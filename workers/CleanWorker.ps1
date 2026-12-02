#Requires -Version 5.0
<#
    CleanWorker.ps1 — 供原生 UI 调用的清理工作进程
    参数：-Ids "id1,id2"  输出：stdout 为 JSON 结果
#>
param(
    [Parameter(Mandatory = $true)][string]$Ids,
    [string]$Drive = 'C:'
)

$ErrorActionPreference = 'Continue'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }

$script:ErrOut = [Console]::OpenStandardError()
function Write-Line([string]$msg) {
    try {
        $b = [Text.Encoding]::UTF8.GetBytes($msg + "`n")
        $script:ErrOut.Write($b, 0, $b.Length)
        $script:ErrOut.Flush()
    } catch { }
}

$script:SelfDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
. (Join-Path $script:SelfDir 'Core.ps1')

$cfg = Load-Rules -RulesFile (Join-Path $script:SelfDir 'rules.json')
$Global:ADC_Drive = $Drive

$idList = @($Ids.Split(',') | Where-Object { $_.Trim() } | ForEach-Object { $_.Trim() })

$isAdmin = $false
try {
    $wid = [Security.Principal.WindowsIdentity]::GetCurrent()
    $isAdmin = ([Security.Principal.WindowsPrincipal]::new($wid)).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)
} catch { }

$freed = [long]0
$okCount = 0
$skipCount = 0
$skipReasons = @{}   # 原因 -> 次数

function Add-SkipReason([string]$raw, [string]$ruleName) {
    $r = [string]$raw
    if ([string]::IsNullOrWhiteSpace($r)) { $r = '未知错误' }

    # ── 提取文件名（便于用户定位）──
    $file = ''
    if ($r -match '文件\s*"([^"]+)"') {
        $file = $matches[1]
    } elseif ($r -match '"([^"]+\.(?:tmp|log|dat|bin|db|baj|db-journal|ldb|cache))"') {
        $file = $matches[1]
    }
    if ($file) {
        $file = Split-Path $file -Leaf
        if (-not $file) { $file = '' }
    }

    # ── 归一化：内部标识 + 小白提示 ──
    $tag = ''
    $hint = ''
    if ($r -match '拒绝访问|Access.*denied|UnauthorizedAccess|无权|权限不足|EPERM|EACCES') {
        $tag  = '权限不足'
        $hint = '需要管理员权限，右键软件选「以管理员身份运行」'
    } elseif ($r -match '占用|in use|正在使用|being used|另一进程|无法访问|正由|locked|EBUSY') {
        $tag  = '文件被占用'
        $hint = '关掉对应软件后再清理'
    } elseif ($r -match '不存在|not exist|NotFound|找不到|no such file|ENOENT') {
        $tag  = '文件已不存在'
        $hint = '可能之前已经清理过了'
    } elseif ($r -match '只读|readonly|ReadOnly') {
        $tag  = '文件是只读'
        $hint = '文件属性被设为只读，删不掉'
    } elseif ($r -match '路径过长|too long|MAX_PATH') {
        $tag  = '路径太长'
        $hint = '路径超过 260 字符，系统限制'
    } elseif ($r -match '目录不为空|directory is not empty|ENOTEMPTY') {
        $tag  = '文件夹没删干净'
        $hint = '里面有删不掉的文件'
    } elseif ($r -match '不支持|unsupported|NotSupported') {
        $tag  = '这类项目不支持删除'
        $hint = '规则类型不支持自动删除'
    } else {
        $tag  = '其他原因'
        $hint = '未知错误'
    }

    # ── 按「规则名 + 原因」聚合 ──
    $key = if ($ruleName) { $ruleName + '||' + $tag } else { '||' + $tag }
    if (-not $script:skipReasons.ContainsKey($key)) {
        $script:skipReasons[$key] = [pscustomobject]@{
            rule  = if ($ruleName) { $ruleName } else { '' }
            tag   = $tag
            hint  = $hint
            count = 0
            files = [System.Collections.Generic.List[string]]::new()
        }
    }
    $script:skipReasons[$key].count++
    if ($file -and $script:skipReasons[$key].files.Count -lt 6) {
        if (-not $script:skipReasons[$key].files.Contains($file)) {
            $script:skipReasons[$key].files.Add($file)
        }
    }
}

$totalIds = [Math]::Max(1, $idList.Count)
$idx = 0

foreach ($id in $idList) {
    $idx++
    $pct = [int](($idx - 1) / $totalIds * 95)

    $rule = @($cfg.rules | Where-Object { $_.id -eq $id })
    if ($rule.Count -eq 0) {
        # 可能是 reportOnly
        $ro = @($cfg.reportOnly | Where-Object { $_.id -eq $id })
        if ($ro.Count -gt 0) {
            Write-Line ('PROGRESS|{0}|{1}' -f $ro[0].name, $pct)
            $r0 = $ro[0]
            foreach ($pat in @($r0.paths)) {
                foreach ($p in @(Expand-RulePath $pat)) {
                    $st = Get-DirSize $p
                    if ($st.Bytes -le 0) { continue }
                    try {
                        [IO.Directory]::Delete($p, $true)
                        $okCount++
                        $freed += $st.Bytes
                    } catch { $skipCount++; Add-SkipReason $_.Exception.Message $r0.name }
                }
            }
        }
        continue
    }

    $r = $rule[0]
    Write-Line ('PROGRESS|{0}|{1}' -f $r.name, $pct)

    $entries = @()
    try { $entries = @(Resolve-Rule -Rule $r) } catch { }
    foreach ($e in $entries) {
        $res = Remove-Entry -Entry $e -Apply
        if ($res.Ok) { $okCount++; $freed += [long]$res.Freed }
        else { $skipCount++; Add-SkipReason $res.Reason $r.name }
    }
}

Write-Line 'PROGRESS|完成|100'

$di = $null
try { $di = [IO.DriveInfo]::new($Drive) } catch { }

$skipDetails = @()
foreach ($k in $skipReasons.Keys) {
    $e = $skipReasons[$k]
    if ($e -is [int] -or $e -is [long]) {
        $skipDetails += [pscustomobject]@{ rule=''; tag='其他原因'; hint=''; count=[int]$e; files=@() }
    } else {
        $skipDetails += [pscustomobject]@{
            rule  = [string]$e.rule
            tag   = [string]$e.tag
            hint  = [string]$e.hint
            count = [int]$e.count
            files = @($e.files)
        }
    }
}
$skipDetails = @($skipDetails | Sort-Object count -Descending)

$result = [pscustomobject]@{
    freed       = $freed
    ok          = $okCount
    skip        = $skipCount
    skipDetails = $skipDetails
    freeGB      = $(if ($di) { [math]::Round($di.AvailableFreeSpace / 1GB, 2) } else { 0 })
}

[Console]::Out.Write(($result | ConvertTo-Json -Compress))
[Console]::Out.Flush()

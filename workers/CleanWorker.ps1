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

function Add-SkipReason([string]$raw) {
    $r = [string]$raw
    if ([string]::IsNullOrWhiteSpace($r)) { $r = '未知原因' }
    # 归一到人类可读的分类
    if ($r -match '拒绝访问|Access.*denied|UnauthorizedAccess|权限') {
        $r = '权限不足（需管理员运行）'
    } elseif ($r -match '占用|in use|正在使用|being used') {
        $r = '文件被占用（程序正在运行）'
    } elseif ($r -match '不存在|not exist|NotFound|找不到') {
        $r = '路径已不存在'
    } elseif ($r -match '只读|readonly|ReadOnly') {
        $r = '文件为只读属性'
    } elseif ($r -match '不支持|unsupported') {
        $r = '规则类型不支持自动删除'
    }
    $script:skipReasons[$r] = [int]$script:skipReasons[$r] + 1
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
                    } catch { $skipCount++; Add-SkipReason $_.Exception.Message }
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
        else { $skipCount++; Add-SkipReason $res.Reason }
    }
}

Write-Line 'PROGRESS|完成|100'

$di = $null
try { $di = [IO.DriveInfo]::new($Drive) } catch { }

$skipDetails = @()
foreach ($k in $skipReasons.Keys) {
    $skipDetails += [pscustomobject]@{ reason = $k; count = $skipReasons[$k] }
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

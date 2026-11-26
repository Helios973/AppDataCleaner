#Requires -Version 3.0
<#
    AutoScan.ps1 — 动态缓存发现（不依赖预写规则）
    遍历 AppData 下所有软件目录，按通用特征名识别缓存子目录。
    配置从 config.json 读取，改配置不用动脚本。
    输出：stdout 为 JSON，stderr 为进度（PROGRESS|名称|百分比）
#>
param(
    [int]$MinSizeMB = 0,
    [int]$MaxDepth = 0
)

$ErrorActionPreference = 'Continue'

$script:ErrOut = [Console]::OpenStandardError()
function Write-Line([string]$msg) {
    try {
        $b = [Text.Encoding]::UTF8.GetBytes($msg + "`n")
        $script:ErrOut.Write($b, 0, $b.Length)
        $script:ErrOut.Flush()
    } catch { }
}

# ══════════ 读配置 ══════════
$script:SelfDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$cfgPath = Join-Path $script:SelfDir 'config.json'

$Cfg = $null
if (Test-Path -LiteralPath $cfgPath) {
    try { $Cfg = Get-Content $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json } catch { }
}

# 默认值（config.json 缺失时的兜底）
$CacheNames = @(
    'Cache','Caches','cache','caches',
    'Code Cache','GPUCache','ShaderCache','DawnCache','GrShaderCache',
    'CachedData','CachedExtensionVSIXs','CachedProfilesData',
    'logs','log','Logs','Log',
    'Crashpad','crash','crash-reports','CrashReports','CrashDumps',
    'blob_storage','CacheStorage','ScriptCache',
    'tmp','temp','Temp','Tmp',
    'startupCache','cache2','shader-cache'
)
$KeepNames = @(
    'User','Users','Profiles','Profile','User Data',
    'resources','node_modules','Extensions','extensions',
    'Local Storage','IndexedDB','databases','Database',
    'settings','config','Config','conf'
)

$TimeoutSec = 180
if ($Cfg -and $Cfg.scan) {
    if ($Cfg.scan.cacheNames) { $CacheNames = @($Cfg.scan.cacheNames) }
    if ($Cfg.scan.keepNames)  { $KeepNames  = @($Cfg.scan.keepNames) }
    if ($Cfg.scan.minSizeMB -and $MinSizeMB -le 0) { $MinSizeMB = [int]$Cfg.scan.minSizeMB }
    if ($Cfg.scan.maxDepth  -and $MaxDepth  -le 0) { $MaxDepth  = [int]$Cfg.scan.maxDepth }
    if ($Cfg.scan.timeoutSec) { $TimeoutSec = [int]$Cfg.scan.timeoutSec }
}
if ($MinSizeMB -le 0) { $MinSizeMB = 20 }
if ($MaxDepth  -le 0) { $MaxDepth  = 3 }

# ══════════ 扫描根目录（从配置或环境变量）══════════
$roots = @()
if ($Cfg -and $Cfg.scan -and $Cfg.scan.roots) {
    foreach ($r in @($Cfg.scan.roots)) {
        $p = [string]$r.env
        if ($p -like '*|*') {
            $parts = $p.Split('|')
            $base = [Environment]::GetEnvironmentVariable($parts[0])
            if ($base) { $p = Join-Path $base $parts[1] } else { $p = '' }
        } else {
            $p = [Environment]::GetEnvironmentVariable($p)
        }
        if ($p -and (Test-Path -LiteralPath $p)) {
            $roots += @{ Path = $p; Label = [string]$r.label }
        }
    }
}
if ($roots.Count -eq 0) {
    if ($env:LOCALAPPDATA) { $roots += @{ Path = $env:LOCALAPPDATA; Label = 'Local' } }
    if ($env:APPDATA)      { $roots += @{ Path = $env:APPDATA;      Label = 'Roaming' } }
    $ll = Join-Path $env:USERPROFILE 'AppData\LocalLow'
    if (Test-Path -LiteralPath $ll) { $roots += @{ Path = $ll; Label = 'LocalLow' } }
}

# ══════════ 读注册表：软件名映射 ══════════
Write-Line 'PROGRESS|读取已安装软件|3'

$appMap = @{}
$uninstPaths = @(
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
)
foreach ($up in $uninstPaths) {
    try {
        Get-ItemProperty $up -ErrorAction SilentlyContinue |
            Where-Object { $_.DisplayName -and -not $_.SystemComponent } |
            ForEach-Object {
                $dn = [string]$_.DisplayName
                if (-not $dn) { return }
                $key = ($dn -replace '\s*\(.*?\)', '' -replace '\d+(\.\d+)+.*', '' -replace '\s+$', '').Trim()
                if ($key.Length -ge 2) { $appMap[$key.ToLower()] = $dn }
                if ($_.InstallLocation) {
                    $leaf = Split-Path ([string]$_.InstallLocation) -Leaf
                    if ($leaf -and $leaf.Length -ge 2) { $appMap[$leaf.ToLower()] = $dn }
                }
            }
    } catch { }
}

# ══════════ 目录大小（带截止时间）══════════
function Get-SizeFast {
    param([string]$Dir, [datetime]$Deadline)

    $bytes = [long]0
    $files = 0
    $loops = 0

    try {
        $stack = New-Object System.Collections.Stack
        $stack.Push($Dir)

        while ($stack.Count -gt 0) {
            $loops++
            if (($loops % 400) -eq 0 -and (Get-Date) -gt $Deadline) { break }

            $cur = $stack.Pop()
            try {
                foreach ($f in [IO.Directory]::EnumerateFiles($cur)) {
                    try {
                        $bytes += (New-Object IO.FileInfo $f).Length
                        $files++
                    } catch { }
                }
                foreach ($d in [IO.Directory]::EnumerateDirectories($cur)) {
                    try {
                        $di = New-Object IO.DirectoryInfo $d
                        if (-not ($di.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                            $stack.Push($d)
                        }
                    } catch { }
                }
            } catch { }
        }
    } catch { }

    return [pscustomobject]@{ Bytes = $bytes; Files = $files }
}

# ══════════ 在软件目录内找缓存子目录 ══════════
function Find-CacheDirs {
    param([string]$AppDir, [int]$Depth)

    $found = @()
    $queue = New-Object System.Collections.Queue
    $queue.Enqueue([pscustomobject]@{ Path = $AppDir; D = 0 })

    while ($queue.Count -gt 0) {
        $item = $queue.Dequeue()
        if ($item.D -ge $Depth) { continue }

        try {
            foreach ($sub in [IO.Directory]::EnumerateDirectories($item.Path)) {
                $nm = [IO.Path]::GetFileName($sub)

                # 用户数据目录：不再深入
                if ($KeepNames -contains $nm) { continue }

                if ($CacheNames -contains $nm) {
                    $found += $sub
                    continue
                }

                $queue.Enqueue([pscustomobject]@{ Path = $sub; D = ($item.D + 1) })
            }
        } catch { }
    }

    return $found
}

# ══════════ 枚举候选软件目录 ══════════
$candidates = @()
foreach ($r in $roots) {
    try {
        $subs = Get-ChildItem -LiteralPath $r.Path -Force -ErrorAction SilentlyContinue
        foreach ($d in $subs) {
            if ($d.PSIsContainer) {
                $candidates += [pscustomobject]@{ Path = $d.FullName; Name = $d.Name; Root = $r.Label }
            }
        }
    } catch { }
}

$total = $candidates.Count
$i = 0
$deadline = (Get-Date).AddSeconds($TimeoutSec)
$items = @()
$grandTotal = [long]0

foreach ($c in $candidates) {
    $i++

    if ((Get-Date) -gt $deadline) { break }

    $pct = [int]($i / [Math]::Max(1, $total) * 90) + 8
    Write-Line ('PROGRESS|{0}|{1}' -f $c.Name, $pct)

    # 整个软件目录小于阈值就跳过
    $appSize = Get-SizeFast -Dir $c.Path -Deadline $deadline
    if ($appSize.Bytes -lt ($MinSizeMB * 1MB)) { continue }

    # 找缓存子目录
    $cacheDirs = @(Find-CacheDirs -AppDir $c.Path -Depth $MaxDepth)
    if ($cacheDirs.Count -eq 0) { continue }

    $cacheBytes = [long]0
    $cacheFiles = 0
    $fullPaths = @()
    $relPaths = @()

    foreach ($cd in $cacheDirs) {
        $st = Get-SizeFast -Dir $cd -Deadline $deadline
        if ($st.Bytes -le 0) { continue }

        $cacheBytes += $st.Bytes
        $cacheFiles += $st.Files
        $fullPaths += $cd

        $rel = $cd
        foreach ($r in $roots) {
            if ($rel.StartsWith($r.Path, [StringComparison]::OrdinalIgnoreCase)) {
                $rel = $r.Label + $rel.Substring($r.Path.Length)
                break
            }
        }
        $relPaths += $rel
    }

    if ($cacheBytes -lt ($MinSizeMB * 1MB)) { continue }

    $grandTotal += $cacheBytes

    # 匹配软件名
    $appName = $c.Name
    $lk = $c.Name.ToLower()
    if ($appMap.ContainsKey($lk)) {
        $appName = $appMap[$lk]
    } else {
        foreach ($k in $appMap.Keys) {
            if ($k.Length -ge 3 -and $lk.Contains($k)) { $appName = $appMap[$k]; break }
        }
    }

    $items += [pscustomobject]@{
        id       = 'auto-' + ($c.Name -replace '[^\w]', '-').ToLower()
        name     = $appName + ' 缓存'
        app      = $appName
        size     = $cacheBytes
        files    = $cacheFiles
        risk     = 'confirm'
        category = 'software'
        root     = $c.Root
        path     = $(if ($relPaths.Count -gt 0) { $relPaths[0] } else { '' })
        fullPath = $(if ($fullPaths.Count -gt 0) { $fullPaths[0] } else { '' })
        allPaths = $fullPaths
        allRel   = $relPaths
        count    = $cacheDirs.Count
        note     = '动态识别：该软件目录下的缓存子目录，删后会自动重建'
        auto     = $true
    }
}

Write-Line 'PROGRESS|完成|100'

$items = @($items | Sort-Object size -Descending)

$result = [pscustomobject]@{
    total  = $grandTotal
    count  = $items.Count
    method = 'auto-discovery'
    items  = $items
}

[Console]::Out.Write(($result | ConvertTo-Json -Depth 6 -Compress))
[Console]::Out.Flush()

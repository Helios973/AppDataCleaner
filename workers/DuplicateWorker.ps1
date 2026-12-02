#Requires -Version 3.0
<#
    DuplicateWorker.ps1 — 重复文件检测
    三阶段比对：大小分组 → 首尾 4KB → 全文件 SHA-256
    输出：stdout = JSON，stderr = PROGRESS|名称|百分比
#>
param(
    [string]$Drives = 'C:',
    [int]$MinSizeMB = 10,
    [int]$MaxDepth = 0,
    [int]$TimeoutSec = 300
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

# 系统路径：落在这些位置的重复文件不能随便删
$SystemPaths = @(
    '\Program Files\', '\Program Files (x86)\',
    '\Windows\', '\ProgramData\Microsoft\',
    '\ProgramData\Package Cache\',
    '\Windows\WinSxS\', '\Windows\System32\'
)

$SkipDirs = @(
    '\Windows\', '\$Recycle.Bin\', '\System Volume Information\',
    '\Windows.old\', '\node_modules\', '\.git\', '\ProgramData\Microsoft\Windows\WER\'
)

function Test-Skip([string]$path) {
    foreach ($s in $SkipDirs) {
        if ($path.IndexOf($s, [StringComparison]::OrdinalIgnoreCase) -ge 0) { return $true }
    }
    return $false
}

$minBytes = [long]$MinSizeMB * 1MB
$deadline = (Get-Date).AddSeconds($TimeoutSec)
$drives = $Drives -split ',' | ForEach-Object { $_.Trim() }

# ══════════ 阶段 1：按大小分组 ══════════
Write-Line 'PROGRESS|扫描文件|2'

$bySize = @{}      # size -> List[path]
$scanned = 0
$driveIdx = 0

foreach ($drv in $drives) {
    $driveIdx++
    $root = if ($drv -match '^[A-Za-z]:') { $drv + '\' } else { $drv }
    if (-not (Test-Path -LiteralPath $root)) { continue }

    $stack = New-Object System.Collections.Stack
    $stack.Push(@($root, 0))
    $loops = 0

    while ($stack.Count -gt 0) {
        if ((Get-Date) -gt $deadline) { break }

        $item = $stack.Pop()
        $cur = $item[0]
        $depth = $item[1]
        $loops++

        if (($loops % 500) -eq 0) {
            $pct = [int](($driveIdx - 1) / [Math]::Max(1, $drives.Count) * 35) + 2
            Write-Line ('PROGRESS|扫描 {0} (已看 {1} 目录)|{2}' -f $drv, $loops, $pct)
        }

        try {
            foreach ($f in [IO.Directory]::EnumerateFiles($cur)) {
                $scanned++
                try {
                    $fi = New-Object IO.FileInfo $f
                    $len = $fi.Length
                    if ($len -lt $minBytes) { continue }
                    if (Test-Skip $f) { continue }

                    if (-not $bySize.ContainsKey($len)) {
                        $bySize[$len] = [System.Collections.Generic.List[string]]::new()
                    }
                    $bySize[$len].Add($fi.FullName)
                } catch { }
            }

            if ($MaxDepth -gt 0 -and $depth -ge $MaxDepth) { continue }

            foreach ($d in [IO.Directory]::EnumerateDirectories($cur)) {
                try {
                    $di = New-Object IO.DirectoryInfo $d
                    if ($di.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
                    if (Test-Skip $d) { continue }
                    $stack.Push(@($d, ($depth + 1)))
                } catch { }
            }
        } catch { }
    }
}

# 只保留有重复的
$candidates = @()
foreach ($k in $bySize.Keys) {
    if ($bySize[$k].Count -gt 1) {
        $candidates += [pscustomobject]@{ Size = $k; Files = $bySize[$k] }
    }
}

Write-Line ('PROGRESS|大小分组完成: {0} 组候选|38' -f $candidates.Count)

# ══════════ 阶段 2：首尾 4KB 比对 ══════════
$CHUNK = 4096

function Get-HeadTailHash([string]$path, [long]$size) {
    try {
        $fs = [IO.File]::Open($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
        try {
            $buf = New-Object byte[] $CHUNK
            # 头 4KB
            $n1 = $fs.Read($buf, 0, $CHUNK)
            $head = [BitConverter]::ToString($buf, 0, $n1)

            # 尾 4KB
            $seek = [Math]::Max(0, $size - $CHUNK)
            $fs.Seek($seek, [IO.SeekOrigin]::Begin) | Out-Null
            $buf2 = New-Object byte[] $CHUNK
            $n2 = $fs.Read($buf2, 0, $CHUNK)
            $tail = [BitConverter]::ToString($buf2, 0, $n2)

            return ($head + '|' + $tail + '|' + $size)
        } finally { $fs.Close() }
    } catch { return $null }
}

$stage2 = @{}      # size|headtail -> List[path]
$idx = 0
$total = $candidates.Count

foreach ($c in $candidates) {
    $idx++
    if ((Get-Date) -gt $deadline) { break }

    if (($idx % 20) -eq 0) {
        $pct = 38 + [int]($idx / [Math]::Max(1, $total) * 30)
        Write-Line ('PROGRESS|比对首尾块 {0}/{1}|{2}' -f $idx, $total, $pct)
    }

    foreach ($f in $c.Files) {
        $h = Get-HeadTailHash -path $f -size $c.Size
        if (-not $h) { continue }
        if (-not $stage2.ContainsKey($h)) {
            $stage2[$h] = [System.Collections.Generic.List[string]]::new()
        }
        $stage2[$h].Add($f)
    }
}

$stage2Groups = @($stage2.Keys | Where-Object { $stage2[$_].Count -gt 1 })

Write-Line ('PROGRESS|首尾比对完成: {0} 组|70' -f $stage2Groups.Count)

# ══════════ 阶段 3：全文件 SHA-256 ══════════
$finalGroups = @()
$idx2 = 0
$total2 = $stage2Groups.Count

foreach ($k in $stage2Groups) {
    $idx2++
    if ((Get-Date) -gt $deadline) { break }

    if (($idx2 % 5) -eq 0) {
        $pct = 70 + [int]($idx2 / [Math]::Max(1, $total2) * 25)
        Write-Line ('PROGRESS|计算哈希 {0}/{1}|{2}' -f $idx2, $total2, $pct)
    }

    $hashes = @{}
    foreach ($f in $stage2[$k]) {
        try {
            $sha = (Get-FileHash -LiteralPath $f -Algorithm SHA256 -ErrorAction Stop).Hash
            if (-not $hashes.ContainsKey($sha)) {
                $hashes[$sha] = [System.Collections.Generic.List[string]]::new()
            }
            $hashes[$sha].Add($f)
        } catch { }
    }

    foreach ($h in $hashes.Keys) {
        $list = $hashes[$h]
        if ($list.Count -lt 2) { continue }

        $size = 0
        try { $size = (New-Object IO.FileInfo $list[0]).Length } catch { }

        $files = @()
        foreach ($p in $list) {
            $fi = $null
            try { $fi = New-Object IO.FileInfo $p } catch { }
            $files += [pscustomobject]@{
                path  = $p
                mtime = $(if ($fi) { $fi.LastWriteTime.ToString('yyyy-MM-dd HH:mm') } else { '' })
                size  = $(if ($fi) { $fi.Length } else { 0 })
            }
        }

        # 判定是否系统组件
        $isSystem = $false
        $sysCount = 0
        foreach ($fp in $list) {
            $isSys = $false
            foreach ($sp in $SystemPaths) {
                if ($fp.IndexOf($sp, [StringComparison]::OrdinalIgnoreCase) -ge 0) {
                    $isSys = $true
                    break
                }
            }
            if ($isSys) { $sysCount++ }
        }
        # 任意一个在系统路径 → 标记为系统组件（保守策略）
        if ($sysCount -gt 0) { $isSystem = $true }

        $finalGroups += [pscustomobject]@{
            hash     = $h.Substring(0, 16)
            size     = $size
            count    = $list.Count
            wasted   = $size * ($list.Count - 1)
            isSystem = $isSystem
            sysCount = $sysCount
            files    = $files
        }
    }
}

Write-Line 'PROGRESS|完成|100'

# ══════════ 汇总 ══════════
$finalGroups = @($finalGroups | Sort-Object wasted -Descending)
$totalWasted = ($finalGroups | Measure-Object wasted -Sum).Sum
$totalFiles = ($finalGroups | Measure-Object count -Sum).Sum

# 分开统计
$sysGroups = @($finalGroups | Where-Object { $_.isSystem })
$usrGroups = @($finalGroups | Where-Object { -not $_.isSystem })
$sysWasted = ($sysGroups | Measure-Object wasted -Sum).Sum
$usrWasted = ($usrGroups | Measure-Object wasted -Sum).Sum

$result = [pscustomobject]@{
    scanned     = $scanned
    groupCount  = $finalGroups.Count
    fileCount   = $totalFiles
    totalWasted = $totalWasted
    sysCount    = $sysGroups.Count
    sysWasted   = $sysWasted
    usrCount    = $usrGroups.Count
    usrWasted   = $usrWasted
    minMB       = $MinSizeMB
    drives      = $drives
    groups      = $finalGroups
}

$json = $result | ConvertTo-Json -Depth 6 -Compress
$outBytes = [Text.Encoding]::UTF8.GetBytes($json)
$stdout = [Console]::OpenStandardOutput()
$stdout.Write($outBytes, 0, $outBytes.Length)
$stdout.Flush()

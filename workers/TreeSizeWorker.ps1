#Requires -Version 3.0
<#
    TreeSizeWorker.ps1 — 完整目录树扫描（流式）
    Depth=0 表示不限深度，只按 MinSizeMB 剪枝
#>
param(
    [string]$Path = '',
    [int]$Depth = 0,
    [int]$MinSizeMB = 50,
    [int]$TimeoutSec = 600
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

if ([string]::IsNullOrWhiteSpace($Path)) { $Path = $env:LOCALAPPDATA }
if (-not (Test-Path -LiteralPath $Path)) {
    Write-Line 'DONE|{"error":"路径不存在"}'
    exit
}

$script:Deadline = (Get-Date).AddSeconds($TimeoutSec)
$script:MinBytes = [long]$MinSizeMB * 1MB
$script:NodeCount = 0
$script:TotalCount = 0

# ══════════ 算目录大小（递归，带剪枝）══════════
function Get-DirSize([string]$Dir) {
    $sz = [long]0
    $stack = New-Object System.Collections.Stack
    $stack.Push($Dir)
    $loops = 0
    while ($stack.Count -gt 0) {
        if ((Get-Date) -gt $script:Deadline) { break }
        $loops++
        $cur = $stack.Pop()
        try {
            foreach ($f in [IO.Directory]::EnumerateFiles($cur)) {
                try { $sz += (New-Object IO.FileInfo $f).Length } catch { }
            }
            foreach ($d in [IO.Directory]::EnumerateDirectories($cur)) {
                try {
                    $di = New-Object IO.DirectoryInfo $d
                    if ($di.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
                    $stack.Push($d)
                } catch { }
            }
        } catch { }
    }
    return $sz
}

# ══════════ 递归构建节点树 ══════════
function Build-Node {
    param([string]$Dir, [int]$CurDepth)

    if ((Get-Date) -gt $script:Deadline) { return $null }

    $name = Split-Path $Dir -Leaf
    if (-not $name) { $name = $Dir }

    $ownSize = [long]0
    try {
        foreach ($f in [IO.Directory]::EnumerateFiles($Dir)) {
            try { $ownSize += (New-Object IO.FileInfo $f).Length } catch { }
        }
    } catch { }

    $totalSize = $ownSize
    $kids = [System.Collections.Generic.List[object]]::new()

    # 深度限制：0 = 不限
    $canGoDeeper = ($Depth -eq 0) -or ($CurDepth -lt $Depth)

    if ($canGoDeeper) {
        try {
            $subDirs = @([IO.Directory]::EnumerateDirectories($Dir))
            foreach ($d in $subDirs) {
                if ((Get-Date) -gt $script:Deadline) { break }
                try {
                    $di = New-Object IO.DirectoryInfo $d
                    if ($di.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
                    if ($d -match '\\\$Recycle\.Bin|\\System Volume Information') { continue }

                    # 先快速算这个子目录总大小
                    $childSize = Get-DirSize $d
                    $totalSize += $childSize

                    # 只保留够大的
                    if ($childSize -lt $script:MinBytes) { continue }

                    # 递归构建（只有够大才深入）
                    $childNode = Build-Node -Dir $d -CurDepth ($CurDepth + 1)
                    if ($childNode) {
                        $childNode.size = $childSize
                        $kids.Add($childNode)
                    } else {
                        $kids.Add([pscustomobject]@{
                            name = Split-Path $d -Leaf
                            path = $d
                            size = $childSize
                            children = @()
                        })
                    }
                } catch { }
            }
        } catch { }
    } else {
        # 达到深度上限，只算剩余大小
        try {
            foreach ($d in [IO.Directory]::EnumerateDirectories($Dir)) {
                try {
                    $di = New-Object IO.DirectoryInfo $d
                    if ($di.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
                    $totalSize += Get-DirSize $d
                } catch { }
            }
        } catch { }
    }

    return [pscustomobject]@{
        name     = $name
        path     = $Dir
        size     = $totalSize
        own      = $ownSize
        children = @($kids | Sort-Object size -Descending)
    }
}

# ══════════ 主流程 ══════════
$rootName = Split-Path $Path -Leaf
if (-not $rootName) { $rootName = $Path }

Write-Line ('PROGRESS|列出顶层目录|1')

$topDirs = @()
try {
    foreach ($d in [IO.Directory]::EnumerateDirectories($Path)) {
        try {
            $di = New-Object IO.DirectoryInfo $d
            if ($di.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
            if ($d -match '\\\$Recycle\.Bin|\\System Volume Information') { continue }
            $topDirs += $d
        } catch { }
    }
} catch { }

$rootOwn = [long]0
try {
    foreach ($f in [IO.Directory]::EnumerateFiles($Path)) {
        try { $rootOwn += (New-Object IO.FileInfo $f).Length } catch { }
    }
} catch { }

$total = $rootOwn
$done = 0
$totalCount = [Math]::Max(1, $topDirs.Count)

$childNodes = [System.Collections.Generic.List[object]]::new()

foreach ($d in $topDirs) {
    if ((Get-Date) -gt $script:Deadline) { Write-Line 'PROGRESS|超时|99'; break }

    $done++
    $name = Split-Path $d -Leaf
    Write-Line ('PROGRESS|{0} ({1}/{2})|{3}' -f $name, $done, $totalCount, [int]($done / $totalCount * 95))

    $node = Build-Node -Dir $d -CurDepth 1
    if (-not $node) { continue }

    $total += $node.size
    $childNodes.Add($node)

    # ★ 流式推送：扫完一个顶层目录立刻发出去
    $nodeJson = $node | ConvertTo-Json -Depth 30 -Compress
    Write-Line ('NODE|{0}' -f $nodeJson)
}

$root = [pscustomobject]@{
    name     = $rootName
    path     = $Path
    size     = $total
    own      = $rootOwn
    children = @($childNodes | Sort-Object size -Descending)
}

Write-Line 'PROGRESS|完成|100'

$result = [pscustomobject]@{
    root = $root
    path = $Path
}

$finalJson = $result | ConvertTo-Json -Depth 40 -Compress
Write-Line ('DONE|{0}' -f $finalJson)

$outBytes = [Text.Encoding]::UTF8.GetBytes($finalJson)
$stdout = [Console]::OpenStandardOutput()
$stdout.Write($outBytes, 0, $outBytes.Length)
$stdout.Flush()

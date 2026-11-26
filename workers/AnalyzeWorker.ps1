#Requires -Version 5.0
<#
    AnalyzeWorker.ps1 — 目录占用分析
    列出指定路径下各子目录的大小，按从大到小排序。
    输出：stdout 为 JSON，stderr 为进度（PROGRESS|名称|百分比）
#>
param(
    [string]$Path = '',
    [int]$Top = 0,
    [int]$TimeoutSec = 60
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

$script:SelfDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$core = Join-Path $script:SelfDir 'Core.ps1'
if (Test-Path -LiteralPath $core) { . $core }

function Get-Size2 {
    param([string]$Dir, [datetime]$Deadline = [datetime]::MaxValue)
    $bytes = [long]0; $files = 0
    try {
        $stack = New-Object System.Collections.Stack
        $stack.Push($Dir)
        $loops = 0
        while ($stack.Count -gt 0) {
            $loops++
            if (($loops % 200) -eq 0 -and (Get-Date) -gt $Deadline) { break }
            $cur = $stack.Pop()
            try {
                foreach ($f in [IO.Directory]::EnumerateFiles($cur)) {
                    try { $bytes += (New-Object IO.FileInfo $f).Length; $files++ } catch { }
                }
                foreach ($d in [IO.Directory]::EnumerateDirectories($cur)) {
                    try {
                        $di = New-Object IO.DirectoryInfo $d
                        if (-not ($di.Attributes -band [IO.FileAttributes]::ReparsePoint)) { $stack.Push($d) }
                    } catch { }
                }
            } catch { }
        }
    } catch { }
    return [pscustomobject]@{ Bytes = $bytes; Files = $files }
}

if ([string]::IsNullOrWhiteSpace($Path)) {
    $Path = [Environment]::GetFolderPath('LocalApplicationData')
}
if (-not (Test-Path -LiteralPath $Path)) {
    [Console]::Out.Write('{"error":"路径不存在"}')
    exit
}

Write-Line ('PROGRESS|枚举 {0}|5' -f $Path)

$dirs = @()
try {
    $dirs = @([IO.Directory]::GetDirectories($Path))
} catch {
    [Console]::Out.Write('{"error":"无法读取目录"}')
    exit
}

$total = $dirs.Count
$i = 0
$rows = @()
$deadline = (Get-Date).AddSeconds($TimeoutSec)
$timedOut = $false

foreach ($d in $dirs) {
    if ((Get-Date) -gt $deadline) { $timedOut = $true; break }
    $i++
    $nm = [IO.Path]::GetFileName($d)
    $pct = if ($total -gt 0) { [int](($i - 1) / $total * 90) + 5 } else { 50 }
    Write-Line ('PROGRESS|{0}|{1}' -f $nm, $pct)

    $st = Get-Size2 -Dir $d -Deadline $deadline
    if ($st.Bytes -le 0) { continue }

    $rows += [pscustomobject]@{
        name  = $nm
        path  = $d
        size  = $st.Bytes
        files = $st.Files
    }
}

$rows = @($rows | Sort-Object size -Descending)
if ($Top -gt 0) { $rows = @($rows | Select-Object -First $Top) }

$totalBytes = [long]0
foreach ($r in $rows) { $totalBytes += $r.size }

Write-Line 'PROGRESS|完成|100'

$result = [pscustomobject]@{
    root      = $Path
    total     = $totalBytes
    count     = $rows.Count
    timedOut  = $timedOut
    scanned   = $i
    totalDirs = $total
    items     = $rows
}

[Console]::Out.Write(($result | ConvertTo-Json -Depth 5 -Compress))
[Console]::Out.Flush()

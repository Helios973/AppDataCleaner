#Requires -Version 3.0
<#
    BigFileWorker.ps1 — 大文件扫描
    找出指定磁盘上超过阈值的单个文件，按类型分类。
    输出：stdout = JSON，stderr = PROGRESS|名称|百分比
#>
param(
    [int]$MinSizeMB = 300,
    [string]$Drives = 'C:',
    [int]$TimeoutSec = 300,
    [int]$MaxDepth = 0,
    [switch]$IncludeSystem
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

# ── 文件类型分类 ──
$TypeMap = @{
    # 视频
    '.mp4'='video'; '.mkv'='video'; '.avi'='video'; '.mov'='video'; '.wmv'='video'
    '.flv'='video'; '.webm'='video'; '.m4v'='video'; '.ts'='video'; '.mpg'='video'
    # 镜像
    '.iso'='image'; '.img'='image'; '.wim'='image'; '.esd'='image'; '.dmg'='image'
    '.ozip'='image'
    # 压缩包
    '.zip'='archive'; '.7z'='archive'; '.rar'='archive'; '.tar'='archive'
    '.gz'='archive'; '.bz2'='archive'; '.xz'='archive'; '.zst'='archive'
    # 虚拟机 / 磁盘
    '.vdi'='vm'; '.vhd'='vm'; '.vhdx'='vm'; '.vmdk'='vm'; '.qcow2'='vm'
    '.vmem'='vm'; '.vmsn'='vm'; '.vmsd'='vm'
    # AI 模型
    '.gguf'='model'; '.safetensors'='model'; '.ckpt'='model'; '.pt'='model'
    '.pth'='model'; '.onnx'='model'; '.bin'='model'; '.h5'='model'; '.pkl'='model'
    # 安装包
    '.exe'='installer'; '.msi'='installer'; '.appx'='installer'; '.msix'='installer'
    # 转储
    '.dmp'='dump'; '.mdmp'='dump'
    # 数据库
    '.mdf'='database'; '.ldf'='database'; '.sqlite'='database'; '.db'='database'
}

function Get-FileType([string]$ext) {
    $e = $ext.ToLower()
    if ($TypeMap.ContainsKey($e)) { return $TypeMap[$e] }
    return 'other'
}

# 无扩展名或无匹配时，按路径特征判断
function Get-FileTypeByPath([string]$path, [string]$ext) {
    $byExt = Get-FileType $ext
    if ($byExt -ne 'other') { return $byExt }

    $lp = $path.ToLower()
    # HuggingFace / 模型缓存
    if ($lp -match '\\models\\blobs\\|\\huggingface\\|\\\.cache\\huggingface|\\ollama\\models|\\lm-studio\\.*models') { return 'model' }
    # 浏览器 / 应用缓存的大 blob
    if ($lp -match '\\cache\\|\\gpucache\\') { return 'other' }
    # 录屏（ev4a 是 EVCapture 格式）
    if ($lp -match '\.ev4a$|\\录屏\\|\\视频\\|\\obs|\\record') { return 'video' }
    # 抓包 / 内存转储
    if ($lp -match '\.vmem$|\.vmsn$|\\_scan\\|\.pcap$') { return 'vm' }
    # 数据库
    if ($lp -match '\.sqlite|\.mdf$|\.ldf$|\.db$') { return 'database' }
    return 'other'
}

# ── 系统目录（默认跳过，避免扫到系统文件）──
$SkipDirs = @(
    '\Windows\', '\$Recycle.Bin\', '\System Volume Information\',
    '\Windows.old\', '\ProgramData\Microsoft\Windows\WER\',
    '\node_modules\', '\.git\'
)

function Test-Skip([string]$path) {
    if ($IncludeSystem) { return $false }
    # 根路径本身不算跳过（否则扫描 C:\Windows 会全部命中）
    if ($path.TrimEnd('\') -eq $script:SkipRoot.TrimEnd('\')) { return $false }
    foreach ($s in $SkipDirs) {
        if ($path.IndexOf($s, [StringComparison]::OrdinalIgnoreCase) -ge 0) { return $true }
    }
    return $false
}

$script:SkipRoot = if ($Drives -match '^[A-Za-z]:') { ($Drives -split ',')[0].Trim() + '\' } else { $Drives }
$minBytes = [long]$MinSizeMB * 1MB
$deadline = (Get-Date).AddSeconds($TimeoutSec)
$drives = $Drives -split ',' | ForEach-Object { $_.Trim() }
$items = @()
$grandTotal = [long]0
$scanned = 0

$driveIdx = 0
foreach ($drv in $drives) {
    $driveIdx++
    $root = if ($drv -match '^[A-Za-z]:') { $drv + '\' } else { $drv }
    if (-not (Test-Path -LiteralPath $root)) { continue }

    Write-Line ('PROGRESS|扫描 {0}|{1}' -f $drv, [int](($driveIdx - 1) / [Math]::Max(1, $drives.Count) * 90))

    try {
        $stack = New-Object System.Collections.Stack
        $stack.Push(@($root, 0))
        $loops = 0

        while ($stack.Count -gt 0) {
            if ((Get-Date) -gt $deadline) { break }

            $item = $stack.Pop()
            $cur = $item[0]
            $curDepth = $item[1]
            $loops++

            # 每 300 个目录更新一次进度
            if (($loops % 300) -eq 0) {
                $pct = [int](($driveIdx - 1) / [Math]::Max(1, $drives.Count) * 90) + [Math]::Min(8, [int]($loops / 2000))
                Write-Line ('PROGRESS|扫描 {0} (已看 {1} 个目录)|{2}' -f $drv, $loops, $pct)
            }

            try {
                # 文件
                foreach ($f in [IO.Directory]::EnumerateFiles($cur)) {
                    $scanned++
                    try {
                        $fi = New-Object IO.FileInfo $f
                        if ($fi.Length -ge $minBytes -and -not (Test-Skip $f)) {
                            $items += [pscustomobject]@{
                                path  = $fi.FullName
                                size  = $fi.Length
                                ext   = $fi.Extension
                                type  = (Get-FileTypeByPath $fi.FullName $fi.Extension)
                                mtime = $fi.LastWriteTime.ToString('yyyy-MM-dd')
                                drive = $drv
                            }
                        }
                    } catch { }
                }

                # 子目录（深度限制）
                if ($MaxDepth -gt 0 -and $curDepth -ge $MaxDepth) { continue }

                foreach ($d in [IO.Directory]::EnumerateDirectories($cur)) {
                    try {
                        $di = New-Object IO.DirectoryInfo $d
                        if ($di.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
                        if (Test-Skip $d) { continue }
                        $stack.Push(@($d, ($curDepth + 1)))
                    } catch { }
                }
            } catch { }
        }
    } catch { }
}

Write-Line 'PROGRESS|整理结果|95'

$items = @($items | Sort-Object size -Descending)
$grandTotal = ($items | Measure-Object size -Sum).Sum

# ── 按类型汇总 ──
# ── 按扩展名汇总（找体积大户）──
$byExt = @{}
foreach ($it in $items) {
    $e = if ($it.ext) { $it.ext.ToLower() } else { "(无扩展名)" }
    if (-not $byExt.ContainsKey($e)) {
        $byExt[$e] = [pscustomobject]@{ ext = $e; count = 0; size = [long]0 }
    }
    $byExt[$e].count++
    $byExt[$e].size += $it.size
}
$extSummary = @($byExt.Values | Sort-Object size -Descending | Select-Object -First 20)

$byType = @{}
foreach ($it in $items) {
    if (-not $byType.ContainsKey($it.type)) {
        $byType[$it.type] = [pscustomobject]@{ type = $it.type; count = 0; size = [long]0 }
    }
    $byType[$it.type].count++
    $byType[$it.type].size += $it.size
}
$typeSummary = @($byType.Values | Sort-Object size -Descending)

Write-Line 'PROGRESS|完成|100'

$result = [pscustomobject]@{
    total   = $grandTotal
    count   = $items.Count
    scanned = $scanned
    minMB   = $MinSizeMB
    maxDepth = $MaxDepth
    drives  = $drives
    byType  = $typeSummary
    byExt   = $extSummary
    items   = $items
}

$json = $result | ConvertTo-Json -Depth 6 -Compress
$outBytes = [Text.Encoding]::UTF8.GetBytes($json)
$stdout = [Console]::OpenStandardOutput()
$stdout.Write($outBytes, 0, $outBytes.Length)
$stdout.Flush()

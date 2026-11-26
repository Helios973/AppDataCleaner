#Requires -Version 5.0
<#
    ScanWorker.ps1 — 供原生 UI 调用的扫描工作进程
    输出：stdout 为 JSON 结果，stderr 为进度行（PROGRESS|当前项|百分比）
#>
param(
    [string]$Drive = 'C:',
    [switch]$IncludeConfirm
)

$ErrorActionPreference = 'Continue'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }

# 进度走 UTF-8 字节直写，绕开控制台代码页（否则中文到 C# 端变乱码）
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

$isAdmin = $false
try {
    $wid = [Security.Principal.WindowsIdentity]::GetCurrent()
    $isAdmin = ([Security.Principal.WindowsPrincipal]::new($wid)).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)
} catch { }

$rules = @($cfg.rules | Where-Object {
    $scope = if ($_.driveScope) { [string]$_.driveScope } else { 'system' }
    if ($scope -eq 'all') { return $true }
    return ($Drive -eq 'C:')
})
# 注意：risk 只是 UI 标记（safe/confirm/readonly），不参与扫描过滤。
# 之前这里排除 confirm 导致微信/浏览器/WPS 等大项全部扫不到。
if (-not $isAdmin) {
    $rules = @($rules | Where-Object { -not $_.adminOnly })
}

$items = @()
$total = [long]0
$i = 0
$n = [Math]::Max(1, $rules.Count)

foreach ($r in $rules) {
    $i++
    Write-Line ('PROGRESS|{0}|{1}' -f $r.name, [int](($i-1)/$n*100))

    $entries = @()
    try { $entries = @(Resolve-Rule -Rule $r) } catch { $entries = @() }
    if ($entries.Count -eq 0) { continue }

    $sum = [long]0
    foreach ($e in $entries) { $sum += [long]$e.Bytes }
    $isSpecial = ($r.type -eq 'special' -or $r.type -eq 'registry')
    if ($sum -le 0 -and -not $isSpecial) { continue }

    $appInfo = Get-AppSummary -Entries $entries -Rule $r
    $note = [string]$appInfo.Purpose
    if (-not $note) { $note = [string]$r.note }

    $pathText = ''
    if ($entries.Count -gt 0) {
        $pathText = Get-RelPath ([string]$entries[0].Path)
        if ($entries.Count -gt 1) { $pathText += ('  等 {0} 处' -f $entries.Count) }
    }

    $total += $sum

    # 全部路径（供右栏逐条展开 + 逐个打开）
    $allPaths = @()
    $allRel = @()
    foreach ($e in $entries) {
        $ap = [string]$e.Path
        if ($ap) {
            $allPaths += $ap
            $allRel += (Get-RelPath $ap)
        }
    }

    $fullPath = ''
    if ($entries.Count -gt 0) { $fullPath = [string]$entries[0].Path }

    $items += [pscustomobject]@{
        id       = [string]$r.id
        name     = [string]$r.name
        size     = $sum
        risk     = $(if ($r.risk -eq 'safe') { 'safe' } else { 'confirm' })
        category = $(if ($r.category) { [string]$r.category } else { 'software' })
        app      = [string]$appInfo.App
        path     = $pathText
        fullPath = $fullPath
        allPaths = $allPaths
        allRel   = $allRel
        note     = $note
        count    = $entries.Count
        admin    = [bool]$r.adminOnly
    }
}

# 仅报告项
if ($cfg.reportOnly) {
    foreach ($ro in @($cfg.reportOnly)) {
        $roScope = if ($ro.driveScope) { [string]$ro.driveScope } else { 'system' }
        if ($roScope -ne 'all' -and $Drive -ne 'C:') { continue }
        $sumB = [long]0
        $firstPath = ''
        foreach ($pat in @($ro.paths)) {
            foreach ($p in @(Expand-RulePath $pat)) {
                $st = Get-DirSize $p
                if ($st.Bytes -le 0) { continue }
                $sumB += $st.Bytes
                if (-not $firstPath) { $firstPath = $p }
            }
        }
        if ($sumB -le 0) { continue }
        $items += [pscustomobject]@{
            id       = [string]$ro.id
            name     = [string]$ro.name
            size     = $sumB
            risk     = 'readonly'
            category = 'report'
            app      = ''
            path     = (Get-RelPath $firstPath)
            fullPath = [string]$firstPath
            allPaths = @($firstPath)
            allRel   = @(Get-RelPath $firstPath)
            note     = [string]$ro.note
            count    = 0
            admin    = $false
        }
    }
}

Write-Line 'PROGRESS|完成|100'

$result = [pscustomobject]@{
    drive = $Drive
    total = $total
    count = $items.Count
    admin = $isAdmin
    items = $items
}

$json = $result | ConvertTo-Json -Depth 6 -Compress
[Console]::Out.Write($json)
[Console]::Out.Flush()

# Core.ps1 — AppDataCleaner 共用函数库
# 由 AppDataCleaner.ps1（命令行）与 AppDataCleanerGUI.ps1（图形界面）dot-source 引入。
# 全局变量：$Global:ADC_ProtectedFragments、$Global:ADC_Cfg、$Global:ADC_Pump

function Format-Size {
    param([double]$Bytes)
    if ($Bytes -ge 1TB) { return ('{0:N2} TB' -f ($Bytes / 1TB)) }
    if ($Bytes -ge 1GB) { return ('{0:N2} GB' -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ('{0:N2} MB' -f ($Bytes / 1MB)) }
    if ($Bytes -ge 1KB) { return ('{0:N1} KB' -f ($Bytes / 1KB)) }
    return ('{0} B' -f [int]$Bytes)
}

function Pad-Display {
    param([string]$Text, [int]$Width, [switch]$Right)
    if ($null -eq $Text) { $Text = '' }
    $w = 0
    foreach ($ch in $Text.ToCharArray()) {
        $cp = [int]$ch
        if (($cp -ge 0x1100 -and $cp -le 0x115F) -or
            ($cp -ge 0x2E80 -and $cp -le 0xA4CF) -or
            ($cp -ge 0xAC00 -and $cp -le 0xD7A3) -or
            ($cp -ge 0xF900 -and $cp -le 0xFAFF) -or
            ($cp -ge 0xFE30 -and $cp -le 0xFE6F) -or
            ($cp -ge 0xFF00 -and $cp -le 0xFF60) -or
            ($cp -ge 0xFFE0 -and $cp -le 0xFFE6)) {
            $w += 2
        } else {
            $w += 1
        }
    }
    if ($w -ge $Width) { return $Text }
    if ($Right) { return (' ' * ($Width - $w)) + $Text }
    return $Text + (' ' * ($Width - $w))
}

# 让长时间遍历可以被调用方泵消息（GUI 用），CLI 下 $Global:ADC_Pump 为 $null 时零开销
function Invoke-Pump {
    param([int]$Counter)
    if ($null -ne $Global:ADC_Pump -and ($Counter % 400) -eq 0) {
        try { & $Global:ADC_Pump } catch { }
    }
}

function Get-DirSize {
    param([string]$Path)
    $b = [long]0
    $c = [long]0
    if (-not [IO.Directory]::Exists($Path)) {
        return [pscustomobject]@{ Bytes = $b; Files = $c }
    }
    $stack = [System.Collections.Generic.Stack[string]]::new()
    $stack.Push($Path)
    $n = 0
    while ($stack.Count -gt 0) {
        $cur = $stack.Pop()
        try {
            foreach ($f in [IO.Directory]::EnumerateFiles($cur)) {
                try { $b += ([IO.FileInfo]::new($f)).Length; $c++ } catch { }
                $n++
                Invoke-Pump $n
            }
        } catch { }
        try {
            foreach ($d in [IO.Directory]::EnumerateDirectories($cur)) {
                try {
                    if (([IO.File]::GetAttributes($d)) -band [IO.FileAttributes]::ReparsePoint) { continue }
                } catch { continue }
                $stack.Push($d)
            }
        } catch { }
    }
    return [pscustomobject]@{ Bytes = $b; Files = $c }
}

function Test-Protected {
    param([string]$Path)
    foreach ($frag in @($Global:ADC_ProtectedFragments)) {
        if ([string]::IsNullOrEmpty($frag)) { continue }
        if ($Path.IndexOf($frag, [StringComparison]::OrdinalIgnoreCase) -ge 0) { return $true }
    }
    return $false
}

# 按 appHints 表把路径映射到「哪个应用 + 这个目录管什么」
function Resolve-App {
    param([string]$Path)
    if ([string]::IsNullOrEmpty($Path)) { return $null }

    # 目录路径本身不以反斜杠结尾，补一个才能匹配 \Roaming\Python\ 这类模式
    $probe = $Path
    if (-not $probe.EndsWith('\')) { $probe = $probe + '\' }

    foreach ($h in @($Global:ADC_AppHints)) {
        if ($null -eq $h -or [string]::IsNullOrEmpty($h.match)) { continue }
        if ($probe.IndexOf([string]$h.match, [StringComparison]::OrdinalIgnoreCase) -ge 0) {
            return $h
        }
    }
    return $null
}

# 一组条目的应用摘要：单一应用直接返回；多个应用时合并或计数
function Get-AppSummary {
    param($Entries, $Rule)

    $names = [System.Collections.Generic.List[string]]::new()
    $seen = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $purpose = ''

    foreach ($e in @($Entries)) {
        if ($null -eq $e) { continue }
        $h = Resolve-App ([string]$e.Path)
        if ($null -eq $h) { continue }
        if ($seen.Add([string]$h.app)) { $names.Add([string]$h.app) | Out-Null }
        if (-not $purpose) { $purpose = [string]$h.purpose }
    }

    if ($names.Count -eq 0) {
        return [pscustomobject]@{
            App = $(if ($Rule -and $Rule.app) { [string]$Rule.app } else { '' })
            Purpose = $(if ($Rule -and $Rule.note) { [string]$Rule.note } else { '' })
            Multi = $false
        }
    }

    $appText = if ($names.Count -eq 1) { $names[0] }
               elseif ($names.Count -eq 2) { ($names -join ' / ') }
               else { ('{0} 等 {1} 个应用' -f $names[0], $names.Count) }

    return [pscustomobject]@{
        App = $appText
        Purpose = $purpose
        Multi = ($names.Count -gt 1)
    }
}

function Expand-RulePath {
    param([string]$Pattern)
    if ([string]::IsNullOrWhiteSpace($Pattern)) { return @() }

    $p = $Pattern
    # <DRIVE> 占位符：让同一条规则可以在任意盘上复用（例如 <DRIVE>/$Recycle.Bin）
    if ($p.IndexOf('<DRIVE>') -ge 0) {
        $drv = if ($Global:ADC_Drive) { [string]$Global:ADC_Drive } else { 'C:' }
        $p = $p.Replace('<DRIVE>', $drv)
    }
    if ($p -eq 'AppData' -or $p -like 'AppData\*' -or $p -like 'AppData/*') {
        $p = Join-Path $env:USERPROFILE $p
    }
    $p = [Environment]::ExpandEnvironmentVariables($p)
    $p = $p -replace '/', '\'

    if ($p -match '[\*\?]') {
        $parent = Split-Path -Path $p -Parent
        $leaf   = Split-Path -Path $p -Leaf
        if ([string]::IsNullOrEmpty($parent)) { return @() }

        $parents = @()
        if ($parent -match '[\*\?]') {
            $parents = @(Expand-RulePath $parent)
        } elseif (Test-Path -LiteralPath $parent) {
            $parents = @($parent)
        }

        $out = [System.Collections.Generic.List[string]]::new()
        foreach ($pp in $parents) {
            if (-not (Test-Path -LiteralPath $pp)) { continue }
            try {
                Get-ChildItem -LiteralPath $pp -Force -ErrorAction SilentlyContinue |
                    Where-Object { $_.Name -like $leaf } |
                    ForEach-Object { $out.Add($_.FullName) | Out-Null }
            } catch { }
        }
        return $out.ToArray()
    }

    if (Test-Path -LiteralPath $p) { return @($p) }
    return @()
}

function Find-LeafDirs {
    param(
        [string]$Root,
        [string[]]$LeafNames,
        [int]$MaxDepth = 5,
        [scriptblock]$OnProgress
    )
    $set = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($n in $LeafNames) { [void]$set.Add($n) }

    $hits = [System.Collections.Generic.List[string]]::new()
    if (-not [IO.Directory]::Exists($Root)) { return $hits.ToArray() }

    $stack = [System.Collections.Generic.Stack[object]]::new()
    $stack.Push(@($Root, 0))
    $seen = 0

    while ($stack.Count -gt 0) {
        $item = $stack.Pop()
        $cur  = [string]$item[0]
        $depth = [int]$item[1]
        $seen++
        Invoke-Pump $seen
        if ($null -ne $OnProgress -and ($seen % 2000) -eq 0) {
            try { & $OnProgress $cur } catch { }
        }
        try {
            foreach ($sub in [IO.Directory]::EnumerateDirectories($cur)) {
                try {
                    if (([IO.File]::GetAttributes($sub)) -band [IO.FileAttributes]::ReparsePoint) { continue }
                } catch { continue }

                $leaf = [IO.Path]::GetFileName($sub)
                if ($set.Contains($leaf)) {
                    $hits.Add($sub) | Out-Null
                    continue
                }
                if (($depth + 1) -lt $MaxDepth) {
                    $stack.Push(@($sub, ($depth + 1)))
                }
            }
        } catch { }
    }
    return $hits.ToArray()
}

function Resolve-Rule {
    param($Rule, [scriptblock]$OnProgress)
    $entries = [System.Collections.Generic.List[object]]::new()
    $kind = [string]$Rule.type

    switch ($kind) {

        'path' {
            foreach ($pat in @($Rule.paths)) {
                foreach ($p in @(Expand-RulePath $pat)) {
                    if (Test-Protected $p) { continue }
                    $s = Get-DirSize $p
                    if ($s.Bytes -le 0 -and $s.Files -le 0) { continue }
                    $entries.Add([pscustomobject]@{
                        RuleId = $Rule.id; Path = $p; IsDir = $true
                        Bytes = $s.Bytes; Files = $s.Files; Mode = 'purge'
                    }) | Out-Null
                }
            }
        }

        'contents' {
            foreach ($pat in @($Rule.paths)) {
                foreach ($root in @(Expand-RulePath $pat)) {
                    if (-not [IO.Directory]::Exists($root)) { continue }
                    try {
                        foreach ($child in [IO.Directory]::EnumerateFileSystemEntries($root)) {
                            if (Test-Protected $child) { continue }
                            if ([IO.Directory]::Exists($child)) {
                                $s = Get-DirSize $child
                                $entries.Add([pscustomobject]@{
                                    RuleId = $Rule.id; Path = $child; IsDir = $true
                                    Bytes = $s.Bytes; Files = $s.Files; Mode = 'purge'
                                }) | Out-Null
                            } else {
                                try {
                                    $fi = [IO.FileInfo]::new($child)
                                    $entries.Add([pscustomobject]@{
                                        RuleId = $Rule.id; Path = $child; IsDir = $false
                                        Bytes = $fi.Length; Files = 1; Mode = 'purge'
                                    }) | Out-Null
                                } catch { }
                            }
                        }
                    } catch { }
                }
            }
        }

        'dir-leaf' {
            $rootPat = if ($Rule.root) { [string]$Rule.root } else { 'AppData' }
            foreach ($root in @(Expand-RulePath $rootPat)) {
                $found = Find-LeafDirs -Root $root -LeafNames @($Rule.leafNames) -MaxDepth ([int]$Rule.maxDepth) -OnProgress $OnProgress
                foreach ($p in $found) {
                    if (Test-Protected $p) { continue }
                    $s = Get-DirSize $p
                    if ($s.Bytes -le 0) { continue }
                    $entries.Add([pscustomobject]@{
                        RuleId = $Rule.id; Path = $p; IsDir = $true
                        Bytes = $s.Bytes; Files = $s.Files; Mode = 'purge'
                    }) | Out-Null
                    if ($null -ne $OnProgress) { try { & $OnProgress $p } catch { } }
                }
            }
        }

        'file-leaf' {
            $rootPat = if ($Rule.root) { [string]$Rule.root } else { 'AppData' }
            $exts = @($Rule.extensions)
            $minAge = if ($Rule.minAgeDays) { [int]$Rule.minAgeDays } else { 0 }
            $cutoff = (Get-Date).AddDays(- $minAge)
            foreach ($root in @(Expand-RulePath $rootPat)) {
                if (-not [IO.Directory]::Exists($root)) { continue }
                $stack = [System.Collections.Generic.Stack[string]]::new()
                $stack.Push($root)
                $n = 0
                while ($stack.Count -gt 0) {
                    $cur = $stack.Pop()
                    try {
                        foreach ($f in [IO.Directory]::EnumerateFiles($cur)) {
                            $n++
                            Invoke-Pump $n
                            try {
                                $fi = [IO.FileInfo]::new($f)
                                if (-not ($exts -contains $fi.Extension.ToLowerInvariant())) { continue }
                                if ($fi.LastWriteTime -gt $cutoff) { continue }
                                if (Test-Protected $f) { continue }
                                $entries.Add([pscustomobject]@{
                                    RuleId = $Rule.id; Path = $f; IsDir = $false
                                    Bytes = $fi.Length; Files = 1; Mode = 'purge'
                                }) | Out-Null
                            } catch { }
                        }
                    } catch { }
                    try {
                        foreach ($d in [IO.Directory]::EnumerateDirectories($cur)) {
                            try {
                                if (([IO.File]::GetAttributes($d)) -band [IO.FileAttributes]::ReparsePoint) { continue }
                            } catch { continue }
                            $stack.Push($d)
                        }
                    } catch { }
                }
            }
        }

        'squirrel' {
            foreach ($base in @(Expand-RulePath ([string]$Rule.path))) {
                $apps = @()
                try {
                    $apps = @(Get-ChildItem -LiteralPath $base -Directory -Force -ErrorAction SilentlyContinue |
                        Where-Object { $_.Name -match '^app-\d+(\.\d+)+$' } |
                        Sort-Object -Property @{ Expression = { [version]($_.Name -replace '^app-', '') } } -Descending)
                } catch { }

                $keep = @()
                if ($apps.Count -gt 0) {
                    $keep = @($apps | Select-Object -First ([int]$Rule.keepNewest))
                }
                $keepNames = @($keep | ForEach-Object { $_.Name })

                foreach ($a in $apps) {
                    if ($keepNames -contains $a.Name) { continue }
                    $s = Get-DirSize $a.FullName
                    $entries.Add([pscustomobject]@{
                        RuleId = $Rule.id; Path = $a.FullName; IsDir = $true
                        Bytes = $s.Bytes; Files = $s.Files; Mode = 'purge'
                    }) | Out-Null
                }
            }
            foreach ($pat in @($Rule.also)) {
                foreach ($p in @(Expand-RulePath $pat)) {
                    if (Test-Protected $p) { continue }
                    $s = Get-DirSize $p
                    if ($s.Bytes -le 0) { continue }
                    $entries.Add([pscustomobject]@{
                        RuleId = $Rule.id; Path = $p; IsDir = $true
                        Bytes = $s.Bytes; Files = $s.Files; Mode = 'purge'
                    }) | Out-Null
                }
            }
        }

        'command' {
            $bytes = [long]0
            $files = [long]0
            foreach ($pat in @($Rule.targets)) {
                foreach ($p in @(Expand-RulePath $pat)) {
                    $s = Get-DirSize $p
                    $bytes += $s.Bytes
                    $files += $s.Files
                }
            }
            $entries.Add([pscustomobject]@{
                RuleId = $Rule.id; Path = ('{0} {1}' -f $Rule.cmd, ($Rule.args -join ' '))
                IsDir = $false; Bytes = $bytes; Files = $files; Mode = 'command'
                Cmd = [string]$Rule.cmd; Args = @($Rule.args)
            }) | Out-Null
        }

        'special' {
            switch ([string]$Rule.action) {

                'recyclebin' {
                    $drv = if ($Global:ADC_Drive) { [string]$Global:ADC_Drive } else { 'C:' }
                    $rbPath = ('{0}\$Recycle.Bin' -f $drv)
                    $st = Get-DirSize $rbPath
                    $entries.Add([pscustomobject]@{
                        RuleId = $Rule.id; Path = $rbPath; IsDir = $true
                        Bytes = $st.Bytes; Files = $st.Files; Mode = 'special'; Action = 'recyclebin'
                    }) | Out-Null
                }

                'hibernate' {
                    $bytes = [long]0
                    try {
                        if (Test-Path -LiteralPath 'C:\hiberfil.sys') {
                            $bytes = ([IO.FileInfo]::new('C:\hiberfil.sys')).Length
                        }
                    } catch { }
                    $entries.Add([pscustomobject]@{
                        RuleId = $Rule.id; Path = 'C:\hiberfil.sys'; IsDir = $false
                        Bytes = $bytes; Files = 1; Mode = 'special'; Action = 'hibernate'
                    }) | Out-Null
                }

                'dism-cleanup' {
                    $entries.Add([pscustomobject]@{
                        RuleId = $Rule.id; Path = 'DISM /Online /Cleanup-Image /StartComponentCleanup'
                        IsDir = $false; Bytes = [long]0; Files = 0; Mode = 'special'; Action = 'dism-cleanup'
                    }) | Out-Null
                }
            }
        }

        # 失效快捷方式：读 .lnk 的目标路径，目标不存在即视为垃圾
        'shortcut' {
            $roots = @(
                (Join-Path $env:USERPROFILE 'Desktop'),
                (Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs'),
                (Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs'),
                (Join-Path $env:USERPROFILE 'AppData\Roaming\Microsoft\Internet Explorer\Quick Launch')
            )
            $wsh = $null
            try { $wsh = New-Object -ComObject WScript.Shell } catch { $wsh = $null }
            if ($null -eq $wsh) { return $entries }

            $seen = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
            foreach ($root in $roots) {
                if (-not [IO.Directory]::Exists($root)) { continue }
                $files = @()
                try { $files = @([IO.Directory]::GetFiles($root, '*.lnk', [IO.SearchOption]::AllDirectories)) } catch { }
                foreach ($lnk in $files) {
                    if (-not $seen.Add($lnk)) { continue }
                    try {
                        $sc = $wsh.CreateShortcut($lnk)
                        $target = [string]$sc.TargetPath
                        if ([string]::IsNullOrEmpty($target)) { continue }
                        # 目标是 UWP / 特殊 shell 项时跳过
                        if ($target -like '*\WindowsApps\*' -or $target -notmatch '^[A-Za-z]:') { continue }
                        if (Test-Path -LiteralPath $target) { continue }
                        $fi = [IO.FileInfo]::new($lnk)
                        $entries.Add([pscustomobject]@{
                            RuleId = $Rule.id; Path = $lnk; IsDir = $false
                            Bytes = $fi.Length; Files = 1; Mode = 'purge'
                        }) | Out-Null
                    } catch { }
                }
            }
        }

        # 注册表残留：卸载项里 InstallLocation 已不存在
        'registry' {
            $keys = @(
                'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
                'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
                'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
            )
            $seenName = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
            foreach ($k in $keys) {
                $items = @()
                try { $items = @(Get-ItemProperty $k -ErrorAction SilentlyContinue) } catch { }
                foreach ($it in $items) {
                    $name = [string]$it.DisplayName
                    if ([string]::IsNullOrWhiteSpace($name)) { continue }
                    if (-not $seenName.Add($name)) { continue }

                    $loc = [string]$it.InstallLocation
                    $unins = [string]$it.UninstallString
                    $bad = $false

                    if (-not [string]::IsNullOrWhiteSpace($loc)) {
                        $locClean = $loc.Trim('"').TrimEnd('\')
                        if (-not (Test-Path -LiteralPath $locClean)) { $bad = $true }
                    } elseif (-not [string]::IsNullOrWhiteSpace($unins)) {
                        # 没有 InstallLocation 时看卸载程序本体是否还在
                        $exe = $unins.Trim()
                        # 先取引号内的路径，否则取到第一个 .exe 为止，避免乱码与参数混入
                        $m1 = [regex]::Match($exe, '"([^"]+)"')
                        if ($m1.Success) {
                            $exe = $m1.Groups[1].Value
                        } else {
                            $m2 = [regex]::Match($exe, '^([A-Za-z]:\\[^\s"]+?\.exe)')
                            if ($m2.Success) { $exe = $m2.Groups[1].Value } else { $exe = '' }
                        }
                        # 只接受纯 ASCII 的可打印路径，含控制字符一律丢弃
                        if ($exe -and ($exe -match '[^\x20-\x7E]')) { $exe = '' }
                        if ($exe -and $exe -match '^[A-Za-z]:\\') {
                            try {
                                if (-not (Test-Path -LiteralPath $exe)) { $bad = $true }
                            } catch { }
                        }
                    }

                    if (-not $bad) { continue }
                    $entries.Add([pscustomobject]@{
                        RuleId = $Rule.id
                        Path = ('{0}    [{1}]' -f $name, $(if ($loc) { $loc } else { '卸载程序已不存在' }))
                        IsDir = $false; Bytes = [long]0; Files = 1
                        Mode = 'special'; Action = 'registry-key'
                        RegKey = [string]$it.PSPath
                    }) | Out-Null
                }
            }
        }
    }

    return $entries
}

function Remove-Entry {
    param($Entry, [switch]$Apply)

    $res = [pscustomobject]@{
        RuleId  = $Entry.RuleId
        Path    = $Entry.Path
        Bytes   = $Entry.Bytes
        Freed   = [long]0
        Ok      = $false
        Reason  = ''
    }

    if (-not $Apply) {
        $res.Ok = $true
        $res.Reason = '预览'
        return $res
    }

    try {
        switch ($Entry.Mode) {

            'purge' {
                if ($Entry.IsDir) {
                    if (Test-Protected $Entry.Path) { $res.Reason = '受保护路径'; return $res }
                    [IO.Directory]::Delete($Entry.Path, $true)
                } else {
                    [IO.File]::Delete($Entry.Path)
                }
                $res.Freed = $Entry.Bytes
                $res.Ok = $true
            }

            'command' {
                $exe = Get-Command $Entry.Cmd -ErrorAction SilentlyContinue
                if (-not $exe) { $res.Reason = '命令未安装'; return $res }
                $rule = @($Global:ADC_Cfg.rules | Where-Object { $_.id -eq $Entry.RuleId })[0]
                $before = [long]0
                foreach ($pat in @($rule.targets)) {
                    foreach ($p in @(Expand-RulePath $pat)) { $before += (Get-DirSize $p).Bytes }
                }
                $output = & $Entry.Cmd @($Entry.Args) 2>&1 | Out-String
                $after = [long]0
                foreach ($pat in @($rule.targets)) {
                    foreach ($p in @(Expand-RulePath $pat)) { $after += (Get-DirSize $p).Bytes }
                }
                $res.Freed = [Math]::Max(0, ($before - $after))
                $res.Ok = $true
                $res.Reason = (($output -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -Last 2) -join ' / ')
            }

            'special' {
                switch ([string]$Entry.Action) {

                    'recyclebin' {
                        $drv = if ($Global:ADC_Drive) { [string]$Global:ADC_Drive } else { 'C:' }
                        $letter = $drv.Substring(0, 1)
                        if (Get-Command Clear-RecycleBin -ErrorAction SilentlyContinue) {
                            $out = Clear-RecycleBin -DriveLetter $letter -Force -ErrorAction Stop 2>&1 | Out-String
                        } else {
                            # PowerShell 5.0 之前没有这个 cmdlet，用 Shell COM 兜底
                            $shell = New-Object -ComObject Shell.Application
                            $rb = $shell.NameSpace(10)
                            if ($rb) {
                                foreach ($item in @($rb.Items())) {
                                    try {
                                        if ([string]$item.Path -like ($letter + ':*')) {
                                            Remove-Item -LiteralPath $item.Path -Recurse -Force -ErrorAction SilentlyContinue
                                        }
                                    } catch { }
                                }
                            }
                        }
                        $res.Freed = $Entry.Bytes
                        $res.Ok = $true
                        $res.Reason = ('{0} 盘回收站已清空' -f $letter)
                    }

                    'hibernate' {
                        $before = $Entry.Bytes
                        $out = & powercfg.exe /hibernate off 2>&1 | Out-String
                        Start-Sleep -Milliseconds 600
                        $after = [long]0
                        try {
                            if (Test-Path -LiteralPath 'C:\hiberfil.sys') {
                                $after = ([IO.FileInfo]::new('C:\hiberfil.sys')).Length
                            }
                        } catch { }
                        $res.Freed = [Math]::Max(0, ($before - $after))
                        $res.Ok = ($after -eq 0) -or ($before -eq 0)
                        if ($after -eq 0) {
                            $res.Reason = '休眠已关闭，hiberfil.sys 已释放'
                        } else {
                            $first = ($out -split "\r?\n" | Where-Object { $_.Trim() } | Select-Object -First 1)
                            $res.Reason = ([string]$first + ' （可能需要管理员权限）')
                        }
                    }

                    'dism-cleanup' {
                        $osBuild = [Environment]::OSVersion.Version.Build
                        if ($osBuild -lt 9200) {
                            $res.Ok = $false
                            $res.Reason = 'DISM 组件清理需要 Windows 8 及以上系统'
                            return $res
                        }
                        $out = & dism.exe /Online /Cleanup-Image /StartComponentCleanup /Quiet 2>&1 | Out-String
                        $code = $LASTEXITCODE
                        $res.Ok = ($code -eq 0)
                        $res.Freed = [long]0
                        if ($res.Ok) {
                            $res.Reason = 'DISM 组件清理完成，释放量由系统后台回收'
                        } else {
                            $res.Reason = ('DISM 返回错误码 {0}' -f $code)
                        }
                    }

                    'registry-key' {
                        $rk = [string]$Entry.RegKey
                        if ([string]::IsNullOrWhiteSpace($rk)) {
                            $res.Ok = $false
                            $res.Reason = '缺少注册表路径'
                            return $res
                        }
                        Remove-Item -LiteralPath $rk -Recurse -Force -ErrorAction Stop
                        $res.Ok = $true
                        $res.Freed = [long]0
                        $res.Reason = '无效卸载项已移除'
                    }
                }
            }
        }
    } catch {
        $msg = $_.Exception.Message
        if ($msg.Length -gt 90) { $msg = $msg.Substring(0, 90) + '...' }
        $res.Reason = $msg
        $res.Ok = $false
    }

    return $res
}

# 把绝对路径显示成相对 AppData 的简写
function Get-RelPath {
    param([string]$Path)
    if ([string]::IsNullOrEmpty($Path)) { return '' }
    $root = Join-Path $env:USERPROFILE 'AppData'
    if ($Path.StartsWith($root, [StringComparison]::OrdinalIgnoreCase)) {
        return $Path.Substring($root.Length).TrimStart('\')
    }
    return $Path
}
function Load-Rules {
    param([string]$RulesFile)
    if (-not (Test-Path -LiteralPath $RulesFile)) { throw "找不到规则库: $RulesFile" }
    $cfg = Get-Content -LiteralPath $RulesFile -Raw -Encoding UTF8 | ConvertFrom-Json
    $Global:ADC_Cfg = $cfg
    $Global:ADC_ProtectedFragments = @()
    if ($cfg.protectedFragments) { $Global:ADC_ProtectedFragments = @($cfg.protectedFragments) }
    $Global:ADC_AppHints = @()
    if ($cfg.appHints) { $Global:ADC_AppHints = @($cfg.appHints) }
    if (-not $Global:ADC_Drive) { $Global:ADC_Drive = 'C:' }
    return $cfg
}

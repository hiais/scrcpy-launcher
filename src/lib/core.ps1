# core.ps1 — 纯逻辑与日志（不依赖 WinForms，不直接调用 adb/scrcpy）
# 约定：PowerShell 5.1，文件保存为 UTF-8 with BOM。

$script:AppLogFile = $null
$script:AppLogDir = $null
$script:AppLogComponent = 'app'
$script:AppLogMaxBytes = 1048576

# ---------- 日志 ----------

function Initialize-AppLog {
    param([string]$LogDir, [string]$Component = 'app')
    $script:AppLogDir = $LogDir
    $script:AppLogComponent = $Component
    $script:AppLogFile = Join-Path $LogDir 'launcher.log'
    try {
        if (-not (Test-Path -LiteralPath $LogDir)) {
            New-Item -ItemType Directory -Path $LogDir -Force | Out-Null
        }
    } catch {
        $script:AppLogFile = $null
    }
    return $script:AppLogFile
}

function Write-AppLog {
    param(
        [string]$Message = '',
        [ValidateSet('DEBUG', 'INFO', 'WARN', 'ERROR')][string]$Level = 'INFO',
        [string]$Component = ''
    )
    $file = $script:AppLogFile
    if (-not $file) { return }
    if (-not $Component) { $Component = $script:AppLogComponent }
    $mutex = $null
    $acquired = $false
    try {
        $clean = ([string]$Message) -replace "`r?`n", ' | '
        $line = '{0} [{1}] [pid {2}] [{3}] {4}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss.fff'), $Level.PadRight(5), $PID, $Component, $clean
        $enc = New-Object System.Text.UTF8Encoding($false)
        try {
            $mutex = New-Object System.Threading.Mutex($false, 'scrcpy-launcher-log')
            try {
                $acquired = $mutex.WaitOne(1000)
            } catch [System.Threading.AbandonedMutexException] {
                $acquired = $true
            }
        } catch {}
        if (-not $acquired) { return }
        for ($i = 0; $i -lt 3; $i++) {
            try {
                if (Test-Path -LiteralPath $file) {
                    $fi = Get-Item -LiteralPath $file -ErrorAction SilentlyContinue
                    if ($fi -and $fi.Length -gt $script:AppLogMaxBytes) {
                        $bak = $file + '.1'
                        if (Test-Path -LiteralPath $bak) { Remove-Item -LiteralPath $bak -Force -ErrorAction SilentlyContinue }
                        Move-Item -LiteralPath $file -Destination $bak -Force -ErrorAction SilentlyContinue
                    }
                }
                [System.IO.File]::AppendAllText($file, $line + "`r`n", $enc)
                break
            } catch {
                Start-Sleep -Milliseconds 30
            }
        }
    } catch {
    } finally {
        if ($acquired -and $mutex) {
            try { $mutex.ReleaseMutex() } catch {}
        }
        if ($mutex) {
            try { $mutex.Dispose() } catch {}
        }
    }
}

function Invoke-WithNamedMutex {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][scriptblock]$Body,
        [int]$TimeoutMs = 3000
    )
    $mutex = $null
    $acquired = $false
    try {
        $mutex = New-Object System.Threading.Mutex($false, $Name)
        try {
            $acquired = $mutex.WaitOne($TimeoutMs)
        } catch [System.Threading.AbandonedMutexException] {
            $acquired = $true
        }
        if (-not $acquired) { throw "等待互斥锁超时: $Name" }
        return (& $Body)
    } finally {
        if ($acquired -and $mutex) {
            try { $mutex.ReleaseMutex() } catch {}
        }
        if ($mutex) {
            try { $mutex.Dispose() } catch {}
        }
    }
}

# ---------- 配置 ----------

function Get-DefaultAppConfig {
    return [pscustomobject]@{
        Scrcpy           = ''
        Adb              = ''
        Tcpip            = ''
        Pinned           = @()
        AlwaysOnTop      = $true
        CompactMode      = $false
        RefreshHours     = [double]24
        MaxFps           = 60
        VideoCodec       = ''
        WifiVideoBuffer  = 40
        ScreenOffTimeout = 3600
        Loaded           = $false
        Error            = ''
    }
}

function ConvertTo-AppConfig {
    param($Object)
    $conf = Get-DefaultAppConfig
    if ($null -eq $Object) {
        $conf.Error = '配置为空'
        return $conf
    }
    if ($Object.scrcpy) { $conf.Scrcpy = [string]$Object.scrcpy }
    if ($Object.adb) { $conf.Adb = [string]$Object.adb }
    if ($Object.tcpip) { $conf.Tcpip = [string]$Object.tcpip }
    $pinned = @()
    if ($null -ne $Object.pinned) {
        foreach ($pp in @($Object.pinned)) {
            if ($pp) { $pinned += [string]$pp }
        }
    }
    $conf.Pinned = @($pinned)
    if ($null -ne $Object.alwaysOnTop) { $conf.AlwaysOnTop = [bool]$Object.alwaysOnTop }
    if ($null -ne $Object.compactMode) { $conf.CompactMode = [bool]$Object.compactMode }
    if ($null -ne $Object.refreshHours) {
        try {
            $rh = [double]$Object.refreshHours
            if ($rh -gt 0) { $conf.RefreshHours = $rh }
        } catch {}
    }
    if ($null -ne $Object.maxFps) {
        try {
            $mf = [int]$Object.maxFps
            if ($mf -ge 15 -and $mf -le 120) { $conf.MaxFps = $mf }
        } catch {}
    }
    if ($null -ne $Object.videoCodec) {
        $vc = ([string]$Object.videoCodec).Trim().ToLower()
        if ($vc -in @('h264', 'h265', 'av1')) { $conf.VideoCodec = $vc }
    }
    if ($null -ne $Object.wifiVideoBuffer) {
        try {
            $vb = [int]$Object.wifiVideoBuffer
            if ($vb -ge 0 -and $vb -le 500) { $conf.WifiVideoBuffer = $vb }
        } catch {}
    }
    if ($null -ne $Object.screenOffTimeout) {
        try {
            $sot = [int]$Object.screenOffTimeout
            if ($sot -ge 0 -and $sot -le 86400) { $conf.ScreenOffTimeout = $sot }
        } catch {}
    }
    $conf.Loaded = $true
    return $conf
}

function Get-AppConfig {
    param([string]$Path)
    $conf = Get-DefaultAppConfig
    if (-not (Test-Path -LiteralPath $Path)) {
        $conf.Error = "配置文件不存在: $Path"
        return $conf
    }
    try {
        $raw = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
        if (-not $raw.Trim()) { throw '配置文件为空' }
        $obj = $raw | ConvertFrom-Json
        $conf = ConvertTo-AppConfig -Object $obj
    } catch {
        $conf.Loaded = $false
        $conf.Error = $_.Exception.Message
    }
    return $conf
}

function Resolve-RelativeToolPath {
    param(
        [string]$PathValue = '',
        [string]$RootDir = ''
    )
    if (-not $PathValue) { return '' }
    $p = $PathValue.Trim()
    if (-not $p) { return '' }
    if ($RootDir -and -not [System.IO.Path]::IsPathRooted($p)) {
        try {
            return [System.IO.Path]::GetFullPath((Join-Path $RootDir $p))
        } catch {
            return (Join-Path $RootDir $p)
        }
    }
    return $p
}

function Resolve-ToolPaths {
    param(
        [string]$RootDir = '',
        [string]$ConfiguredScrcpy = '',
        [string]$ConfiguredAdb = '',
        [string[]]$SearchDirs = @()
    )
    $cleanDirs = @()
    foreach ($d in @($SearchDirs)) {
        if ($d) {
            $trimmed = ([string]$d).Trim().Trim('"')
            if ($trimmed -and ($cleanDirs -notcontains $trimmed)) { $cleanDirs += $trimmed }
        }
    }

    $cfgScrcpyFull = Resolve-RelativeToolPath -PathValue $ConfiguredScrcpy -RootDir $RootDir
    $cfgAdbFull = Resolve-RelativeToolPath -PathValue $ConfiguredAdb -RootDir $RootDir
    $bundledDir = if ($RootDir) { Join-Path $RootDir 'bin\scrcpy' } else { '' }
    $bundledScrcpy = if ($bundledDir) { Join-Path $bundledDir 'scrcpy.exe' } else { '' }
    $bundledAdb = if ($bundledDir) { Join-Path $bundledDir 'adb.exe' } else { '' }

    $resolvedScrcpy = ''
    $scrcpySource = 'missing'
    if ($cfgScrcpyFull -and (Test-Path -LiteralPath $cfgScrcpyFull -PathType Leaf)) {
        $resolvedScrcpy = $cfgScrcpyFull
        $scrcpySource = 'config'
    } elseif ($bundledScrcpy -and (Test-Path -LiteralPath $bundledScrcpy -PathType Leaf)) {
        $resolvedScrcpy = $bundledScrcpy
        $scrcpySource = 'bundled'
    } else {
        foreach ($d in $cleanDirs) {
            $cand = Join-Path $d 'scrcpy.exe'
            if (Test-Path -LiteralPath $cand -PathType Leaf) {
                $resolvedScrcpy = $cand
                $scrcpySource = 'path'
                break
            }
        }
        if (-not $resolvedScrcpy) {
            $resolvedScrcpy = $cfgScrcpyFull
        }
    }

    $siblingAdb = ''
    if ($resolvedScrcpy) {
        try {
            $scDir = Split-Path -Parent $resolvedScrcpy
            if ($scDir) { $siblingAdb = Join-Path $scDir 'adb.exe' }
        } catch {}
    }

    $resolvedAdb = ''
    $adbSource = 'missing'
    if ($cfgAdbFull -and (Test-Path -LiteralPath $cfgAdbFull -PathType Leaf)) {
        $resolvedAdb = $cfgAdbFull
        $adbSource = 'config'
    } elseif ($siblingAdb -and (Test-Path -LiteralPath $siblingAdb -PathType Leaf)) {
        $resolvedAdb = $siblingAdb
        $adbSource = if ($scrcpySource -eq 'bundled') { 'bundled' } else { 'sibling' }
    } elseif ($bundledAdb -and (Test-Path -LiteralPath $bundledAdb -PathType Leaf)) {
        $resolvedAdb = $bundledAdb
        $adbSource = 'bundled'
    } else {
        foreach ($d in $cleanDirs) {
            $cand = Join-Path $d 'adb.exe'
            if (Test-Path -LiteralPath $cand -PathType Leaf) {
                $resolvedAdb = $cand
                $adbSource = 'path'
                break
            }
        }
        if (-not $resolvedAdb) {
            $resolvedAdb = $cfgAdbFull
        }
    }

    return [pscustomobject]@{
        Scrcpy       = $resolvedScrcpy
        Adb          = $resolvedAdb
        ScrcpySource = $scrcpySource
        AdbSource    = $adbSource
    }
}

function Initialize-AppConfigIfMissing {
    param(
        [Parameter(Mandatory = $true)][string]$ConfigFile,
        [string]$RootDir = '',
        [string[]]$SearchDirs = @()
    )
    if (Test-Path -LiteralPath $ConfigFile) { return $false }
    $resolved = Resolve-ToolPaths -RootDir $RootDir -SearchDirs $SearchDirs
    $scrcpyVal = if ($resolved.ScrcpySource -eq 'bundled') { 'bin\scrcpy\scrcpy.exe' } else { [string]$resolved.Scrcpy }
    $adbVal = if ($resolved.AdbSource -eq 'bundled') { 'bin\scrcpy\adb.exe' } else { [string]$resolved.Adb }
    Invoke-WithNamedMutex -Name 'scrcpy-launcher-config' -Body {
        if (Test-Path -LiteralPath $ConfigFile) { return }
        $parent = Split-Path -Parent $ConfigFile
        if ($parent -and -not (Test-Path -LiteralPath $parent)) {
            New-Item -ItemType Directory -Path $parent -Force | Out-Null
        }
        $obj = [ordered]@{
            scrcpy           = $scrcpyVal
            adb              = $adbVal
            tcpip            = ''
            pinned           = @()
            alwaysOnTop      = $true
            compactMode      = $false
            refreshHours     = 24
            maxFps           = 60
            wifiVideoBuffer  = 40
            videoCodec       = ''
            screenOffTimeout = 3600
        }
        $json = ($obj | ConvertTo-Json -Depth 6) + "`r`n"
        $tmp = $ConfigFile + '.' + $PID + '.tmp'
        [System.IO.File]::WriteAllText($tmp, $json, (New-Object System.Text.UTF8Encoding($false)))
        Move-Item -LiteralPath $tmp -Destination $ConfigFile -Force
    }
    return $true
}

function Set-WindowOptionsInConfig {
    param(
        [string]$ConfigFile,
        [bool]$AlwaysOnTop,
        [bool]$CompactMode
    )
    Invoke-WithNamedMutex -Name 'scrcpy-launcher-config' -Body {
        $raw = [System.IO.File]::ReadAllText($ConfigFile, [System.Text.Encoding]::UTF8)
        $obj = $raw | ConvertFrom-Json
        if ($null -eq $obj) { throw "配置文件为空: $ConfigFile" }
        $obj | Add-Member -NotePropertyName alwaysOnTop -NotePropertyValue ([bool]$AlwaysOnTop) -Force
        $obj | Add-Member -NotePropertyName compactMode -NotePropertyValue ([bool]$CompactMode) -Force
        $json = ($obj | ConvertTo-Json -Depth 6) + "`r`n"
        $tmp = $ConfigFile + '.' + $PID + '.tmp'
        [System.IO.File]::WriteAllText($tmp, $json, (New-Object System.Text.UTF8Encoding($false)))
        Move-Item -LiteralPath $tmp -Destination $ConfigFile -Force
    }
}

function Set-PackagePinned {
    param(
        $Pinned = @(),
        [string]$Package,
        [bool]$Pin
    )
    $result = @()
    $has = $false
    foreach ($p in @($Pinned)) {
        $s = [string]$p
        if (-not $s) { continue }
        if ($s -eq $Package) {
            $has = $true
            if (-not $Pin) { continue }
        }
        if ($result -notcontains $s) { $result += $s }
    }
    if ($Pin -and -not $has -and $Package) { $result += $Package }
    return @($result)
}

function Set-PinnedInConfig {
    param(
        [string]$ConfigFile,
        [string[]]$Pinned = @()
    )
    Invoke-WithNamedMutex -Name 'scrcpy-launcher-config' -Body {
        $raw = [System.IO.File]::ReadAllText($ConfigFile, [System.Text.Encoding]::UTF8)
        $obj = $raw | ConvertFrom-Json
        if ($null -eq $obj) { throw "配置文件为空: $ConfigFile" }
        $clean = @()
        foreach ($pp in @($Pinned)) { if ($pp) { $clean += [string]$pp } }
        $obj | Add-Member -NotePropertyName pinned -NotePropertyValue @($clean) -Force
        $json = ($obj | ConvertTo-Json -Depth 6) + "`r`n"
        $tmp = $ConfigFile + '.' + $PID + '.tmp'
        [System.IO.File]::WriteAllText($tmp, $json, (New-Object System.Text.UTF8Encoding($false)))
        Move-Item -LiteralPath $tmp -Destination $ConfigFile -Force
    }
}

function Set-TcpipInConfig {
    param(
        [string]$ConfigFile,
        [Parameter(Mandatory = $true)][string]$Tcpip
    )
    Assert-ValidSerial -Serial $Tcpip -Label '无线地址'
    if ($Tcpip -notmatch '^[^\s":]+:\d+$') {
        throw "无线地址格式不合法（需为 IP:端口）: [$Tcpip]"
    }
    Invoke-WithNamedMutex -Name 'scrcpy-launcher-config' -Body {
        $raw = [System.IO.File]::ReadAllText($ConfigFile, [System.Text.Encoding]::UTF8)
        $obj = $raw | ConvertFrom-Json
        if ($null -eq $obj) { throw "配置文件为空: $ConfigFile" }
        $obj | Add-Member -NotePropertyName tcpip -NotePropertyValue ([string]$Tcpip) -Force
        $json = ($obj | ConvertTo-Json -Depth 6) + "`r`n"
        $tmp = $ConfigFile + '.' + $PID + '.tmp'
        [System.IO.File]::WriteAllText($tmp, $json, (New-Object System.Text.UTF8Encoding($false)))
        Move-Item -LiteralPath $tmp -Destination $ConfigFile -Force
    }
}

function Get-StreamPresetList {
    return @(
        [pscustomobject]@{ Id = 'smooth'; Label = '流畅看剧 (60fps · H265 · 180ms)'; MaxFps = 60; VideoCodec = 'h265'; WifiVideoBuffer = 180 }
        [pscustomobject]@{ Id = 'low-latency'; Label = '低延迟 (60fps · H264 · 40ms)'; MaxFps = 60; VideoCodec = ''; WifiVideoBuffer = 40 }
        [pscustomobject]@{ Id = 'eco'; Label = '省流稳连 (30fps · H265 · 180ms)'; MaxFps = 30; VideoCodec = 'h265'; WifiVideoBuffer = 180 }
    )
}

function Resolve-StreamPresetId {
    param(
        [int]$MaxFps = 60,
        [string]$VideoCodec = '',
        [int]$WifiVideoBuffer = 40
    )
    $normCodec = if ($VideoCodec) { $VideoCodec.Trim().ToLower() } else { '' }
    if (-not $normCodec) { $normCodec = 'h264' }
    foreach ($p in @(Get-StreamPresetList)) {
        $pCodec = if ($p.VideoCodec) { $p.VideoCodec.Trim().ToLower() } else { 'h264' }
        if ([int]$p.MaxFps -eq $MaxFps -and $pCodec -eq $normCodec -and [int]$p.WifiVideoBuffer -eq $WifiVideoBuffer) {
            return [string]$p.Id
        }
    }
    return ''
}

function Set-StreamOptionsInConfig {
    param(
        [string]$ConfigFile,
        [int]$MaxFps = 60,
        [string]$VideoCodec = '',
        [int]$WifiVideoBuffer = 40
    )
    if ($MaxFps -lt 15 -or $MaxFps -gt 120) { throw "帧率不合法（需为 15~120）: [$MaxFps]" }
    $vc = if ($VideoCodec) { $VideoCodec.Trim().ToLower() } else { '' }
    if ($vc -and ($vc -notin @('h264', 'h265', 'av1'))) { throw "视频编码不合法: [$VideoCodec]" }
    if ($WifiVideoBuffer -lt 0 -or $WifiVideoBuffer -gt 500) { throw "无线视频缓冲不合法（需为 0~500）: [$WifiVideoBuffer]" }
    Invoke-WithNamedMutex -Name 'scrcpy-launcher-config' -Body {
        $raw = [System.IO.File]::ReadAllText($ConfigFile, [System.Text.Encoding]::UTF8)
        $obj = $raw | ConvertFrom-Json
        if ($null -eq $obj) { throw "配置文件为空: $ConfigFile" }
        $obj | Add-Member -NotePropertyName maxFps -NotePropertyValue ([int]$MaxFps) -Force
        $obj | Add-Member -NotePropertyName videoCodec -NotePropertyValue ([string]$vc) -Force
        $obj | Add-Member -NotePropertyName wifiVideoBuffer -NotePropertyValue ([int]$WifiVideoBuffer) -Force
        $json = ($obj | ConvertTo-Json -Depth 6) + "`r`n"
        $tmp = $ConfigFile + '.' + $PID + '.tmp'
        [System.IO.File]::WriteAllText($tmp, $json, (New-Object System.Text.UTF8Encoding($false)))
        Move-Item -LiteralPath $tmp -Destination $ConfigFile -Force
    }
}

# ---------- scrcpy 参数构造 ----------

function Build-WindowArgs {
    param(
        [bool]$AlwaysOnTop = $false,
        [bool]$CompactMode = $false
    )
    $a = @()
    if ($CompactMode) {
        # 不传 --window-borderless：由启动器在窗口出现后应用无边框样式，
        # 避免 SDL 内部保持 borderless 标志导致取消精简后无法恢复标题栏
        $a += @('--always-on-top', '--window-width=360', '--window-height=640')
    } elseif ($AlwaysOnTop) {
        $a += '--always-on-top'
    }
    return $a
}

function Get-CleanTitle {
    param([string]$Title)
    if ($null -eq $Title) { return '' }
    return ($Title -replace '[\r\n"]', '')
}

function Assert-ValidSerial {
    param([string]$Serial, [string]$Label = '序列号')
    if (-not $Serial -or $Serial -match '[\s"\r\n]') {
        throw "${Label}不合法: [$Serial]"
    }
}

function Test-IsWirelessSerial {
    param([string]$Serial = '')
    if (-not $Serial) { return $false }
    return ($Serial -match ':\d+$')
}

function Parse-WlanIpFromAddrOutput {
    param([string]$Output = '')
    if (-not $Output) { return $null }
    foreach ($m in [regex]::Matches($Output, 'inet\s+(\d{1,3}(?:\.\d{1,3}){3})/\d+')) {
        $ip = $m.Groups[1].Value
        if ($ip -like '127.*' -or $ip -eq '0.0.0.0') { continue }
        $parsed = $null
        if ([System.Net.IPAddress]::TryParse($ip, [ref]$parsed)) {
            return $ip
        }
    }
    return $null
}

function Parse-AdbMdnsServices {
    param(
        [string]$Output = '',
        [string]$PreferredTcpip = ''
    )
    if (-not $Output) { return @() }
    $prefIp = ''
    if ($PreferredTcpip -and $PreferredTcpip -match '^([^:\s]+):\d+$') {
        $prefIp = $Matches[1]
    }
    $seen = @{}
    $items = @()
    foreach ($line in ($Output -split "`r?`n")) {
        if ($line -match '^\s*(\S+)\s+(_adb(?:-tls-connect)?\._tcp)\s+(\d{1,3}(?:\.\d{1,3}){3}:\d+)\s*$') {
            $name = $Matches[1]
            $svcType = $Matches[2]
            $addr = $Matches[3]
            if ($addr -like '127.*' -or $addr -like '0.0.0.0:*') { continue }
            $ipPart = ($addr -split ':')[0]
            $parsed = $null
            if (-not [System.Net.IPAddress]::TryParse($ipPart, [ref]$parsed)) { continue }
            if ($seen.ContainsKey($addr)) { continue }
            $seen[$addr] = $true
            $isTls = ($svcType -eq '_adb-tls-connect._tcp')
            $sameIp = ($prefIp -and ($ipPart -eq $prefIp))
            $rank = 0
            if ($sameIp) { $rank += 2 }
            if ($isTls) { $rank += 1 }
            $items += [pscustomobject]@{
                Name        = $name
                ServiceType = $svcType
                Address     = $addr
                IsTls       = $isTls
                Rank        = $rank
            }
        }
    }
    return @($items | Sort-Object -Property @{ Expression = { -$_.Rank } }, @{ Expression = { $_.Address } })
}

function Select-OnlineWirelessSerial {
    param(
        [string[]]$Serials = @(),
        [string]$ConfiguredTcpip = ''
    )
    $list = @($Serials | Where-Object { $_ -and (Test-IsWirelessSerial -Serial $_) })
    if ($list.Count -eq 0) { return $null }
    if ($ConfiguredTcpip -and ($list -contains $ConfiguredTcpip)) {
        return $ConfiguredTcpip
    }
    return [string]$list[0]
}

function Build-SingleAppArgs {
    param(
        [Parameter(Mandatory = $true)][string]$Serial,
        [Parameter(Mandatory = $true)][string]$Package,
        [string]$Title = '',
        [bool]$AlwaysOnTop = $false,
        [bool]$CompactMode = $false,
        [switch]$NoAudio = $false,
        [int]$MaxFps = 60,
        [string]$VideoCodec = '',
        [int]$WifiVideoBuffer = 40,
        [int]$ScreenOffTimeout = 0
    )
    Assert-ValidSerial -Serial $Serial -Label '设备序列号'
    if ($Package -notmatch '^[A-Za-z0-9._]+$') {
        throw "包名不合法: [$Package]"
    }
    $cleanTitle = Get-CleanTitle -Title $Title
    if (-not $cleanTitle) { $cleanTitle = $Package }
    $fps = if ($MaxFps -ge 15 -and $MaxFps -le 120) { $MaxFps } else { 60 }
    $a = @('-s', ('"{0}"' -f $Serial))
    $a += @('--new-display', '--no-vd-system-decorations', ('--max-fps=' + $fps), '-b', '4M', '-m', '1024')
    $vc = if ($VideoCodec) { $VideoCodec.Trim().ToLower() } else { '' }
    if ($vc -in @('h264', 'h265', 'av1')) { $a += ('--video-codec=' + $vc) }
    if ((Test-IsWirelessSerial -Serial $Serial) -and $WifiVideoBuffer -gt 0) {
        $a += ('--video-buffer=' + $WifiVideoBuffer)
    }
    if ($NoAudio) { $a += '--no-audio' } else { $a += '--audio-buffer=100' }
    if ($ScreenOffTimeout -gt 0) { $a += ('--screen-off-timeout=' + $ScreenOffTimeout) }
    $a += @(Build-WindowArgs -AlwaysOnTop $AlwaysOnTop -CompactMode $CompactMode)
    $a += ('--start-app=+{0}' -f $Package)
    $a += ('--window-title="{0}"' -f $cleanTitle)
    return $a
}

function Build-FullScreenArgs {
    param(
        [Parameter(Mandatory = $true)][ValidateSet('usb', 'wifi')][string]$Mode,
        [string]$Serial = '',
        [string]$Tcpip = '',
        [bool]$AlwaysOnTop = $false,
        [bool]$CompactMode = $false,
        [switch]$NoAudio = $false,
        [int]$MaxFps = 0,
        [string]$VideoCodec = '',
        [int]$WifiVideoBuffer = 40,
        [int]$ScreenOffTimeout = 0
    )
    $audioArgs = @('--audio-buffer=100')
    if ($NoAudio) { $audioArgs = @('--no-audio') }
    $vc = if ($VideoCodec) { $VideoCodec.Trim().ToLower() } else { '' }
    $codecArgs = @()
    if ($vc -in @('h264', 'h265', 'av1')) { $codecArgs = @('--video-codec=' + $vc) }
    $wifiBufArgs = @()
    if ($WifiVideoBuffer -gt 0) { $wifiBufArgs = @('--video-buffer=' + $WifiVideoBuffer) }
    $screenArgs = @()
    if ($ScreenOffTimeout -gt 0) { $screenArgs += ('--screen-off-timeout=' + $ScreenOffTimeout) }
    $hasCustomFps = ($MaxFps -ge 15 -and $MaxFps -le 120)
    $compactFps = if ($hasCustomFps) { [Math]::Min($MaxFps, 30) } else { 30 }
    $a = @()
    if ($Mode -eq 'usb') {
        Assert-ValidSerial -Serial $Serial -Label 'USB 序列号'
        if ($CompactMode) {
            $a = @('-s', ('"{0}"' -f $Serial), ('--max-fps=' + $compactFps), '-b', '4M', '-m', '1024') + $codecArgs + $audioArgs + $screenArgs + @('--window-title="手机投屏 USB"')
        } else {
            $usbFps = if ($hasCustomFps) { $MaxFps } else { 60 }
            $a = @('-s', ('"{0}"' -f $Serial), ('--max-fps=' + $usbFps)) + $codecArgs + $audioArgs + $screenArgs + @('--window-title="手机投屏 USB"')
        }
    } else {
        Assert-ValidSerial -Serial $Tcpip -Label '无线地址'
        if ($CompactMode) {
            $a = @("--tcpip=$Tcpip", ('--max-fps=' + $compactFps), '-b', '4M', '-m', '1024') + $codecArgs + $wifiBufArgs + $audioArgs + $screenArgs + @('--window-title="手机投屏 无线"')
        } else {
            $wifiFps = if ($hasCustomFps) { $MaxFps } else { 30 }
            $a = @("--tcpip=$Tcpip", ('--max-fps=' + $wifiFps), '-b', '8M', '-m', '1280') + $codecArgs + $wifiBufArgs + $audioArgs + $screenArgs + @('--window-title="手机投屏 无线"')
        }
    }
    $a += @(Build-WindowArgs -AlwaysOnTop $AlwaysOnTop -CompactMode $CompactMode)
    return $a
}

# ---------- 应用列表解析与排序 ----------

function Parse-ListAppsOutput {
    param([string]$Output = '')
    $apps = @{}
    foreach ($line in ($Output -split "`r?`n")) {
        if ($line -match '^\s*[-*]\s+(.+?)\s{2,}([A-Za-z0-9_.]+)\s*$') {
            $apps[$Matches[2]] = $Matches[1].Trim()
        }
    }
    return $apps
}

function Get-UsageCounts {
    param(
        [string]$UsageStatsText = '',
        [string[]]$KnownPackages = @()
    )
    $known = @{}
    foreach ($p in @($KnownPackages)) { if ($p) { $known[[string]$p] = $true } }
    $counts = @{}
    foreach ($m in [regex]::Matches($UsageStatsText, 'type=ACTIVITY_RESUMED package=([A-Za-z0-9_.]+)')) {
        $pkg = $m.Groups[1].Value
        if ($known.ContainsKey($pkg)) {
            $cur = if ($counts.ContainsKey($pkg)) { [int]$counts[$pkg] } else { 0 }
            $counts[$pkg] = $cur + 1
        }
    }
    return $counts
}

function ConvertTo-AppList {
    param(
        $AppsMap,
        $Counts
    )
    if ($null -eq $AppsMap -or $AppsMap.Count -eq 0) { return @() }
    $result = foreach ($p in $AppsMap.Keys) {
        $count = 0
        if ($null -ne $Counts -and $Counts.ContainsKey($p)) { $count = [int]$Counts[$p] }
        [pscustomobject]@{ Package = [string]$p; Label = [string]$AppsMap[$p]; Count = $count }
    }
    return @($result | Sort-Object @{ Expression = { $_.Count }; Descending = $true }, @{ Expression = { $_.Label } })
}

function Sort-AppList {
    param(
        $Apps,
        [string[]]$Pinned = @()
    )
    $pinIndex = @{}
    $pins = @($Pinned)
    for ($i = 0; $i -lt $pins.Count; $i++) {
        if ($pins[$i]) { $pinIndex[[string]$pins[$i]] = $i }
    }
    return @($Apps | Sort-Object @{ Expression = { if ($pinIndex.ContainsKey([string]$_.Package)) { [int]$pinIndex[[string]$_.Package] } else { 9999 } } }, @{ Expression = { $_.Count }; Descending = $true }, @{ Expression = { $_.Label } })
}

function Filter-AppList {
    param(
        $Apps,
        [string]$Keyword = ''
    )
    $k = ''
    if ($null -ne $Keyword) { $k = $Keyword.Trim() }
    if (-not $k) { return @($Apps) }
    return @($Apps | Where-Object { $_.Label -like "*$k*" -or $_.Package -like "*$k*" })
}

# ---------- 缓存 ----------

function Read-AppCache {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    try {
        $raw = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
        $obj = $raw | ConvertFrom-Json
        if ($null -eq $obj -or $null -eq $obj.apps) { return $null }
        $apps = @($obj.apps | ForEach-Object { [pscustomobject]@{ Package = [string]$_.Package; Label = [string]$_.Label; Count = [int]$_.Count } })
        if ($apps.Count -eq 0) { return $null }
        $item = Get-Item -LiteralPath $Path -ErrorAction SilentlyContinue
        return [pscustomobject]@{
            FetchedAt = [string]$obj.fetchedAt
            Serial    = [string]$obj.serial
            Apps      = $apps
            Stamp     = if ($item) { $item.LastWriteTimeUtc } else { [datetime]::MinValue }
        }
    } catch {
        return $null
    }
}

function Write-AppCache {
    param(
        [string]$Path,
        [string]$Serial,
        $Apps
    )
    $list = @($Apps)
    if ($list.Count -eq 0) { return }
    $dir = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $obj = [pscustomobject]@{
        fetchedAt = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
        serial    = $Serial
        apps      = $list
    }
    $json = $obj | ConvertTo-Json -Depth 4
    $tmp = $Path + '.' + $PID + '.tmp'
    [System.IO.File]::WriteAllText($tmp, $json, (New-Object System.Text.UTF8Encoding($false)))
    Move-Item -LiteralPath $tmp -Destination $Path -Force
}

function Format-CacheTimeText {
    param([string]$FetchedAt = '')
    if ($FetchedAt -and $FetchedAt.Length -ge 16) { return $FetchedAt.Substring(11, 5) }
    return ''
}

function Test-CacheFreshness {
    param(
        $CacheStamp,
        [int]$AppCount = 0,
        [double]$RefreshHours = 24
    )
    if ($null -eq $CacheStamp -or $AppCount -le 0) { return $false }
    $age = ([datetime]::UtcNow - [datetime]$CacheStamp).TotalHours
    return ($age -lt $RefreshHours)
}

# ---------- 会话 ----------

function Read-SessionFileEx {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) {
        return [pscustomobject]@{ Status = 'missing'; Records = @(); Error = '' }
    }
    $raw = $null
    try {
        $raw = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
    } catch {
        return [pscustomobject]@{ Status = 'io'; Records = @(); Error = $_.Exception.Message }
    }
    if (-not $raw -or -not $raw.Trim()) {
        return [pscustomobject]@{ Status = 'empty'; Records = @(); Error = '' }
    }
    try {
        $obj = $raw | ConvertFrom-Json
    } catch {
        return [pscustomobject]@{ Status = 'corrupt'; Records = @(); Error = $_.Exception.Message }
    }
    if ($null -eq $obj) {
        return [pscustomobject]@{ Status = 'empty'; Records = @(); Error = '' }
    }
    $list = @()
    if ($obj -is [System.Array]) {
        foreach ($item in $obj) { if ($null -ne $item) { $list += $item } }
    } else {
        $hasSessions = $false
        foreach ($prop in $obj.PSObject.Properties) {
            if ($prop.Name -eq 'sessions') { $hasSessions = $true; break }
        }
        if ($hasSessions) {
            foreach ($item in @($obj.sessions)) { if ($null -ne $item) { $list += $item } }
        } else {
            $list += $obj
        }
    }
    if (@($list).Count -eq 0) {
        return [pscustomobject]@{ Status = 'empty'; Records = @(); Error = '' }
    }
    return [pscustomobject]@{ Status = 'ok'; Records = @($list); Error = '' }
}

function Read-SessionFile {
    param([string]$Path)
    $st = Read-SessionFileEx -Path $Path
    if ($st.Status -eq 'ok') { return @($st.Records) }
    return $null
}

function Test-SessionRecord {
    param($Record)
    try {
        if ($null -eq $Record) { throw '空记录' }
        $sessPid = [int]$Record.pid
        if ($sessPid -le 0) { throw 'bad pid' }
        $kind = [string]$Record.kind
        if ($kind -notin @('single', 'usb-full', 'wifi-full')) { throw 'bad kind' }
        $pkg = [string]$Record.package
        if ($kind -eq 'single' -and $pkg -notmatch '^[A-Za-z0-9._]+$') { throw 'bad pkg' }
        $title = [string]$Record.title
        if ($title -match '[\r\n"]') { throw 'bad title' }
        $serial = [string]$Record.serial
        if ($serial -and $serial -match '[\s"\r\n]') { throw 'bad serial' }
        $startTicks = [int64]0
        if ($null -ne $Record.startTicks) { $startTicks = [int64]$Record.startTicks }
        $audio = $true
        $audioProp = $null
        foreach ($prop in $Record.PSObject.Properties) {
            if ($prop.Name -eq 'audio') { $audioProp = $prop }
        }
        if ($null -ne $audioProp) {
            if (-not ($audioProp.Value -is [bool])) { throw 'bad audio' }
            $audio = [bool]$audioProp.Value
        }
        $data = [pscustomobject]@{
            ProcessId  = $sessPid
            StartTicks = $startTicks
            Kind       = $kind
            Package    = $pkg
            Title      = $title
            Serial     = $serial
            Audio      = $audio
        }
        return [pscustomobject]@{ Valid = $true; Reason = ''; Data = $data }
    } catch {
        return [pscustomobject]@{ Valid = $false; Reason = $_.Exception.Message; Data = $null }
    }
}

function ConvertTo-CleanSessionRecord {
    param($Record)
    if ($null -eq $Record) { return $null }
    $pidRaw = $null
    if ($null -ne $Record.pid) { $pidRaw = $Record.pid }
    elseif ($null -ne $Record.ProcessId) { $pidRaw = $Record.ProcessId }
    if ($null -eq $pidRaw) { return $null }
    $audioVal = $true
    foreach ($prop in $Record.PSObject.Properties) {
        if ($prop.Name -eq 'audio') {
            if (-not ($prop.Value -is [bool])) { return $null }
            $audioVal = [bool]$prop.Value
            break
        }
    }
    $startVal = [int64]0
    if ($null -ne $Record.startTicks) {
        try { $startVal = [int64]$Record.startTicks } catch { return $null }
    }
    $pidVal = 0
    try { $pidVal = [int]$pidRaw } catch { return $null }
    $clean = [pscustomobject]@{
        pid        = $pidVal
        startTicks = $startVal
        kind       = [string]$Record.kind
        package    = [string]$Record.package
        title      = [string]$Record.title
        serial     = [string]$Record.serial
        audio      = $audioVal
    }
    $chk = Test-SessionRecord -Record $clean
    if (-not $chk.Valid) { return $null }
    return $clean
}

function Write-SessionFile {
    param(
        [string]$Path,
        [object[]]$Records = @()
    )
    $dir = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $clean = @()
    foreach ($r in @($Records)) {
        $c = ConvertTo-CleanSessionRecord -Record $r
        if ($null -ne $c) { $clean += $c }
    }
    $obj = [pscustomobject]@{ sessions = @($clean) }
    $json = $obj | ConvertTo-Json -Depth 4
    $tmp = $Path + '.' + $PID + '.' + (Get-Random -Minimum 1000 -Maximum 999999) + '.tmp'
    [System.IO.File]::WriteAllText($tmp, $json, (New-Object System.Text.UTF8Encoding($false)))
    Move-Item -LiteralPath $tmp -Destination $Path -Force
}

function Add-SessionRecord {
    param(
        [string]$Path,
        $Record
    )
    Invoke-WithNamedMutex -Name 'scrcpy-launcher-session' -Body {
        $cleanNew = ConvertTo-CleanSessionRecord -Record $Record
        if ($null -eq $cleanNew) { throw '无效的会话记录' }
        $state = Read-SessionFileEx -Path $Path
        if ($state.Status -eq 'io') { throw ('读取会话文件失败: ' + $state.Error) }
        $next = @()
        if ($state.Status -eq 'ok') { $next = @($state.Records) }
        $pidVal = [int]$cleanNew.pid
        $found = $false
        $out = @()
        foreach ($r in $next) {
            $c = ConvertTo-CleanSessionRecord -Record $r
            if ($null -eq $c) { continue }
            if ([int]$c.pid -eq $pidVal) {
                if (-not $found) { $out += $cleanNew; $found = $true }
            } else {
                $out += $c
            }
        }
        if (-not $found) { $out += $cleanNew }
        Write-SessionFile -Path $Path -Records $out
    }
}

function Remove-SessionRecord {
    param(
        [string]$Path,
        [int]$ProcessId
    )
    Invoke-WithNamedMutex -Name 'scrcpy-launcher-session' -Body {
        $state = Read-SessionFileEx -Path $Path
        if ($state.Status -ne 'ok') { return }
        $out = @()
        foreach ($r in @($state.Records)) {
            $c = ConvertTo-CleanSessionRecord -Record $r
            if ($null -eq $c) { continue }
            if ([int]$c.pid -ne $ProcessId) { $out += $c }
        }
        if (@($out).Count -eq 0) {
            try { Remove-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue } catch {}
        } else {
            Write-SessionFile -Path $Path -Records $out
        }
    }
}

function Parse-AdbDevicesOutput {
    param([object]$Output)
    if ($null -eq $Output) { return @() }
    $lines = if ($Output -is [System.Array]) {
        @($Output | ForEach-Object { ([string]$_) -split "`r?`n" })
    } else {
        @(([string]$Output) -split "`r?`n")
    }
    $result = @()
    foreach ($line in $lines) {
        if ($line -match '^\s*(\S+)\s+device(\s|$)') {
            $serial = $Matches[1]
            if ($result -notcontains $serial) { $result += $serial }
        }
    }
    return $result
}

function Test-ShouldMuteNewSession {
    param(
        [object[]]$ExistingSessions,
        [string]$TargetKind,
        [string]$TargetPackage = ''
    )
    foreach ($s in @($ExistingSessions)) {
        if ($null -eq $s) { continue }
        $kind = if ($null -ne $s.PSObject.Properties['Kind']) { [string]$s.Kind } elseif ($null -ne $s.PSObject.Properties['kind']) { [string]$s.kind } else { '' }
        $pkg = if ($null -ne $s.PSObject.Properties['Package']) { [string]$s.Package } elseif ($null -ne $s.PSObject.Properties['package']) { [string]$s.package } else { '' }
        if ($TargetKind -eq 'single') {
            if ($kind -eq 'single' -and $pkg -eq $TargetPackage) { continue }
        } else {
            if ($kind -eq $TargetKind) { continue }
        }
        $audioVal = $null
        if ($null -ne $s.PSObject.Properties['Audio']) { $audioVal = $s.Audio }
        elseif ($null -ne $s.PSObject.Properties['audio']) { $audioVal = $s.audio }
        if ($audioVal -is [bool] -and $audioVal) { return $true }
    }
    return $false
}

# ---------- 精简窗口几何计算 ----------

function Get-CompactWindowBounds {
    param(
        [int]$WindowX = 0,
        [int]$WindowY = 0,
        [int]$ClientOffsetX = 0,
        [int]$ClientOffsetY = 0,
        [int]$ClientWidth = 0,
        [int]$ClientHeight = 0,
        [double]$Aspect = 0,
        [int]$WorkLeft = 0,
        [int]$WorkTop = 0,
        [int]$WorkRight = 1920,
        [int]$WorkBottom = 1080,
        [switch]$PreserveCurrent,
        [int]$DefaultHeight = 640
    )
    $maxW = [Math]::Max(1, $WorkRight - $WorkLeft)
    $maxH = [Math]::Max(1, $WorkBottom - $WorkTop)
    if ($PreserveCurrent -and $ClientWidth -gt 0 -and $ClientHeight -gt 0) {
        $tw = $ClientWidth
        $th = $ClientHeight
        $x = $WindowX + $ClientOffsetX
        $y = $WindowY + $ClientOffsetY
    } else {
        $th = if ($DefaultHeight -gt 0) { $DefaultHeight } else { 640 }
        $tw = 360
        if ($Aspect -gt 0) { $tw = [int][Math]::Floor($th * $Aspect) }
        if ($tw -lt 1) { $tw = 1 }
        $x = $WindowX
        $y = $WindowY
    }
    if ($tw -gt $maxW -or $th -gt $maxH) {
        $scale = [double]$maxW / [double]$tw
        $scaleH = [double]$maxH / [double]$th
        if ($scaleH -lt $scale) { $scale = $scaleH }
        $tw = [Math]::Max(1, [int][Math]::Floor($tw * $scale))
        $th = [Math]::Max(1, [int][Math]::Floor($th * $scale))
    }
    if ($x -lt $WorkLeft) { $x = $WorkLeft }
    if ($x + $tw -gt $WorkRight) { $x = $WorkRight - $tw }
    if ($y -lt $WorkTop) { $y = $WorkTop }
    if ($y + $th -gt $WorkBottom) { $y = $WorkBottom - $th }
    if ($x -lt $WorkLeft) { $x = $WorkLeft }
    if ($y -lt $WorkTop) { $y = $WorkTop }
    return [pscustomobject]@{
        X      = [int]$x
        Y      = [int]$y
        Width  = [int]$tw
        Height = [int]$th
    }
}

function Get-WindowedRestoreBounds {
    param(
        [int]$CompactX = 0,
        [int]$CompactY = 0,
        [int]$ClientWidth = 360,
        [int]$ClientHeight = 640,
        [int]$FrameWidth = 0,
        [int]$FrameHeight = 0,
        [int]$ClientOffsetX = 0,
        [int]$ClientOffsetY = 0,
        [int]$WorkLeft = 0,
        [int]$WorkTop = 0,
        [int]$WorkRight = 1920,
        [int]$WorkBottom = 1080
    )
    $fw = [Math]::Max(0, $FrameWidth)
    $fh = [Math]::Max(0, $FrameHeight)
    $ox = [Math]::Max(0, $ClientOffsetX)
    $oy = [Math]::Max(0, $ClientOffsetY)
    $cw = [Math]::Max(1, $ClientWidth)
    $ch = [Math]::Max(1, $ClientHeight)
    $maxCw = [Math]::Max(1, ($WorkRight - $WorkLeft) - $fw)
    $maxCh = [Math]::Max(1, ($WorkBottom - $WorkTop) - $fh)
    if ($cw -gt $maxCw -or $ch -gt $maxCh) {
        $scale = [double]$maxCw / [double]$cw
        $scaleH = [double]$maxCh / [double]$ch
        if ($scaleH -lt $scale) { $scale = $scaleH }
        $cw = [Math]::Max(1, [int][Math]::Floor($cw * $scale))
        $ch = [Math]::Max(1, [int][Math]::Floor($ch * $scale))
    }
    $nw = $cw + $fw
    $nh = $ch + $fh
    $nx = $CompactX - $ox
    $ny = $CompactY - $oy
    if ($nx + $nw -gt $WorkRight) { $nx = $WorkRight - $nw }
    if ($ny + $nh -gt $WorkBottom) { $ny = $WorkBottom - $nh }
    if ($nx -lt $WorkLeft) { $nx = $WorkLeft }
    if ($ny -lt $WorkTop) { $ny = $WorkTop }
    return [pscustomobject]@{
        X      = [int]$nx
        Y      = [int]$ny
        Width  = [int]$nw
        Height = [int]$nh
    }
}

function Get-ProportionalResizeBounds {
    param(
        [int]$StartWidth,
        [int]$StartHeight,
        [int]$DeltaX = 0,
        [int]$DeltaY = 0,
        [double]$Aspect = 0,
        [int]$WinX = 0,
        [int]$WinY = 0,
        [int]$WorkLeft = 0,
        [int]$WorkTop = 0,
        [int]$WorkRight = 1920,
        [int]$WorkBottom = 1080,
        [int]$MinHeight = 240,
        [int]$MinWidth = 200,
        [ValidateSet('SE', 'SW', 'NE', 'NW')][string]$Corner = 'SE'
    )
    $ratio = if ($Aspect -gt 0) {
        $Aspect
    } elseif ($StartHeight -gt 0 -and $StartWidth -gt 0) {
        [double]$StartWidth / [double]$StartHeight
    } else {
        9.0 / 16.0
    }
    $right = $WinX + $StartWidth
    $bottom = $WinY + $StartHeight
    $signX = if ($Corner -eq 'SW' -or $Corner -eq 'NW') { -1.0 } else { 1.0 }
    $signY = if ($Corner -eq 'NE' -or $Corner -eq 'NW') { -1.0 } else { 1.0 }
    # 沿宽高比对角线的正交投影：全局连续零跳变，沿等比角拖动 100% 贴手
    $effDx = [double]$DeltaX * $signX
    $effDy = [double]$DeltaY * $signY
    $deltaH = ($effDx * $ratio + $effDy) / ($ratio * $ratio + 1.0)
    $targetH = [double]$StartHeight + $deltaH
    $availW = if ($signX -lt 0) { [Math]::Max(1, $right - $WorkLeft) } else { [Math]::Max(1, $WorkRight - $WinX) }
    $availH = if ($signY -lt 0) { [Math]::Max(1, $bottom - $WorkTop) } else { [Math]::Max(1, $WorkBottom - $WinY) }
    $maxH = [Math]::Min([double]$availH, [double]$availW / $ratio)
    $effMinH = [Math]::Max([double]$MinHeight, [double]$MinWidth / $ratio)
    if ($effMinH -gt $maxH) { $effMinH = $maxH }
    if ($targetH -lt $effMinH) { $targetH = $effMinH }
    if ($targetH -gt $maxH) { $targetH = $maxH }
    $newH = [Math]::Max(1, [int][Math]::Round($targetH))
    $newW = [Math]::Max(1, [int][Math]::Round($newH * $ratio))
    if ($newW -gt $availW) { $newW = $availW }
    if ($newH -gt $availH) { $newH = $availH }
    $newX = if ($signX -lt 0) { $right - $newW } else { $WinX }
    $newY = if ($signY -lt 0) { $bottom - $newH } else { $WinY }
    return [pscustomobject]@{
        X      = [int]$newX
        Y      = [int]$newY
        Width  = [int]$newW
        Height = [int]$newH
    }
}

function Get-ClampedDragPosition {
    param(
        [int]$X,
        [int]$Y,
        [int]$Width,
        [int]$Height,
        [int]$BoundsLeft = 0,
        [int]$BoundsTop = 0,
        [int]$BoundsRight = 1920,
        [int]$BoundsBottom = 1080,
        [int]$MinVisibleWidth = 80,
        [int]$MinVisibleHeight = 60
    )
    $keepW = [Math]::Min([Math]::Max(1, $Width), [Math]::Max(1, $MinVisibleWidth))
    $keepH = [Math]::Min([Math]::Max(1, $Height), [Math]::Max(1, $MinVisibleHeight))
    $minX = $BoundsLeft - $Width + $keepW
    $maxX = $BoundsRight - $keepW
    $minY = $BoundsTop
    $maxY = $BoundsBottom - $keepH
    if ($maxX -lt $minX) { $maxX = $minX }
    if ($maxY -lt $minY) { $maxY = $minY }
    $nx = $X
    $ny = $Y
    if ($nx -lt $minX) { $nx = $minX }
    if ($nx -gt $maxX) { $nx = $maxX }
    if ($ny -lt $minY) { $ny = $minY }
    if ($ny -gt $maxY) { $ny = $maxY }
    return [pscustomobject]@{
        X = [int]$nx
        Y = [int]$ny
    }
}

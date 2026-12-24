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
        Language         = 'auto'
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
    if ($null -ne $Object.tcpip) {
        $tRaw = ([string]$Object.tcpip).Trim()
        if ($tRaw -and (Test-ValidSerial -Serial $tRaw) -and $tRaw -match '^[^:\s]+:(\d+)$') {
            try {
                $tPort = [int]$Matches[1]
                if ($tPort -ge 1 -and $tPort -le 65535) { $conf.Tcpip = $tRaw }
            } catch {}
        }
    }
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
    if ($null -ne $Object.language) {
        $lg = ([string]$Object.language).Trim().ToLower()
        if ($lg -in @('auto', 'zh', 'en')) { $conf.Language = $lg }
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
            language         = 'auto'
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
    if ($Tcpip -notmatch '^[^\s":]+:(\d+)$') {
        throw "无线地址格式不合法（需为 IP:端口）: [$Tcpip]"
    }
    $tcpipPort = 0
    try { $tcpipPort = [int]$Matches[1] } catch { $tcpipPort = 0 }
    if ($tcpipPort -lt 1 -or $tcpipPort -gt 65535) {
        throw "无线地址端口不合法（需为 1-65535）: [$Tcpip]"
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
    param([string]$Lang = 'zh')
    if ($Lang -eq 'en') {
        return @(
            [pscustomobject]@{ Id = 'smooth'; Label = 'Smooth Video (60fps · H265 · 180ms)'; MaxFps = 60; VideoCodec = 'h265'; WifiVideoBuffer = 180 }
            [pscustomobject]@{ Id = 'low-latency'; Label = 'Low Latency (60fps · H264 · 40ms)'; MaxFps = 60; VideoCodec = ''; WifiVideoBuffer = 40 }
            [pscustomobject]@{ Id = 'eco'; Label = 'Bandwidth Saver (30fps · H265 · 180ms)'; MaxFps = 30; VideoCodec = 'h265'; WifiVideoBuffer = 180 }
        )
    }
    return @(
        [pscustomobject]@{ Id = 'smooth'; Label = '流畅看剧 (60fps · H265 · 180ms)'; MaxFps = 60; VideoCodec = 'h265'; WifiVideoBuffer = 180 }
        [pscustomobject]@{ Id = 'low-latency'; Label = '低延迟 (60fps · H264 · 40ms)'; MaxFps = 60; VideoCodec = ''; WifiVideoBuffer = 40 }
        [pscustomobject]@{ Id = 'eco'; Label = '省流稳连 (30fps · H265 · 180ms)'; MaxFps = 30; VideoCodec = 'h265'; WifiVideoBuffer = 180 }
    )
}

function Get-SystemUiCultureName {
    # PowerShell 5.1 的 CurrentUICulture 在多语言包/英文宿主下常回退为 en-US，
    # 优先读取 Windows 实际用户显示语言（PreferredUILanguages → MuiCached → InstalledUICulture → CurrentUICulture）
    try {
        $pref = (Get-ItemProperty -Path 'HKCU:\Control Panel\Desktop' -Name 'PreferredUILanguages' -ErrorAction SilentlyContinue).PreferredUILanguages
        $first = @($pref | Where-Object { $_ -and ([string]$_).Trim() } | Select-Object -First 1)
        if ($first.Count -gt 0) { return ([string]$first[0]).Trim() }
    } catch {}
    try {
        $cached = (Get-ItemProperty -Path 'HKCU:\Control Panel\Desktop\MuiCached' -Name 'MachinePreferredUILanguages' -ErrorAction SilentlyContinue).MachinePreferredUILanguages
        $first = @($cached | Where-Object { $_ -and ([string]$_).Trim() } | Select-Object -First 1)
        if ($first.Count -gt 0) { return ([string]$first[0]).Trim() }
    } catch {}
    try {
        $inst = [System.Globalization.CultureInfo]::InstalledUICulture.Name
        if ($inst) { return $inst }
    } catch {}
    try {
        return [System.Globalization.CultureInfo]::CurrentUICulture.Name
    } catch {
        return ''
    }
}

function Resolve-UiLanguage {
    param(
        [string]$ConfiguredLanguage = 'auto',
        [string]$CultureName = ''
    )
    $lg = if ($ConfiguredLanguage) { $ConfiguredLanguage.Trim().ToLower() } else { 'auto' }
    if ($lg -eq 'zh' -or $lg -eq 'en') { return $lg }
    $cn = $CultureName
    if (-not $cn) {
        $cn = Get-SystemUiCultureName
    }
    if ($cn -and $cn.Trim().ToLower().StartsWith('zh')) { return 'zh' }
    return 'en'
}

function Set-LanguageInConfig {
    param(
        [string]$ConfigFile,
        [Parameter(Mandatory = $true)][string]$Language
    )
    $lg = $Language.Trim().ToLower()
    if ($lg -notin @('auto', 'zh', 'en')) {
        throw "语言选项不合法（仅支持 auto/zh/en）: [$Language]"
    }
    Invoke-WithNamedMutex -Name 'scrcpy-launcher-config' -Body {
        $raw = [System.IO.File]::ReadAllText($ConfigFile, [System.Text.Encoding]::UTF8)
        $obj = $raw | ConvertFrom-Json
        if ($null -eq $obj) { throw "配置文件为空: $ConfigFile" }
        $obj | Add-Member -NotePropertyName language -NotePropertyValue $lg -Force
        $json = ($obj | ConvertTo-Json -Depth 6) + "`r`n"
        $tmp = $ConfigFile + '.' + $PID + '.tmp'
        [System.IO.File]::WriteAllText($tmp, $json, (New-Object System.Text.UTF8Encoding($false)))
        Move-Item -LiteralPath $tmp -Destination $ConfigFile -Force
    }
}

function Get-UiTextTable {
    return @{
        zh = @{
            'sec.devices'           = '设备'
            'sec.sessions'          = '进行中的投屏 ({0})'
            'sec.fullscreen'        = '整屏投屏'
            'sec.pinned'            = '置顶'
            'sec.recent'            = '最近使用'
            'dev.wifi'              = '无线'
            'dev.connected'         = '已连接'
            'dev.disconnected'      = '未连接'
            'dev.usb_none'          = '未检测到设备'
            'dev.enable_wifi'       = '开启无线'
            'dev.reconnect'         = '重连'
            'btn.reconnect'         = '重连'
            'btn.close'             = '关闭'
            'btn.full_usb'          = 'USB 整屏'
            'btn.full_wifi'         = '无线整屏'
            'btn.open_row'          = ('打开 ' + [char]0x21B5)
            'btn.reconnect_row'     = ('重连 ' + [char]0x21B5)
            'badge.running'         = '投屏中'
            'count.suffix'          = ' 次'
            'sess.empty'            = '暂无进行中的投屏会话'
            'sess.usb_title'        = 'USB 整屏'
            'sess.wifi_title'       = '无线整屏'
            'sess.default_title'    = '投屏'
            'sess.audio_on'         = '有声'
            'sess.audio_muted'      = '静音'
            'win.usb_title'         = '手机投屏 USB'
            'win.wifi_title'        = '手机投屏 无线'
            'mode.normal'           = '普通窗口'
            'mode.compact'          = '精简悬浮'
            'mode.top'              = '置顶窗口'
            'search.placeholder'    = '搜索应用或包名'
            'search.clear_tip'      = '清除搜索 (Esc)'
            'empty.no_match_title'  = '没有匹配的应用'
            'empty.no_match_hint'   = '换个关键词试试，或清除搜索查看全部应用'
            'empty.clear_action'    = '清除搜索'
            'empty.no_apps_title'   = '暂无应用'
            'empty.no_apps_hint'    = '连接手机后点击右上角刷新按钮重试'
            'foot.total'            = '共 {0} 个应用'
            'foot.shown'            = '显示 {0} 个'
            'foot.cache'            = '缓存 {0}'
            'foot.opened'           = '已打开：{0}'
            'foot.reconnected'      = '已重连：{0}'
            'foot.closed_sess'      = '已关闭选中的投屏会话'
            'foot.close_fail'       = '关闭投屏失败，请稍后重试'
            'foot.refreshing'       = '正在后台更新…'
            'foot.refresh_fail'     = '刷新启动失败 · 点击右上角刷新按钮重试'
            'foot.refresh_abort'    = '刷新已中断 · 点击右上角刷新按钮重试'
            'foot.updated'          = '已更新'
            'foot.uptodate'         = '已是最新'
            'foot.no_app_list'      = '手机未返回应用列表 · 点击右上角刷新按钮重试'
            'foot.offline'          = '未连接手机 · 检查 USB 或无线调试后点击右上角刷新按钮'
            'banner.offline_cache'  = '未连接手机 · 显示上次缓存，点击右上角刷新按钮重试'
            'tip.refresh_busy'      = '正在后台更新应用列表…'
            'tip.refresh_idle'      = '刷新应用列表：重新读取手机应用和常用排序'
            'tip.reconn_default'    = '重连选中的投屏会话（按当前置顶/精简设置）'
            'tip.close_default'     = '关闭选中的投屏会话（仅本启动器记录的窗口）'
            'tip.reconn_sel'        = "重新连接：{0}`r`n按当前设置（{1}）关闭该窗口并重连"
            'tip.close_sel'         = "关闭选中会话：{0}`r`n仅关闭本启动器记录的该投屏窗口"
            'tip.wifi_default'      = '右键管理无线连接（从 USB 一键开启 5555 / 重连 / 断开）'
            'tip.wifi_online'       = '无线已连接 ({0}) · 右键可重连或断开'
            'tip.wifi_enable'       = '左键从 USB 一键开启无线 (5555) · 右键更多无线操作'
            'tip.wifi_retry'        = '左键重连无线（自动尝试 5555 与手机无线调试 mDNS）· 右键更多操作'
            'tip.full_usb_ok'       = '使用 USB 设备整屏投屏'
            'tip.full_usb_no'       = '未检测到 USB 设备：请插好数据线并在手机上允许 USB 调试，然后点右上角刷新按钮重试'
            'tip.full_wifi_ok'      = '使用无线设备 {0} 整屏投屏'
            'tip.full_wifi_no'      = '无线设备未连接：请开启手机「无线调试」（同 Wi-Fi 自动发现），或插 USB 后点上方「开启无线」'
            'menu.pin'              = '置顶「{0}」'
            'menu.unpin'            = '取消置顶「{0}」'
            'menu.copy_pkg'         = '复制包名'
            'menu.usb_to_wifi'      = '从 USB 一键开启无线 (5555)'
            'menu.retry_wifi'       = '重新连接无线（含 mDNS 自动发现）'
            'menu.disc_wifi'        = '断开无线 ({0})'
            'tray.idle'             = 'scrcpy-launcher · 选择应用投屏 (Ctrl+Alt+L)'
            'tray.active'           = 'scrcpy-launcher · {0} 个投屏中 (Ctrl+Alt+L)'
            'tray.show'             = '显示选择器 (Ctrl+Alt+L)'
            'tray.open_config'      = '打开配置文件 (config.json)'
            'tray.open_shots'       = '打开截屏目录'
            'tray.open_log'         = '打开运行日志'
            'tray.language'         = '语言 / Language'
            'tray.lang_auto'        = '跟随系统 (Auto)'
            'tray.lang_zh'          = '简体中文'
            'tray.lang_en'          = 'English'
            'tray.exit'             = '退出（保留投屏）'
            'tray.focus'            = '置前窗口'
            'tray.reconnect'        = '重连'
            'tray.close'            = '关闭'
            'tray.close_all'        = '关闭全部投屏 ({0})'
            'ov.drag_tip'           = '按住拖动投屏窗口'
            'ov.pin_locked'         = '精简模式下已自动置顶'
            'ov.pin_on'             = '取消置顶'
            'ov.pin_off'            = '置顶'
            'ov.compact_on'         = '恢复普通窗口（保持当前画面大小与位置）'
            'ov.compact_off'        = '精简无边框（保持当前画面大小与位置）'
            'ov.size_0'             = '窗口尺寸：原始（点击切到 960 高）'
            'ov.size_1'             = '窗口尺寸：960 高（点击切到 1280 高）'
            'ov.size_2'             = '窗口尺寸：1280 高（点击恢复原始）'
            'ov.shot_tip'           = '截屏（保存到 data\screenshots 并复制到剪贴板）'
            'ov.resize_tip'         = '按住等比缩放精简窗口'
            'ov.shot_ok'            = '已截屏并复制到剪贴板'
            'ov.shot_fail'          = '截屏失败，详情见 launcher.log'
            'ov.menu_reconn'        = '重连投屏'
            'ov.menu_quality'       = '画质档位'
            'ov.menu_close'         = '关闭投屏'
            'ov.custom_label'       = '当前：自定义'
            'ov.custom_fmt'         = '当前：自定义 ({0}fps · {1} · {2}ms)'
            'ov.no_session'         = '未找到当前投屏会话记录'
            'ov.reconn_fail'        = '重连失败，详情见 launcher.log'
            'ov.quality_fail'       = '保存画质档位失败，详情见 launcher.log'
            'ov.first_hint'         = '移到投屏顶部显示顶栏；右键顶栏可重连或关闭投屏'
            'err.launch_busy'       = '启动失败或另一个投屏正在启动，请稍后重试。（详情见 data\logs\launcher.log）'
            'err.no_scrcpy'         = '未找到 scrcpy：{0}，请检查 config.json。'
            'err.no_usb'            = '未检测到 USB 设备，请插好数据线并在手机上允许 USB 调试。'
            'err.no_wifi'           = '无法连接无线设备：请开启手机「无线调试」（同 Wi-Fi 下将自动发现），或插 USB 后点左侧「开启无线」。'
            'err.build_args'        = '构建投屏参数失败：{0}（详情见 data\logs\launcher.log）'
            'err.old_close_fail'    = '旧投屏窗口未能关闭，已取消本次启动，请稍后重试。（详情见 data\logs\launcher.log）'
            'err.start_fail_msg'    = '启动投屏失败：{0}（详情见 data\logs\launcher.log）'
            'err.start_fail'        = '启动投屏失败，详情见 data\logs\launcher.log。'
            'err.no_phone_reconn'   = '未找到手机，无法重连投屏。'
            'err.reconn_fail'       = '重连失败：启动 scrcpy 未成功，详情见 data\logs\launcher.log。'
            'err.no_usb_reconn'     = '未检测到 USB 设备，无法重连，请检查数据线。'
            'err.no_wifi_reconn'    = '无法连接无线设备，无法重连（请确认手机无线调试已开启，或插 USB 点「开启无线」）。'
            'err.save_pin'          = '保存置顶失败：{0}（本次仅在当前窗口生效）'
            'err.save_lang'         = '保存语言设置失败：{0}（本次仅在当前窗口生效）'
            'err.no_usb_enable'     = '未检测到 USB 设备，请先插上数据线并允许 USB 调试。'
            'err.no_wifi_ip'        = '未获取到手机 Wi-Fi IP，请确认手机已连接到与电脑相同的 Wi-Fi。'
            'err.tcpip_conn_fail'   = '已向手机发送 tcpip 5555，但未能连接到 {0}，请确认同网段后重试。'
            'err.no_phone_launch'   = '未找到手机，请插上 USB 线，或确认手机与电脑在同一 Wi-Fi 且无线调试(5555)已开启。'
            'err.wifi_timeout'      = '无线探测超时，请检查手机与电脑是否在同一 Wi-Fi。'
            'err.wifi_no_with_usb'  = '未连上无线设备（5555 未开启且未发现无线调试）：已检测到 USB，点击左侧「开启无线」即可一键开启。'
            'err.wifi_no_plain'     = '未连上无线设备（5555 未开启且未发现无线调试）：请开启手机「无线调试」，或插 USB 后点左侧「开启无线」。'
            'info.enabling_wifi'    = '正在读取手机 Wi-Fi IP 并开启无线调试 (5555)…'
            'info.wifi_enabled'     = '已开启无线：{0}（仅限可信局域网）'
            'info.wifi_connected'   = '已连接无线设备：{0}'
            'info.wifi_retrying'    = '正在重连无线设备（自动尝试 5555 与无线调试 mDNS）…'
            'dlg.enable_wifi_confirm' = '开启无线调试 (5555) 会短暂重启手机调试服务，将断开当前进行中的 USB 投屏会话；该端口仅建议在可信局域网使用。是否继续？'
        }
        en = @{
            'sec.devices'           = 'Devices'
            'sec.sessions'          = 'Active Mirrors ({0})'
            'sec.fullscreen'        = 'Full Screen'
            'sec.pinned'            = 'Pinned'
            'sec.recent'            = 'Recent'
            'dev.wifi'              = 'Wi-Fi'
            'dev.connected'         = 'Online'
            'dev.disconnected'      = 'Offline'
            'dev.usb_none'          = 'No device detected'
            'dev.enable_wifi'       = 'Enable Wi-Fi'
            'dev.reconnect'         = 'Reconnect'
            'btn.reconnect'         = 'Reconnect'
            'btn.close'             = 'Close'
            'btn.full_usb'          = 'USB Screen'
            'btn.full_wifi'         = 'Wi-Fi Screen'
            'btn.open_row'          = ('Open ' + [char]0x21B5)
            'btn.reconnect_row'     = ('Reconnect ' + [char]0x21B5)
            'badge.running'         = 'Live'
            'count.suffix'          = 'x'
            'sess.empty'            = 'No active mirror sessions'
            'sess.usb_title'        = 'USB Screen'
            'sess.wifi_title'       = 'Wi-Fi Screen'
            'sess.default_title'    = 'Mirror'
            'sess.audio_on'         = 'Audio'
            'sess.audio_muted'      = 'Muted'
            'win.usb_title'         = 'Phone Screen USB'
            'win.wifi_title'        = 'Phone Screen Wi-Fi'
            'mode.normal'           = 'Normal Window'
            'mode.compact'          = 'Borderless PiP'
            'mode.top'              = 'Always on Top'
            'search.placeholder'    = 'Search apps or package name'
            'search.clear_tip'      = 'Clear search (Esc)'
            'empty.no_match_title'  = 'No matching apps'
            'empty.no_match_hint'   = 'Try another keyword or clear the search filter'
            'empty.clear_action'    = 'Clear search'
            'empty.no_apps_title'   = 'No apps found'
            'empty.no_apps_hint'    = 'Connect your phone and click Refresh in the top right'
            'foot.total'            = '{0} apps'
            'foot.shown'            = '{0} shown'
            'foot.cache'            = 'Cached {0}'
            'foot.opened'           = 'Opened: {0}'
            'foot.reconnected'      = 'Reconnected: {0}'
            'foot.closed_sess'      = 'Closed selected mirror session'
            'foot.close_fail'       = 'Failed to close session, please try again'
            'foot.refreshing'       = 'Refreshing in background...'
            'foot.refresh_fail'     = 'Refresh failed · Click Refresh to retry'
            'foot.refresh_abort'    = 'Refresh interrupted · Click Refresh to retry'
            'foot.updated'          = 'Updated'
            'foot.uptodate'         = 'Up to date'
            'foot.no_app_list'      = 'Phone returned no apps · Click Refresh to retry'
            'foot.offline'          = 'No phone connected · Check USB or Wi-Fi and click Refresh'
            'banner.offline_cache'  = 'Phone offline · Showing cached list, click Refresh to retry'
            'tip.refresh_busy'      = 'Refreshing app list in background...'
            'tip.refresh_idle'      = 'Refresh app list and usage ranking from phone'
            'tip.reconn_default'    = 'Reconnect selected session with current Top/PiP settings'
            'tip.close_default'     = 'Close selected session (only windows managed by this launcher)'
            'tip.reconn_sel'        = "Reconnect: {0}`r`nRestart with current mode ({1})"
            'tip.close_sel'         = "Close session: {0}`r`nCloses only this launcher-managed window"
            'tip.wifi_default'      = 'Right-click for Wi-Fi actions (Enable 5555 via USB / Reconnect / Disconnect)'
            'tip.wifi_online'       = 'Wi-Fi connected ({0}) · Right-click to reconnect or disconnect'
            'tip.wifi_enable'       = 'Left-click to enable Wi-Fi (5555) via USB · Right-click for more'
            'tip.wifi_retry'        = 'Left-click to reconnect Wi-Fi (5555 + mDNS) · Right-click for more'
            'tip.full_usb_ok'       = 'Mirror full phone screen via USB'
            'tip.full_usb_no'       = 'No USB device detected: connect cable, allow USB debugging, then click Refresh'
            'tip.full_wifi_ok'      = 'Mirror full phone screen via Wi-Fi ({0})'
            'tip.full_wifi_no'      = 'Wi-Fi offline: enable Wireless Debugging on phone, or connect USB and click Enable Wi-Fi'
            'menu.pin'              = 'Pin "{0}"'
            'menu.unpin'            = 'Unpin "{0}"'
            'menu.copy_pkg'         = 'Copy package name'
            'menu.usb_to_wifi'      = 'Enable Wi-Fi (5555) via USB'
            'menu.retry_wifi'       = 'Reconnect Wi-Fi (with mDNS discovery)'
            'menu.disc_wifi'        = 'Disconnect Wi-Fi ({0})'
            'tray.idle'             = 'scrcpy-launcher · App Picker (Ctrl+Alt+L)'
            'tray.active'           = 'scrcpy-launcher · {0} active (Ctrl+Alt+L)'
            'tray.show'             = 'Show Launcher (Ctrl+Alt+L)'
            'tray.open_config'      = 'Open Config (config.json)'
            'tray.open_shots'       = 'Open Screenshots Folder'
            'tray.open_log'         = 'Open Log File'
            'tray.language'         = 'Language / 语言'
            'tray.lang_auto'        = 'Auto (System)'
            'tray.lang_zh'          = '简体中文'
            'tray.lang_en'          = 'English'
            'tray.exit'             = 'Exit (Keep Mirrors)'
            'tray.focus'            = 'Bring to Front'
            'tray.reconnect'        = 'Reconnect'
            'tray.close'            = 'Close'
            'tray.close_all'        = 'Close All Mirrors ({0})'
            'ov.drag_tip'           = 'Drag to move mirror window'
            'ov.pin_locked'         = 'Always-on-top is locked in Borderless PiP mode'
            'ov.pin_on'             = 'Unpin window'
            'ov.pin_off'            = 'Pin always on top'
            'ov.compact_on'         = 'Restore title bar (keeps size & position)'
            'ov.compact_off'        = 'Borderless PiP mode (keeps size & position)'
            'ov.size_0'             = 'Window size: Original (click for 960px height)'
            'ov.size_1'             = 'Window size: 960px height (click for 1280px)'
            'ov.size_2'             = 'Window size: 1280px height (click for Original)'
            'ov.shot_tip'           = 'Screenshot (save to data\screenshots & copy to clipboard)'
            'ov.resize_tip'         = 'Drag to proportionally resize window'
            'ov.shot_ok'            = 'Screenshot saved & copied to clipboard'
            'ov.shot_fail'          = 'Screenshot failed (see launcher.log)'
            'ov.menu_reconn'        = 'Reconnect Mirror'
            'ov.menu_quality'       = 'Stream Quality'
            'ov.menu_close'         = 'Close Mirror'
            'ov.custom_label'       = 'Current: Custom'
            'ov.custom_fmt'         = 'Current: Custom ({0}fps · {1} · {2}ms)'
            'ov.no_session'         = 'Active session record not found'
            'ov.reconn_fail'        = 'Reconnect failed (see launcher.log)'
            'ov.quality_fail'       = 'Failed to save quality preset (see launcher.log)'
            'ov.first_hint'         = 'Hover top edge for controls; right-click bar to reconnect or close'
            'err.launch_busy'       = 'Launch failed or another mirror is starting. Please retry (see data\logs\launcher.log).'
            'err.no_scrcpy'         = 'scrcpy not found: {0}. Please check config.json.'
            'err.no_usb'            = 'No USB device detected. Connect cable and allow USB debugging on your phone.'
            'err.no_wifi'           = 'Cannot connect via Wi-Fi: enable Wireless Debugging on phone, or connect USB and click Enable Wi-Fi.'
            'err.build_args'        = 'Failed to build launch arguments: {0} (see data\logs\launcher.log)'
            'err.old_close_fail'    = 'Could not close previous mirror window; launch cancelled (see data\logs\launcher.log).'
            'err.start_fail_msg'    = 'Failed to start mirror: {0} (see data\logs\launcher.log)'
            'err.start_fail'        = 'Failed to start mirror (see data\logs\launcher.log).'
            'err.no_phone_reconn'   = 'No phone found to reconnect.'
            'err.reconn_fail'       = 'Reconnect failed: scrcpy did not start (see data\logs\launcher.log).'
            'err.no_usb_reconn'     = 'No USB device detected to reconnect. Check cable.'
            'err.no_wifi_reconn'    = 'Cannot reach Wi-Fi device to reconnect. Enable Wireless Debugging or use Enable Wi-Fi via USB.'
            'err.save_pin'          = 'Failed to save pinned state: {0} (applied for this session only)'
            'err.save_lang'         = 'Failed to save language setting: {0} (applied for this session only)'
            'err.no_usb_enable'     = 'No USB device detected. Connect cable and allow USB debugging first.'
            'err.no_wifi_ip'        = 'Could not read phone Wi-Fi IP. Ensure phone and PC are on the same Wi-Fi.'
            'err.tcpip_conn_fail'   = 'Enabled tcpip 5555 on phone, but could not connect to {0}. Check network and retry.'
            'err.no_phone_launch'   = 'No phone found. Connect USB or ensure Wi-Fi debugging is enabled on the same network.'
            'err.wifi_timeout'      = 'Wi-Fi probe timed out. Check that phone and PC are on the same Wi-Fi.'
            'err.wifi_no_with_usb'  = 'Wi-Fi device not reachable: USB detected — click Enable Wi-Fi on the left to set it up.'
            'err.wifi_no_plain'     = 'Wi-Fi device not reachable: enable Wireless Debugging on phone, or connect USB and click Enable Wi-Fi.'
            'info.enabling_wifi'    = 'Reading phone Wi-Fi IP and enabling tcpip 5555...'
            'info.wifi_enabled'     = 'Wi-Fi connected: {0} (trusted LAN only)'
            'info.wifi_connected'   = 'Wi-Fi connected: {0}'
            'info.wifi_retrying'    = 'Reconnecting Wi-Fi (trying 5555 and mDNS discovery)...'
            'dlg.enable_wifi_confirm' = 'Enabling Wireless ADB (5555) briefly restarts adbd and will disconnect active USB mirrors. Only use it on a trusted LAN. Continue?'
        }
    }
}

function Get-UiText {
    param(
        [Parameter(Mandatory = $true)][string]$Key,
        [string]$Lang = 'zh',
        [object[]]$FormatArgs = @()
    )
    if (-not $script:UiTextTableCache) {
        $script:UiTextTableCache = Get-UiTextTable
    }
    $lg = if ($Lang -eq 'en') { 'en' } else { 'zh' }
    $val = $null
    if ($script:UiTextTableCache.ContainsKey($lg) -and $script:UiTextTableCache[$lg].ContainsKey($Key)) {
        $val = [string]$script:UiTextTableCache[$lg][$Key]
    } elseif ($script:UiTextTableCache['zh'].ContainsKey($Key)) {
        $val = [string]$script:UiTextTableCache['zh'][$Key]
    } else {
        $val = $Key
    }
    if ($null -ne $FormatArgs -and @($FormatArgs).Count -gt 0) {
        try { return ($val -f $FormatArgs) } catch { return $val }
    }
    return $val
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
    return (($Title -replace '[\r\n"]', '').TrimEnd('\'))
}

function Test-ValidSerial {
    param([string]$Serial)
    if (-not $Serial) { return $false }
    if ($Serial.StartsWith('-')) { return $false }
    return ($Serial -match '^[A-Za-z0-9._:@-]+$')
}

function Assert-ValidSerial {
    param([string]$Serial, [string]$Label = '序列号')
    if (-not (Test-ValidSerial -Serial $Serial)) {
        throw "${Label}不合法: [$Serial]"
    }
}

function Test-IsWirelessSerial {
    param([string]$Serial = '')
    if (-not $Serial) { return $false }
    return ($Serial -match ':\d+$' -or $Serial -match '\._adb(?:-tls-connect)?\._tcp\.?$')
}

function Test-PrivateLanIPv4 {
    param([string]$Ip = '')
    if (-not $Ip) { return $false }
    $parsed = $null
    if (-not [System.Net.IPAddress]::TryParse($Ip, [ref]$parsed)) { return $false }
    if ($parsed.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) { return $false }
    $b = $parsed.GetAddressBytes()
    if ($b[0] -eq 10) { return $true }
    if ($b[0] -eq 172 -and $b[1] -ge 16 -and $b[1] -le 31) { return $true }
    if ($b[0] -eq 192 -and $b[1] -eq 168) { return $true }
    if ($b[0] -eq 169 -and $b[1] -eq 254) { return $true }
    return $false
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
        if ($line -match '^\s*(\S+)\s+(_adb(?:-tls-connect)?\._tcp)\s+(\d{1,3}(?:\.\d{1,3}){3}):(\d+)\s*$') {
            $name = $Matches[1]
            $svcType = $Matches[2]
            $ipPart = $Matches[3]
            $portStr = $Matches[4]
            $portNum = 0
            try { $portNum = [int]$portStr } catch { continue }
            if ($portNum -lt 1 -or $portNum -gt 65535) { continue }
            if (-not (Test-PrivateLanIPv4 -Ip $ipPart)) { continue }
            $addr = ('{0}:{1}' -f $ipPart, $portNum)
            if ($seen.ContainsKey($addr)) { continue }
            $isTls = ($svcType -eq '_adb-tls-connect._tcp')
            $sameIp = ($prefIp -and ($ipPart -eq $prefIp))
            # 安全门禁：仅自动发现 TLS 双向配对服务，或 IP 匹配用户已配置 tcpip 的明文 _adb._tcp
            if (-not $isTls -and -not $sameIp) { continue }
            $seen[$addr] = $true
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

function Resolve-AudioBufferMs {
    param(
        [bool]$IsWireless = $false,
        [int]$WifiVideoBuffer = 0
    )
    if ($IsWireless -and $WifiVideoBuffer -gt 100) {
        return [Math]::Min($WifiVideoBuffer, 200)
    }
    return 100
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
    $isWireless = Test-IsWirelessSerial -Serial $Serial
    $a = @('-s', ('"{0}"' -f $Serial))
    $a += @('--new-display', '--no-vd-system-decorations', ('--max-fps=' + $fps), '-b', '4M', '-m', '1024')
    $vc = if ($VideoCodec) { $VideoCodec.Trim().ToLower() } else { '' }
    if ($vc -in @('h264', 'h265', 'av1')) { $a += ('--video-codec=' + $vc) }
    if ($isWireless -and $WifiVideoBuffer -gt 0) {
        $a += ('--video-buffer=' + $WifiVideoBuffer)
    }
    if ($NoAudio) {
        $a += '--no-audio'
    } else {
        $audioBuf = Resolve-AudioBufferMs -IsWireless $isWireless -WifiVideoBuffer $WifiVideoBuffer
        $a += ('--audio-buffer=' + $audioBuf)
    }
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
        [int]$ScreenOffTimeout = 0,
        [string]$WindowTitle = ''
    )
    $audioBuf = Resolve-AudioBufferMs -IsWireless ($Mode -eq 'wifi') -WifiVideoBuffer $WifiVideoBuffer
    $audioArgs = @('--audio-buffer=' + $audioBuf)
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
        $usbTitle = Get-CleanTitle -Title $WindowTitle
        if (-not $usbTitle) { $usbTitle = '手机投屏 USB' }
        if ($CompactMode) {
            $a = @('-s', ('"{0}"' -f $Serial), ('--max-fps=' + $compactFps), '-b', '4M', '-m', '1024') + $codecArgs + $audioArgs + $screenArgs + @('--window-title="' + $usbTitle + '"')
        } else {
            $usbFps = if ($hasCustomFps) { $MaxFps } else { 60 }
            $a = @('-s', ('"{0}"' -f $Serial), ('--max-fps=' + $usbFps)) + $codecArgs + $audioArgs + $screenArgs + @('--window-title="' + $usbTitle + '"')
        }
    } else {
        Assert-ValidSerial -Serial $Tcpip -Label '无线地址'
        $wifiTitle = Get-CleanTitle -Title $WindowTitle
        if (-not $wifiTitle) { $wifiTitle = '手机投屏 无线' }
        $connArgs = @(if ($Tcpip -match ':\d+$') { "--tcpip=$Tcpip" } else { '-s'; ('"{0}"' -f $Tcpip) })
        if ($CompactMode) {
            $a = $connArgs + @(('--max-fps=' + $compactFps), '-b', '4M', '-m', '1024') + $codecArgs + $wifiBufArgs + $audioArgs + $screenArgs + @('--window-title="' + $wifiTitle + '"')
        } else {
            $wifiFps = if ($hasCustomFps) { $MaxFps } else { 30 }
            $a = $connArgs + @(('--max-fps=' + $wifiFps), '-b', '8M', '-m', '1280') + $codecArgs + $wifiBufArgs + $audioArgs + $screenArgs + @('--window-title="' + $wifiTitle + '"')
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
        if ($serial -and -not (Test-ValidSerial -Serial $serial)) { throw 'bad serial' }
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
            if (-not (Test-ValidSerial -Serial $serial)) { continue }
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

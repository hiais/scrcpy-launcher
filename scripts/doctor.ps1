# doctor.ps1 — scrcpy-launcher 环境体检（只读，不修改配置/缓存/会话）
param([switch]$NoProbe)

$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'src\lib\core.ps1')

$script:failCount = 0
$script:warnCount = 0

function Add-Check {
    param(
        [ValidateSet('OK', 'WARN', 'FAIL', 'INFO')][string]$Status,
        [string]$Name,
        [string]$Detail = ''
    )
    if ($Status -eq 'FAIL') { $script:failCount++ }
    elseif ($Status -eq 'WARN') { $script:warnCount++ }
    $line = '[{0,-4}] {1}' -f $Status, $Name
    if ($Detail) { $line += (': ' + $Detail) }
    Write-Output $line
}

Write-Output '=== scrcpy-launcher doctor ==='
Write-Output ("时间: " + (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))
Write-Output ("项目: " + $root)
Write-Output ''

$configFile = Join-Path $root 'config.json'
$cfg = Get-AppConfig -Path $configFile
$pathDirs = @()
if ($env:PATH) { $pathDirs = @($env:PATH -split ';') }
$resolvedTools = Resolve-ToolPaths -RootDir $root -ConfiguredScrcpy $cfg.Scrcpy -ConfiguredAdb $cfg.Adb -SearchDirs $pathDirs
$scrcpyPath = $resolvedTools.Scrcpy
$adbPath = $resolvedTools.Adb
$pinnedCount = @($cfg.Pinned).Count
if (-not (Test-Path -LiteralPath $configFile)) {
    Add-Check WARN '配置文件' ("未找到（首次启动会自动生成）: " + $configFile)
} elseif (-not $cfg.Loaded) {
    Add-Check FAIL '配置文件' ("解析失败: " + $cfg.Error)
} else {
    Add-Check OK '配置文件' ("tcpip={0} pinned={1} alwaysOnTop={2} compactMode={3} refreshHours={4}" -f $cfg.Tcpip, $pinnedCount, $cfg.AlwaysOnTop, $cfg.CompactMode, $cfg.RefreshHours)
}
if (-not $cfg.Tcpip) {
    Add-Check INFO 'tcpip 配置' '未配置固定无线地址（USB 投屏或无线自动发现不受影响）'
} elseif ($cfg.Tcpip -notmatch '^[^\s"]+:\d+$') {
    Add-Check WARN 'tcpip 格式' ("建议为 IP:端口，当前: " + $cfg.Tcpip)
}

# ---------- 依赖 ----------
$scrcpyOk = ($scrcpyPath -and (Test-Path -LiteralPath $scrcpyPath))
if ($scrcpyOk) { Add-Check OK 'scrcpy 路径' ("{0} ({1})" -f $scrcpyPath, $resolvedTools.ScrcpySource) } else { Add-Check FAIL 'scrcpy 路径' ("未找到: " + $scrcpyPath) }
if ($scrcpyOk -and -not $NoProbe) {
    try {
        $verOut = & $scrcpyPath --version 2>&1 | Select-Object -First 1
        $verText = ([string]$verOut).Trim()
        if ($verText) {
            Add-Check OK 'scrcpy 版本' $verText
            if ($verText -match 'scrcpy\s+(\d+(?:\.\d+)+)') {
                try {
                    $ver = [version]$Matches[1]
                    if ($ver -lt [version]'5.1') {
                        Add-Check WARN 'scrcpy 版本建议' ("当前 {0}，建议 >= 5.1（修复虚拟屏旋转冻结）" -f $ver)
                    }
                } catch {}
            }
        } else {
            Add-Check WARN 'scrcpy 版本' '--version 无输出'
        }
    } catch {
        Add-Check WARN 'scrcpy 版本' ("执行 --version 失败: " + $_.Exception.Message)
    }
}

$adbOk = ($adbPath -and (Test-Path -LiteralPath $adbPath))
if ($adbOk) { Add-Check OK 'adb 路径' ("{0} ({1})" -f $adbPath, $resolvedTools.AdbSource) } else { Add-Check FAIL 'adb 路径' ("未找到: " + $adbPath) }
if ($adbOk -and -not $NoProbe) {
    try {
        $adbVer = & $adbPath version 2>&1 | Select-Object -First 1
        Add-Check OK 'adb 版本' ([string]$adbVer).Trim()
    } catch {
        Add-Check WARN 'adb 版本' ("执行 version 失败: " + $_.Exception.Message)
    }
    try {
        $devOut = @(& $adbPath devices 2>&1)
        $online = @()
        $bad = @()
        foreach ($ln in $devOut) {
            $s = ([string]$ln).Trim()
            if (-not $s -or $s -match '^List of devices') { continue }
            if ($s -match '^(\S+)\s+device(\s|$)') {
                $online += $Matches[1]
            } elseif ($s -match '^(\S+)\s+(\S+)') {
                $bad += ($Matches[1] + '(' + $Matches[2] + ')')
            }
        }
        $usbOnline = @($online | Where-Object { $_ -notmatch ':\d+$' })
        if ($usbOnline.Count -gt 0) {
            Add-Check OK '设备在线(USB)' ($usbOnline -join ', ')
        } elseif ($online -contains $cfg.Tcpip) {
            Add-Check OK '设备在线(无线)' $cfg.Tcpip
        } else {
            Add-Check WARN '设备在线' '未发现配置的设备（USB/无线）；投屏前请确认连接'
        }
        if ($bad.Count -gt 0) { Add-Check INFO '其他 adb 设备' ($bad -join ', ') }
        if ($online.Count -gt 0) { Add-Check INFO '全部在线设备' ($online -join ', ') }
    } catch {
        Add-Check WARN 'adb devices' ("执行失败: " + $_.Exception.Message)
    }
}

if (-not $NoProbe -and $cfg.Tcpip -match '^([^\s":]+):(\d+)$') {
    $wifiHost = $Matches[1]
    $wifiPort = [int]$Matches[2]
    $portOpen = $false
    $tcp = $null
    try {
        $tcp = New-Object System.Net.Sockets.TcpClient
        $ar = $tcp.BeginConnect($wifiHost, $wifiPort, $null, $null)
        if ($ar.AsyncWaitHandle.WaitOne(600, $false)) {
            $tcp.EndConnect($ar)
            $portOpen = $true
        }
    } catch {
        $portOpen = $false
    } finally {
        if ($tcp) { try { $tcp.Close() } catch {} }
    }
    if ($portOpen) {
        Add-Check OK '无线端口' ("{0}:{1} 可连通" -f $wifiHost, $wifiPort)
    } else {
        Add-Check WARN '无线端口' ("{0}:{1} 不可达（请确认同 Wi-Fi 且已开启 tcpip {1}）" -f $wifiHost, $wifiPort)
    }
    $ping = $null
    try {
        $ping = New-Object System.Net.NetworkInformation.Ping
        $rtts = @()
        $lost = 0
        for ($i = 0; $i -lt 4; $i++) {
            $rep = $ping.Send($wifiHost, 500)
            if ($rep.Status -eq [System.Net.NetworkInformation.IPStatus]::Success) {
                $rtts += [int]$rep.RoundtripTime
            } else {
                $lost++
            }
        }
        if ($rtts.Count -eq 0) {
            Add-Check WARN '无线延迟' ("Ping {0} 全部超时（丢包 4/4）" -f $wifiHost)
        } else {
            $minRtt = ($rtts | Measure-Object -Minimum).Minimum
            $maxRtt = ($rtts | Measure-Object -Maximum).Maximum
            $avgRtt = [Math]::Round(($rtts | Measure-Object -Average).Average, 1)
            $jitter = $maxRtt - $minRtt
            $summary = "{0} min/avg/max={1}/{2}/{3}ms 抖动={4}ms 丢包={5}/4" -f $wifiHost, $minRtt, $avgRtt, $maxRtt, $jitter, $lost
            if ($lost -gt 0 -or $avgRtt -gt 40 -or $jitter -gt 30) {
                Add-Check WARN '无线延迟' ($summary + '（延迟或抖动偏高，无线投屏可能卡顿）')
            } else {
                Add-Check OK '无线延迟' $summary
            }
        }
    } catch {
        Add-Check WARN '无线延迟' ("Ping 失败: " + $_.Exception.Message)
    } finally {
        if ($ping) { try { $ping.Dispose() } catch {} }
    }
}

# ---------- 数据 / 缓存 / 会话 / 日志 ----------
$dataDir = Join-Path $root 'data'
if (Test-Path -LiteralPath $dataDir) { Add-Check OK 'data 目录' $dataDir } else { Add-Check WARN 'data 目录' '尚不存在（首次启动/刷新后自动创建）' }

$cacheFile = Join-Path $dataDir 'apps-cache.json'
if (-not (Test-Path -LiteralPath $cacheFile)) {
    Add-Check WARN '应用缓存' '无 apps-cache.json（首次启动会自动生成）'
} else {
    $cache = Read-AppCache -Path $cacheFile
    if (-not $cache) {
        Add-Check WARN '应用缓存' '文件存在但无法解析/为空（删除后点刷新重建）'
    } else {
        $fresh = Test-CacheFreshness -CacheStamp $cache.Stamp -AppCount $cache.Apps.Count -RefreshHours $cfg.RefreshHours
        $freshText = '已过期'
        if ($fresh) { $freshText = '新鲜' }
        $detail = "应用 {0} 个, 获取于 {1}, serial={2}, {3}" -f $cache.Apps.Count, $cache.FetchedAt, $cache.Serial, $freshText
        Add-Check OK '应用缓存' $detail
    }
}

$sessionFile = Join-Path $dataDir 'session.json'
$sessionState = Read-SessionFileEx -Path $sessionFile
if ($sessionState.Status -eq 'missing') {
    Add-Check INFO '投屏会话' '无 session.json（当前无记录）'
} elseif ($sessionState.Status -eq 'io') {
    Add-Check WARN '投屏会话' ("session.json 读取失败（未清理）: " + $sessionState.Error)
} elseif ($sessionState.Status -ne 'ok') {
    Add-Check WARN '投屏会话' 'session.json 存在但为空或无法解析（下次打开选择器会自动清理）'
} else {
    $total = 0
    $running = 0
    $stale = 0
    $invalid = 0
    $details = @()
    foreach ($rec in @($sessionState.Records)) {
        $total++
        $chk = Test-SessionRecord -Record $rec
        if (-not $chk.Valid) { $invalid++; continue }
        $proc = Get-Process -Id $chk.Data.ProcessId -ErrorAction SilentlyContinue
        $okProc = ($proc -and $proc.ProcessName -eq 'scrcpy')
        if ($okProc -and $chk.Data.StartTicks -gt 0) {
            try {
                $ticks = $proc.StartTime.ToUniversalTime().Ticks
                if ([Math]::Abs($ticks - $chk.Data.StartTicks) -gt 20000000) { $okProc = $false }
            } catch { $okProc = $false }
        }
        if ($okProc) {
            $running++
            $details += ("运行中: pid={0} kind={1} pkg={2} serial={3} audio={4}" -f $chk.Data.ProcessId, $chk.Data.Kind, $chk.Data.Package, $chk.Data.Serial, $chk.Data.Audio)
        } else {
            $stale++
            $details += ("已退出: pid={0}" -f $chk.Data.ProcessId)
        }
    }
    if ($invalid -gt 0 -or $stale -gt 0) {
        $msg = "会话数 {0}: 运行中 {1} / 已退出 {2} / 无效 {3}（下次打开选择器会自动清理）" -f $total, $running, $stale, $invalid
        if ($running -gt 0) { $msg += "；" + ($details -join ' | ') }
        Add-Check WARN '投屏会话' $msg
    } elseif ($running -gt 0) {
        Add-Check OK '投屏会话' ("{0} 个会话运行中；{1}" -f $running, ($details -join ' | '))
    } else {
        Add-Check INFO '投屏会话' '无运行中的会话'
    }
}

$logFile = Join-Path $dataDir 'logs\launcher.log'
if (Test-Path -LiteralPath $logFile) {
    $fi = Get-Item -LiteralPath $logFile
    $lastLine = Get-Content -LiteralPath $logFile -Tail 1 -Encoding UTF8 -ErrorAction SilentlyContinue
    Add-Check INFO '日志' ("{0} ({1} bytes) 最近: {2}" -f $logFile, $fi.Length, $lastLine)
} else {
    Add-Check INFO '日志' '尚无日志（启动一次后会写入 data\logs\launcher.log）'
}

# ---------- 快捷方式 ----------
$desktop = [Environment]::GetFolderPath('Desktop')
$lnkPath = Join-Path $desktop 'scrcpy-launcher.lnk'
if (Test-Path -LiteralPath $lnkPath) {
    try {
        $ws = New-Object -ComObject WScript.Shell
        $lnk = $ws.CreateShortcut($lnkPath)
        $expectVbs = Join-Path $root 'scripts\launch.vbs'
        $expectChooser = Join-Path $root 'src\app-chooser.ps1'
        $expectExe = Join-Path $root 'scrcpy-launcher.exe'
        $targetPath = [string]$lnk.TargetPath
        $argStr = [string]$lnk.Arguments
        $isPortableExe = ($targetPath -eq $expectExe) -and (Test-Path -LiteralPath $targetPath)
        $isShim = ($targetPath -like '*\scrcpy-launcher\bin\launcher-shim-*.exe') -and (Test-Path -LiteralPath $targetPath) -and ($argStr -like ('*' + $expectChooser + '*'))
        $isVbs = ($argStr -like ('*' + $expectVbs + '*'))
        if ($isPortableExe -or $isShim -or $isVbs) {
            Add-Check OK '桌面快捷方式' ("scrcpy-launcher.lnk -> " + $targetPath)
        } else {
            Add-Check WARN '桌面快捷方式' ("目标或参数指向异常: " + $targetPath + " " + $argStr + "（可重跑 install-shortcuts.ps1）")
        }
    } catch {
        Add-Check WARN '桌面快捷方式' ("无法读取: " + $_.Exception.Message)
    }
} else {
    Add-Check WARN '桌面快捷方式' ("未找到 " + $lnkPath + "（可运行 scripts\install-shortcuts.ps1 重建）")
}

# ---------- 脚本编码（PS 5.1 中文依赖 UTF-8 BOM） ----------
$psFiles = @()
foreach ($dir in @('src', 'scripts', 'tests')) {
    $full = Join-Path $root $dir
    if (Test-Path -LiteralPath $full) {
        $psFiles += @(Get-ChildItem -LiteralPath $full -Recurse -Filter '*.ps1' -File -ErrorAction SilentlyContinue)
    }
}
$noBom = @()
foreach ($f in $psFiles) {
    $bytes = [System.IO.File]::ReadAllBytes($f.FullName)
    $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
    if (-not $hasBom) { $noBom += $f.Name }
}
if ($noBom.Count -eq 0) {
    Add-Check OK '脚本编码' '全部为 UTF-8 with BOM'
} else {
    Add-Check WARN '脚本编码' ('缺 BOM（PS5.1 中文可能乱码）: ' + ($noBom -join ', '))
}

Write-Output ''
Write-Output ("=== 结果: FAIL={0} WARN={1} ===" -f $script:failCount, $script:warnCount)
if ($script:failCount -gt 0) { exit 1 }
exit 0

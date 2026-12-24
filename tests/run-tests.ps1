# run-tests.ps1 — 零依赖单元测试（不联网、不连手机、不启动 GUI）
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'src\lib\core.ps1')
$fixtures = Join-Path $PSScriptRoot 'fixtures'

$script:passCount = 0
$script:failCount = 0
$script:failedNames = @()

function Test-Case {
    param([string]$Name, [scriptblock]$Body)
    try {
        & $Body
        $script:passCount++
        Write-Output ("  PASS " + $Name)
    } catch {
        $script:failCount++
        $script:failedNames += $Name
        Write-Output ("  FAIL " + $Name + " :: " + $_.Exception.Message)
    }
}

function Assert-True {
    param($Condition, [string]$Label = '条件')
    if (-not $Condition) { throw ($Label + ' 为假') }
}

function Assert-Equal {
    param($Expected, $Actual, [string]$Label = '值')
    if ([string]$Expected -ne [string]$Actual) {
        throw ("{0} 期望 [{1}] 实际 [{2}]" -f $Label, [string]$Expected, [string]$Actual)
    }
}

function Assert-Throws {
    param([scriptblock]$Body, [string]$Label = '预期抛出异常')
    $threw = $false
    try { & $Body } catch { $threw = $true }
    if (-not $threw) { throw ($Label + '（未抛出）') }
}

$tmpRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('scrcpy-launcher-tests-' + $PID)
if (Test-Path -LiteralPath $tmpRoot) { Remove-Item -LiteralPath $tmpRoot -Recurse -Force }
New-Item -ItemType Directory -Path $tmpRoot -Force | Out-Null

try {
    Write-Output '--- config ---'

    Test-Case '默认配置（空对象）' {
        $c = ConvertTo-AppConfig -Object ('{}' | ConvertFrom-Json)
        Assert-True $c.Loaded 'Loaded'
        Assert-Equal '' $c.Scrcpy 'Scrcpy 默认空'
        Assert-Equal '' $c.Adb 'Adb 默认空'
        Assert-Equal '' $c.Tcpip 'Tcpip 默认空'
        Assert-Equal 0 @($c.Pinned).Count 'Pinned'
        Assert-True $c.AlwaysOnTop 'AlwaysOnTop'
        Assert-True (-not $c.CompactMode) 'CompactMode'
        Assert-Equal 24 $c.RefreshHours 'RefreshHours'
        Assert-Equal '' $c.VideoCodec 'VideoCodec 默认空'
        Assert-Equal 40 $c.WifiVideoBuffer 'WifiVideoBuffer 默认 40'
    }

    Test-Case '自定义配置解析 + 过滤空 pinned' {
        $raw = '{"scrcpy":"C:\\x\\scrcpy.exe","adb":"D:\\adb.exe","tcpip":"10.0.0.5:5555","pinned":["a.b","","c.d"],"alwaysOnTop":false,"compactMode":true,"refreshHours":12.5,"videoCodec":"H265","wifiVideoBuffer":60}'
        $c = ConvertTo-AppConfig -Object ($raw | ConvertFrom-Json)
        Assert-True $c.Loaded 'Loaded'
        Assert-Equal 'C:\x\scrcpy.exe' $c.Scrcpy 'Scrcpy'
        Assert-Equal 'D:\adb.exe' $c.Adb 'Adb'
        Assert-Equal '10.0.0.5:5555' $c.Tcpip 'Tcpip'
        Assert-Equal 'a.b,c.d' (@($c.Pinned) -join ',') 'Pinned'
        Assert-True (-not $c.AlwaysOnTop) 'AlwaysOnTop'
        Assert-True $c.CompactMode 'CompactMode'
        Assert-Equal 12.5 $c.RefreshHours 'RefreshHours'
        Assert-Equal 'h265' $c.VideoCodec 'VideoCodec 小写化'
        Assert-Equal 60 $c.WifiVideoBuffer 'WifiVideoBuffer'
    }

    Test-Case 'videoCodec 与 wifiVideoBuffer 非法值回退默认' {
        $cBad = ConvertTo-AppConfig -Object ('{"videoCodec":"vp9","wifiVideoBuffer":-1}' | ConvertFrom-Json)
        Assert-Equal '' $cBad.VideoCodec '非法编码器回退空'
        Assert-Equal 40 $cBad.WifiVideoBuffer '负数缓冲回退 40'
        $cBig = ConvertTo-AppConfig -Object ('{"wifiVideoBuffer":999}' | ConvertFrom-Json)
        Assert-Equal 40 $cBig.WifiVideoBuffer '超上限回退 40'
        $cZero = ConvertTo-AppConfig -Object ('{"wifiVideoBuffer":0}' | ConvertFrom-Json)
        Assert-Equal 0 $cZero.WifiVideoBuffer '0 表示关闭缓冲'
    }

    Test-Case 'refreshHours 非法值回退 24' {
        $c0 = ConvertTo-AppConfig -Object ('{"refreshHours":0}' | ConvertFrom-Json)
        Assert-Equal 24 $c0.RefreshHours '0 -> 24'
        $cNeg = ConvertTo-AppConfig -Object ('{"refreshHours":-5}' | ConvertFrom-Json)
        Assert-Equal 24 $cNeg.RefreshHours '-5 -> 24'
    }

    Test-Case 'ConvertTo-AppConfig 校验 tcpip 格式与端口范围' {
        Assert-Equal '192.168.1.100:5555' (ConvertTo-AppConfig -Object ('{"tcpip":"192.168.1.100:5555"}' | ConvertFrom-Json)).Tcpip '合法 tcpip 保留'
        Assert-Equal '' (ConvertTo-AppConfig -Object ('{"tcpip":""}' | ConvertFrom-Json)).Tcpip '空 tcpip 保留为空'
        Assert-Equal '' (ConvertTo-AppConfig -Object ('{"tcpip":"192.168.1.100:5555 --flag"}' | ConvertFrom-Json)).Tcpip '含空格/参数回退为空'
        Assert-Equal '' (ConvertTo-AppConfig -Object ('{"tcpip":"-bad:5555"}' | ConvertFrom-Json)).Tcpip '前导横线回退为空'
        Assert-Equal '' (ConvertTo-AppConfig -Object ('{"tcpip":"192.168.1.100:0"}' | ConvertFrom-Json)).Tcpip '端口 0 回退为空'
        Assert-Equal '' (ConvertTo-AppConfig -Object ('{"tcpip":"192.168.1.100:70000"}' | ConvertFrom-Json)).Tcpip '超范围端口回退为空'
    }

    Test-Case 'Get-AppConfig 文件不存在' {
        $c = Get-AppConfig -Path (Join-Path $tmpRoot 'nope.json')
        Assert-True (-not $c.Loaded) 'Loaded'
        Assert-True ($c.Error -ne '') 'Error 非空'
        Assert-Equal '' $c.Tcpip '默认 Tcpip 为空'
    }

    Test-Case 'Resolve-ToolPaths 优先级与相对路径展开' {
        $fakeRoot = Join-Path $tmpRoot 'portable-app'
        $bundledDir = Join-Path $fakeRoot 'bin\scrcpy'
        $pathDir = Join-Path $tmpRoot 'fake-path'
        $customDir = Join-Path $tmpRoot 'custom-bin'
        New-Item -ItemType Directory -Path $bundledDir, $pathDir, $customDir -Force | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $bundledDir 'scrcpy.exe'), 'b')
        [System.IO.File]::WriteAllText((Join-Path $bundledDir 'adb.exe'), 'b')
        [System.IO.File]::WriteAllText((Join-Path $pathDir 'scrcpy.exe'), 'p')
        [System.IO.File]::WriteAllText((Join-Path $pathDir 'adb.exe'), 'p')
        [System.IO.File]::WriteAllText((Join-Path $customDir 'scrcpy.exe'), 'c')
        [System.IO.File]::WriteAllText((Join-Path $customDir 'adb.exe'), 'c')

        $rBundled = Resolve-ToolPaths -RootDir $fakeRoot -SearchDirs @($pathDir)
        Assert-Equal (Join-Path $bundledDir 'scrcpy.exe') $rBundled.Scrcpy '内置 scrcpy 优先于 PATH'
        Assert-Equal 'bundled' $rBundled.ScrcpySource '来源 bundled'
        Assert-Equal (Join-Path $bundledDir 'adb.exe') $rBundled.Adb '内置 adb'

        $rRel = Resolve-ToolPaths -RootDir $fakeRoot -ConfiguredScrcpy 'bin\scrcpy\scrcpy.exe' -ConfiguredAdb 'bin\scrcpy\adb.exe'
        Assert-Equal (Join-Path $bundledDir 'scrcpy.exe') $rRel.Scrcpy '相对路径展开'
        Assert-Equal 'config' $rRel.ScrcpySource '来源 config'

        $rSibling = Resolve-ToolPaths -RootDir $fakeRoot -ConfiguredScrcpy (Join-Path $customDir 'scrcpy.exe') -SearchDirs @($pathDir)
        Assert-Equal (Join-Path $customDir 'adb.exe') $rSibling.Adb '同目录 adb 优先'
        Assert-Equal 'sibling' $rSibling.AdbSource '来源 sibling'

        $emptyRoot = Join-Path $tmpRoot 'empty-root'
        New-Item -ItemType Directory -Path $emptyRoot -Force | Out-Null
        $rPath = Resolve-ToolPaths -RootDir $emptyRoot -SearchDirs @($pathDir)
        Assert-Equal (Join-Path $pathDir 'scrcpy.exe') $rPath.Scrcpy '回退到 PATH'
        Assert-Equal 'path' $rPath.ScrcpySource '来源 path'
    }

    Test-Case 'Initialize-AppConfigIfMissing 首次自动生成配置' {
        $fakeRoot = Join-Path $tmpRoot 'auto-init'
        $bundledDir = Join-Path $fakeRoot 'bin\scrcpy'
        New-Item -ItemType Directory -Path $bundledDir -Force | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $bundledDir 'scrcpy.exe'), 'b')
        [System.IO.File]::WriteAllText((Join-Path $bundledDir 'adb.exe'), 'b')
        $cfgFile = Join-Path $fakeRoot 'config.json'
        $created = Initialize-AppConfigIfMissing -ConfigFile $cfgFile -RootDir $fakeRoot
        Assert-True $created '首次应创建'
        Assert-True (Test-Path -LiteralPath $cfgFile) '文件存在'
        $loaded = Get-AppConfig -Path $cfgFile
        Assert-True $loaded.Loaded '自动生成配置可解析'
        Assert-Equal 'bin\scrcpy\scrcpy.exe' $loaded.Scrcpy '内置 scrcpy 写相对路径'
        Assert-Equal 'bin\scrcpy\adb.exe' $loaded.Adb '内置 adb 写相对路径'
        Assert-Equal '' $loaded.Tcpip '默认 tcpip 为空'
        Assert-True (-not (Initialize-AppConfigIfMissing -ConfigFile $cfgFile -RootDir $fakeRoot)) '已存在时不覆盖'
    }

    Test-Case 'Get-AppConfig 正常与损坏文件' {
        $p = Join-Path $tmpRoot 'cfg-ok.json'
        [System.IO.File]::WriteAllText($p, '{"tcpip":"1.2.3.4:5555","refreshHours":6}', (New-Object System.Text.UTF8Encoding($false)))
        $c = Get-AppConfig -Path $p
        Assert-True $c.Loaded 'Loaded'
        Assert-Equal '1.2.3.4:5555' $c.Tcpip 'Tcpip'
        $bad = Join-Path $tmpRoot 'cfg-bad.json'
        [System.IO.File]::WriteAllText($bad, '{bad json', (New-Object System.Text.UTF8Encoding($false)))
        $c2 = Get-AppConfig -Path $bad
        Assert-True (-not $c2.Loaded) '坏文件 Loaded=false'
    }

    Test-Case 'Set-WindowOptionsInConfig 保留其他字段' {
        $p = Join-Path $tmpRoot 'cfg-win.json'
        [System.IO.File]::WriteAllText($p, '{"scrcpy":"C:\\s.exe","tcpip":"1.2.3.4:5555","pinned":["a.b"],"alwaysOnTop":true,"compactMode":false}', (New-Object System.Text.UTF8Encoding($false)))
        Set-WindowOptionsInConfig -ConfigFile $p -AlwaysOnTop $false -CompactMode $true
        $c = Get-AppConfig -Path $p
        Assert-True $c.Loaded 'Loaded'
        Assert-True (-not $c.AlwaysOnTop) 'alwaysOnTop 已改 false'
        Assert-True $c.CompactMode 'compactMode 已改 true'
        Assert-Equal 'C:\s.exe' $c.Scrcpy '其他字段保留'
        Assert-Equal 'a.b' (@($c.Pinned) -join ',') 'pinned 保留'
    }

    Test-Case 'Set-PackagePinned 增删与去重' {
        $p0 = @('a.b', 'c.d')
        Assert-Equal 'a.b,c.d,e.f' (@(Set-PackagePinned -Pinned $p0 -Package 'e.f' -Pin $true) -join ',') '新增置顶追加到末尾'
        Assert-Equal 'a.b,c.d' (@(Set-PackagePinned -Pinned $p0 -Package 'a.b' -Pin $true) -join ',') '重复置顶保持原序'
        Assert-Equal 'c.d' (@(Set-PackagePinned -Pinned $p0 -Package 'a.b' -Pin $false) -join ',') '取消置顶'
        Assert-Equal 'a.b,c.d' (@(Set-PackagePinned -Pinned $p0 -Package 'x.y' -Pin $false) -join ',') '取消未置顶项不变'
        Assert-Equal 'a.b,c.d' (@(Set-PackagePinned -Pinned @('a.b', 'a.b', '', 'c.d') -Package 'z.z' -Pin $false) -join ',') '过滤空值与重复'
    }

    Test-Case 'Set-PinnedInConfig 保留其他字段' {
        $p = Join-Path $tmpRoot 'cfg-pin.json'
        [System.IO.File]::WriteAllText($p, '{"scrcpy":"C:\\s.exe","tcpip":"1.2.3.4:5555","pinned":["a.b"],"alwaysOnTop":true,"compactMode":true}', (New-Object System.Text.UTF8Encoding($false)))
        Set-PinnedInConfig -ConfigFile $p -Pinned @('a.b', 'c.d')
        $c = Get-AppConfig -Path $p
        Assert-True $c.Loaded 'Loaded'
        Assert-Equal 'a.b,c.d' (@($c.Pinned) -join ',') 'pinned 已更新'
        Assert-Equal 'C:\s.exe' $c.Scrcpy '其他字段保留'
        Assert-True $c.AlwaysOnTop 'alwaysOnTop 保留'
        Assert-True $c.CompactMode 'compactMode 保留'
    }

    Test-Case 'Set-TcpipInConfig 保留其他字段并校验格式' {
        $p = Join-Path $tmpRoot 'cfg-tcpip.json'
        [System.IO.File]::WriteAllText($p, '{"scrcpy":"C:\\s.exe","tcpip":"1.2.3.4:5555","pinned":["a.b"],"alwaysOnTop":true}', (New-Object System.Text.UTF8Encoding($false)))
        Set-TcpipInConfig -ConfigFile $p -Tcpip '192.168.1.88:5555'
        $c = Get-AppConfig -Path $p
        Assert-True $c.Loaded 'Loaded'
        Assert-Equal '192.168.1.88:5555' $c.Tcpip 'tcpip 已更新'
        Assert-Equal 'C:\s.exe' $c.Scrcpy '其他字段保留'
        Assert-Equal 'a.b' (@($c.Pinned) -join ',') 'pinned 保留'
        Assert-Throws { Set-TcpipInConfig -ConfigFile $p -Tcpip 'bad ip' } '非法 tcpip 抛错'
        Assert-Throws { Set-TcpipInConfig -ConfigFile $p -Tcpip '192.168.1.100' } '缺少端口抛错'
    }

    Write-Output '--- 参数构造 ---'

    Test-Case 'Build-WindowArgs 三种状态' {
        Assert-Equal 0 @(Build-WindowArgs -AlwaysOnTop $false -CompactMode $false).Count '全关'
        Assert-Equal '--always-on-top' (@(Build-WindowArgs -AlwaysOnTop $true -CompactMode $false) -join ' ') '仅置顶'
        $compact = @(Build-WindowArgs -AlwaysOnTop $false -CompactMode $true) -join ' '
        Assert-Equal '--always-on-top --window-width=360 --window-height=640' $compact '精简优先'
    }

    Test-Case 'Build-SingleAppArgs 默认/置顶/精简' {
        $base = @(Build-SingleAppArgs -Serial 'ABC123' -Package 'com.phoenix.read' -Title '红果免费短剧') -join ' '
        Assert-Equal '-s "ABC123" --new-display --no-vd-system-decorations --max-fps=60 -b 4M -m 1024 --audio-buffer=100 --start-app=+com.phoenix.read --window-title="红果免费短剧"' $base '默认'
        $top = @(Build-SingleAppArgs -Serial 'ABC123' -Package 'com.phoenix.read' -Title '红果免费短剧' -AlwaysOnTop $true) -join ' '
        Assert-True ($top -like '*--audio-buffer=100 --always-on-top --start-app=+com.phoenix.read*') '置顶插入位置'
        $compact = @(Build-SingleAppArgs -Serial '192.168.1.100:5555' -Package 'com.ss.android.ugc.aweme' -Title '抖音' -CompactMode $true) -join ' '
        Assert-True ($compact -like '*--video-buffer=40 --audio-buffer=100 --always-on-top --window-width=360 --window-height=640 --start-app=+com.ss.android.ugc.aweme*') '无线精简含视频缓冲'
        Assert-True ($base -notlike '*--video-buffer*') 'USB 单应用不含视频缓冲'
        $h265 = @(Build-SingleAppArgs -Serial '192.168.1.100:5555' -Package 'com.a.b' -Title 'A' -VideoCodec 'h265' -WifiVideoBuffer 0) -join ' '
        Assert-True ($h265 -like '*--video-codec=h265*') '可选编码器 h265'
        Assert-True ($h265 -notlike '*--video-buffer*') 'WifiVideoBuffer=0 不传视频缓冲'
        Assert-True ($h265 -like '*--audio-buffer=100*') 'WifiVideoBuffer=0 音频缓冲保持 100'
        $wifiHighBuf = @(Build-SingleAppArgs -Serial '192.168.1.100:5555' -Package 'com.a.b' -Title 'A' -WifiVideoBuffer 180) -join ' '
        Assert-True ($wifiHighBuf -like '*--video-buffer=180 --audio-buffer=180*') '无线高缓冲对齐音频缓冲 180'
        $wifiCapBuf = @(Build-SingleAppArgs -Serial '192.168.1.100:5555' -Package 'com.a.b' -Title 'A' -WifiVideoBuffer 300) -join ' '
        Assert-True ($wifiCapBuf -like '*--video-buffer=300 --audio-buffer=200*') '无线音频缓冲上限 200'
        $usbHighBuf = @(Build-SingleAppArgs -Serial 'ABC123' -Package 'com.a.b' -Title 'A' -WifiVideoBuffer 180) -join ' '
        Assert-True ($usbHighBuf -like '*--audio-buffer=100*') 'USB 音频缓冲不受 WifiVideoBuffer 影响'
        $noAudio = @(Build-SingleAppArgs -Serial 'ABC123' -Package 'com.phoenix.read' -Title '红果免费短剧' -NoAudio) -join ' '
        Assert-Equal '-s "ABC123" --new-display --no-vd-system-decorations --max-fps=60 -b 4M -m 1024 --no-audio --start-app=+com.phoenix.read --window-title="红果免费短剧"' $noAudio 'NoAudio'
        Assert-True ($noAudio -notlike '*--audio-buffer*') 'NoAudio 不含 audio-buffer'
    }

    Test-Case 'Build-SingleAppArgs 非法包名/序列号抛错' {
        Assert-Throws { Build-SingleAppArgs -Serial 'ABC' -Package 'bad pkg' -Title 'x' } '包名含空格'
        Assert-Throws { Build-SingleAppArgs -Serial 'A B' -Package 'com.a.b' -Title 'x' } '序列号含空格'
        Assert-Throws { Build-SingleAppArgs -Serial 'ABC' -Package 'com.a.b;rm' -Title 'x' } '包名非法字符'
        Assert-Throws { Build-SingleAppArgs -Serial 'DEV\' -Package 'com.a.b' -Title 'x' } '序列号尾随反斜杠'
        Assert-Throws { Build-SingleAppArgs -Serial 'DEV\1' -Package 'com.a.b' -Title 'x' } '序列号含反斜杠'
        Assert-Throws { Build-SingleAppArgs -Serial 'DEV"1' -Package 'com.a.b' -Title 'x' } '序列号含引号'
        Assert-Throws { Build-SingleAppArgs -Serial '-flag' -Package 'com.a.b' -Title 'x' } '序列号前导横线'
        Assert-Throws { Build-FullScreenArgs -Mode 'usb' -Serial 'DEV\' } '整屏 USB 序列号含反斜杠'
        Assert-True (Test-ValidSerial -Serial 'adb-PHONE-123._adb-tls-connect._tcp') 'openscreen 序列号合法'
    }

    Test-Case 'Build-SingleAppArgs 标题清洗与空标题回退' {
        $args1 = @(Build-SingleAppArgs -Serial 'ABC' -Package 'com.a.b' -Title ("A`"B`nC")) -join ' '
        Assert-True ($args1 -like '*--window-title="ABC"') '去引号换行'
        $args2 = @(Build-SingleAppArgs -Serial 'ABC' -Package 'com.a.b' -Title '') -join ' '
        Assert-True ($args2 -like '*--window-title="com.a.b"') '空标题回退包名'
        Assert-Equal 'a\b' (Get-CleanTitle -Title 'a\b\\') '保留内部反斜杠并去除尾随反斜杠'
        $args3 = @(Build-SingleAppArgs -Serial 'ABC' -Package 'com.a.b' -Title '\\') -join ' '
        Assert-True ($args3 -like '*--window-title="com.a.b"') '纯尾随反斜杠标题回退包名'
    }

    Test-Case 'Build-FullScreenArgs USB 普通/置顶/精简' {
        $usb = @(Build-FullScreenArgs -Mode 'usb' -Serial 'ABC123') -join ' '
        Assert-Equal '-s "ABC123" --max-fps=60 --audio-buffer=100 --window-title="手机投屏 USB"' $usb 'USB 普通'
        $usbTop = @(Build-FullScreenArgs -Mode 'usb' -Serial 'ABC123' -AlwaysOnTop $true) -join ' '
        Assert-Equal '-s "ABC123" --max-fps=60 --audio-buffer=100 --window-title="手机投屏 USB" --always-on-top' $usbTop 'USB 置顶'
        $usbCompact = @(Build-FullScreenArgs -Mode 'usb' -Serial 'ABC123' -CompactMode $true) -join ' '
        Assert-Equal '-s "ABC123" --max-fps=30 -b 4M -m 1024 --audio-buffer=100 --window-title="手机投屏 USB" --always-on-top --window-width=360 --window-height=640' $usbCompact 'USB 精简'
        $usbNoAudio = @(Build-FullScreenArgs -Mode 'usb' -Serial 'ABC123' -NoAudio) -join ' '
        Assert-Equal '-s "ABC123" --max-fps=60 --no-audio --window-title="手机投屏 USB"' $usbNoAudio 'USB NoAudio'
        Assert-True ($usbNoAudio -notlike '*--audio-buffer*') 'USB NoAudio 不含 audio-buffer'
    }

    Test-Case 'Build-FullScreenArgs Wi-Fi 普通/精简' {
        $wifi = @(Build-FullScreenArgs -Mode 'wifi' -Tcpip '192.168.1.100:5555') -join ' '
        Assert-Equal '--tcpip=192.168.1.100:5555 --max-fps=30 -b 8M -m 1280 --video-buffer=40 --audio-buffer=100 --window-title="手机投屏 无线"' $wifi 'Wi-Fi 普通'
        $wifiCompact = @(Build-FullScreenArgs -Mode 'wifi' -Tcpip '192.168.1.100:5555' -CompactMode $true) -join ' '
        Assert-Equal '--tcpip=192.168.1.100:5555 --max-fps=30 -b 4M -m 1024 --video-buffer=40 --audio-buffer=100 --window-title="手机投屏 无线" --always-on-top --window-width=360 --window-height=640' $wifiCompact 'Wi-Fi 精简'
        $wifiNoAudio = @(Build-FullScreenArgs -Mode 'wifi' -Tcpip '192.168.1.100:5555' -NoAudio) -join ' '
        Assert-Equal '--tcpip=192.168.1.100:5555 --max-fps=30 -b 8M -m 1280 --video-buffer=40 --no-audio --window-title="手机投屏 无线"' $wifiNoAudio 'Wi-Fi NoAudio'
        $wifiH265 = @(Build-FullScreenArgs -Mode 'wifi' -Tcpip '192.168.1.100:5555' -VideoCodec 'h265' -WifiVideoBuffer 50) -join ' '
        Assert-Equal '--tcpip=192.168.1.100:5555 --max-fps=30 -b 8M -m 1280 --video-codec=h265 --video-buffer=50 --audio-buffer=100 --window-title="手机投屏 无线"' $wifiH265 'Wi-Fi h265 + 50ms 缓冲'
        $wifiHighBuf = @(Build-FullScreenArgs -Mode 'wifi' -Tcpip '192.168.1.100:5555' -VideoCodec 'h265' -WifiVideoBuffer 180) -join ' '
        Assert-Equal '--tcpip=192.168.1.100:5555 --max-fps=30 -b 8M -m 1280 --video-codec=h265 --video-buffer=180 --audio-buffer=180 --window-title="手机投屏 无线"' $wifiHighBuf 'Wi-Fi 180ms 缓冲对齐音频'
        $wifiMdns = @(Build-FullScreenArgs -Mode 'wifi' -Tcpip 'adb-PHONE-123._adb-tls-connect._tcp' -WifiVideoBuffer 180) -join ' '
        Assert-True ($wifiMdns -like '-s "adb-PHONE-123._adb-tls-connect._tcp" *--video-buffer=180 --audio-buffer=180*') 'openscreen 无线序列号使用 -s 并对齐缓冲'
        Assert-Throws { Build-FullScreenArgs -Mode 'wifi' -Tcpip 'bad ip' } '非法 tcpip'
    }

    Test-Case 'Test-IsWirelessSerial 与 Parse-WlanIpFromAddrOutput' {
        Assert-True (Test-IsWirelessSerial -Serial '192.168.1.100:5555') 'IP:端口 识别为无线'
        Assert-True (Test-IsWirelessSerial -Serial 'adb-PHONE-123._adb-tls-connect._tcp') 'openscreen TLS 序列号识别为无线'
        Assert-True (Test-IsWirelessSerial -Serial 'adb-PHONE-123._adb._tcp.') 'openscreen TCP 序列号识别为无线'
        Assert-True (-not (Test-IsWirelessSerial -Serial 'ABC12345')) 'USB 序列号非无线'
        Assert-True (-not (Test-IsWirelessSerial -Serial '')) '空串非无线'
        $mdnsApp = @(Build-SingleAppArgs -Serial 'adb-PHONE-123._adb-tls-connect._tcp' -Package 'com.a.b' -Title 'A' -WifiVideoBuffer 180) -join ' '
        Assert-True ($mdnsApp -like '*--video-buffer=180 --audio-buffer=180*') 'openscreen 单应用启用无线视频/音频缓冲'

        $wlanSample = @(
            '35: wlan0: <BROADCAST,MULTICAST,UP,LOWER_UP> mtu 1500 qdisc mq state UP',
            '    inet 127.0.0.1/8 scope host lo',
            '    inet 192.168.1.100/24 brd 192.168.1.255 scope global wlan0',
            '       valid_lft 86000sec preferred_lft 86000sec'
        ) -join "`n"
        Assert-Equal '192.168.1.100' (Parse-WlanIpFromAddrOutput -Output $wlanSample) '提取 wlan0 IPv4 并跳过 127.0.0.1'
        Assert-True ($null -eq (Parse-WlanIpFromAddrOutput -Output 'Device "wlan0" does not exist.')) '无 IP 返回 null'
    }

    Write-Output '--- 应用列表/缓存 ---'

    Test-Case 'Parse-ListAppsOutput 解析 fixture' {
        $txt = [System.IO.File]::ReadAllText((Join-Path $fixtures 'list-apps.txt'), [System.Text.Encoding]::UTF8)
        $apps = Parse-ListAppsOutput -Output $txt
        Assert-Equal 4 $apps.Count '应用数'
        Assert-Equal '红果免费短剧' $apps['com.phoenix.read'] '红果'
        Assert-Equal '抖音' $apps['com.ss.android.ugc.aweme'] '抖音'
        Assert-Equal 'Settings' $apps['com.android.settings'] 'Settings'
        Assert-Equal 'Camera' $apps['com.oplus.camera'] 'Camera'
    }

    Test-Case 'Get-UsageCounts 只统计已知应用且忽略 PAUSED' {
        $txt = [System.IO.File]::ReadAllText((Join-Path $fixtures 'usagestats.txt'), [System.Text.Encoding]::UTF8)
        $known = @('com.phoenix.read', 'com.ss.android.ugc.aweme', 'com.android.settings', 'com.oplus.camera')
        $counts = Get-UsageCounts -UsageStatsText $txt -KnownPackages $known
        Assert-Equal 2 $counts['com.ss.android.ugc.aweme'] '抖音 2 次'
        Assert-Equal 1 $counts['com.phoenix.read'] '红果 1 次'
        Assert-Equal 1 $counts['com.android.settings'] 'Settings 1 次'
        Assert-True (-not $counts.ContainsKey('com.oplus.camera')) '无记录不计'
        Assert-True (-not $counts.ContainsKey('com.unknown.app')) '未知包名排除'
    }

    Test-Case 'ConvertTo-AppList 使用次数降序' {
        $apps = Parse-ListAppsOutput -Output " - 甲   com.a`n - 乙   com.b`n - 丙   com.c"
        $counts = @{ 'com.a' = 1; 'com.b' = 5; 'com.c' = 0 }
        $list = @(ConvertTo-AppList -AppsMap $apps -Counts $counts)
        Assert-Equal 3 $list.Count '数量'
        Assert-Equal 'com.b' $list[0].Package '首位为次数最多'
        Assert-Equal 'com.c' $list[2].Package '末位为 0 次'
        Assert-Equal 5 $list[0].Count 'Count 值'
    }

    Test-Case 'Sort-AppList 置顶顺序优先' {
        $apps = @(
            [pscustomobject]@{ Package = 'com.a'; Label = 'A'; Count = 5 },
            [pscustomobject]@{ Package = 'com.b'; Label = 'B'; Count = 1 },
            [pscustomobject]@{ Package = 'com.c'; Label = 'C'; Count = 9 },
            [pscustomobject]@{ Package = 'com.d'; Label = 'D'; Count = 5 }
        )
        $sorted = @(Sort-AppList -Apps $apps -Pinned @('com.b', 'com.zzz', 'com.a'))
        Assert-Equal 'B,A,C,D' (($sorted | ForEach-Object { $_.Label }) -join ',') '置顶+次数'
        $sorted2 = @(Sort-AppList -Apps $apps -Pinned @())
        Assert-Equal 'C,A,D,B' (($sorted2 | ForEach-Object { $_.Label }) -join ',') '无置顶按次数+名称'
    }

    Test-Case 'Filter-AppList 按名称/包名过滤' {
        $apps = @(
            [pscustomobject]@{ Package = 'com.alpha'; Label = 'A'; Count = 0 },
            [pscustomobject]@{ Package = 'com.beta'; Label = 'B'; Count = 0 },
            [pscustomobject]@{ Package = 'com.phoenix.read'; Label = '红果免费短剧'; Count = 0 }
        )
        Assert-Equal 1 @(Filter-AppList -Apps $apps -Keyword 'phoenix').Count '包名匹配'
        Assert-Equal 1 @(Filter-AppList -Apps $apps -Keyword '红果').Count '名称匹配'
        Assert-Equal 3 @(Filter-AppList -Apps $apps -Keyword 'COM.').Count '大小写不敏感'
        Assert-Equal 0 @(Filter-AppList -Apps $apps -Keyword 'zzz').Count '无匹配'
        Assert-Equal 3 @(Filter-AppList -Apps $apps -Keyword '  ').Count '空词返回全部'
    }

    Test-Case 'Write-AppCache/Read-AppCache 往返与空列表' {
        $p = Join-Path $tmpRoot 'sub\apps-cache.json'
        $apps = @(
            [pscustomobject]@{ Package = 'com.a'; Label = '甲'; Count = 2 },
            [pscustomobject]@{ Package = 'com.b'; Label = '乙'; Count = 0 }
        )
        Write-AppCache -Path $p -Serial 'SER1' -Apps $apps
        $c = Read-AppCache -Path $p
        Assert-True ($null -ne $c) '读取成功'
        Assert-Equal 'SER1' $c.Serial 'Serial'
        Assert-Equal 2 $c.Apps.Count '应用数'
        Assert-True ($c.FetchedAt -match '^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}$') 'FetchedAt 格式'
        Assert-True ($c.Stamp -gt [datetime]::MinValue) 'Stamp'
        $pEmpty = Join-Path $tmpRoot 'empty-cache.json'
        Write-AppCache -Path $pEmpty -Serial 'S' -Apps @()
        Assert-True (-not (Test-Path -LiteralPath $pEmpty)) '空列表不落盘'
    }

    Test-Case 'Read-AppCache 缺失/损坏返回 null' {
        Assert-True ($null -eq (Read-AppCache -Path (Join-Path $tmpRoot 'none.json'))) '缺失'
        $bad = Join-Path $tmpRoot 'bad-cache.json'
        [System.IO.File]::WriteAllText($bad, '{oops', (New-Object System.Text.UTF8Encoding($false)))
        Assert-True ($null -eq (Read-AppCache -Path $bad)) '损坏'
    }

    Test-Case 'Format-CacheTimeText 与 Test-CacheFreshness' {
        Assert-Equal '08:05' (Format-CacheTimeText -FetchedAt '2026-12-19 08:05:00') '时间截取'
        Assert-Equal '' (Format-CacheTimeText -FetchedAt 'short') '过短'
        Assert-True (Test-CacheFreshness -CacheStamp ([datetime]::UtcNow.AddHours(-1)) -AppCount 1 -RefreshHours 24) '1 小时前新鲜'
        Assert-True (-not (Test-CacheFreshness -CacheStamp ([datetime]::UtcNow.AddHours(-25)) -AppCount 1 -RefreshHours 24)) '25 小时前过期'
        Assert-True (-not (Test-CacheFreshness -CacheStamp ([datetime]::UtcNow) -AppCount 0 -RefreshHours 24)) '无应用视为不新鲜'
        Assert-True (-not (Test-CacheFreshness -CacheStamp $null -AppCount 1 -RefreshHours 24)) '空时间戳'
    }

    Write-Output '--- 会话 ---'

    Test-Case 'Test-SessionRecord 合法记录' {
        $r = [pscustomobject]@{ pid = 123; startTicks = [long]0; kind = 'single'; package = 'com.a.b'; title = '测试'; serial = 'ABC' }
        $c = Test-SessionRecord -Record $r
        Assert-True $c.Valid 'single 合法'
        Assert-Equal 123 $c.Data.ProcessId 'ProcessId'
        Assert-True $c.Data.Audio 'audio 缺省为 true'
        $r2 = [pscustomobject]@{ pid = 456; startTicks = [long]99; kind = 'usb-full'; package = ''; title = '手机投屏 USB'; serial = 'ABC'; audio = $false }
        $c2 = Test-SessionRecord -Record $r2
        Assert-True $c2.Valid 'usb-full 合法'
        Assert-True (-not $c2.Data.Audio) 'audio=false'
    }

    Test-Case 'Test-SessionRecord 非法记录' {
        $base = [pscustomobject]@{ pid = 1; startTicks = [long]0; kind = 'single'; package = 'com.a.b'; title = 'Ok'; serial = 'ABC' }
        Assert-True (-not (Test-SessionRecord -Record $null).Valid) 'null'
        $badKind = [pscustomobject]@{ pid = 1; startTicks = [long]0; kind = 'weird'; package = 'com.a.b'; title = 'Ok'; serial = 'ABC' }
        Assert-Equal 'bad kind' (Test-SessionRecord -Record $badKind).Reason 'kind'
        $badPkg = [pscustomobject]@{ pid = 1; startTicks = [long]0; kind = 'single'; package = 'bad pkg'; title = 'Ok'; serial = 'ABC' }
        Assert-Equal 'bad pkg' (Test-SessionRecord -Record $badPkg).Reason 'pkg'
        $badTitle = [pscustomobject]@{ pid = 1; startTicks = [long]0; kind = 'single'; package = 'com.a.b'; title = "a`"b"; serial = 'ABC' }
        Assert-Equal 'bad title' (Test-SessionRecord -Record $badTitle).Reason 'title'
        $badSerial = [pscustomobject]@{ pid = 1; startTicks = [long]0; kind = 'single'; package = 'com.a.b'; title = 'Ok'; serial = 'a b' }
        Assert-Equal 'bad serial' (Test-SessionRecord -Record $badSerial).Reason 'serial space'
        $badSerialSlash = [pscustomobject]@{ pid = 1; startTicks = [long]0; kind = 'single'; package = 'com.a.b'; title = 'Ok'; serial = 'DEV\' }
        Assert-Equal 'bad serial' (Test-SessionRecord -Record $badSerialSlash).Reason 'serial backslash'
        $badSerialDash = [pscustomobject]@{ pid = 1; startTicks = [long]0; kind = 'single'; package = 'com.a.b'; title = 'Ok'; serial = '-opt' }
        Assert-Equal 'bad serial' (Test-SessionRecord -Record $badSerialDash).Reason 'serial leading dash'
        Assert-Equal 'bad serial' (Test-SessionRecord -Record $badSerial).Reason 'serial'
        $badAudio = [pscustomobject]@{ pid = 1; startTicks = [long]0; kind = 'single'; package = 'com.a.b'; title = 'Ok'; serial = 'ABC'; audio = 'yes' }
        Assert-Equal 'bad audio' (Test-SessionRecord -Record $badAudio).Reason 'audio 类型'
    }

    Test-Case 'Write-SessionFile/Read-SessionFile 多会话往返与损坏' {
        $p = Join-Path $tmpRoot 'session.json'
        $r1 = [pscustomobject]@{ pid = 888; startTicks = [long]12345; kind = 'single'; package = 'com.a.b'; title = '测试'; serial = 'ABC'; audio = $true }
        $r2 = [pscustomobject]@{ pid = 889; startTicks = [long]67890; kind = 'wifi-full'; package = ''; title = '手机投屏 无线'; serial = '192.168.1.100:5555'; audio = $false }
        Write-SessionFile -Path $p -Records @($r1, $r2)
        $all = @(Read-SessionFile -Path $p)
        Assert-Equal 2 $all.Count '读取 2 条'
        $chk = Test-SessionRecord -Record $all[0]
        Assert-True $chk.Valid '往返后合法'
        Assert-Equal 888 $chk.Data.ProcessId 'pid'
        Assert-Equal ([long]12345) $chk.Data.StartTicks 'ticks'
        $chk2 = Test-SessionRecord -Record $all[1]
        Assert-True $chk2.Valid '第二条合法'
        Assert-True (-not $chk2.Data.Audio) '第二条静音'
        $bad = Join-Path $tmpRoot 'session-bad.json'
        [System.IO.File]::WriteAllText($bad, 'not json', (New-Object System.Text.UTF8Encoding($false)))
        Assert-True ($null -eq (Read-SessionFile -Path $bad)) '损坏返回 null'
    }

    Test-Case 'Read-SessionFile 兼容旧单对象格式' {
        $p = Join-Path $tmpRoot 'session-legacy.json'
        $legacy = [pscustomobject]@{ pid = 777; startTicks = [long]55; kind = 'single'; package = 'com.a.b'; title = '旧格式'; serial = 'ABC' }
        [System.IO.File]::WriteAllText($p, ($legacy | ConvertTo-Json -Depth 3), (New-Object System.Text.UTF8Encoding($false)))
        $all = @(Read-SessionFile -Path $p)
        Assert-Equal 1 $all.Count '旧格式 1 条'
        $chk = Test-SessionRecord -Record $all[0]
        Assert-True $chk.Valid '旧格式合法'
        Assert-Equal 777 $chk.Data.ProcessId '旧格式 pid'
        Assert-True $chk.Data.Audio '旧格式默认有声'
    }

    Test-Case 'Add-SessionRecord/Remove-SessionRecord 多会话增删替换' {
        $p = Join-Path $tmpRoot 'session-multi.json'
        if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force }
        $r1 = [pscustomobject]@{ pid = 101; startTicks = [long]1; kind = 'single'; package = 'com.a.b'; title = 'A'; serial = 'ABC'; audio = $true }
        $r2 = [pscustomobject]@{ pid = 102; startTicks = [long]2; kind = 'single'; package = 'com.c.d'; title = 'B'; serial = 'ABC'; audio = $false }
        $r2b = [pscustomobject]@{ pid = 102; startTicks = [long]3; kind = 'single'; package = 'com.c.d'; title = 'B2'; serial = 'ABC'; audio = $false }
        Add-SessionRecord -Path $p -Record $r1
        Add-SessionRecord -Path $p -Record $r2
        $all = @(Read-SessionFile -Path $p)
        Assert-Equal 2 $all.Count '追加后 2 条'
        Add-SessionRecord -Path $p -Record $r2b
        $all = @(Read-SessionFile -Path $p)
        Assert-Equal 2 $all.Count '同 pid 替换不增加'
        Assert-Equal 'B2' ([string]$all[1].title) '同 pid 内容替换'
        Remove-SessionRecord -Path $p -ProcessId 101
        $all = @(Read-SessionFile -Path $p)
        Assert-Equal 1 $all.Count '删除后剩 1 条'
        Assert-Equal 102 ([int]$all[0].pid) '保留其它会话'
        Remove-SessionRecord -Path $p -ProcessId 102
        Assert-True (-not (Test-Path -LiteralPath $p)) '空会话文件清理'
    }

    Test-Case 'Write-SessionFile 兼容 PascalCase 会话对象并严格校验 audio' {
        $p = Join-Path $tmpRoot 'session-pascal.json'
        if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force }
        $r1 = [pscustomobject]@{ ProcessId = 501; StartTicks = [long]11; Kind = 'single'; Package = 'com.a.b'; Title = 'A'; Serial = 'ABC'; Audio = $true }
        $r2 = [pscustomobject]@{ ProcessId = 502; StartTicks = [long]22; Kind = 'wifi-full'; Package = ''; Title = '无线'; Serial = '192.168.1.100:5555'; Audio = $false }
        $badAudio = [pscustomobject]@{ pid = 503; startTicks = [long]33; kind = 'single'; package = 'com.c.d'; title = 'C'; serial = 'ABC'; audio = 'false' }
        Write-SessionFile -Path $p -Records @($r1, $r2, $badAudio)
        $all = @(Read-SessionFile -Path $p)
        Assert-Equal 2 $all.Count 'PascalCase 保留、非 bool audio 被丢弃'
        $chk = Test-SessionRecord -Record $all[0]
        Assert-True $chk.Valid 'PascalCase 记录合法'
        Assert-Equal 501 $chk.Data.ProcessId 'ProcessId 写入为 pid'
        Assert-True $chk.Data.Audio 'Audio=true 保留'
        $chk2 = Test-SessionRecord -Record $all[1]
        Assert-Equal 502 $chk2.Data.ProcessId '第二条 pid'
        Assert-True (-not $chk2.Data.Audio) 'Audio=false 保留'
    }

    Test-Case 'Read-SessionFileEx 区分损坏与不存在' {
        $missing = Join-Path $tmpRoot 'session-missing.json'
        Assert-Equal 'missing' (Read-SessionFileEx -Path $missing).Status '不存在'
        $corrupt = Join-Path $tmpRoot 'session-corrupt.json'
        [System.IO.File]::WriteAllText($corrupt, '{bad', (New-Object System.Text.UTF8Encoding($false)))
        Assert-Equal 'corrupt' (Read-SessionFileEx -Path $corrupt).Status '损坏'
        $emptyArr = Join-Path $tmpRoot 'session-emptyarr.json'
        [System.IO.File]::WriteAllText($emptyArr, '{"sessions":[]}', (New-Object System.Text.UTF8Encoding($false)))
        Assert-Equal 'empty' (Read-SessionFileEx -Path $emptyArr).Status '空数组'
    }

    Test-Case 'Add-SessionRecord 拒绝非法新记录' {
        $p = Join-Path $tmpRoot 'session-invalid-add.json'
        if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force }
        $threw = $false
        try {
            Add-SessionRecord -Path $p -Record ([pscustomobject]@{ pid = 0; startTicks = [long]0; kind = 'single'; package = 'com.a.b'; title = 'A'; serial = 'ABC'; audio = $true })
        } catch { $threw = $true }
        Assert-True $threw '非法记录抛错'
        Assert-True (-not (Test-Path -LiteralPath $p)) '未写入文件'
    }

    Write-Output '--- 日志 ---'

    Test-Case 'Write-AppLog 写文件并清理换行' {
        $logDir = Join-Path $tmpRoot 'logs'
        $file = Initialize-AppLog -LogDir $logDir -Component 'unit'
        Write-AppLog -Level WARN -Component 'test' -Message "第一行`n第二行"
        $lines = @(Get-Content -LiteralPath $file -Encoding UTF8)
        Assert-Equal 1 $lines.Count '消息合并为一行'
        Assert-True ($lines[0] -like '*[WARN ]*[test]*第一行 | 第二行') '格式与内容'
        Assert-True ($lines[0] -match '^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\.\d{3}') '时间戳前缀'
    }

    Test-Case 'Write-AppLog 超过上限轮转到 .1 并替换旧备份' {
        $oldMax = $script:AppLogMaxBytes
        try {
            $script:AppLogMaxBytes = 100
            $logDir = Join-Path $tmpRoot 'logs-rot'
            $file = Initialize-AppLog -LogDir $logDir -Component 'unit'
            Write-AppLog -Message 'first-msg'
            Write-AppLog -Message 'second-msg'
            Write-AppLog -Message 'third-msg'
            $bak = $file + '.1'
            Assert-True (Test-Path -LiteralPath $bak) '第一次轮转生成 .1'
            $curText = Get-Content -LiteralPath $file -Encoding UTF8 -Raw
            $bakText = Get-Content -LiteralPath $bak -Encoding UTF8 -Raw
            Assert-True ($curText -like '*third-msg*' -and $curText -notlike '*first-msg*' -and $curText -notlike '*second-msg*') '当前日志只含最新一条'
            Assert-True ($bakText -like '*first-msg*' -and $bakText -like '*second-msg*') '.1 含前两条'
            Write-AppLog -Message 'fourth-msg'
            Write-AppLog -Message 'fifth-msg'
            $curText2 = Get-Content -LiteralPath $file -Encoding UTF8 -Raw
            $bakText2 = Get-Content -LiteralPath $bak -Encoding UTF8 -Raw
            Assert-True ($curText2 -like '*fifth-msg*' -and $curText2 -notlike '*third-msg*') '第二次轮转当前只含最新'
            Assert-True ($bakText2 -like '*third-msg*' -and $bakText2 -like '*fourth-msg*' -and $bakText2 -notlike '*first-msg*') '.1 替换为上一批'
        } finally {
            $script:AppLogMaxBytes = $oldMax
        }
    }

    Test-Case 'Write-AppLog 无管道输出且跨进程并发写入不丢行' {
        $quietDir = Join-Path $tmpRoot 'logs-quiet'
        [void](Initialize-AppLog -LogDir $quietDir -Component 'unit')
        $quiet = @(Write-AppLog -Message 'quiet-check')
        Assert-Equal 0 $quiet.Count '不向 stdout/管道输出'

        $logDir = Join-Path $tmpRoot 'logs-conc'
        $file = Initialize-AppLog -LogDir $logDir -Component 'unit'
        $core = Join-Path $root 'src\lib\core.ps1'
        $childFile = Join-Path $tmpRoot 'log-writer.ps1'
        $childCode = @'
param([string]$Core, [string]$LogDir, [int]$Count = 15)
. $Core
[void](Initialize-AppLog -LogDir $LogDir -Component 'child')
for ($i = 1; $i -le $Count; $i++) {
    Write-AppLog -Message ('msg-' + $PID + '-' + $i)
}
'@
        [System.IO.File]::WriteAllText($childFile, $childCode, (New-Object System.Text.UTF8Encoding($true)))
        $procs = @()
        for ($n = 0; $n -lt 3; $n++) {
            $psi = New-Object System.Diagnostics.ProcessStartInfo
            $psi.FileName = 'powershell.exe'
            $psi.Arguments = '-NoProfile -ExecutionPolicy Bypass -File "' + $childFile + '" -Core "' + $core + '" -LogDir "' + $logDir + '" -Count 15'
            $psi.UseShellExecute = $false
            $psi.CreateNoWindow = $true
            $procs += [System.Diagnostics.Process]::Start($psi)
        }
        foreach ($p in $procs) {
            Assert-True ($p.WaitForExit(30000)) '子进程超时'
            Assert-Equal 0 $p.ExitCode '子进程退出码'
        }
        $lines = @(Get-Content -LiteralPath $file -Encoding UTF8)
        Assert-Equal (3 * 15) $lines.Count '总行数'
        $bad = @($lines | Where-Object { $_ -notmatch '^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\.\d{3} \[INFO \] \[pid \d+\] \[child\] msg-\d+-\d+$' })
        Assert-Equal 0 $bad.Count '无损坏行'
        Assert-Equal (3 * 15) @($lines | Select-Object -Unique).Count '无重复或丢失行'
    }

    Write-Output '--- 设备与多会话声音策略 ---'
    Test-Case 'Parse-AdbDevicesOutput 解析字符串与数组并过滤非在线状态' {
        $text = @(
            'List of devices attached',
            '',
            "ABC12345`tdevice",
            "192.168.1.100:5555`tdevice product:demo model:phone",
            "DEAD0001`toffline",
            "UNAUTH01`tunauthorized",
            "FAKE0001`tdevice_extra",
            "DEV\`tdevice",
            "DEV`"`tdevice",
            "--flag`tdevice",
            "adb-PHONE-123._adb-tls-connect._tcp`tdevice",
            "ABC12345`tdevice"
        ) -join "`r`n"
        $s1 = @(Parse-AdbDevicesOutput -Output $text)
        Assert-Equal 3 $s1.Count '字符串输入过滤非法序列号并保留去重后的在线设备'
        Assert-Equal 'ABC12345' $s1[0] '首个 USB 序列号'
        Assert-Equal '192.168.1.100:5555' $s1[1] '无线序列号'
        Assert-Equal 'adb-PHONE-123._adb-tls-connect._tcp' $s1[2] 'openscreen mDNS 序列号'

        $s2 = @(Parse-AdbDevicesOutput -Output @('List of devices attached', "192.168.1.100:5555`tdevice"))
        Assert-Equal 1 $s2.Count '数组输入单设备'
        Assert-Equal '192.168.1.100:5555' $s2[0] '单设备值'

        Assert-Equal 0 @(Parse-AdbDevicesOutput -Output $null).Count 'null 返回空数组'
        Assert-Equal 0 @(Parse-AdbDevicesOutput -Output '').Count '空串返回空数组'
    }

    Test-Case 'Test-ShouldMuteNewSession 多会话声音判定边界' {
        Assert-Equal $false (Test-ShouldMuteNewSession -ExistingSessions @() -TargetKind 'single' -TargetPackage 'com.a') '无会话时有声'

        $singleAudio = [pscustomobject]@{ Kind = 'single'; Package = 'com.a'; Audio = $true }
        $singleMuted = [pscustomobject]@{ Kind = 'single'; Package = 'com.b'; Audio = $false }
        $wifiAudio = [pscustomobject]@{ kind = 'wifi-full'; package = ''; audio = $true }

        Assert-Equal $false (Test-ShouldMuteNewSession -ExistingSessions @($singleAudio) -TargetKind 'single' -TargetPackage 'com.a') '替换唯一有声单应用时恢复有声'
        Assert-Equal $true (Test-ShouldMuteNewSession -ExistingSessions @($singleAudio) -TargetKind 'single' -TargetPackage 'com.b') '已有其他有声单应用时新应用静音'
        Assert-Equal $false (Test-ShouldMuteNewSession -ExistingSessions @($singleMuted) -TargetKind 'single' -TargetPackage 'com.c') '已有会话全部静音时新应用有声'
        Assert-Equal $true (Test-ShouldMuteNewSession -ExistingSessions @($singleAudio, $singleMuted) -TargetKind 'usb-full') '单应用有声时新开整屏静音'
        Assert-Equal $false (Test-ShouldMuteNewSession -ExistingSessions @($wifiAudio) -TargetKind 'wifi-full') '替换唯一有声无线整屏时恢复有声'
        Assert-Equal $true (Test-ShouldMuteNewSession -ExistingSessions @($wifiAudio) -TargetKind 'usb-full') '无线整屏有声时新开 USB 整屏静音（兼容 camelCase）'
    }

    Test-Case 'ConvertTo-AppConfig 支持 screenOffTimeout' {
        $def = Get-DefaultAppConfig
        Assert-Equal 3600 $def.ScreenOffTimeout '默认 screenOffTimeout 为 3600'

        $c1 = ConvertTo-AppConfig -Object ([pscustomobject]@{ screenOffTimeout = 1800 })
        Assert-Equal 1800 $c1.ScreenOffTimeout '有效 screenOffTimeout'

        $c2 = ConvertTo-AppConfig -Object ([pscustomobject]@{ screenOffTimeout = 0 })
        Assert-Equal 0 $c2.ScreenOffTimeout '0 表示关闭超时覆盖'

        $cBad = ConvertTo-AppConfig -Object ([pscustomobject]@{ screenOffTimeout = -5 })
        Assert-Equal 3600 $cBad.ScreenOffTimeout '负数回退默认 3600'
    }

    Test-Case 'Build-SingleAppArgs 与 Build-FullScreenArgs 支持防息屏参数' {
        $a1 = @(Build-SingleAppArgs -Serial '192.168.1.100:5555' -Package 'com.phoenix.read' -ScreenOffTimeout 3600)
        Assert-True ($a1 -contains '--screen-off-timeout=3600') '单应用含 --screen-off-timeout=3600'

        $a2 = @(Build-FullScreenArgs -Mode 'wifi' -Tcpip '192.168.1.100:41157' -ScreenOffTimeout 7200)
        Assert-True ($a2 -contains '--screen-off-timeout=7200') '无线整屏含 --screen-off-timeout=7200'
        Assert-True ($a2 -contains '--tcpip=192.168.1.100:41157') '支持 mDNS 动态端口无线整屏'
    }

    Test-Case 'Test-PrivateLanIPv4 与 Parse-AdbMdnsServices 安全过滤与排序' {
        Assert-True (Test-PrivateLanIPv4 -Ip '10.0.0.1') '10/8 私网合法'
        Assert-True (Test-PrivateLanIPv4 -Ip '172.16.5.4') '172.16/12 私网合法'
        Assert-True (Test-PrivateLanIPv4 -Ip '192.168.1.100') '192.168/16 私网合法'
        Assert-True (Test-PrivateLanIPv4 -Ip '169.254.1.2') '169.254/16 链路本地合法'
        Assert-True (-not (Test-PrivateLanIPv4 -Ip '8.8.8.8')) '公网 IP 拒绝'
        Assert-True (-not (Test-PrivateLanIPv4 -Ip '127.0.0.1')) '回环拒绝'
        Assert-True (-not (Test-PrivateLanIPv4 -Ip '172.32.0.1')) '172.32 非私网拒绝'

        $mdnsText = @(
            'List of discovered mdns services',
            "adb-OTHER-111`t_adb-tls-connect._tcp`t192.168.1.88:39999",
            "adb-ROGUE-000`t_adb._tcp`t192.168.1.99:5555",
            "adb-PUBLIC-001`t_adb-tls-connect._tcp`t8.8.8.8:41157",
            "adb-PORT0-002`t_adb-tls-connect._tcp`t192.168.1.88:0",
            "adb-PORTBIG-003`t_adb-tls-connect._tcp`t192.168.1.88:70000",
            "adb-PHONE-222`t_adb._tcp`t192.168.1.100:5555",
            "adb-PHONE-222`t_adb-tls-connect._tcp`t192.168.1.100:41157",
            "adb-LOCAL-333`t_adb-tls-connect._tcp`t127.0.0.1:41158",
            "adb-PHONE-222`t_adb-tls-connect._tcp`t192.168.1.100:41157"
        ) -join "`r`n"
        $res = @(Parse-AdbMdnsServices -Output $mdnsText -PreferredTcpip '192.168.1.100:5555')
        Assert-Equal 3 $res.Count '过滤未配置明文 _adb._tcp、公网 IP、非法端口、回环并去重后剩 3 条'
        Assert-Equal '192.168.1.100:41157' $res[0].Address '同 IP 且 TLS 服务排第一'
        Assert-True $res[0].IsTls '首条为 TLS'
        Assert-Equal '192.168.1.100:5555' $res[1].Address '同 IP 普通 tcpip 排第二'
        Assert-Equal '192.168.1.88:39999' $res[2].Address '其它 IP 的 TLS 排第三'

        $resNoPref = @(Parse-AdbMdnsServices -Output $mdnsText -PreferredTcpip '')
        Assert-Equal 2 $resNoPref.Count '无 PreferredTcpip 时仅保留私网 TLS 服务'
        Assert-Equal 0 @(Parse-AdbMdnsServices -Output '').Count '空输入返回空数组'
    }

    Test-Case 'Select-OnlineWirelessSerial 优先配置地址并兼容 mDNS 动态端口' {
        Assert-Equal '192.168.1.100:5555' (Select-OnlineWirelessSerial -Serials @('USB123', '192.168.1.100:41157', '192.168.1.100:5555') -ConfiguredTcpip '192.168.1.100:5555') '优先匹配配置地址'
        Assert-Equal '192.168.1.100:41157' (Select-OnlineWirelessSerial -Serials @('USB123', '192.168.1.100:41157') -ConfiguredTcpip '192.168.1.100:5555') '无 5555 时选择在线 mDNS 动态端口'
        Assert-Equal $null (Select-OnlineWirelessSerial -Serials @('USB123') -ConfiguredTcpip '192.168.1.100:5555') '仅 USB 时返回 null'
    }

    Test-Case 'ConvertTo-AppConfig 支持 maxFps 与 Build-SingleAppArgs -MaxFps' {
        $c1 = ConvertTo-AppConfig -Object ([pscustomobject]@{ maxFps = 30 })
        Assert-Equal 30 $c1.MaxFps '合法 maxFps=30'
        $c2 = ConvertTo-AppConfig -Object ([pscustomobject]@{ maxFps = 5 })
        Assert-Equal 60 $c2.MaxFps '过小值回退默认 60'
        $c3 = ConvertTo-AppConfig -Object ([pscustomobject]@{ maxFps = 240 })
        Assert-Equal 60 $c3.MaxFps '过大值回退默认 60'
        $a30 = @(Build-SingleAppArgs -Serial 'ABC123' -Package 'com.phoenix.read' -MaxFps 30)
        Assert-True ($a30 -contains '--max-fps=30') '传入 MaxFps=30 生效'
        $w60 = @(Build-FullScreenArgs -Mode 'wifi' -Tcpip '192.168.1.100:5555' -MaxFps 60)
        Assert-True ($w60 -contains '--max-fps=60') '无线整屏普通模式支持 MaxFps=60'
        $wCompact60 = @(Build-FullScreenArgs -Mode 'wifi' -Tcpip '192.168.1.100:5555' -CompactMode $true -MaxFps 60)
        Assert-True ($wCompact60 -contains '--max-fps=30') '无线整屏精简模式仍封顶 30fps'
        $u30 = @(Build-FullScreenArgs -Mode 'usb' -Serial 'ABC123' -MaxFps 30)
        Assert-True ($u30 -contains '--max-fps=30') 'USB 整屏支持 MaxFps=30'
        $uCompact24 = @(Build-FullScreenArgs -Mode 'usb' -Serial 'ABC123' -CompactMode $true -MaxFps 24)
        Assert-True ($uCompact24 -contains '--max-fps=24') 'USB 整屏精简模式不反向拉高低于 30 的帧率'
    }

    Test-Case 'Get-StreamPresetList 与 Resolve-StreamPresetId 匹配预设与自定义' {
        $presets = @(Get-StreamPresetList)
        Assert-Equal 3 $presets.Count '共 3 个画质档位'
        Assert-Equal 'smooth' (Resolve-StreamPresetId -MaxFps 60 -VideoCodec 'h265' -WifiVideoBuffer 180) '匹配流畅看剧'
        Assert-Equal 'low-latency' (Resolve-StreamPresetId -MaxFps 60 -VideoCodec '' -WifiVideoBuffer 40) '空编码归一化为 H264 匹配低延迟'
        Assert-Equal 'low-latency' (Resolve-StreamPresetId -MaxFps 60 -VideoCodec 'h264' -WifiVideoBuffer 40) '显式 h264 匹配低延迟'
        Assert-Equal 'eco' (Resolve-StreamPresetId -MaxFps 30 -VideoCodec 'h265' -WifiVideoBuffer 180) '匹配省流稳连'
        Assert-Equal '' (Resolve-StreamPresetId -MaxFps 45 -VideoCodec 'h265' -WifiVideoBuffer 80) '自定义组合返回空'
    }

    Test-Case 'Set-StreamOptionsInConfig 原子写回并校验参数' {
        $cfgPath = Join-Path $tmpRoot 'stream-opts-config.json'
        [System.IO.File]::WriteAllText($cfgPath, '{"tcpip":"192.168.1.100:5555","alwaysOnTop":true}', (New-Object System.Text.UTF8Encoding($false)))
        Set-StreamOptionsInConfig -ConfigFile $cfgPath -MaxFps 30 -VideoCodec 'h265' -WifiVideoBuffer 120
        $loaded = Get-AppConfig -Path $cfgPath
        Assert-Equal 30 $loaded.MaxFps '写回 maxFps'
        Assert-Equal 'h265' $loaded.VideoCodec '写回 videoCodec'
        Assert-Equal 120 $loaded.WifiVideoBuffer '写回 wifiVideoBuffer'
        Assert-Equal '192.168.1.100:5555' $loaded.Tcpip '保留原 tcpip 字段'
        Assert-Throws { Set-StreamOptionsInConfig -ConfigFile $cfgPath -MaxFps 10 -VideoCodec 'h265' -WifiVideoBuffer 120 } '非法 maxFps 抛错'
        Assert-Throws { Set-StreamOptionsInConfig -ConfigFile $cfgPath -MaxFps 60 -VideoCodec 'vp9' -WifiVideoBuffer 120 } '非法 videoCodec 抛错'
        Assert-Throws { Set-StreamOptionsInConfig -ConfigFile $cfgPath -MaxFps 60 -VideoCodec 'h265' -WifiVideoBuffer 600 } '非法 wifiVideoBuffer 抛错'
    }

    Test-Case 'Get-CompactWindowBounds 原地去边框与默认小窗计算' {
        $b1 = Get-CompactWindowBounds -WindowX 100 -WindowY 80 -ClientOffsetX 8 -ClientOffsetY 31 -ClientWidth 450 -ClientHeight 900 -WorkLeft 0 -WorkTop 0 -WorkRight 1920 -WorkBottom 1040 -PreserveCurrent
        Assert-Equal 108 $b1.X '原地去框对齐客户区 X'
        Assert-Equal 111 $b1.Y '原地去框对齐客户区 Y'
        Assert-Equal 450 $b1.Width '原地去框保持客户区宽度'
        Assert-Equal 900 $b1.Height '原地去框保持客户区高度'

        $b2 = Get-CompactWindowBounds -WindowX 1700 -WindowY 600 -Aspect 0.5 -WorkLeft 0 -WorkTop 0 -WorkRight 1920 -WorkBottom 1040
        Assert-Equal 320 $b2.Width '冷启动按比例算 640 高宽度'
        Assert-Equal 640 $b2.Height '冷启动默认 640 高'
        Assert-Equal 1600 $b2.X '超出右边时夹紧回工作区'
        Assert-Equal 400 $b2.Y '超出底边时夹紧回工作区'
    }

    Test-Case 'Get-WindowedRestoreBounds 原地恢复外框与夹紧' {
        $r1 = Get-WindowedRestoreBounds -CompactX 200 -CompactY 150 -ClientWidth 450 -ClientHeight 800 -FrameWidth 16 -FrameHeight 39 -ClientOffsetX 8 -ClientOffsetY 31 -WorkLeft 0 -WorkTop 0 -WorkRight 1920 -WorkBottom 1040
        Assert-Equal 192 $r1.X '恢复外框左移 ClientOffsetX 保持画面不动'
        Assert-Equal 119 $r1.Y '恢复外框上移 ClientOffsetY 保持画面不动'
        Assert-Equal 466 $r1.Width '宽度补回边框'
        Assert-Equal 839 $r1.Height '高度补回标题栏与边框'

        $r2 = Get-WindowedRestoreBounds -CompactX 200 -CompactY 10 -ClientWidth 450 -ClientHeight 800 -FrameWidth 16 -FrameHeight 39 -ClientOffsetX 8 -ClientOffsetY 31 -WorkLeft 0 -WorkTop 0 -WorkRight 1920 -WorkBottom 1040
        Assert-Equal 0 $r2.Y '贴顶恢复时标题栏不超出工作区顶边'
    }

    Test-Case 'Get-ProportionalResizeBounds 等比拖拽缩放与上下界夹紧' {
        $s1 = Get-ProportionalResizeBounds -StartWidth 360 -StartHeight 640 -DeltaX 90 -DeltaY 160 -Aspect 0.5625 -WinX 100 -WinY 100 -WorkRight 1920 -WorkBottom 1040
        Assert-Equal 450 $s1.Width '沿等比对角线放大保持 9:16 比例'
        Assert-Equal 800 $s1.Height '沿等比对角线放大 100% 贴手'

        $sOpp1 = Get-ProportionalResizeBounds -StartWidth 360 -StartHeight 640 -DeltaX 50 -DeltaY -88 -Aspect 0.5625 -WinX 100 -WinY 100 -WorkRight 1920 -WorkBottom 1040
        $sOpp2 = Get-ProportionalResizeBounds -StartWidth 360 -StartHeight 640 -DeltaX 50 -DeltaY -90 -Aspect 0.5625 -WinX 100 -WinY 100 -WorkRight 1920 -WorkBottom 1040
        Assert-True ([Math]::Abs($sOpp1.Height - $sOpp2.Height) -le 3) '异号拖动跨阈值连续无跳变'

        $s2 = Get-ProportionalResizeBounds -StartWidth 360 -StartHeight 640 -DeltaX -300 -DeltaY -500 -Aspect 0.5625 -WinX 100 -WinY 100 -WorkRight 1920 -WorkBottom 1040 -MinHeight 240 -MinWidth 200
        Assert-Equal 200 $s2.Width '缩小时受最小宽度 200 保护'
        Assert-Equal 356 $s2.Height '受最小宽度保护时保持等比高度'

        $s3 = Get-ProportionalResizeBounds -StartWidth 360 -StartHeight 640 -DeltaX 600 -DeltaY 600 -Aspect 0.5625 -WinX 100 -WinY 100 -WorkRight 1920 -WorkBottom 1040
        Assert-Equal 940 $s3.Height '放大时不超过屏幕工作区底边'
        Assert-Equal 529 $s3.Width '贴底边时保持等比宽度'

        # 贴右下角时拖左上角（NW）：右下角锚点 (1920, 1040) 不动，向左上方拉放大
        $sNW = Get-ProportionalResizeBounds -StartWidth 360 -StartHeight 640 -DeltaX -90 -DeltaY -160 -Aspect 0.5625 -WinX 1560 -WinY 400 -WorkLeft 0 -WorkTop 0 -WorkRight 1920 -WorkBottom 1040 -Corner 'NW'
        Assert-Equal 450 $sNW.Width '左上角放大宽度正确'
        Assert-Equal 800 $sNW.Height '左上角放大高度正确'
        Assert-Equal 1470 $sNW.X '左上角放大固定右边界 1920'
        Assert-Equal 240 $sNW.Y '左上角放大固定底边界 1040'

        # 拖左下角（SW）：右上角锚点 (1920, 100) 不动
        $sSW = Get-ProportionalResizeBounds -StartWidth 360 -StartHeight 640 -DeltaX -90 -DeltaY 160 -Aspect 0.5625 -WinX 1560 -WinY 100 -WorkLeft 0 -WorkTop 0 -WorkRight 1920 -WorkBottom 1040 -Corner 'SW'
        Assert-Equal 1470 $sSW.X '左下角放大固定右边界 1920'
        Assert-Equal 100 $sSW.Y '左下角放大固定顶边界 100'
        Assert-Equal 800 $sSW.Height '左下角放大高度正确'

        # 拖右上角（NE）：左下角锚点 (100, 1040) 不动
        $sNE = Get-ProportionalResizeBounds -StartWidth 360 -StartHeight 640 -DeltaX 90 -DeltaY -160 -Aspect 0.5625 -WinX 100 -WinY 400 -WorkLeft 0 -WorkTop 0 -WorkRight 1920 -WorkBottom 1040 -Corner 'NE'
        Assert-Equal 100 $sNE.X '右上角放大固定左边界 100'
        Assert-Equal 240 $sNE.Y '右上角放大固定底边界 1040'
        Assert-Equal 800 $sNE.Height '右上角放大高度正确'
    }

    Test-Case 'Get-ClampedDragPosition 防止精简窗口拖出屏幕丢失' {
        $p1 = Get-ClampedDragPosition -X 2000 -Y -50 -Width 360 -Height 640 -BoundsLeft 0 -BoundsTop 0 -BoundsRight 1920 -BoundsBottom 1040
        Assert-Equal 1840 $p1.X '右侧至少保留 80px 可见宽度'
        Assert-Equal 0 $p1.Y '顶边不超出虚拟屏幕顶部'

        $p2 = Get-ClampedDragPosition -X -500 -Y 1200 -Width 360 -Height 640 -BoundsLeft 0 -BoundsTop 0 -BoundsRight 1920 -BoundsBottom 1040
        Assert-Equal -280 $p2.X '左侧至少保留 80px 可见宽度'
        Assert-Equal 980 $p2.Y '底边至少保留 60px 可见高度'
    }

    Write-Output '--- i18n ---'

    Test-Case '语言配置解析、Resolve-UiLanguage 与 Set-LanguageInConfig' {
        $cDef = ConvertTo-AppConfig -Object ('{}' | ConvertFrom-Json)
        Assert-Equal 'auto' $cDef.Language '默认 language=auto'
        $cEn = ConvertTo-AppConfig -Object ('{"language":"EN"}' | ConvertFrom-Json)
        Assert-Equal 'en' $cEn.Language '合法值小写化'
        $cBad = ConvertTo-AppConfig -Object ('{"language":"fr"}' | ConvertFrom-Json)
        Assert-Equal 'auto' $cBad.Language '非法值回退 auto'

        Assert-Equal 'zh' (Resolve-UiLanguage -ConfiguredLanguage 'auto' -CultureName 'zh-CN') 'auto+zh-CN -> zh'
        Assert-Equal 'zh' (Resolve-UiLanguage -ConfiguredLanguage 'auto' -CultureName 'zh-Hans-CN') 'auto+zh-Hans-CN -> zh'
        Assert-Equal 'en' (Resolve-UiLanguage -ConfiguredLanguage 'auto' -CultureName 'en-US') 'auto+en-US -> en'
        Assert-Equal 'en' (Resolve-UiLanguage -ConfiguredLanguage 'en' -CultureName 'zh-CN') '强制 en'
        Assert-Equal 'zh' (Resolve-UiLanguage -ConfiguredLanguage 'zh' -CultureName 'en-US') '强制 zh'
        $sysCulture = Get-SystemUiCultureName
        Assert-True ($sysCulture.Length -gt 0) 'Get-SystemUiCultureName 返回非空系统显示语言'

        $p = Join-Path $tmpRoot 'cfg-lang.json'
        [System.IO.File]::WriteAllText($p, '{"alwaysOnTop":true,"language":"auto"}', (New-Object System.Text.UTF8Encoding($false)))
        Set-LanguageInConfig -ConfigFile $p -Language 'en'
        $loaded = Get-AppConfig -Path $p
        Assert-Equal 'en' $loaded.Language '写回 language=en'
        Assert-True $loaded.AlwaysOnTop '保留其他字段'
        Assert-Throws { Set-LanguageInConfig -ConfigFile $p -Language 'jp' } '非法语言抛错'
    }

    Test-Case '中英文词典 key 100% 对齐且无空值' {
        $tbl = Get-UiTextTable
        $zhKeys = @($tbl['zh'].Keys | Sort-Object)
        $enKeys = @($tbl['en'].Keys | Sort-Object)
        Assert-Equal $zhKeys.Count $enKeys.Count '中英文 key 数量一致'
        foreach ($k in $zhKeys) {
            Assert-True ($tbl['en'].ContainsKey($k)) ("英文词典缺少 key: $k")
            Assert-True ([string]$tbl['zh'][$k] -ne '') ("中文词典空值: $k")
            Assert-True ([string]$tbl['en'][$k] -ne '') ("英文词典空值: $k")
        }
        Assert-Equal 'Active Mirrors (2)' (Get-UiText -Key 'sec.sessions' -Lang 'en' -FormatArgs @(2)) '英文格式化'
        Assert-Equal '进行中的投屏 (2)' (Get-UiText -Key 'sec.sessions' -Lang 'zh' -FormatArgs @(2)) '中文格式化'
        Assert-Equal 'Active Mirrors (0)' (Get-UiText -Key 'sec.sessions' -Lang 'en' -FormatArgs @(0)) '英文 0 值格式化'
        Assert-Equal '进行中的投屏 (0)' (Get-UiText -Key 'sec.sessions' -Lang 'zh' -FormatArgs @(0)) '中文 0 值格式化'
        Assert-Equal '0 apps' (Get-UiText -Key 'foot.total' -Lang 'en' -FormatArgs @(0)) '英文 foot.total 0 值'
        $zhPresets = @(Get-StreamPresetList -Lang 'zh')
        $enPresets = @(Get-StreamPresetList -Lang 'en')
        Assert-Equal $zhPresets.Count $enPresets.Count '中英文画质档位数量一致'
        Assert-Equal 3 $enPresets.Count '英文画质档位数量'
        Assert-True ($enPresets[0].Label -like 'Smooth Video*') '英文画质档位文案'
        for ($pi = 0; $pi -lt $zhPresets.Count; $pi++) {
            Assert-Equal $zhPresets[$pi].Id $enPresets[$pi].Id ("画质档位 Id 一致: index=$pi")
            Assert-Equal $zhPresets[$pi].MaxFps $enPresets[$pi].MaxFps ("画质档位 MaxFps 一致: $($zhPresets[$pi].Id)")
            Assert-Equal $zhPresets[$pi].VideoCodec $enPresets[$pi].VideoCodec ("画质档位 VideoCodec 一致: $($zhPresets[$pi].Id)")
            Assert-Equal $zhPresets[$pi].WifiVideoBuffer $enPresets[$pi].WifiVideoBuffer ("画质档位 WifiVideoBuffer 一致: $($zhPresets[$pi].Id)")
        }

        # 占位符对齐校验
        foreach ($k in $zhKeys) {
            $zhPh = @([regex]::Matches([string]$tbl['zh'][$k], '\{\d+\}') | ForEach-Object { $_.Value } | Sort-Object -Unique)
            $enPh = @([regex]::Matches([string]$tbl['en'][$k], '\{\d+\}') | ForEach-Object { $_.Value } | Sort-Object -Unique)
            Assert-Equal ($zhPh -join ',') ($enPh -join ',') ("中英文占位符一致: $k")
        }

        # NotifyIcon.Text 硬限制（<= 63 字符）
        Assert-True ((Get-UiText -Key 'tray.idle' -Lang 'zh').Length -le 63) '中文托盘空闲文案 <= 63'
        Assert-True ((Get-UiText -Key 'tray.idle' -Lang 'en').Length -le 63) '英文托盘空闲文案 <= 63'
        Assert-True ((Get-UiText -Key 'tray.active' -Lang 'zh' -FormatArgs @(99)).Length -le 63) '中文托盘活跃文案 <= 63'
        Assert-True ((Get-UiText -Key 'tray.active' -Lang 'en' -FormatArgs @(99)).Length -le 63) '英文托盘活跃文案 <= 63'

        # app-chooser.ps1 中引用的 key 与词典双向对齐（零漏翻、零死 key）
        $chooserPath = Join-Path $root 'src\app-chooser.ps1'
        $chooserSrc = [System.IO.File]::ReadAllText($chooserPath, [System.Text.Encoding]::UTF8)
        $usedKeys = @{}
        foreach ($m in [regex]::Matches($chooserSrc, "\bT\s+'([^']+)'")) {
            $uk = $m.Groups[1].Value
            $usedKeys[$uk] = $true
            Assert-True ($tbl['zh'].ContainsKey($uk)) ("中文词典缺少引用 key: $uk")
            Assert-True ($tbl['en'].ContainsKey($uk)) ("英文词典缺少引用 key: $uk")
        }
        foreach ($k in $zhKeys) {
            Assert-True ($usedKeys.ContainsKey($k)) ("词典存在未引用死 key: $k")
        }
    }

    Test-Case 'Build-FullScreenArgs 支持 -WindowTitle 自定义与清洗' {
        $uEn = @(Build-FullScreenArgs -Mode 'usb' -Serial 'ABC123' -WindowTitle 'Phone Screen USB')
        Assert-True ($uEn -contains '--window-title="Phone Screen USB"') 'USB 英文标题'
        $wEn = @(Build-FullScreenArgs -Mode 'wifi' -Tcpip '192.168.1.100:5555' -WindowTitle 'Phone Screen Wi-Fi')
        Assert-True ($wEn -contains '--window-title="Phone Screen Wi-Fi"') 'Wi-Fi 英文标题'
        $san = @(Build-FullScreenArgs -Mode 'usb' -Serial 'ABC123' -WindowTitle "Phone`r`n`"Screen`"")
        Assert-True ($san -contains '--window-title="PhoneScreen"') '清洗换行与引号'
        $defU = @(Build-FullScreenArgs -Mode 'usb' -Serial 'ABC123' -WindowTitle '')
        Assert-True ($defU -contains '--window-title="手机投屏 USB"') '空 USB 标题回退默认'
        $defW = @(Build-FullScreenArgs -Mode 'wifi' -Tcpip '192.168.1.100:5555' -WindowTitle '""')
        Assert-True ($defW -contains '--window-title="手机投屏 无线"') '清洗后空 Wi-Fi 标题回退默认'
    }
}
finally {
    if (Test-Path -LiteralPath $tmpRoot) {
        Remove-Item -LiteralPath $tmpRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Output ''
Write-Output ("=== 测试结果: 通过 {0}，失败 {1} ===" -f $script:passCount, $script:failCount)
if ($script:failCount -gt 0) {
    Write-Output ("失败用例: " + ($script:failedNames -join '; '))
    exit 1
}
exit 0

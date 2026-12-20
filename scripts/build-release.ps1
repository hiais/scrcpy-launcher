# build-release.ps1 — 构建“下载解压即用”便携版 ZIP（本地与 GitHub Actions 共用）
param(
    [string]$Version = '',
    [string]$ScrcpyVersion = '5.1',
    [string]$ScrcpyZip = '',
    [string]$ScrcpyDir = '',
    [string]$OutputDir = 'dist'
)

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
if (-not $Version) {
    $verFile = Join-Path $root 'VERSION'
    if (-not (Test-Path -LiteralPath $verFile)) { throw "未找到 VERSION 文件: $verFile" }
    $Version = ([System.IO.File]::ReadAllText($verFile, [System.Text.Encoding]::UTF8)).Trim()
}
if ($Version -notmatch '^\d+\.\d+\.\d+$') {
    throw "非法版本号: $Version"
}

if (-not [System.IO.Path]::IsPathRooted($OutputDir)) {
    $OutputDir = Join-Path $root $OutputDir
}
if (-not (Test-Path -LiteralPath $OutputDir)) {
    New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null
}

# 解析 official scrcpy 版本
[System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12
if ($ScrcpyVersion -eq 'latest') {
    Write-Output '正在查询 Genymobile/scrcpy 最新正式版...'
    $headers = @{ 'User-Agent' = 'scrcpy-launcher-builder' }
    $rel = Invoke-RestMethod -Uri 'https://api.github.com/repos/Genymobile/scrcpy/releases/latest' -Headers $headers
    $tag = [string]$rel.tag_name
    if ($tag -match '^v?(.+)$') { $ScrcpyVersion = $Matches[1] }
}
if ($ScrcpyVersion -notmatch '^\d+\.\d+(\.\d+)?$') {
    throw "非法 scrcpy 版本号: $ScrcpyVersion"
}
$scrcpyVerClean = $ScrcpyVersion.TrimStart('v')
Write-Output ("=== build-release: scrcpy-launcher v{0} (scrcpy v{1}) ===" -f $Version, $scrcpyVerClean)

$stageBase = Join-Path $OutputDir ('staging-' + $PID)
$workTmp = Join-Path $OutputDir ('work-' + $PID)
$pkgRoot = Join-Path $stageBase 'scrcpy-launcher'
$binScrcpy = Join-Path $pkgRoot 'bin\scrcpy'

try {
    New-Item -ItemType Directory -Path $binScrcpy -Force | Out-Null
    New-Item -ItemType Directory -Path $workTmp -Force | Out-Null

    # 1. 复制项目源码与资源
    foreach ($dir in @('src', 'assets')) {
        Copy-Item -LiteralPath (Join-Path $root $dir) -Destination (Join-Path $pkgRoot $dir) -Recurse -Force
    }
    $pkgScripts = Join-Path $pkgRoot 'scripts'
    New-Item -ItemType Directory -Path $pkgScripts -Force | Out-Null
    foreach ($sf in @('install-shortcuts.ps1', 'doctor.ps1', 'launch.vbs')) {
        $srcSf = Join-Path $root ('scripts\' + $sf)
        if (-not (Test-Path -LiteralPath $srcSf -PathType Leaf)) {
            throw "缺少发布所需脚本: scripts\$sf"
        }
        Copy-Item -LiteralPath $srcSf -Destination (Join-Path $pkgScripts $sf) -Force
    }
    # README 内引用的界面预览与演示图一并打包，避免包内文档图片失效
    $pkgDocs = Join-Path $pkgRoot 'docs'
    $docsImages = Join-Path $root 'docs\images'
    if (-not (Test-Path -LiteralPath $docsImages -PathType Container)) {
        throw '缺少 docs\images 目录，无法生成包含文档图片的发布包'
    }
    New-Item -ItemType Directory -Path $pkgDocs -Force | Out-Null
    Copy-Item -LiteralPath $docsImages -Destination $pkgDocs -Recurse -Force
    # 第三方完整许可文本一并打包，满足 Apache-2.0 / LGPL-2.1 / zlib 分发要求
    $licensesSrc = Join-Path $root 'licenses'
    if (-not (Test-Path -LiteralPath $licensesSrc -PathType Container)) {
        throw '缺少 licenses 目录，无法生成包含完整第三方许可文本的发布包'
    }
    Copy-Item -LiteralPath $licensesSrc -Destination $pkgRoot -Recurse -Force
    foreach ($rf in @('install-shortcuts.cmd', 'config.example.json', 'README.md', 'README.zh-CN.md', 'CHANGELOG.md', 'VERSION', 'LICENSE', 'THIRD_PARTY_NOTICES.md')) {
        $srcRf = Join-Path $root $rf
        if (-not (Test-Path -LiteralPath $srcRf -PathType Leaf)) {
            throw "缺少发布所需文件: $rf"
        }
        Copy-Item -LiteralPath $srcRf -Destination (Join-Path $pkgRoot $rf) -Force
    }

    # 2. 准备官方 scrcpy-win64
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    if ($ScrcpyDir) {
        if (-not (Test-Path -LiteralPath $ScrcpyDir)) { throw "指定的 ScrcpyDir 不存在: $ScrcpyDir" }
        Write-Output ("从本地目录复制 scrcpy: " + $ScrcpyDir)
        Copy-Item -Path (Join-Path $ScrcpyDir '*') -Destination $binScrcpy -Recurse -Force
    } else {
        $zipPath = $ScrcpyZip
        if (-not $zipPath) {
            $cacheDir = Join-Path $OutputDir 'cache'
            if (-not (Test-Path -LiteralPath $cacheDir)) { New-Item -ItemType Directory -Path $cacheDir -Force | Out-Null }
            $zipName = "scrcpy-win64-v$scrcpyVerClean.zip"
            $zipPath = Join-Path $cacheDir $zipName
            if (-not (Test-Path -LiteralPath $zipPath)) {
                $url = "https://github.com/Genymobile/scrcpy/releases/download/v$scrcpyVerClean/$zipName"
                Write-Output ("正在下载官方 scrcpy: " + $url)
                $tmpZip = $zipPath + '.' + $PID + '.tmp'
                try {
                    Invoke-WebRequest -Uri $url -OutFile $tmpZip -UseBasicParsing
                    Move-Item -LiteralPath $tmpZip -Destination $zipPath -Force
                } finally {
                    if (Test-Path -LiteralPath $tmpZip) { Remove-Item -LiteralPath $tmpZip -Force -ErrorAction SilentlyContinue }
                }
            } else {
                Write-Output ("复用已缓存的官方 scrcpy: " + $zipPath)
            }
            $sumsName = "SHA256SUMS-v$scrcpyVerClean.txt"
            $sumsPath = Join-Path $cacheDir $sumsName
            if (-not (Test-Path -LiteralPath $sumsPath)) {
                $sumsUrl = "https://github.com/Genymobile/scrcpy/releases/download/v$scrcpyVerClean/SHA256SUMS.txt"
                Write-Output ("正在下载官方校验文件: " + $sumsUrl)
                $tmpSums = $sumsPath + '.' + $PID + '.tmp'
                try {
                    Invoke-WebRequest -Uri $sumsUrl -OutFile $tmpSums -UseBasicParsing
                    Move-Item -LiteralPath $tmpSums -Destination $sumsPath -Force
                } finally {
                    if (Test-Path -LiteralPath $tmpSums) { Remove-Item -LiteralPath $tmpSums -Force -ErrorAction SilentlyContinue }
                }
            }
            $expectedHash = ''
            foreach ($line in [System.IO.File]::ReadAllLines($sumsPath, [System.Text.Encoding]::UTF8)) {
                if ($line -match '(?i)^\s*([0-9a-f]{64})\s+\*?([^\s]+)\s*$') {
                    if ($Matches[2] -eq $zipName) {
                        $expectedHash = $Matches[1].ToLower()
                        break
                    }
                }
            }
            if (-not $expectedHash) {
                Remove-Item -LiteralPath $sumsPath -Force -ErrorAction SilentlyContinue
                throw ("在 SHA256SUMS.txt 中未找到 {0} 的校验值" -f $zipName)
            }
            $actualHash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLower()
            if ($actualHash -ne $expectedHash) {
                Remove-Item -LiteralPath $zipPath -Force -ErrorAction SilentlyContinue
                throw ("官方 scrcpy SHA256 校验失败: {0} (expected={1}, actual={2})" -f $zipName, $expectedHash, $actualHash)
            }
            Write-Output ("OK 校验官方 scrcpy SHA256: " + $actualHash)
        }
        if (-not (Test-Path -LiteralPath $zipPath)) { throw "未找到 scrcpy 压缩包: $zipPath" }
        $extractDir = Join-Path $workTmp 'scrcpy-extract'
        [System.IO.Compression.ZipFile]::ExtractToDirectory($zipPath, $extractDir)
        $inner = @(Get-ChildItem -LiteralPath $extractDir)
        $srcScrcpyRoot = if ($inner.Count -eq 1 -and $inner[0].PSIsContainer) { $inner[0].FullName } else { $extractDir }
        Copy-Item -Path (Join-Path $srcScrcpyRoot '*') -Destination $binScrcpy -Recurse -Force
    }

    if (-not (Test-Path -LiteralPath (Join-Path $binScrcpy 'scrcpy.exe'))) {
        throw "bin\scrcpy 缺少 scrcpy.exe"
    }
    if (-not (Test-Path -LiteralPath (Join-Path $binScrcpy 'adb.exe'))) {
        throw "bin\scrcpy 缺少 adb.exe"
    }

    # 3. 编译根目录极简启动器 scrcpy-launcher.exe（带图标，双击即用）
    $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
    if (-not (Test-Path -LiteralPath $csc)) {
        $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe'
    }
    if (-not (Test-Path -LiteralPath $csc)) {
        throw "未找到 .NET Framework csc.exe"
    }

    $csSource = @"
using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Threading;

[assembly: AssemblyTitle("scrcpy-launcher")]
[assembly: AssemblyProduct("scrcpy-launcher")]
[assembly: AssemblyVersion("$Version.0")]
[assembly: AssemblyFileVersion("$Version.0")]

public static class PortableLauncher {
    [DllImport("user32.dll")]
    private static extern bool AllowSetForegroundWindow(uint dwProcessId);

    [STAThread]
    public static int Main(string[] args) {
        string baseDir = AppDomain.CurrentDomain.BaseDirectory;
        string chooserPath = Path.Combine(baseDir, @"src\app-chooser.ps1");
        bool startHidden = false;
        if (args != null) {
            for (int i = 0; i < args.Length; i++) {
                if (string.Equals(args[i], "-StartHidden", StringComparison.OrdinalIgnoreCase)) {
                    startHidden = true;
                } else if (!args[i].StartsWith("-") && File.Exists(args[i])) {
                    chooserPath = args[i];
                }
            }
        }
        try {
            using (EventWaitHandle ev = EventWaitHandle.OpenExisting("scrcpy-launcher-chooser-show")) {
                if (!startHidden) {
                    try { AllowSetForegroundWindow(unchecked((uint)-1)); } catch {}
                    ev.Set();
                }
                return 0;
            }
        } catch (WaitHandleCannotBeOpenedException) {
        } catch {
        }
        if (!File.Exists(chooserPath)) return 1;
        string psExe = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.System),
            @"WindowsPowerShell\v1.0\powershell.exe"
        );
        string psArgs = "-NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File \"" + chooserPath + "\"";
        if (startHidden) psArgs += " -StartHidden";
        ProcessStartInfo psi = new ProcessStartInfo();
        psi.FileName = psExe;
        psi.Arguments = psArgs;
        psi.UseShellExecute = false;
        psi.CreateNoWindow = true;
        psi.WorkingDirectory = baseDir;
        try {
            Process.Start(psi);
            return 0;
        } catch {
            return 1;
        }
    }
}
"@
    $csPath = Join-Path $workTmp 'PortableLauncher.cs'
    $outExe = Join-Path $pkgRoot 'scrcpy-launcher.exe'
    $iconFile = Join-Path $root 'assets\icons\launcher.ico'
    [System.IO.File]::WriteAllText($csPath, $csSource, (New-Object System.Text.UTF8Encoding($false)))

    $cscArgs = @('/nologo', '/target:winexe', '/optimize+', ('/out:' + $outExe), '/r:System.dll')
    if (Test-Path -LiteralPath $iconFile) {
        $cscArgs += ('/win32icon:' + $iconFile)
    }
    $cscArgs += $csPath
    $cscOut = & $csc @cscArgs 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $outExe)) {
        throw ("编译 scrcpy-launcher.exe 失败: " + $cscOut)
    }
    Write-Output ('OK 编译入口: ' + $outExe)

    # 4. 预置便携版默认 config.json（相对路径，移动目录不失效）
    $portableCfg = [ordered]@{
        scrcpy           = 'bin\scrcpy\scrcpy.exe'
        adb              = 'bin\scrcpy\adb.exe'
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
    $cfgJson = ($portableCfg | ConvertTo-Json -Depth 6) + "`r`n"
    [System.IO.File]::WriteAllText((Join-Path $pkgRoot 'config.json'), $cfgJson, (New-Object System.Text.UTF8Encoding($false)))

    # 5. 打包 ZIP 与 SHA256
    $outZipName = "scrcpy-launcher-v$Version-win64.zip"
    $outZip = Join-Path $OutputDir $outZipName
    if (Test-Path -LiteralPath $outZip) { Remove-Item -LiteralPath $outZip -Force }
    [System.IO.Compression.ZipFile]::CreateFromDirectory($stageBase, $outZip, [System.IO.Compression.CompressionLevel]::Optimal, $false)

    $hash = (Get-FileHash -LiteralPath $outZip -Algorithm SHA256).Hash.ToLower()
    $shaFile = $outZip + '.sha256'
    [System.IO.File]::WriteAllText($shaFile, ("{0}  {1}`r`n" -f $hash, $outZipName), (New-Object System.Text.UTF8Encoding($false)))

    $sizeMb = [Math]::Round(((Get-Item -LiteralPath $outZip).Length / 1MB), 2)
    Write-Output ("OK 打包完成: {0} ({1} MB)" -f $outZip, $sizeMb)
    Write-Output ("OK SHA256  : {0}" -f $hash)
} finally {
    if (Test-Path -LiteralPath $stageBase) {
        Remove-Item -LiteralPath $stageBase -Recurse -Force -ErrorAction SilentlyContinue
    }
    if (Test-Path -LiteralPath $workTmp) {
        Remove-Item -LiteralPath $workTmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

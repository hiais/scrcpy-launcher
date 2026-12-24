param([switch]$WithStartup)

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'src\lib\core.ps1')

$cfgPath = Join-Path $root 'config.json'
$pathDirs = @()
if ($env:PATH) { $pathDirs = @($env:PATH -split ';') }
if (-not (Test-Path -LiteralPath $cfgPath)) {
    [void](Initialize-AppConfigIfMissing -ConfigFile $cfgPath -RootDir $root -SearchDirs $pathDirs)
    Write-Output ('CREATED ' + $cfgPath)
}
$cfg = Get-AppConfig -Path $cfgPath
$uiLang = if ($cfg.Loaded) { Resolve-UiLanguage -ConfiguredLanguage $cfg.Language } else { Resolve-UiLanguage -ConfiguredLanguage 'auto' }
if (-not $cfg.Loaded) {
    $msg = if ($uiLang -eq 'zh') { "配置文件解析失败: $($cfg.Error)" } else { "Failed to parse config.json: $($cfg.Error)" }
    throw $msg
}

$resolved = Resolve-ToolPaths -RootDir $root -ConfiguredScrcpy $cfg.Scrcpy -ConfiguredAdb $cfg.Adb -SearchDirs $pathDirs
$scrcpyExe = [string]$resolved.Scrcpy
$adbExe = [string]$resolved.Adb
$chooser = Join-Path $root 'src\app-chooser.ps1'
$launcherVbs = Join-Path $root 'scripts\launch.vbs'
$portableExe = Join-Path $root 'scrcpy-launcher.exe'
$iconDir = Join-Path $root 'assets\icons'
$iconCacheDir = Join-Path $env:LOCALAPPDATA 'scrcpy-launcher\icons'
$binCacheDir = Join-Path $env:LOCALAPPDATA 'scrcpy-launcher\bin'
$shortcutDir = Join-Path $root 'shortcuts'
$desktop = [Environment]::GetFolderPath('Desktop')
$startupDir = [Environment]::GetFolderPath('Startup')

if (-not (Test-Path -LiteralPath $chooser)) {
    throw $(if ($uiLang -eq 'zh') { "未找到脚本: $chooser" } else { "Script not found: $chooser" })
}
if (-not (Test-Path -LiteralPath $launcherVbs)) {
    throw $(if ($uiLang -eq 'zh') { "未找到启动包装脚本: $launcherVbs" } else { "Launcher wrapper not found: $launcherVbs" })
}
if (-not $scrcpyExe -or -not (Test-Path -LiteralPath $scrcpyExe)) {
    throw $(if ($uiLang -eq 'zh') { "未找到 scrcpy.exe（请下载官方便携包，或在 config.json 中配置 scrcpy 路径，或将其加入系统 PATH）" } else { "scrcpy.exe not found (use the portable release, set 'scrcpy' in config.json, or add it to PATH)" })
}
if (-not $adbExe -or -not (Test-Path -LiteralPath $adbExe)) {
    throw $(if ($uiLang -eq 'zh') { "未找到 adb.exe（请确保与 scrcpy 同目录存在 adb.exe，或在 config.json 中配置 adb 路径）" } else { "adb.exe not found (keep adb.exe alongside scrcpy.exe, or set 'adb' in config.json)" })
}
if (-not (Test-Path -LiteralPath $iconDir)) {
    throw $(if ($uiLang -eq 'zh') { "未找到图标目录: $iconDir" } else { "Icon directory not found: $iconDir" })
}

$wscriptExe = Join-Path $env:SystemRoot 'System32\wscript.exe'

# 快捷方式图标复制到带内容哈希的缓存路径，避免 Explorer 按旧路径缓存导致图标不更新
$srcIcon = Join-Path $iconDir 'launcher.ico'
if (-not (Test-Path -LiteralPath $srcIcon)) {
    throw $(if ($uiLang -eq 'zh') { "缺少图标: $srcIcon" } else { "Missing icon: $srcIcon" })
}
if (-not (Test-Path -LiteralPath $iconCacheDir)) { New-Item -ItemType Directory -Path $iconCacheDir -Force | Out-Null }
$iconHash = (Get-FileHash -LiteralPath $srcIcon -Algorithm SHA1).Hash.Substring(0, 10).ToLower()
$shortcutIcon = Join-Path $iconCacheDir ("launcher-$iconHash.ico")
if (-not (Test-Path -LiteralPath $shortcutIcon)) {
    Copy-Item -LiteralPath $srcIcon -Destination $shortcutIcon -Force
    Get-ChildItem -LiteralPath $iconCacheDir -Filter 'launcher-*.ico' -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -ne $shortcutIcon } |
        Remove-Item -Force -ErrorAction SilentlyContinue
}

# 用系统自带 .NET 编译器按源码哈希生成极简 winexe 启动器（不入仓库、零外部依赖）：
# 目标脚本路径在编译期固化进常量，避免沦为任意 .ps1 代理执行入口；
# 已有常驻实例时直接 EventWaitHandle.Set()（~30ms 唤醒，绕开 wscript + powershell 启动开销），
# 无常驻实例时再拉起隐藏 powershell 执行 app-chooser.ps1。
$chooserCs = $chooser.Replace('"', '""')
$shimSource = @"
using System;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;

[assembly: DefaultDllImportSearchPaths(DllImportSearchPath.System32)]

public static class LauncherShim {
    private const string ChooserPath = @"$chooserCs";

    [DllImport("user32.dll")]
    private static extern bool AllowSetForegroundWindow(uint dwProcessId);

    [STAThread]
    public static int Main(string[] args) {
        bool startHidden = false;
        if (args != null) {
            for (int i = 0; i < args.Length; i++) {
                if (string.Equals(args[i], "-StartHidden", StringComparison.OrdinalIgnoreCase)) {
                    startHidden = true;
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
        if (!File.Exists(ChooserPath)) return 1;
        string psExe = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.System),
            @"WindowsPowerShell\v1.0\powershell.exe"
        );
        string psArgs = "-NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File \"" + ChooserPath + "\"";
        if (startHidden) psArgs += " -StartHidden";
        ProcessStartInfo psi = new ProcessStartInfo();
        psi.FileName = psExe;
        psi.Arguments = psArgs;
        psi.UseShellExecute = false;
        psi.CreateNoWindow = true;
        psi.WorkingDirectory = Path.GetDirectoryName(Path.GetDirectoryName(ChooserPath));
        try {
            Process.Start(psi);
            return 0;
        } catch {
            return 1;
        }
    }
}
"@

$isElevated = $false
try {
    $wp = New-Object System.Security.Principal.WindowsPrincipal([System.Security.Principal.WindowsIdentity]::GetCurrent())
    $isElevated = $wp.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
} catch {}

$usePortableExe = Test-Path -LiteralPath $portableExe
$useShim = $false
$shimExe = $null
if (-not $usePortableExe -and -not $isElevated) {
    try {
        if (-not (Test-Path -LiteralPath $binCacheDir)) { New-Item -ItemType Directory -Path $binCacheDir -Force | Out-Null }
        $shaShim = [System.Security.Cryptography.SHA1]::Create()
        try {
            $shimHash = ([BitConverter]::ToString($shaShim.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($shimSource)))).Replace('-', '').Substring(0, 10).ToLower()
        } finally {
            $shaShim.Dispose()
        }
        $shimExe = Join-Path $binCacheDir ("launcher-shim-$shimHash.exe")
        $tmpShim = Join-Path $binCacheDir ("launcher-shim-$shimHash-$PID.exe")
        try {
            Add-Type -TypeDefinition $shimSource -ReferencedAssemblies @('System.dll') -OutputAssembly $tmpShim -OutputType WindowsApplication -ErrorAction Stop
            Move-Item -LiteralPath $tmpShim -Destination $shimExe -Force -ErrorAction Stop
        } finally {
            if (Test-Path -LiteralPath $tmpShim) { Remove-Item -LiteralPath $tmpShim -Force -ErrorAction SilentlyContinue }
        }
        Get-ChildItem -LiteralPath $binCacheDir -Filter 'launcher-shim-*.exe' -ErrorAction SilentlyContinue |
            Where-Object { $_.FullName -ne $shimExe } |
            Remove-Item -Force -ErrorAction SilentlyContinue
        if (Test-Path -LiteralPath $shimExe) { $useShim = $true }
    } catch {
        Write-Output ('WARN shim build failed, fallback to launch.vbs: ' + $_.Exception.Message)
    }
}

if ($usePortableExe) {
    $launchTarget = $portableExe
    $launchArgsMain = ''
    $launchArgsTray = '-StartHidden'
} elseif ($useShim) {
    $launchTarget = $shimExe
    $launchArgsMain = ''
    $launchArgsTray = '-StartHidden'
} else {
    $launchTarget = $wscriptExe
    $launchArgsMain = '"' + $launcherVbs + '"'
    $launchArgsTray = '"' + $launcherVbs + '" -StartHidden'
}

$shortcutDesc = if ($uiLang -eq 'zh') { 'scrcpy-launcher：手机整屏/单应用投屏' } else { 'scrcpy-launcher: Android screen & single-app mirroring' }
$startupDesc = if ($uiLang -eq 'zh') { 'scrcpy-launcher：登录后静默常驻托盘，双击桌面快捷方式快速唤醒' } else { 'scrcpy-launcher: Start silently in system tray on login' }

$defs = @(
    @{
        Name = 'scrcpy-launcher.lnk'
        Target = $launchTarget
        Args = $launchArgsMain
        WorkDir = $root
        Icon = $shortcutIcon
        Desc = $shortcutDesc
    }
)

if (-not (Test-Path -LiteralPath $shortcutDir)) { New-Item -ItemType Directory -Path $shortcutDir -Force | Out-Null }
$ws = New-Object -ComObject WScript.Shell
foreach ($d in $defs) {
    if (-not (Test-Path -LiteralPath $d.Icon)) {
        throw $(if ($uiLang -eq 'zh') { "缺少图标: $($d.Icon)" } else { "Missing icon: $($d.Icon)" })
    }
    foreach ($dir in @($shortcutDir, $desktop)) {
        $p = Join-Path $dir $d.Name
        $lnk = $ws.CreateShortcut($p)
        $lnk.TargetPath = $d.Target
        $lnk.Arguments = $d.Args
        $lnk.WorkingDirectory = $d.WorkDir
        $lnk.IconLocation = $d.Icon + ',0'
        $lnk.Description = $d.Desc
        $lnk.Save()
    }
    Write-Output ('OK ' + $d.Name)
}

# 可选：登录后静默常驻托盘（传入 -WithStartup 时启用）
if ($WithStartup -and $startupDir) {
    $startupPath = Join-Path $startupDir 'scrcpy-launcher-tray.lnk'
    $lnkStartup = $ws.CreateShortcut($startupPath)
    $lnkStartup.TargetPath = $launchTarget
    $lnkStartup.Arguments = $launchArgsTray
    $lnkStartup.WorkingDirectory = $root
    $lnkStartup.IconLocation = $shortcutIcon + ',0'
    $lnkStartup.Description = $startupDesc
    $lnkStartup.Save()
    Write-Output ('OK startup ' + $startupPath)
}
try {
    if (-not ('ShellNotify' -as [type])) {
        Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
[assembly: DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
public static class ShellNotify {
    [DllImport("shell32.dll")]
    public static extern void SHChangeNotify(int wEventId, uint uFlags, IntPtr dwItem1, IntPtr dwItem2);
}
"@
    }
    [ShellNotify]::SHChangeNotify(0x08000000, 0, [IntPtr]::Zero, [IntPtr]::Zero)
} catch {}
Write-Output ('done -> ' + $shortcutDir + ' ; desktop=' + $desktop)

@echo off
setlocal
cd /d "%~dp0"
set "APP_ROOT=%~dp0"
set "PS_EXE=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if not exist "%~dp0src\app-chooser.ps1" (
    echo Error: src\app-chooser.ps1 not found. Extract the full ZIP into its own folder first.
    pause
    exit /b 1
)
echo Unblocking downloaded files...
"%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -Command "foreach ($rel in @('scrcpy-launcher.exe','install-shortcuts.cmd')) { $p = Join-Path $env:APP_ROOT $rel; if (Test-Path -LiteralPath $p -PathType Leaf) { Unblock-File -LiteralPath $p -ErrorAction SilentlyContinue } }; foreach ($dir in @('src','scripts','bin\scrcpy','assets','docs','licenses')) { $d = Join-Path $env:APP_ROOT $dir; if (Test-Path -LiteralPath $d -PathType Container) { Get-ChildItem -LiteralPath $d -Recurse -File -ErrorAction SilentlyContinue | Unblock-File -ErrorAction SilentlyContinue } }"
echo Creating desktop shortcut...
"%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\install-shortcuts.ps1" %*
if errorlevel 1 (
    echo.
    echo Failed to create shortcut. See error above.
    pause
    exit /b 1
)
echo.
echo Done! Desktop shortcut "scrcpy-launcher" created.
echo Tip: Run "install-shortcuts.cmd -WithStartup" to also enable tray auto-start on login.
pause

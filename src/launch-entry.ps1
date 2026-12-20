param([switch]$StartHidden)

# 轻量入口：已有选择器常驻时只做一次事件唤醒（免去加载 WinForms / 编译 C# 的开销）；
# 没有常驻实例时再在同一进程内执行完整的选择器脚本。
$ErrorActionPreference = 'SilentlyContinue'

$woke = $false
try {
    $ev = [System.Threading.EventWaitHandle]::OpenExisting('scrcpy-launcher-chooser-show')
    try {
        if (-not $StartHidden) { [void]$ev.Set() }
        $woke = $true
    } finally {
        $ev.Dispose()
    }
} catch { }

if ($woke) { exit 0 }

$chooser = Join-Path $PSScriptRoot 'app-chooser.ps1'
if (-not (Test-Path -LiteralPath $chooser)) { exit 1 }
if ($StartHidden) {
    & $chooser -StartHidden
} else {
    & $chooser
}
exit 0

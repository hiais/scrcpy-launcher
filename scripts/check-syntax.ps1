#requires -Version 5.1
# 共享校验：所有 .ps1 必须是 UTF-8 with BOM 且可通过 PowerShell 语法解析。
# 供 CI / Release 工作流调用；也可本地执行。
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$files = @(Get-ChildItem -LiteralPath $root -Recurse -Filter '*.ps1' -File | Where-Object { $_.FullName -notmatch '\\\.git\\' })
$failed = 0

foreach ($f in $files) {
    $bytes = [System.IO.File]::ReadAllBytes($f.FullName)
    if (-not ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)) {
        Write-Output ("[FAIL] Missing UTF-8 BOM: {0}" -f $f.FullName)
        $failed++
    }
    $tokens = $null
    $err = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tokens, [ref]$err)
    if ($err -and $err.Count -gt 0) {
        foreach ($e in $err) {
            Write-Output ("[FAIL] {0}:L{1} {2}" -f $f.Name, $e.Extent.StartLineNumber, $e.Message)
        }
        $failed++
    }
}

if ($failed -gt 0) {
    Write-Output ("[FAIL] PowerShell syntax/BOM check failed ({0} error(s))" -f $failed)
    exit 1
}
Write-Output ("[OK  ] {0} 个 .ps1 语法与 UTF-8 BOM 检查通过" -f $files.Count)
exit 0

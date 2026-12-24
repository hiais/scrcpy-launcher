#requires -Version 5.1
# 下载固定版本的 actionlint（校验 SHA256）并检查 .github\workflows 下的全部 workflow。
# 供 CI / Release 工作流调用；需要网络，不参与零依赖单元测试。
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$ver = '1.7.12'
$zipName = "actionlint_${ver}_windows_amd64.zip"
$expected = '6e7241b51e6817ea6a047693d8e6fed13b31819c9a0dd6c5a726e1592d22f6e9'
$baseTmp = if ($env:RUNNER_TEMP) { $env:RUNNER_TEMP } else { [System.IO.Path]::GetTempPath() }
$dir = Join-Path $baseTmp "actionlint-$ver-$PID"
New-Item -ItemType Directory -Path $dir -Force | Out-Null
$code = 1

try {
    [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12
    $zip = Join-Path $dir $zipName
    Invoke-WebRequest -Uri "https://github.com/rhysd/actionlint/releases/download/v$ver/$zipName" -OutFile $zip -UseBasicParsing
    $actual = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actual -ne $expected) { throw "actionlint SHA256 mismatch: expected $expected, got $actual" }
    Expand-Archive -LiteralPath $zip -DestinationPath $dir -Force
    $wfDir = Join-Path $root '.github\workflows'
    $wf = @(Get-ChildItem -LiteralPath $wfDir -File | Where-Object { $_.Extension -in '.yml', '.yaml' } | ForEach-Object { $_.FullName })
    if ($wf.Count -eq 0) { throw 'No workflow files found' }
    & (Join-Path $dir 'actionlint.exe') -color $wf
    $code = $LASTEXITCODE
} finally {
    Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
}

if ($code -ne 0) { exit $code }
exit 0

#requires -Version 5.1
# 共享校验：VERSION 格式、CHANGELOG 版本标题，以及（在 GitHub tag 上下文或传入 -Tag 时）tag 一致性。
# 供 CI / Release 工作流与 verify.ps1 调用。
param(
    [string]$Tag = ''
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not $Tag -and $env:GITHUB_REF_TYPE -eq 'tag' -and $env:GITHUB_REF_NAME) {
    $Tag = [string]$env:GITHUB_REF_NAME
}

$verFile = Join-Path $root 'VERSION'
$clFile = Join-Path $root 'CHANGELOG.md'
if (-not (Test-Path -LiteralPath $verFile -PathType Leaf)) {
    Write-Output '[FAIL] 缺少 VERSION 文件'
    exit 1
}
if (-not (Test-Path -LiteralPath $clFile -PathType Leaf)) {
    Write-Output '[FAIL] 缺少 CHANGELOG.md 文件'
    exit 1
}

$ver = ([System.IO.File]::ReadAllText($verFile, [System.Text.Encoding]::UTF8)).Trim()
if ($ver -notmatch '^\d+\.\d+\.\d+$') {
    Write-Output ("[FAIL] VERSION 格式非法: [{0}]（应为 x.y.z）" -f $ver)
    exit 1
}

if ($Tag) {
    if ($Tag -match '^v(.+)$') {
        if ($Matches[1] -ne $ver) {
            Write-Output ("[FAIL] tag {0} 与 VERSION {1} 不一致" -f $Tag, $ver)
            exit 1
        }
    } else {
        Write-Output ("[FAIL] tag 格式非法: [{0}]（应为 vx.y.z）" -f $Tag)
        exit 1
    }
}

$cl = [System.IO.File]::ReadAllText($clFile, [System.Text.Encoding]::UTF8)
if ($cl -notmatch ('(?m)^##\s+\[' + [regex]::Escape($ver) + '\]')) {
    Write-Output ("[FAIL] CHANGELOG.md 未找到 ## [{0}] 标题（发布时把 [未发布] 改为版本号）" -f $ver)
    exit 1
}

if ($Tag) {
    Write-Output ("[OK  ] VERSION {0} 已在 CHANGELOG 中登记，tag {1} 一致" -f $ver, $Tag)
} else {
    Write-Output ("[OK  ] VERSION {0} 已在 CHANGELOG 中登记" -f $ver)
}
exit 0

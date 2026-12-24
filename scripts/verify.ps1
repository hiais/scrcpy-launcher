# verify.ps1 — 改动后一键验证（提交前必跑；不启动投屏、不连手机）
$ErrorActionPreference = 'Continue'

$root = Split-Path -Parent $PSScriptRoot
$failed = 0

Write-Output '=== verify: 1/4 脚本语法、BOM 与工作流固定 ==='
$syntaxScript = Join-Path $PSScriptRoot 'check-syntax.ps1'
if (-not (Test-Path -LiteralPath $syntaxScript -PathType Leaf)) {
    Write-Output '[FAIL] 缺少 scripts\check-syntax.ps1'
    $failed++
} else {
    & powershell -NoProfile -ExecutionPolicy Bypass -File $syntaxScript
    if ($LASTEXITCODE -ne 0) {
        Write-Output '[FAIL] 脚本语法/BOM 检查未通过（scripts\check-syntax.ps1）'
        $failed++
    }
}

$wfDir = Join-Path $root '.github\workflows'
$wfFiles = @(Get-ChildItem -LiteralPath $wfDir -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -in '.yml', '.yaml' })
$unpinned = @()
foreach ($wf in $wfFiles) {
    $wfLines = [System.IO.File]::ReadAllLines($wf.FullName)
    foreach ($line in $wfLines) {
        if ($line -match '^\s*-?\s*uses:\s*([^\s#]+)') {
            $ref = $Matches[1]
            if ($ref -notmatch '@[0-9a-fA-F]{40}$' -and $ref -notmatch '@sha256:[0-9a-fA-F]{64}$') {
                $unpinned += ("{0}: {1}" -f $wf.Name, $ref)
            }
        }
    }
}
if ($wfFiles.Count -eq 0) {
    Write-Output '[FAIL] 未找到 .github\workflows\*.yml'
    $failed++
} elseif ($unpinned.Count -gt 0) {
    Write-Output ("[FAIL] Actions 未固定到 40 位 commit SHA: " + ($unpinned -join '; '))
    $failed++
} else {
    Write-Output ("[OK  ] {0} 个 workflow 的 uses 均固定到 commit SHA" -f $wfFiles.Count)
}

Write-Output '=== verify: 2/4 版本与 CHANGELOG 一致 ==='
$versionScript = Join-Path $PSScriptRoot 'check-version.ps1'
if (-not (Test-Path -LiteralPath $versionScript -PathType Leaf)) {
    Write-Output '[FAIL] 缺少 scripts\check-version.ps1'
    $failed++
} else {
    & powershell -NoProfile -ExecutionPolicy Bypass -File $versionScript
    if ($LASTEXITCODE -ne 0) {
        Write-Output '[FAIL] 版本/CHANGELOG 校验未通过（scripts\check-version.ps1）'
        $failed++
    }
}

Write-Output '=== verify: 3/4 单元测试 ==='
& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'tests\run-tests.ps1')
if ($LASTEXITCODE -ne 0) {
    Write-Output ("[FAIL] 单元测试失败 exit={0}" -f $LASTEXITCODE)
    $failed++
} else {
    Write-Output '[OK  ] 单元测试通过'
}

Write-Output '=== verify: 4/4 环境体检（doctor -NoProbe，只读） ==='
& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'scripts\doctor.ps1') -NoProbe
if ($LASTEXITCODE -ne 0) {
    Write-Output ("[FAIL] doctor 有 FAIL exit={0}" -f $LASTEXITCODE)
    $failed++
} else {
    Write-Output '[OK  ] doctor 无 FAIL'
}

Write-Output ''
if ($failed -gt 0) {
    Write-Output ("=== verify: 失败 {0} 项 ===" -f $failed)
    exit 1
}
Write-Output '=== verify: 全部通过 ==='
exit 0

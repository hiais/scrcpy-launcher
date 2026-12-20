# verify.ps1 — 改动后一键验证（提交前必跑；不启动投屏、不连手机）
$ErrorActionPreference = 'Continue'

$root = Split-Path -Parent $PSScriptRoot
$failed = 0

Write-Output '=== verify: 1/4 脚本语法、BOM 与工作流固定 ==='
$psFiles = @(Get-ChildItem -LiteralPath $root -Recurse -Filter '*.ps1' -File | Where-Object { $_.FullName -notmatch '\\\.git\\' })
$bomMissing = @()
$parseErrors = 0
foreach ($f in $psFiles) {
    $bytes = [System.IO.File]::ReadAllBytes($f.FullName)
    $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
    if (-not $hasBom) { $bomMissing += $f.FullName }
    $tokens = $null
    $err = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tokens, [ref]$err)
    if ($err -and $err.Count -gt 0) {
        $parseErrors++
        foreach ($e in $err) {
            Write-Output ("  PARSE FAIL {0}:L{1} {2}" -f $f.Name, $e.Extent.StartLineNumber, $e.Message)
        }
    }
}
if ($parseErrors -gt 0) {
    Write-Output ("[FAIL] 语法错误 {0} 个" -f $parseErrors)
    $failed++
} else {
    Write-Output ("[OK  ] {0} 个 .ps1 语法通过" -f $psFiles.Count)
}
if ($bomMissing.Count -gt 0) {
    $names = @($bomMissing | ForEach-Object { Split-Path $_ -Leaf })
    Write-Output ("[FAIL] 缺少 UTF-8 BOM: " + ($names -join ', '))
    $failed++
} else {
    Write-Output '[OK  ] 全部 .ps1 为 UTF-8 with BOM'
}

$wfDir = Join-Path $root '.github\workflows'
$wfFiles = @(Get-ChildItem -LiteralPath $wfDir -Filter '*.yml' -File -ErrorAction SilentlyContinue)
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
$versionFile = Join-Path $root 'VERSION'
$changelogFile = Join-Path $root 'CHANGELOG.md'
if (-not (Test-Path -LiteralPath $versionFile)) {
    Write-Output '[FAIL] 缺少 VERSION'
    $failed++
} elseif (-not (Test-Path -LiteralPath $changelogFile)) {
    Write-Output '[FAIL] 缺少 CHANGELOG.md'
    $failed++
} else {
    $ver = ([System.IO.File]::ReadAllText($versionFile, [System.Text.Encoding]::UTF8)).Trim()
    if ($ver -notmatch '^\d+\.\d+\.\d+$') {
        Write-Output ("[FAIL] VERSION 格式非法: [{0}]（应为 x.y.z）" -f $ver)
        $failed++
    } else {
        $cl = [System.IO.File]::ReadAllText($changelogFile, [System.Text.Encoding]::UTF8)
        if ($cl -match ('(?m)^##\s+\[' + [regex]::Escape($ver) + '\]')) {
            Write-Output ("[OK  ] VERSION {0} 已在 CHANGELOG 中登记" -f $ver)
        } else {
            Write-Output ("[FAIL] CHANGELOG 未找到 ## [{0}] 标题（发布时把 [未发布] 改为版本号）" -f $ver)
            $failed++
        }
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

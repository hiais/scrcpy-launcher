#requires -Version 5.1
# 共享打包冒烟：用 mock scrcpy 目录运行 build-release.ps1，校验便携 ZIP 结构与关键条目。
# 供 CI / Release 工作流调用。
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Add-Type -AssemblyName System.IO.Compression.FileSystem
$tmpRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('scrcpy-pkg-smoke-' + $PID)
$mockDir = Join-Path $tmpRoot 'mock\scrcpy-win64-v5.1'
$mockZip = Join-Path $tmpRoot 'scrcpy-win64-v5.1.zip'
$outDir = Join-Path $tmpRoot 'dist'

try {
    New-Item -ItemType Directory -Path $mockDir -Force | Out-Null
    New-Item -ItemType Directory -Path $outDir -Force | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $mockDir 'scrcpy.exe'), 'mock-scrcpy')
    [System.IO.File]::WriteAllText((Join-Path $mockDir 'adb.exe'), 'mock-adb')
    [System.IO.File]::WriteAllText((Join-Path $mockDir 'LICENSE.txt'), 'Apache-2.0')
    [System.IO.Compression.ZipFile]::CreateFromDirectory((Join-Path $tmpRoot 'mock'), $mockZip)

    powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'build-release.ps1') -ScrcpyZip $mockZip -OutputDir $outDir
    if ($LASTEXITCODE -ne 0) { throw "build-release.ps1 exited with $LASTEXITCODE" }

    $zips = @(Get-ChildItem -LiteralPath $outDir -Filter '*.zip' -File)
    $shas = @(Get-ChildItem -LiteralPath $outDir -Filter '*.sha256' -File)
    if ($zips.Count -ne 1 -or $shas.Count -ne 1) {
        throw "Expected 1 zip and 1 sha256 file, got zip=$($zips.Count) sha256=$($shas.Count)"
    }

    $zipHash = (Get-FileHash -LiteralPath $zips[0].FullName -Algorithm SHA256).Hash.ToLowerInvariant()
    $shaText = [System.IO.File]::ReadAllText($shas[0].FullName, [System.Text.Encoding]::UTF8)
    if ($shaText -notmatch ('(?i)^\s*' + [regex]::Escape($zipHash) + '\s+\*?' + [regex]::Escape($zips[0].Name) + '\s*$')) {
        throw "SHA256 file does not match ZIP: $(([string]$shaText).Trim())"
    }

    $archive = [System.IO.Compression.ZipFile]::OpenRead($zips[0].FullName)
    try {
        $names = @($archive.Entries | ForEach-Object { $_.FullName -replace '\\', '/' })
    } finally {
        $archive.Dispose()
    }

    $badEntries = @($names | Where-Object { $_ -notlike 'scrcpy-launcher/*' })
    if ($badEntries.Count -gt 0) {
        throw ("Unexpected top-level entries: " + ($badEntries -join ', '))
    }
    $dirtyEntries = @($names | Where-Object { $_ -match 'scrcpy-extract|PortableLauncher\.cs' })
    if ($dirtyEntries.Count -gt 0) {
        throw ("Dirty build artifacts found in ZIP: " + ($dirtyEntries -join ', '))
    }

    $required = New-Object System.Collections.Generic.List[string]
    foreach ($item in @(
        'scrcpy-launcher/scrcpy-launcher.exe',
        'scrcpy-launcher/bin/scrcpy/scrcpy.exe',
        'scrcpy-launcher/bin/scrcpy/adb.exe',
        'scrcpy-launcher/config.json',
        'scrcpy-launcher/config.example.json',
        'scrcpy-launcher/install-shortcuts.cmd',
        'scrcpy-launcher/README.md',
        'scrcpy-launcher/README.zh-CN.md',
        'scrcpy-launcher/CHANGELOG.md',
        'scrcpy-launcher/VERSION',
        'scrcpy-launcher/LICENSE',
        'scrcpy-launcher/THIRD_PARTY_NOTICES.md',
        'scrcpy-launcher/scripts/install-shortcuts.ps1',
        'scrcpy-launcher/scripts/doctor.ps1',
        'scrcpy-launcher/scripts/launch.vbs'
    )) {
        $required.Add($item)
    }
    foreach ($f in @(Get-ChildItem -LiteralPath (Join-Path $root 'docs\images') -File)) {
        $required.Add('scrcpy-launcher/docs/images/' + $f.Name)
    }
    foreach ($f in @(Get-ChildItem -LiteralPath (Join-Path $root 'licenses') -File)) {
        $required.Add('scrcpy-launcher/licenses/' + $f.Name)
    }
    foreach ($req in $required) {
        if ($names -notcontains $req) { throw "Missing required entry in ZIP: $req" }
    }
    Write-Output ("OK: Portable ZIP smoke test passed (" + $names.Count + " entries).")

    # 负向冒烟：在隔离的临时仓库副本中移除必需资源，build-release 必须失败（fail-closed）
    $negBase = Join-Path $tmpRoot 'neg-base'
    New-Item -ItemType Directory -Path (Join-Path $negBase 'scripts') -Force | Out-Null
    foreach ($d in @('src', 'assets', 'docs', 'licenses')) {
        Copy-Item -LiteralPath (Join-Path $root $d) -Destination (Join-Path $negBase $d) -Recurse -Force
    }
    foreach ($sf in @('build-release.ps1', 'install-shortcuts.ps1', 'doctor.ps1', 'launch.vbs')) {
        Copy-Item -LiteralPath (Join-Path $root ('scripts\' + $sf)) -Destination (Join-Path $negBase ('scripts\' + $sf)) -Force
    }
    foreach ($rf in @('install-shortcuts.cmd', 'config.example.json', 'README.md', 'README.zh-CN.md', 'CHANGELOG.md', 'VERSION', 'LICENSE', 'THIRD_PARTY_NOTICES.md')) {
        Copy-Item -LiteralPath (Join-Path $root $rf) -Destination (Join-Path $negBase $rf) -Force
    }
    $negCases = @(
        @{ Name = 'licenses'; Remove = 'licenses'; Expect = '缺少 licenses 目录' },
        @{ Name = 'docs-images'; Remove = 'docs\images'; Expect = '缺少 docs\images 目录' },
        @{ Name = 'notices'; Remove = 'THIRD_PARTY_NOTICES.md'; Expect = '缺少发布所需文件: THIRD_PARTY_NOTICES.md' }
    )
    $oldEap = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        foreach ($case in $negCases) {
            $caseRoot = Join-Path $tmpRoot ('neg-' + $case.Name)
            $caseOut = Join-Path $tmpRoot ('neg-out-' + $case.Name)
            Copy-Item -LiteralPath $negBase -Destination $caseRoot -Recurse -Force
            New-Item -ItemType Directory -Path $caseOut -Force | Out-Null
            Remove-Item -LiteralPath (Join-Path $caseRoot $case.Remove) -Recurse -Force
            $caseBuild = Join-Path $caseRoot 'scripts\build-release.ps1'
            $caseLog = (& powershell -NoProfile -ExecutionPolicy Bypass -File $caseBuild -ScrcpyZip $mockZip -OutputDir $caseOut 2>&1 | Out-String)
            $caseCode = $LASTEXITCODE
            if ($caseCode -eq 0 -or $caseLog -notmatch [regex]::Escape($case.Expect)) {
                throw "Fail-closed case '$($case.Name)' did not fail as expected (exit=$caseCode): $caseLog"
            }
        }
    } finally {
        $ErrorActionPreference = $oldEap
    }
    Write-Output ("OK: fail-closed packaging checks passed (" + $negCases.Count + " cases).")
} finally {
    if (Test-Path -LiteralPath $tmpRoot) {
        Remove-Item -LiteralPath $tmpRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

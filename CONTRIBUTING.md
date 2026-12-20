# Contributing to scrcpy-launcher

Thanks for your interest in contributing! This is a zero-dependency Windows PowerShell 5.1 + WinForms project, so please keep changes lightweight and compatible with Windows PowerShell 5.1.

## Ground Rules

- **PowerShell 5.1 only**: no `??`, ternary `?:`, `&&`/`||`, or .NET Core-only APIs (such as `ProcessStartInfo.ArgumentList`).
- **UTF-8 with BOM**: every `.ps1` file must be UTF-8 with BOM (`scripts\doctor.ps1` checks this).
- **Pure core logic**: keep `src\lib\core.ps1` free of WinForms, adb/scrcpy calls, and window creation so it stays unit-testable.
- **Keep the stdout protocol**: `-RefreshCache`, `-AutoPick`, and `-DryRun` output is consumed by `launch.vbs` and callers; write logs to files with `Write-AppLog`, never `Write-Output` to stdout.
- **Only close launcher-owned sessions**: never kill arbitrary adb/scrcpy processes; validate recorded sessions (`data\session.json`, PID + scrcpy + startTicks).
- **Do not commit runtime state**: `config.json`, `data/`, logs, shortcuts, `*.tmp`, or personal paths/IP addresses.
- **No new dependencies**: no Pester, extra modules, or bundled executables; the test runner must stay zero-dependency.

See [AGENTS.md](AGENTS.md) for the detailed Chinese developer guide and change map.

## Local Checks

```powershell
# Unit tests only — no phone, GUI, or scrcpy installation required
powershell -NoProfile -ExecutionPolicy Bypass -File tests\run-tests.ps1

# Full pre-commit verification: syntax + BOM, VERSION/CHANGELOG sync, unit tests, doctor -NoProbe
# Note: doctor expects a local scrcpy installation; on a machine without scrcpy use the unit tests above.
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\verify.ps1
```

Please run `scripts\verify.ps1` before opening a pull request if `scrcpy` is available locally; otherwise run the unit tests and mention that in the PR.

## Pull Requests

- Keep each PR focused on one change.
- Add or update unit tests in `tests\run-tests.ps1` for any pure-logic change.
- Add an entry under `## [未发布]` in [CHANGELOG.md](CHANGELOG.md) for user-visible changes.
- Update both [README.md](README.md) and [README.zh-CN.md](README.zh-CN.md) when behavior changes.
- Use commit messages like `feat: ...`, `fix: ...`, `docs: ...`, `chore: ...`.
- For UI/window changes, note which manual smoke tests you performed (open picker, refresh cache, USB full-screen, single app + floating overlay, reconnect app).
- Security issues should be reported privately as described in [SECURITY.md](SECURITY.md), not in public issues or PRs.

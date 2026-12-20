# scrcpy-launcher

English | [简体中文](README.zh-CN.md)

[![CI](https://img.shields.io/github/actions/workflow/status/hiais/scrcpy-launcher/ci.yml?branch=main&style=flat-square&label=CI)](https://github.com/hiais/scrcpy-launcher/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/hiais/scrcpy-launcher?style=flat-square)](https://github.com/hiais/scrcpy-launcher/releases)
[![License: MIT](https://img.shields.io/badge/License-MIT-amber.svg?style=flat-square)](LICENSE)
[![Platform](https://img.shields.io/badge/Platform-Windows%2010%2F11-blue.svg?style=flat-square)](#requirements)

A lightweight, **zero-dependency** Windows desktop launcher for **[scrcpy](https://github.com/Genymobile/scrcpy)** — turn any Android app into a floating, borderless, always-on-top desktop window via scrcpy's virtual display, without Electron bloat.

Built purely with native Windows PowerShell 5.1 + WinForms. Portable ZIP comes with official `scrcpy` & `adb` pre-bundled — extract and double-click to run.

![scrcpy-launcher demo](docs/images/demo-en.gif)

---

## Highlights

- **Single-App Virtual Display & Multi-Window**: Launch any installed Android app in its own independent virtual display (`--new-display --start-app`) without disturbing your phone's main screen. Run multiple app windows side by side (only the first active session forwards audio automatically to avoid overlapping sound).
- **Floating Pill Overlay Bar**: Hover near the top edge of any mirrored window to reveal a translucent dark pill bar (auto-hides on mouse leave, never steals focus):
  - **Drag Handle (`⋮⋮`)**: Move borderless windows freely
  - **Always-on-Top (Pin)**: Toggle window topmost state on the fly
  - **Borderless Compact Mode (PiP)**: In-place toggle between titled window and borderless floating mini-window, with hoverable corner handles for proportional resizing
  - **Quick Size Presets**: Cycle between original / 960px / 1280px height
  - **One-Click Screenshot**: Capture client area (no title bar/borders), save to `data\screenshots\`, and copy to clipboard
  - **Right-Click Menu**: Switch stream quality presets (*Smooth Video 60fps H.265* / *Low Latency 60fps H.264* / *Bandwidth Saver 30fps H.265*), reconnect in place, or close the session
- **Smart App Picker**: Dual-pane launcher with instant search, pinned apps (right-click to pin/unpin), automatic sorting by 24-hour Android usage frequency (`dumpsys usagestats`), and local caching for instant startup.
- **Seamless Wireless & Anti-Sleep**: One-click `adb tcpip 5555` setup from USB, automatic Android 11+ wireless debugging discovery via `adb mdns`, and automatic temporary screen-off timeout extension during streaming (restored on exit).
- **Tray Resident & Global Hotkey**: Closes to system tray; wake/hide instantly via `Ctrl+Alt+L` or double-clicking the shortcut (~30ms wake via native event handle).
- **Bilingual UI (English / 简体中文)**: Automatically follows your Windows display language on first launch (`zh-*` uses Chinese, everything else uses English). Switch anytime via tray right-click → **Language / 语言**.

---

## Quick Start

### Option 1: Portable ZIP (Recommended — Zero Setup)

1. Download the latest `scrcpy-launcher-vX.Y.Z-win64.zip` from **[Releases](https://github.com/hiais/scrcpy-launcher/releases)** (official `scrcpy` + `adb` included).
2. Extract to any local folder (e.g., `D:\Tools\scrcpy-launcher`).
3. Enable **Developer Options → USB Debugging** on your Android phone, connect via USB, and approve the debugging prompt.
4. *(Recommended for browser downloads)* Run **`install-shortcuts.cmd`** to remove Windows Mark-of-the-Web blocks (`Unblock-File`) and create a desktop shortcut (run `install-shortcuts.cmd -WithStartup` to also enable silent tray auto-start on login).
5. Launch via the desktop shortcut or double-click **`scrcpy-launcher.exe`** in the extracted folder.

> **Windows SmartScreen Note**: Because the tiny launcher executable is not commercially code-signed, Windows SmartScreen may show a warning on first run — click **More info → Run anyway**. All source code is open in this repo and release archives are built automatically by GitHub Actions.

### Option 2: Run from Source

1. Install official [scrcpy (Windows 64-bit)](https://github.com/Genymobile/scrcpy/releases) (`>= 5.1` recommended) and add it to `PATH`, or extract it into `bin\scrcpy\`.
2. Clone this repository and create the desktop shortcut (auto-detects `scrcpy`/`adb` and generates `config.json`):
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\install-shortcuts.ps1
   ```
3. Launch from the **scrcpy-launcher** desktop shortcut.

---

## Screenshot

![scrcpy-launcher UI](docs/images/chooser-en.png)

---

## Requirements

| Component | Requirement | Notes |
|---|---|---|
| OS | Windows 10 / 11 (64-bit) | Uses built-in PowerShell 5.1 & .NET Framework |
| scrcpy | `>= 5.1` recommended | Pre-bundled in portable Releases (Apache-2.0) |
| Phone | Android 11+ recommended | USB debugging enabled; no root or phone app required |

---

## Shortcuts & Usage

- **Launch App**: Double-click an app row, press `Enter`, or click **Open** on the selected row.
- **Pin / Unpin**: Right-click any app row → **Pin / Unpin** (persisted to `config.json` immediately).
- **Search & Navigate**: Search box auto-focuses on open; press `↓` to jump to the list; `Esc` clears search first, then hides to tray.
- **Global Hotkey**: `Ctrl+Alt+L` toggles the launcher window from anywhere.
- **Wireless Setup**: Connect via USB once, then click **Enable Wi-Fi** on the left **Wi-Fi** row to auto-detect LAN IP and enable `tcpip 5555`.

> **Wireless ADB security note**: `adb tcpip 5555` exposes a legacy ADB TCP port on your local network (ADB RSA pairing still applies, but the traffic is not TLS-encrypted). Enable it only on a trusted LAN, prefer Android 11+ wireless debugging when available, and turn wireless debugging off when you are done.

---

## Configuration (`config.json`)

Generated automatically on first launch (see [config.example.json](config.example.json)):

| Key | Default | Description |
|---|---|---|
| `scrcpy` | `bin\scrcpy\scrcpy.exe` | Path to `scrcpy.exe` (relative paths supported; auto-detects `bin\scrcpy\` and `PATH` if empty) |
| `adb` | `bin\scrcpy\adb.exe` | Path to `adb.exe` (reuses `adb.exe` alongside `scrcpy.exe` if empty) |
| `tcpip` | `""` | Fixed wireless address (`IP:port`, e.g. `192.168.1.100:5555`); optional when using USB or mDNS |
| `pinned` | `[]` | Array of pinned Android package names |
| `alwaysOnTop` | `true` | Default topmost state for new mirroring windows |
| `compactMode` | `false` | Start in borderless compact mini-window mode (implies topmost) |
| `refreshHours` | `24` | Auto-refresh interval for cached app list (hours) |
| `maxFps` | `60` | Frame rate cap (`15`–`120`; compact fullscreen caps at `30`) |
| `wifiVideoBuffer` | `40` | Video buffer in ms for wireless streams (`0`–`500`, `0` disables) |
| `videoCodec` | `""` | Video codec (`""` for default `h264`, or `h264` / `h265` / `av1`) |
| `screenOffTimeout` | `3600` | Temporary phone screen-off timeout in seconds during mirroring (`0` disables) |
| `language` | `"auto"` | UI language (`"auto"` follows Windows display language — Chinese for `zh-*`, English otherwise; or force `"en"` / `"zh"`, also switchable from the tray menu) |

---

## Troubleshooting

1. **"Device not found" / Empty device list**
   - Make sure your USB cable supports data transfer and set the phone's USB mode to **File Transfer**.
   - Unlock your phone and accept the **Allow USB debugging** prompt. On OPPO / OnePlus / Realme devices, if video works but mouse clicks don't respond, enable **Disable permission monitoring** in Developer Options.
2. **Black screen in a single-app window**
   - Some DRM video apps and banking/security apps block rendering on virtual displays. Use **Full Screen** mirroring for those apps instead.
3. **Wireless mirroring stutters or lags**
   - Right-click the floating pill overlay bar and switch **Quality Preset** to **Smooth Video (H.265 · 180ms)** or **Bandwidth Saver (30fps)**.
4. **How to run self-diagnostics and find logs?**
   - Run the read-only environment checker below; runtime logs are written to `data\logs\launcher.log`:
     ```powershell
     powershell -NoProfile -ExecutionPolicy Bypass -File scripts\doctor.ps1
     ```

---

## Development & Building

```powershell
# Run zero-dependency unit tests (no phone or GUI required)
powershell -NoProfile -ExecutionPolicy Bypass -File tests\run-tests.ps1

# Pre-commit verification (syntax, UTF-8 BOM, VERSION/CHANGELOG sync, tests, doctor)
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\verify.ps1

# Run read-only environment diagnostics
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\doctor.ps1

# Build portable release ZIP locally (outputs to dist/)
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\build-release.ps1
```

Contributions are welcome — see [CONTRIBUTING.md](CONTRIBUTING.md). Please report security issues privately as described in [SECURITY.md](SECURITY.md).

---

## License

- Source code is licensed under the [MIT License](LICENSE).
- Portable release packages bundle official `scrcpy` (including `adb`, FFmpeg, `libusb`, and `SDL3`) under their respective open-source licenses — see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). Full license texts are included under `licenses/` and bundled in portable archives.

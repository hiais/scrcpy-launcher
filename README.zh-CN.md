# scrcpy-launcher

[English](README.md) | 简体中文

[![CI](https://img.shields.io/github/actions/workflow/status/hiais/scrcpy-launcher/ci.yml?branch=main&style=flat-square&label=CI)](https://github.com/hiais/scrcpy-launcher/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/hiais/scrcpy-launcher?style=flat-square)](https://github.com/hiais/scrcpy-launcher/releases)
[![License: MIT](https://img.shields.io/badge/License-MIT-amber.svg?style=flat-square)](LICENSE)
[![Platform](https://img.shields.io/badge/Platform-Windows%2010%2F11-blue.svg?style=flat-square)](#系统要求)

面向 Windows 的 **scrcpy** 桌面单入口启动器（基于系统自带 PowerShell 5.1 + WinForms，零第三方运行时依赖）。

一个轻量窗口覆盖 **USB / 无线整屏投屏**、**单应用虚拟屏多开**、**置顶 / 精简无边框悬浮顶栏**、**一键截屏与画质档位切换**、**应用常用排序 / 置顶 / 本地缓存**，以及 **系统托盘常驻与秒级唤醒**。

![scrcpy-launcher 功能演示](docs/images/demo.gif)

---

## 核心特性

- **单入口横版双栏选择器**：左栏查看 USB/无线设备状态、管理进行中的多路投屏会话、一键启动整屏投屏；右栏搜索、置顶、双击打开任意手机应用。
- **单应用虚拟屏 & 多开**：以虚拟屏单独投出指定 App，不影响手机主屏操作；支持同时打开多个不同应用的投屏窗口（自动仅首个会话转发声音，其余静音避免混音）。
- **悬浮顶栏（投屏中实时控制）**：鼠标移至投屏窗口内容区顶部自动淡入深色胶囊顶栏，支持：
  - 拖动手柄（`⋮⋮`）：精简无边框模式下直接拖动窗口
  - 置顶切换（图钉）：实时切换窗口置顶
  - 精简无边框（画中画）：原地去边框/恢复标题栏，四角悬停可等比拖拽缩放
  - 窗口尺寸切换：原始 / 960 高 / 1280 高 循环切换
  - 一键截屏：按客户区裁剪保存到 `data\screenshots\` 并复制到剪贴板
  - 右键菜单：一键切换画质档位（流畅看剧 / 低延迟 / 省流稳连）、重连投屏、关闭投屏
- **无线无感发现与一键开启**：支持从 USB 一键开启 `tcpip 5555` 无线连接，也支持 Android 11+ 无线调试的 `adb mdns` 自动发现；默认防自动息屏停播，退出投屏自动恢复手机原息屏设置。
- **托盘常驻与全局热键**：关闭窗口最小化到托盘，双击入口或按 `Ctrl+Alt+L` 快速呼出/收起。
- **中英文双语界面**：首次启动自动跟随 Windows 系统语言（`zh-*` 显示中文，其余显示英文），也可随时在托盘右键「**语言 / Language**」一键切换。

---

## 快速开始（下载即用）

### 方式一：下载便携版（推荐）

1. 前往本仓库右侧 **[Releases](https://github.com/hiais/scrcpy-launcher/releases)** 页面，下载最新的 `scrcpy-launcher-vX.Y.Z-win64.zip`（已内置官方原版 `scrcpy` 与 `adb`）。
2. 解压到任意不含特殊字符的本地目录（如 `D:\Tools\scrcpy-launcher`）。
3. 手机开启 **开发者选项 → USB 调试**，用数据线连接电脑并在手机上点击「允许 USB 调试」。
4. （浏览器下载推荐）先双击运行根目录 **`install-shortcuts.cmd`**，解除 Windows 下载文件阻止标记（`Unblock-File`）并创建桌面快捷方式（如需开机静默常驻托盘，可在命令行运行 `install-shortcuts.cmd -WithStartup`）。
5. 双击桌面 **scrcpy-launcher** 快捷方式或根目录 **`scrcpy-launcher.exe`** 即可使用！

> **Windows 安全提示**：由于便携包内的轻量启动器没有商业代码签名，首次运行可能会弹出 Windows Defender SmartScreen 提示，点击「更多信息 → 仍要运行」即可。所有源码均在仓库中公开，Release 压缩包由 GitHub Actions 自动构建。

### 方式二：从源码运行

适合开发者或本机已安装 `scrcpy` 的用户：

1. 准备官方 [scrcpy (Windows 64-bit)](https://github.com/Genymobile/scrcpy/releases)（建议 `>= 5.1`），将其加入系统 `PATH`，或解压到本项目 `bin\scrcpy\` 目录。
2. 克隆仓库后，运行创建快捷方式脚本（会自动探测 `scrcpy`/`adb` 并生成 `config.json`）：
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\install-shortcuts.ps1
   ```
3. 双击桌面生成的 **scrcpy-launcher** 快捷方式即可启动。

---

## 界面预览

![scrcpy-launcher 主界面](docs/images/chooser.png)

---

## 系统要求

| 组件 | 要求 | 说明 |
|---|---|---|
| 操作系统 | Windows 10 / 11 (64-bit) | 使用系统自带 PowerShell 5.1 与 .NET Framework |
| scrcpy | 建议 `>= 5.1` | 便携版已内置官方原版（Apache-2.0），无需单独安装 |
| 手机 | Android 11+ 推荐 | 需开启 USB 调试；无需 root、无需在手机端安装 App |

---

## 常用操作与快捷键

- **打开应用**：在列表双击、按 `Enter`，或点击选中行右侧「打开 ↵」。
- **置顶常用应用**：在应用行上点击 **右键 → 置顶 / 取消置顶**，即时写回 `config.json`。
- **搜索与导航**：打开选择器自动聚焦搜索框；`↓` 跳转到列表；`Esc` 先清空搜索，再按一次隐藏到托盘。
- **全局热键**：`Ctrl+Alt+L` 随时呼出或隐藏选择器窗口。
- **无线投屏**：插 USB 后在左栏「无线」行点击「开启无线」（或右键选择），自动读取手机局域网 IP 并开启 `adb tcpip 5555`。

> **无线 ADB 安全提示**：`adb tcpip 5555` 会在局域网暴露传统 ADB TCP 端口（依赖 ADB RSA 配对认证，但流量不走 TLS 加密）。请仅在可信局域网中开启，优先使用 Android 11+ 无线调试，并在使用完毕后关闭无线调试。

---

## config.json 配置说明

首次运行会自动生成 `config.json`（格式参考 [config.example.json](config.example.json)），常见配置项如下：

| 字段 | 默认值 | 说明 |
|---|---|---|
| `scrcpy` | `bin\scrcpy\scrcpy.exe` | `scrcpy.exe` 路径（支持相对路径；留空时自动探测 `bin\scrcpy\` 与 `PATH`） |
| `adb` | `bin\scrcpy\adb.exe` | `adb.exe` 路径（留空时优先复用 `scrcpy.exe` 同目录的 `adb.exe`） |
| `tcpip` | `""` | 固定无线地址（如 `192.168.1.100:5555`）；留空时仅用 USB 或无线 mDNS 自动发现 |
| `pinned` | `[]` | 置顶应用包名数组（可在界面右键直接增删） |
| `alwaysOnTop` | `true` | 启动投屏时默认窗口置顶（悬浮顶栏切换时自动写回） |
| `compactMode` | `false` | 启动投屏时默认精简无边框小窗（开启时自动置顶） |
| `refreshHours` | `24` | 应用列表缓存自动刷新间隔（小时） |
| `maxFps` | `60` | 帧率上限（`15`–`120`；精简整屏封顶 `30`） |
| `wifiVideoBuffer` | `40` | 仅无线链路生效的视频缓冲毫秒数（`0`–`500`，`0` 关闭） |
| `videoCodec` | `""` | 视频编码器（默认留空即 `h264`，可选 `h264` / `h265` / `av1`） |
| `screenOffTimeout` | `3600` | 投屏期间临时拉长的手机息屏超时秒数（`0`–`86400`，`0` 关闭） |
| `language` | `"auto"` | 界面语言（`"auto"` 自动跟随 Windows 系统语言，`zh-*` 显示中文、其余显示英文；也可设为 `"zh"` / `"en"`，或在托盘右键「语言 / Language」一键切换） |

---

## 常见问题

1. **提示“未找到手机” / 设备列表为空**
   - 检查数据线是否支持数据传输，手机 USB 模式改为「传输文件」。
   - 解锁手机确认「允许 USB 调试」弹窗；OPPO / 一加 / Realme 等机型如画面可看但无法点击控制，请在开发者选项开启「禁止权限监控」。
2. **单应用窗口黑屏**
   - 部分 DRM 视频或银行/安全类应用禁止在虚拟屏渲染，请改用整屏投屏。
3. **无线投屏卡顿**
   - 右键悬浮顶栏切换「画质档位」为「流畅看剧（H265·180ms）」或「省流稳连（30fps）」。
4. **如何自检排障？**
   - 运行环境体检脚本查看详细诊断，日志位于 `data\logs\launcher.log`：
     ```powershell
     powershell -NoProfile -ExecutionPolicy Bypass -File scripts\doctor.ps1
     ```

---

## 开发与本地构建

```powershell
# 运行零依赖单元测试（不连手机、不开窗口）
powershell -NoProfile -ExecutionPolicy Bypass -File tests\run-tests.ps1

# 提交前一键验证（语法+BOM、版本一致性、单测、doctor -NoProbe）
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\verify.ps1

# 本地构建便携版 ZIP（输出到 dist/）
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\build-release.ps1
```

欢迎贡献代码，请先阅读 [CONTRIBUTING.md](CONTRIBUTING.md)；安全问题请按 [SECURITY.md](SECURITY.md) 私下报告。

---

## 开源协议

- 本项目源码采用 [MIT License](LICENSE)。
- 便携发布包中附带的官方 `scrcpy`（含 `adb`、FFmpeg、`libusb`、`SDL3`）遵循各自开源协议，详见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。完整许可文本位于仓库 `licenses/`，并随便携包一并分发。

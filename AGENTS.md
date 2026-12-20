# AGENTS.md — scrcpy-launcher 协作指南

面向 AI/协作者的**一页纸**：改这个仓库前先读完本文；用户使用说明与排障见 [README.md](README.md)。

## 项目一句话

Windows 上的 scrcpy 单入口启动器：PowerShell 5.1 + WinForms 选择器（USB/无线整屏、虚拟屏单应用、置顶/精简悬浮顶栏、缓存、会话重连），零第三方依赖。

## 硬约束（不可破坏）

- **PowerShell 5.1**：不能用 `??`、三元 `?:`、`&&`/`||`、`.NET Core` API（如 `ProcessStartInfo.ArgumentList`）。
- **所有 `.ps1` 必须是 UTF-8 with BOM**（PS 5.1 解析中文依赖 BOM）；`scripts\doctor.ps1` 会检查。
- **`src\lib\core.ps1` 保持纯逻辑**：不引用 WinForms、不调用 adb/scrcpy、不开窗口；可单元测试。
- **标准输出有协议**（被 `launch.vbs` / AutoPick / RefreshCache 调用方读取）：日志只写文件，不能 `Write-Output` 到 stdout。
  - `-RefreshCache`：exit `0` 成功 / `2` 无设备或参数错误 / `3` 无应用。
  - `-AutoPick <pkg>`：无设备输出 `NO_DEVICE` 并 exit `1`；成功输出 `LAUNCHED <pkg> | <title> | <serial>`；启动失败输出 `LAUNCH_FAILED <pkg>` 并 exit `2`。
  - `-DryRun` 仅配合 `-AutoPick <pkg>`：exit `0` 输出参数 JSON；参数非法输出 `INVALID_ARGS <原因>` 并 exit `2`；与 `-RefreshCache` 同用输出错误并 exit `2`。
  - 新增日志统一用 `Write-AppLog -Level .. -Component .. -Message ..`。
- **不杀非本会话进程**：只关闭由 `data\session.json` 记录并校验（PID + scrcpy + startTicks）的会话；不要 kill 其他 adb/scrcpy。
- **不提交运行态**：`data/`（缓存/会话/日志）、`*.tmp`、`*.log` 不入 git；`config.json` 含本机路径与 IP。
- **不引入外部依赖**（Pester/模块/新 exe）；测试运行器必须零依赖。

## 常用命令

```powershell
# 提交前一键验证：语法+BOM、VERSION/CHANGELOG 一致性、单元测试、doctor(-NoProbe)
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\verify.ps1

# 单元测试（不连手机、不开窗口，秒级）
powershell -NoProfile -ExecutionPolicy Bypass -File tests\run-tests.ps1

# 环境体检（只读；-NoProbe 跳过外部命令）
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\doctor.ps1

# 只看参数不启动（不需要手机在线）
powershell -NoProfile -ExecutionPolicy Bypass -File src\app-chooser.ps1 -AutoPick com.phoenix.read -DryRun

# 强制刷新应用缓存
powershell -NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File src\app-chooser.ps1 -RefreshCache

# 重建快捷方式
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\install-shortcuts.ps1
```

## 修改地图

| 要改什么 | 改哪里 |
|---|---|
| scrcpy 启动参数（单应用/整屏/置顶/精简） | `src\lib\core.ps1`：`Build-SingleAppArgs`、`Build-FullScreenArgs`、`Build-WindowArgs` |
| 配置字段与默认值 | `src\lib\core.ps1`：`Get-DefaultAppConfig`、`ConvertTo-AppConfig`、`Get-AppConfig` |
| `--list-apps` / usagestats 解析、排序、搜索过滤 | `src\lib\core.ps1`：`Parse-ListAppsOutput`、`Get-UsageCounts`、`ConvertTo-AppList`、`Sort-AppList`、`Filter-AppList` |
| 缓存 / 会话文件格式 | `src\lib\core.ps1`：`Read-AppCache`、`Write-AppCache`、`Test-SessionRecord`、`Write-SessionFile` |
| 界面、列表、事件、悬浮顶栏、托盘 | `src\app-chooser.ps1` |
| 启动入口 / 单实例快速唤醒 / C# 类型缓存 / 静默常驻 | `src\launch-entry.ps1`、`scripts\launch.vbs`、`src\app-chooser.ps1`：`Add-CachedTypeDefinition`、`-StartHidden` |
| 快捷方式与登录启动项 | `scripts\install-shortcuts.ps1` |
| 环境体检项 | `scripts\doctor.ps1` |
| 测试与样例数据 | `tests\run-tests.ps1`、`tests\fixtures\` |

## 改动流程（Definition of Done）

1. 读 `README.md` 相关章节与 `AGENTS.md`（本文）。
2. 改代码；纯逻辑改动**必须**同步 `tests\run-tests.ps1`。
3. 本地验证：`scripts\verify.ps1` 全过 → `-AutoPick <pkg> -DryRun` 输出符合预期。
4. 涉及启动/UI/窗口行为时，做 5 项真机冒烟：打开选择器、刷新缓存、USB 整屏、单应用 + 悬浮顶栏、重连应用。
5. 更新 `CHANGELOG.md`（在最新版本标题下加一条；尚未发布时先写 `## [未发布]`）；行为变化时同步 `README.md`。
6. 提交信息：`feat|fix|docs|chore: 摘要`，一提交一件事；不要提交 `data/`。
7. 发布：递增 `VERSION`（语义化 `x.y.z`）→ `CHANGELOG.md` 标题改为 `## [x.y.z] - YYYY-MM-DD` → `scripts\verify.ps1` 通过 → 提交并打 `vX.Y.Z` tag。

## 排障入口

- 日志：`data\logs\launcher.log`（1MB 轮转 `.log.1`），关注 `[launch]`、`[session]`、`[device]`、`[refresh]`、`[config]` 组件。
- 先跑 `scripts\doctor.ps1`；再对照 `README.md` 的 Troubleshooting / 常见问题章节（虚拟屏旋转冻结问题要求 scrcpy >= 5.1，doctor 会对低版本给出提示）。
- 调参数后的实际 argv 看 `-DryRun` 的 JSON 与日志 `[launch]`/`[dryrun]` 行。

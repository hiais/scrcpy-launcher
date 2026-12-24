# 更新日志

格式参考 Keep a Changelog；仓库根目录 `VERSION` 为当前版本号。发布流程：更新 `VERSION` → 在下方新建同名标题 `## [x.y.z] - YYYY-MM-DD` → 提交后打 `vX.Y.Z` tag。`scripts\verify.ps1` 会校验两者一致。

## [0.5.4] - 2026-12-24

### 安全
- 序列号与标题参数注入防护：新增 `Test-ValidSerial` 白名单（`^[A-Za-z0-9._:@-]+$`，禁前导 `-`），同步应用于 `Assert-ValidSerial`、`Parse-AdbDevicesOutput`、`Test-SessionRecord` 与 `ConvertTo-AppConfig`（`tcpip` 同步校验 `1-65535` 端口）；`Get-CleanTitle` 去除尾随 `\` 防止 Windows CRT 引号转义注入，并同步应用于会话记录标题。
- 无线 mDNS 自动发现安全门禁：新增 `Test-PrivateLanIPv4`，`Parse-AdbMdnsServices` 仅接受私网/链路本地 IPv4 与 `1-65535` 端口，并禁止在公共/未配置局域网自动发现并连接未加密的 `_adb._tcp` 服务（仅自动连接 TLS 双向配对的 `_adb-tls-connect._tcp`，或 IP 匹配已配置 `tcpip` 的地址）。
- 发布供应链与启动器加固：`scripts/build-release.ps1` 固定已审计的官方 `scrcpy` SHA256 表并移除未固定的 `latest` 自动拉取（CI/本地未固定版本 fail-closed），复制改用 `-LiteralPath`；`PortableLauncher`（`scrcpy-launcher.exe`）与 `LauncherShim` 不再接受任意外部 `.ps1` 路径参数；全部内嵌 C# 与启动器补齐 `DefaultDllImportSearchPaths(System32)`，提权运行跳过 `%LOCALAPPDATA%` 缓存 DLL/shim；`install-shortcuts.cmd` 与 `app-chooser.ps1` 改用 System32 绝对路径且 `Unblock-File` 仅作用于项目已知目录与文件；`scripts/verify.ps1` 同步校验 `.yaml` 工作流，`scripts/run-actionlint.ps1` 显式启用 TLS 1.2。

### 修复
- 修复无线探测多阶段期间 USB 状态与按钮脱节的问题：在 `devices`/`devices2`/`devices3` 阶段检测到 USB 插拔变化后立即刷新 UI，避免点“重连”误触发开启无线 5555。
- 修复无线自动重连 5 秒退避冷却失效、默认空 `tcpip` 每轮执行非法 `adb connect ` 以及清空 `tcpip` 配置不生效的问题：冷却时间戳改为完整探测结束/失败时更新；`tcpip` 为空时直接进入 `mdns` 发现；`Sync-WindowOptionsFromConfig` 同步接受空 `tcpip`。
- 修复手动“断开无线”被延迟刷新或在途探测打穿的问题：断开前先 `Stop-DeviceProbe`；延迟刷新不在 `-StartHidden` 或手动断开无线（且无 USB）时启动，且在启动投屏/手动刷新时自动取消；仅手动点击刷新才清除手动断开状态。
- 修复 `Enable-WirelessFromUsb` 模态弹窗期间后台轮询误覆写无线状态、误置 `$script:enablingWifi`（移除 `Invoke-Reconnect` 多余清理行）以及 `Start-AdbAsync` 同步 `ReadToEnd()` 在 >4KB 输出时的管道死锁风险（改为 `ReadToEndAsync()`）；超时去重改为按键集合记录，避免多阶段乒乓刷屏；`Test-IsWirelessSerial` 与 `Build-FullScreenArgs` 兼容新版 ADB openscreen mDNS 无线序列号。

## [0.5.3] - 2026-12-24

### 变更
- 无线掉线自动重连：选择器窗口可见且未最小化时，若检测到无线设备掉线且非用户手动“断开无线”，每约 5 秒自动执行一次完整重连探测（`adb connect` + mDNS），恢复后回到每 2 秒的轻量设备轮询；手动断开状态在用户点击重试/刷新或从 USB 开启无线时解除（切回窗口激活不再强行自动重连）；重复的连接失败、超时与 mDNS 无结果日志按状态去重，避免离线期间刷屏。
- 无线投屏音频缓冲对齐：`Build-SingleAppArgs` 与 `Build-FullScreenArgs` 新增 `Resolve-AudioBufferMs`，无线模式下当 `wifiVideoBuffer > 100` 时将 `--audio-buffer` 对齐至 `Min(wifiVideoBuffer, 200)`（如 180ms 预设下音视频同为 180ms），减少无线抖动时声音早于画面断续；USB 模式及低缓冲预设保持 `100ms` 不变。

### 修复
- 修复横屏或受屏幕宽度夹紧时顶栏切换尺寸出现重复空档的问题：当目标档位计算出的尺寸与当前窗口几乎一致时自动跳过重复档位；同时在已有缓存仅过期时将自动后台刷新错峰延迟 6 秒启动，避免打开选择器秒点投屏时刚起进程就被中止。
- 修复无线重连（Reconnect）期间连点会中断正在进行的 `adb connect` 以及 `stage=connect` / `connect-mdns` 超时后直接放弃探测的问题：正在执行完整重连且目标地址未变时不再重复杀掉当前探测进程，`connect` 超时自动转入 `mdns` 发现、`connect-mdns` 超时继续消费下一个候选，并保留已有 USB 在线状态。
- 修复选择器窗口已打开时插入 USB 设备后“USB 在线”状态长时间不更新的问题：窗口可见且未最小化时每 2 秒触发一次设备可用性探测（复用 `Start-DeviceProbe` 的节流与防重入），插拔后无需再次点击或切换窗口即可刷新。
- 修复按住悬浮顶栏（或精简模式角标）拖拽/缩放时，悬浮栏频繁闪现抖动的问题：`MoveWindowOnly` 与 `SetWindowBoundsNoFrame` 补齐 `SWP_NOZORDER` 避免移动/缩放时把投屏窗口压到悬浮栏前方，并对 `MouseMove` 增加坐标/尺寸去重，切断 Z-Order 互压引发的 `WM_MOUSEMOVE` 自激循环。
- 修复只读会话探测（托盘刷新调用 `Get-ActiveSessions -NoCleanup`）在存在陈旧会话记录时反复输出“已移除”日志但未实际清理 `session.json` 的问题：只读模式不再误报，陈旧/无效记录改由正常清理路径移除。

## [0.5.2] - 2026-12-20

### 修复
- 修复主窗口放大/拉伸后，搜索框（以及左侧卡片、应用列表卡片、内联提示条）的自绘圆角边框残留旧位置边框线的问题：布局更新后对自绘 Panel 调用 `Invalidate()` 整体重绘。

### 变更
- 公开仓库整理：新增 `.gitattributes` 统一跨平台行尾（`.ps1` / `.cmd` / `.vbs` 使用 CRLF，图片标记为二进制）；`ci.yml` 增加 `contents: read` 最小权限；`release.yml` 构建前校验 tag、`VERSION` 与 `CHANGELOG.md` 版本一致；便携包一并打包 `docs/images/` 修复包内 README 图片失效；`tests\run-tests.ps1` 示例 IP 改为中性地址；修正 `AGENTS.md` 中过时的排障章节指引。
- 开源合规与社区文件：仓库与便携包新增 `licenses/`（Apache-2.0 / LGPL-2.1 / SDL3 zlib 全文）并更新 `THIRD_PARTY_NOTICES.md`；GitHub Actions 固定到 commit SHA；新增 `SECURITY.md`、`CONTRIBUTING.md`、PR 模板与 `dependabot.yml`；README 与无线开启确认/提示补充 ADB 5555 仅限可信局域网的安全说明。
- 发布资料加固：缩短无线开启内联提示并让内联提示条按字体行高动态支持两行与完整 tooltip；`-ScrcpyVersion` 增加格式校验；便携包构建对脚本、文档图片、许可目录和根文件全部 fail-closed；workflow checkout 关闭凭据持久化，release 构建前校验 BOM/语法与 VERSION 格式；`SECURITY.md` 支持版本改为 latest release on `main`；`THIRD_PARTY_NOTICES.md` 补充 scrcpy 5.1 捆绑的 FFmpeg/libusb/SDL3 版本信息。
- CI 校验：BOM/语法检查抽成共享脚本 `scripts/check-syntax.ps1` 供 CI 与 Release 复用；CI 新增固定版本且校验 SHA256 的 actionlint 检查 workflow。
- Release 加固：workflow 拆分为 `build`（`contents: read`）与 `publish`（仅 tag 时 `contents: write`）两个 job，发布 job 不执行仓库代码；CI 与 Release 共用 `scripts/run-actionlint.ps1` 与 `scripts/smoke-package.ps1`；修正 `GITHUB_OUTPUT` 为无 BOM UTF-8 写入。
- CI 校验：VERSION/CHANGELOG/tag 校验抽成共享脚本 `scripts/check-version.ps1`；`publish` job 移除多余的 `actions: read`；打包冒烟补充缺少 `licenses/`、`docs\images/`、`THIRD_PARTY_NOTICES.md` 时的 fail-closed 负向用例。
- CI 稳定性：CI 增加 `concurrency` 取消旧运行并设置 `timeout-minutes`；Release 的 `build`/`publish` 设置超时；Release 显式向 `check-version.ps1` 传 `-Tag`，`publish` 仅在 push tag 时运行。

## [0.5.1] - 2026-12-20

### 新增
- 中英文双语界面：`config.json` 与 `config.example.json` 新增可选字段 `language`（默认 `"auto"`，自动跟随 Windows 系统语言，`zh-*` 显示中文，其余显示英文；也支持强制 `"zh"` / `"en"`）；托盘右键新增「语言 / Language」子菜单，选中后原子写回配置并实时刷新选择器与悬浮顶栏；`core.ps1` 维护完整词典与 `Get-UiText` / `Resolve-UiLanguage` / `Set-LanguageInConfig` 并补充双向覆盖、占位符对齐与托盘长度单元测试；按钮与徽标支持按英文文案宽度自适应；新增英文界面预览图 `docs/images/chooser-en.png` 并更新英文主 `README.md`。
- 开源发布基础设施：新增极简 Bug Report Issue 模板（`.github/ISSUE_TEMPLATE/bug_report.yml`）；`README.md` 补全英文 `Troubleshooting` 排障章节、Mark-of-the-Web 解锁提示与 CI 徽章（`README.zh-CN.md` 同步徽章与协议说明）；`ci.yml` 增加 `VERSION`/`CHANGELOG.md` 一致性校验与便携包 ZIP 结构冒烟测试。

### 修复
- 修复 `scripts/build-release.ps1` 下载解压分支将 `scrcpy-extract/` 与 `PortableLauncher.cs` 一并打进 Release ZIP 的问题：临时目录隔离到独立工作目录 `$workTmp`，确保 ZIP 仅包含单一顶层 `scrcpy-launcher/` 目录；联网下载官方 `scrcpy` 后新增 `SHA256SUMS.txt` 校验。
- 补全 `THIRD_PARTY_NOTICES.md`：修正 `bin/scrcpy/LICENSE` 为实际文件名 `bin/scrcpy/LICENSE.txt`，并补充说明便携包内附带的 FFmpeg（LGPL v2.1+）、libusb（LGPL v2.1+）与 SDL3（zlib）组件许可及源码来源。
- 加固 `.github/workflows/release.yml`：改用 `env:` 传递 `RELEASE_VERSION` 与 `SCRCPY_VERSION`，避免表达式直接拼接进 PowerShell 脚本。
- 修复 `install-shortcuts.cmd` 解压路径含单引号等特殊字符时 `Unblock-File` 报错的问题；`scripts/install-shortcuts.ps1` 快捷方式描述与报错提示跟随界面语言自动使用英文或中文。

## [0.5.0] - 2026-12-20

### 新增
- 开源便携发布与自动探测：`core.ps1` 移除本机硬编码路径与 IP，新增 `Resolve-ToolPaths`（按 `config.json` → 内置 `bin\scrcpy\` → 系统 `PATH` 自动解析，并优先复用 `scrcpy` 同目录 `adb.exe`）及首次缺失 `config.json` 自动初始化；新增 `scripts\build-release.ps1`、`install-shortcuts.cmd`、MIT `LICENSE`、`THIRD_PARTY_NOTICES.md` 与 GitHub Actions CI/Release 自动打包流程。
- 无线无感自动发现（mDNS）：当 `config.json` 的固定 `tcpip`（如 5555）因手机重启失效时，探测与连接流程自动查询 `adb mdns services`（优先同网段已配对的 `_adb-tls-connect._tcp` 动态端口）并自动连接，无需每次插 USB 重开 5555。
- 左侧「无线」设备行显性快捷操作：无线离线时右侧直接显示胶囊标签——检测到 USB 时显示蜂蜜橙「开启无线」，未插 USB 时显示「重连」，左键点击即可执行（右键菜单继续保留）；连接失败时在日志和内联提示条给出明确原因与操作指引。
- 防自动息屏停播：投屏默认追加 `--screen-off-timeout=3600`（`config.json` 可配 `screenOffTimeout`，设为 `0` 关闭），无线投屏期间不会因手机 60 秒自动息屏锁屏而中断视频播放，退出投屏后自动恢复手机原息屏超时。
- 精简无边框模式拖动与缩放：悬浮顶栏左侧新增拖动手柄（`⋮⋮`，按住可拖动投屏窗口位置），精简模式下解锁顶栏尺寸切换按钮，并在窗口四个角新增悬停自动出现的半透明等比缩放角标（复用单角标窗体，以对角为锚点等比缩放）；同时切换精简/恢复普通窗口改为原地对齐视频画面大小与位置（零跳变，冷启动精简模式仍默认 640 高）。

### 变更
- 单应用虚拟屏帧率上限由 `--max-fps=30` 提升至 `--max-fps=60`（`Build-SingleAppArgs`），并新增 `config.json` 可选字段 `maxFps`（`15`–`120`，默认 `60`，同步作用于单应用与普通整屏；精简整屏仍封顶 `30`）。
- 悬浮顶栏右键菜单新增「画质档位」子菜单（流畅看剧 60fps·H265·180ms / 低延迟 60fps·H264·40ms / 省流稳连 30fps·H265·180ms），选中即原子写回 `config.json` 并原地重连生效；同时移除易误触的「退出悬浮栏（保留投屏）」菜单项。

## [0.4.0] - 2026-12-20

### 新增
- 无线连接快捷管理：左栏「设备 → 无线」行支持右键菜单「从 USB 一键开启无线 (5555) / 重新连接无线 / 断开无线」；一键开启会自动从手机 `wlan0` 读取局域网 IP、执行 `adb tcpip 5555` 并连接，成功后原子写回 `config.json`（`Set-TcpipInConfig`）并热更新常驻选择器（已有 USB 投屏时先弹窗确认避免误断）。
- 无线流畅度配置项：`config.json` 新增可选 `wifiVideoBuffer`（默认 `40`ms，仅对无线链路生效，0 关闭）与 `videoCodec`（默认空即 h264，可选 `h264`/`h265`/`av1`）。
- 交互与诊断增强：左栏「进行中的投屏」列表支持双击置前对应投屏窗口；选择器托盘右键新增「打开配置文件 / 打开截屏目录 / 打开运行日志」；悬浮顶栏托盘右键新增「重连投屏」；`scripts\doctor.ps1`（非 `-NoProbe`）新增无线 5555 TCP 端口连通性与 4 次 Ping 延迟/抖动体检。
- 启动提速：`scripts\install-shortcuts.ps1` 使用系统自带 .NET 编译器按源码哈希生成极简本地启动器 `%LOCALAPPDATA%\scrcpy-launcher\bin\launcher-shim-<hash>.exe`（不入仓库、零外部依赖，失败自动回退 `launch.vbs`），已有常驻选择器时直接 `EventWaitHandle.Set()` 并授予前台焦点权限（绕开 `wscript` + `powershell` 拉起开销，实测唤醒 <80ms）；`app-chooser.ps1` 新增 `ChooserWakeHost` 实现 0ms 事件驱动唤醒（替代 250ms 定时轮询）与全局热键 `Ctrl+Alt+L`（呼出/收起选择器）；`AppIdentity` / `NativeCue`、`AppListControl` 与悬浮顶栏 `OverlayDraw` / `OverlayBarForm` 均按源码哈希缓存编译结果到 `%LOCALAPPDATA%\scrcpy-launcher\cache`。
- 登录静默常驻：新增内部参数 `-StartHidden`，选择器可隐藏启动到托盘不弹窗、不占任务栏；`scripts\install-shortcuts.ps1` 会在当前用户「启动」文件夹创建 `scrcpy-launcher-tray.lnk`（`launch.vbs -StartHidden`），登录后常驻托盘，配合轻量入口实现双击快速唤醒；若已有实例在运行，静默启动分支不会误唤醒其窗口。
- 选择器窗口改为常驻：启动投屏后不再自动关闭，可连续打开其它投屏；左侧「进行中的投屏 (N)」列表支持选择、重连、关闭选中会话，并每 1.5 秒同步手动关闭的投屏窗口。
- 多投屏会话：允许同时打开多个不同应用的单应用虚拟屏；USB 整屏、无线整屏各自同一时间只保留一个（重复点同目标自动替换旧窗口）。会话记录 `data/session.json` 升级为 `{ "sessions": [...] }` 数组（兼容读取旧的单对象格式），新增 `Add-SessionRecord` / `Remove-SessionRecord` 与命名互斥锁 `scrcpy-launcher-session`。
- 多窗口声音策略：首个活动会话转发声音，第二个及之后自动追加 `--no-audio` 并省略 `--audio-buffer`；会话列表标注「有声/静音」。`Build-SingleAppArgs` / `Build-FullScreenArgs` 新增 `-NoAudio` 开关。
- 关闭窗口（X / Esc / Alt+F4）最小化到 Windows 右下角系统托盘；选择器托盘图标菜单「显示选择器 / 退出（保留投屏）」，双击或左键托盘恢复窗口。托盘退出只退出选择器，已打开的 scrcpy 投屏与各自悬浮顶栏继续运行。
- GUI 单实例：重复双击桌面快捷方式不再启动第二个选择器，而是通过命名 Mutex + 名字事件唤醒并置前已有窗口；`-RefreshCache` / `-AutoPick` / `-DryRun` / `-OverlayWatch` 不受单实例限制。
- 悬浮顶栏控制器改为每个会话独立隐藏子进程（新增内部参数 `-OverlayWatch <pid>`），选择器常驻与退出均不影响顶栏；`Set-WindowOptionsInConfig` / `Set-PinnedInConfig` 增加命名互斥锁 `scrcpy-launcher-config` 避免多会话并发写配置互相覆盖。

### 变更
- 统一投屏窗口与选择器标题栏外观：提取 `Apply-LightWindowChrome`，在投屏窗口（scrcpy）创建及从精简模式恢复普通窗口时应用与选择器一致的浅暖白 DWM 标题栏、文字与边框色。
- 单系统托盘图标收口：移除每个投屏悬浮顶栏各自创建的重复托盘图标，改为右键悬浮顶栏本身操作（重连 / 关闭投屏 / 退出悬浮栏）并在顶栏就地提示截屏结果；选择器唯一托盘图标的右键菜单动态列出当前活跃投屏（支持置前、重连、关闭与关闭全部），Tooltip 实时显示投屏数量。
- 无线流畅度调优：无线整屏普通模式追加 `-m 1280` 分辨率上限，避免原生 2K+ 画面在 Wi-Fi 下高负载掉帧；无线整屏与走无线的单应用自动追加 `--video-buffer=<wifiVideoBuffer>`（默认 40ms）平滑网络抖动，USB 链路保持 0 缓冲。
- 无线连接 `adb connect` 改为短轮询早退（最长仍为 1200ms，每 200ms 检查一次，在线即返回），消除无谓的固定等待；`Parse-AdbDevicesOutput` 与多会话声音判定 `Test-ShouldMuteNewSession` 下沉至 `src\lib\core.ps1` 并补充单元测试。
- `config.json` 与 `shortcuts/*.lnk` 移出 git 跟踪并加入 `.gitignore`，避免本机路径、用户名与局域网 IP 误提交（配置模板以 `config.example.json` 为准，快捷方式由 `scripts\install-shortcuts.ps1` 本机生成）。
- 选择器刷新按钮从左侧「设备」卡片移到右栏搜索框右侧，并明确为「刷新应用列表」（Tooltip：刷新应用列表：重新读取手机应用和常用排序）；设备可用性仍由打开/激活窗口与刷新完成后自动探测，离线提示与整屏不可用提示同步改为指向右上角刷新按钮。
- 左侧栏视觉收敛：区块标题统一为 9pt 粗体，设备状态改用 9pt 常规字重让绿色仅作为状态提示，IP 提升到 8.5pt 等宽并略提对比度，会话项改为 9.5pt、版本号改用 UI 字体；会话卡按会话数自适应高度（最少保留 2 行高度，最多 3 行）消除单会话时的大片留白，边框弱化为 `#F3E6D3`；「关闭」按钮平时为中性样式、悬停/按下才变红。刷新图标圆弧缩至 13px、线宽 1.5，与搜索放大镜视觉同级，并在搜索框聚焦时与放大镜同步变为蜂蜜色；「整屏投屏」区块按会话卡高度在剩余空间中垂直居中分布，消除单会话时底部留白过大的问题。

- 左侧栏与列表 UI 精修：去掉「进行中的投屏」外层嵌套边框，选中会话改为柔和暖色圆角胶囊（左侧绿点 + 右对齐「有声/静音」副标签），「重连」升级为暖琥珀主按钮、「关闭」保持中性危险按钮；「整屏投屏」锚定底部并去掉与设备区重复的状态文案，改为轻量矢量右箭头；右侧应用列表与运行会话实时联动，投屏中应用显示绿色「投屏中」徽标且选中按钮自动切换为「重连 ↵」，按钮直接复用右侧次数位保持列对齐；搜索框收窄至 38px/9pt、底栏精简前缀，默认窗口高度微调为 960×528 完整容纳 6 行不裁切。

### 修复
- 修复单应用启动时的设备序列号缓存粘滞：打开单应用不再复用缓存里的历史 `serial`，改为实时优先选择当前在线设备（USB 优先，其次无线，未探测完则同步兜底），消除拔线/插线后串链路或启动失败问题；常驻选择器重读配置时同步热更新 `tcpip`、`videoCodec`、`wifiVideoBuffer`。
- 常驻多会话稳定性：`Get-ActiveSessions` 清理失效会话时在 `scrcpy-launcher-session` 互斥锁内回写，并修正回写对象字段（`ProcessId` 兼容为 `pid`）避免存活会话被写成 pid=0；`Write-SessionFile` 严格校验 `audio` 布尔值并丢弃非法记录；`Read-SessionFile` 区分 IO 失败与损坏，读取失败不再误删 `session.json`。
- 多会话声音判定改为「其余存活会话中是否已有有声会话」，关闭唯一有声会话后新开或重连投屏可恢复声音；`-DryRun` 同步计入 `-NoAudio` 以匹配实际启动参数。
- 修复会话列表重绘时清空条目触发的 `SelectedIndexChanged` 重置选中会话问题；单实例唤醒改为先建事件后抢 Mutex 并调整释放顺序；关闭事件仅对用户关闭（X/Esc/Alt+F4）隐藏到托盘，系统关机/注销时正常退出；启动/重连/唤醒窗口前重读 `config.json` 的置顶/精简默认值；`doctor.ps1` 区分会话文件读取失败与损坏、校验 StartTicks，并在同时存在运行中与已退出会话时正确告警；会话列表仅在选择变化时滚动到选中项，避免定时刷新打断手动滚动。
- 桌面快捷方式更换图标后仍显示旧图标：`scripts\install-shortcuts.ps1` 改为把 `assets\icons\launcher.ico` 按内容 SHA1 复制到 `%LOCALAPPDATA%\scrcpy-launcher\icons\launcher-<hash>.ico`，快捷方式 `IconLocation` 指向该哈希路径并清理旧副本，重建后调用 `SHChangeNotify` 通知 Shell 刷新，绕开 Explorer 按旧路径缓存图标。
- 关闭会话与悬浮顶栏控制器增加进程身份二次校验：`Stop-Session` 在发关闭消息/强杀前再次校验进程名 `scrcpy` 与 `startTicks`；`-OverlayWatch` 新增内部参数 `-OverlayTicks`，派生与进入时都校验目标进程身份，避免 PID 复用误关或误控非本会话进程。
- 多会话启动决策（读取会话→判断有无声/同目标→停旧→启动→登记）由命名互斥锁 `scrcpy-launcher-launch` 串行化，并发 `-AutoPick` 或 GUI 启动时不再出现双有声或重复窗口；等待超时记录日志并在界面提示稍后重试。
- 会话强杀改为对已校验身份的 `Process` 对象调用 `Kill()`，避免按 PID 重新查找期间 PID 复用误杀；「重连」不再在锁外提前关闭旧会话，改由 `Start-SingleApp` / `Start-FullScreen` 在启动锁内原子替换；`Set-RefreshBusy` 在无界面（`-AutoPick`）模式下的空控件保护。
- 悬浮顶栏托盘「关闭投屏」同步改为对已校验 `Process` 对象 `Kill()`；`Start-OverlayWatcher` 无法确认目标进程 `startTicks` 时不再派生控制器，`-OverlayWatch` 入口要求 `-OverlayTicks > 0` 并校验身份；`Stop-Session` 在强杀后进程仍存活时记录 WARN 并保留会话记录；重连整屏失败早退时不再清空当前选中会话。
- `Stop-Session` 返回关闭结果：选择器「关闭」按钮失败时显示红色提示且不清空选中；单应用/整屏启动若旧会话未能关闭则取消本次启动并提示，避免产生同目标重复窗口。

- 修复「重连」「关闭」按钮随 1.5 秒会话轮询周期性闪烁：为自绘按钮与设备行开启 `DoubleBuffered`，且 `Update-SessionUi` / `Update-SessionButtons` 仅在列表、可见性或禁用态实际变化时重排与重绘。

## [0.3.0] - 2026-12-19

### 变更
- 选择器窗口标题简化为 `scrcpy-launcher`（去掉「· 选择应用投屏」副标题），并通过 DWM 将标题栏设为方案中的浅色 `#F3F3F5`、标题文字 `#52525B`、边框 `#E4E4E7`（Win11 22H2+，旧系统自动回退）；窗口左上角图标、快捷方式图标 `launcher.ico` 与 scrcpy 投屏/断开图标统一改为蜂蜜色 `#B45309` + 白色手机/无线图形。
- 选择器界面改为浅色极简 + 蜂蜜强调主题：中性白/浅灰表面与描边，蜂蜜色只用于焦点环、选中条与强调状态点；移除内容区重复标题「选择应用投屏」、置顶/精简胶囊按钮（改由悬浮顶栏控制）及次数胶囊，包名改用等宽字体并提升小字对比度。
- 选择器改为 960×540 横版双栏（最小约 820×520，可调整大小）：左栏 236px 卡片集中「设备」（无线 IP / USB 实时探测状态）、「当前会话」（重连 + 新增断开，断开仅关闭本启动器记录的校验会话）与「整屏投屏」（USB / 无线两枚带状态 Secondary 按钮，不可用置灰并显示原因 Tooltip），底部显示版本号；右栏为 40px 圆角搜索框（自动聚焦、蜂蜜焦点环、清除 ×）、应用列表与 40px 底栏键帽提示条（↑↓ / ↵ / Esc + 单行摘要），移除底部常驻「打开投屏」主按钮。
- 应用列表分区与行内交互升级：新增「置顶 / 最近使用」分区标题（搜索时隐藏，不改变外部应用索引与滚动/键盘行为）；头像改为按包名稳定 hash 取色并显示白色首字；图钉改为标题后实心灰色；使用次数改为中性灰且不再带「次」；包名更弱化（选中行加深）；选中行右侧新增行内「打开 ↵」按钮（悬停反馈，点击直接启动），保留双击行 / 回车 / 右键菜单（右键命中改用列表 `IndexAt`）。
- 悬浮顶栏胶囊化为 172×40 深色胶囊 `#241F1A`（92%）+ `#51453A` 描边；按钮 36×32 r16，选中态 `#FFB95F` / 图标 `#4A2800`，与主窗共享 honey 令牌。
- 悬浮顶栏新增「尺寸」按钮：点击在 原始 → 960 高 → 1280 高 循环调整投屏窗口大小（宽度按视频比例推导，保持当前边框样式与置顶状态，精简模式下锁定）；新增「截屏」按钮：用 `PrintWindow` 捕获当前投屏画面，保存为 `data\screenshots\scrcpy_时间戳.png` 并尝试复制到剪贴板，托盘气泡提示成功/失败。
- 应用列表改为 C# 自绘控件 `AppListControl`：支持行 hover、键盘上下/Home/End/PageUp/PageDown/回车、滚轮与可拖动细滚动条、空态提示与「清除搜索」按钮；移除 `ListBox` OwnerDraw。
- 首次加载/刷新且无缓存时列表显示 C# 自绘骨架占位行（脉冲微光）；离线且已有缓存时在列表上方显示内联提示条「未连接手机 · 显示上次缓存，点击「刷新」重试」；刷新失败改为底栏红色内联错误提示，不再弹阻塞式 MessageBox。
- 细节打磨：窗口打开增加约 120ms 轻量淡入；搜索框聚焦显示蜂蜜色焦点环并同步放大镜颜色；按钮/筛选胶囊增加按下态，列表行 hover 显示手型光标，空态按钮增加按下态。
- 悬浮顶栏可发现性：首次投屏（无 `data\overlay-hint.txt` 标记）自动展示顶栏约 2.2 秒并弹一次托盘气泡说明入口与用法；顶部感应热区由 10px 加大到 14px。
- 应用列表行支持右键菜单：置顶 / 取消置顶（写回 `config.json` 的 `pinned`，即时重排并更新图钉标记，无需重启）、复制包名（写入剪贴板）。
- 新增纯逻辑 `Set-PackagePinned`（增删/去重/保序）与 `Set-PinnedInConfig`（保留其他配置字段写回 pinned），并补充单元测试。
- 左栏 USB / 无线整屏按钮与设备行状态化：窗口打开、激活、刷新完成时异步探测可用性（`adb devices` + 后台 `adb connect tcpip`，6 秒超时，不阻塞界面）；设备行显示已连接/未连接与序列号/IP，不可用按钮置灰、悬停显示具体原因（无 USB 设备 / 无线不可达）、点击不响应，连接设备后点左栏刷新或重新激活窗口即可恢复。
- 左栏「设备」标题旁的图标刷新按钮在刷新期间显示旋转指示器并禁用（Tooltip 同步为「正在后台更新应用列表…」），刷新完成、中断或被启动流程提前结束时自动恢复。
- 搜索框打开即自动聚焦；有输入时右侧显示清除按钮（×，悬停变色，点击清空并聚焦搜索框）；`Esc` 改为先清空搜索、再按一次关闭窗口；点击搜索卡片空白区域也会聚焦输入。
- 选择器内所有操作错误（找不到 scrcpy / 无可用设备 / 无线连接失败 / 重连失败 / 启动失败）统一改为搜索行下方的非阻塞内联提示条（error 为红点 + 浅红底，与离线 warning 共用同一条），不再弹出阻塞式 MessageBox；重新开始刷新时会清掉上一次错误提示。
- README 同步横版双栏布局、左栏设备/会话/整屏命令、列表分区与行内打开交互说明。

### 修复
- 悬浮顶栏改为贴 scrcpy 客户区顶部居中显示（普通窗口位于标题栏下方，不再压住标题栏与窗口按钮；精简无边框窗口保持原位），触发带同步改为客户区顶部 10px。
- 悬浮栏「截屏」改为按客户区裁剪后再保存/复制，不再包含标题栏与黑色边框。
- 「尺寸」预设与精简小窗改为按视频比例自适应：读取 scrcpy 客户区宽高比后再计算窗口宽度（精简高 640、预设高 960 / 1280），超出屏幕工作区时等比缩小并回落到工作区内，消除窗口两侧黑边。
- 修复精简模式启动后通过悬浮栏取消精简看不到标题栏：精简启动不再传 `--window-borderless`，改由启动器在 scrcpy 窗口出现后应用无边框样式（按视频比例计算尺寸，本机约 293×640），避免 SDL 窗口持续按无边框处理客户区；取消精简恢复标题栏时补回标题栏/边框外框，保持客户区视频比例不变。

## [0.2.0] - 2026-12-19

### 新增
- `src/lib/core.ps1`：拆出纯逻辑与日志（配置/参数构造/解析排序/缓存/会话/日志），不依赖 GUI，可不连手机测试。
- `tests/run-tests.ps1` + `tests/fixtures/`：零依赖单元测试（26 个用例，含日志轮转与跨进程并发写入）。
- `scripts/doctor.ps1`：只读环境体检（配置、scrcpy/adb 版本与设备、缓存、会话、日志、快捷方式、脚本 BOM）。
- `data/logs/launcher.log`：运行日志，覆盖启动、设备、应用解析、缓存刷新、投屏启动参数、会话、顶栏切换、配置写回；1MB 轮转。
- `src/app-chooser.ps1 -AutoPick <pkg> -DryRun`：只输出 scrcpy 参数 JSON，不启动、不连手机。
- `AGENTS.md`、`config.example.json`、`CHANGELOG.md`、`VERSION`（0.2.0）。
- `scripts/verify.ps1`：一键验证（.ps1 语法与 BOM、VERSION/CHANGELOG 一致性、单元测试、doctor 只读体检）。

### 变更
- 启动参数增加启动前校验：非法包名/序列号直接拦截；窗口标题清洗引号与换行，空标题回退为包名。
- 投屏窗口/任务栏图标支持 `assets/icons/scrcpy/`（经 `SCRCPY_ICON_DIR` 传入）。
- 原有 `.ps1` 统一为 UTF-8 with BOM（PS 5.1 中文需要）。
- README 同步目录结构、自检/调试命令与参数位置。

### 修复
- 参数校验失败或 `Process.Start` 异常不再被 `$ErrorActionPreference='SilentlyContinue'` 静默吞掉：改为显式捕获并写 ERROR 日志，界面弹出提示；选择器/重连仅在启动成功后关闭窗口。
- `-AutoPick` 启动失败输出 `LAUNCH_FAILED <pkg>` 并 exit `2`；`-AutoPick -DryRun` 参数非法输出 `INVALID_ARGS <原因>` 并 exit `2`。
- `-DryRun` 必须配合 `-AutoPick` 使用，且不能与 `-RefreshCache` 同用，误用直接报错并 exit `2`（不再打开界面或执行真实刷新）。
- 日志追加/轮转增加跨进程命名互斥锁（`scrcpy-launcher-log`），避免选择器与后台 `-RefreshCache` 并发写日志时互相干扰。
- `doctor.ps1` 读取日志末行显式使用 UTF-8，避免非 UTF-8 系统区域设置下中文乱码。

## 2026-12-19（历史记录）

- `1eb1286` docs: 统一 scrcpy 5.1 单安装说明与虚拟屏冻结排障
- `d330bfa` feat: 投屏窗口悬浮顶栏（置顶/精简实时切换）+ 升级 scrcpy 5.1 路径
- `8e65e28` fix: 移除列表悬停重绘，彻底消除鼠标滑动微闪
- `2faa734` / `544d7d7` fix: 列表悬停仅重绘变化行消除闪动，置顶窗口默认开启
- `39c05bb` / `81b58c9` feat: 应用列表缓存按 `refreshHours` 定期刷新
- `33b95c2` feat: 新增置顶/精简悬浮与重连应用，无黑窗启动并修复列表跳动
- `116a6c9` feat: 统一桌面快捷方式为 scrcpy-launcher 并更新图标
- `a8a2694` feat: 初始化 scrcpy-launcher 桌面投屏工具

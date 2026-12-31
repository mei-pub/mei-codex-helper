# MeiCodexHelper 交互与视觉全面升级设计文档

- **日期**：2026-12-31
- **分支**：`feat/ui-polish`
- **范围**：macOS（SwiftUI + AppKit + `engine.sh` + `gen-icon.swift`）与 Windows（定制 Tkinter + Win11 DWM + 托盘浮窗 + `build.py` 图标）双端统一改版，并新增白盒流量监测可视化与 ChatGPT 重启/更新护航能力。

---

## 1. 背景与目标

当前版本底层能力完整（TLS 指纹中继、CONNECT MITM 代理、远程控制 WS 隧道、多配置方案），但两端的界面和交互仍停留在「功能拼装期」：
- macOS 顶部 Tab + 挤占 220px 空间的黑绿日志框 + 灰块堆叠的菜单栏面板，缺乏视觉层次，按钮和文案易换行；
- Windows 仍使用原生默认样式的 ttk/Tkinter 控件，且仅有右键文本菜单、缺少现代化托盘弹出面板；
- 应用图标偏防火墙/杀软风格，未体现「为 AI 智能体保驾护航」的产品气质；
- ChatGPT 已运行时点击「启动」无法真正重启，且 App 内更新重启后会丢失代理与证书参数注入导致断连；
- 用户无法直观看到背后的中继、MITM 代理、上游 SOCKS 如何打通每一次对话、Codex 编码与远程控制。

### 核心目标
1. **双端统一现代视觉语言**：极简深空/自适应浅色工具风（对标 OrbStack / Linear），主窗口默认放大至 **`1080 × 700`**（最小 **`960 × 640`**），彻底消除按钮与卡片换行。
2. **新应用图标（「破云领航」方案 3）**：流线领航翼 + AI 星芒航标 + 柔光尾迹，同步覆盖 macOS `.icns`、菜单栏单色小图标、Windows `.ico` 及托盘图标。
3. **双端一致的弹出面板**：macOS 顶部菜单栏弹出面板（330px）+ Windows 右下角任务栏上弹无边框圆角托盘浮窗（330px，失焦自动隐藏；右键保留系统兜底菜单）。
4. **ChatGPT 智能启停/重启 + 更新护航**：
   - 所有入口统一：未启动显示「启动 ChatGPT」，已运行显示「重启 ChatGPT」（真正优雅退出后重新注入增强参数冷启动）。
   - 新增「更新 ChatGPT」按钮：开启更新护航监听（持续 5 分钟或手动结束），自动识别 App 内更新完成后新拉起的无注入进程，自动重启补注增强参数并通知用户。
5. **macOS Dock 图标动态联动**：主窗口打开/可见时切换 `.regular` 显示 Dock 图标；主窗口全部关闭后切回 `.accessory` 隐藏 Dock，菜单栏图标常驻不受影响。
6. **白盒「流量监测」可视化页面**：基于真实 `relay-access.log` 与 `tlsproxy.log` 增量解析，实时驱动动态粒子流拓扑画布，白盒化展示 `ChatGPT 桌面端 / Codex CLI / 远程控制 WS` → `Relay TLS 中继 / CONNECT MITM` → `上游 SOCKS` → `OpenAI 云端` 的实时请求流向、延迟与自愈状态。

### 非目标
- 不改动底层 `core/relay.py`、`core/tlsproxy.py` 的核心代理转发协议（仅在需要时提供只读日志解析工具函数，保持零侵入）。
- 不引入 Electron / PyQt6 等使 Windows 单文件体积膨胀 50MB+ 的重型框架。

---

## 2. 技术实现方案选型

### macOS 端
- **纯 SwiftUI + AppKit（macOS 13+，零第三方依赖）**，继续由 `mac/build.sh` 通过 `swiftc` 直接编译打包（可拆分为多个 `.swift` 源文件如 `Theme.swift`、`TrafficView.swift`、`App.swift` 保持清晰可维护）。
- 流量拓扑画布采用 SwiftUI `Canvas` + `TimelineView(.animation)` 60fps 原生渲染。
- Dock 联动通过监听主窗口的 `NSWindow` 显示/关闭事件动态调用 `NSApp.setActivationPolicy(.regular / .accessory)`。

### Windows 端
考虑了三种方案：
1. **方案 A（采用）：深度定制 `tkinter` + `Canvas` 自绘圆角卡片/按钮/侧边栏/拓扑画布 + Win11 DWM 深色标题栏（`ctypes`）+ 高 DPI 感知（`SetProcessDpiAwareness`）+ 无边框圆角托盘浮窗（`Toplevel(overrideredirect)`）**
   - 权衡：零新增重依赖，单文件 exe 体积与启动速度不变，UI 与交互可控度最高，可完整实现深/浅色主题与动态流量画布。
2. 方案 B：`customtkinter` — 新增外部依赖，单文件冷启动略慢且自定义拓扑画布仍需原生 `Canvas`。
3. 方案 C：`pywebview`（WebView2）— 需维护 JS-Python 桥接且强依赖目标机 WebView2 运行时。

最终采用 **macOS 纯 SwiftUI + Windows 方案 A**。

---

## 3. 信息架构与页面设计

### 3.1 主窗口（1080 × 700，最小 960 × 640）
- **左侧导航栏（204px）**：
  - 顶部：新「破云领航」品牌图标 + 名称 + 当前启用配置方案状态点。
  - 4 个核心页面入口：
    1. **概览（Dashboard）**：带在线计数徽章（如 `6/6`）
    2. **流量监测（Traffic）**：带实时脉动指示点
    3. **实时日志（Logs）**
    4. **配置方案（Settings）**
  - 底部工具区：`诊断检查`（弹窗报告）、`打开日志目录`、`维护与卸载`（弹出菜单：Windows 含 `安装 / 修复环境`，双端含 `停止全部服务…`、`卸载并还原配置…`）。

### 3.2 概览页（Dashboard）
- **Hero 状态横幅**：整体健康指示（脉动绿点/琥珀警告）+ 在线比例胶囊 + 当前方案摘要（上游 SOCKS / 指纹 / 看门狗周期）+ 右侧单行不换行按钮组：
  - `重启服务`
  - `↻ 更新 ChatGPT`（点击后展示「更新护航中」状态横幅，可随时取消）
  - 主按钮：未启动时 `▶ 启动 ChatGPT`，运行中时 `↻ 重启 ChatGPT`
- **6 项核心组件卡片（2 × 3 网格）**：
  - 卡片展示：状态点 + 组件名、等宽端口/类型徽章（`:8943` / `:8945` / `:8944` / `:7890` / `进程` / `WS 隧道`）+ 简短职责说明 + 右侧状态胶囊与单卡操作按钮（`重启`；ChatGPT 卡片随状态显示 `启动` 或 `重启`）。
  - 异常卡片自动红框高亮并突出修复按钮。
- **底部最新活动条**：单行展示最近一条实时请求，右侧提供 `流量可视化 →` 与 `日志 →` 快捷跳转。

### 3.3 流量监测页（Traffic Monitor，用户视角 + 白盒可视化）
- **核心设计原则**：不过度堆砌晦涩的底层协议路径，而是将每一条真实请求**翻译为用户听得懂的场景语义**，让用户直观感知 MeiCodexHelper 正在为哪些具体体验保驾护航，同时保留轻技术副标满足排障需求。
- **顶部 4 格用户视角 KPI 指标卡**：
  - **今日护航次数**：累计打通请求数与通畅率
  - **对话 / 编码响应**：最近一次模型处理耗时（如 `138 ms`）与当前伪装指纹
  - **远程控制支撑**：实时连接状态（`已连接 · 随时可控` / `待机中`）
  - **波动无感自愈**：自动重试成功次数（`0 次中断`）
- **实时请求流向拓扑画布（核心视区，高度 ≥ 300px）**：
  - 3 列 7 节点（用户视角主标题 + 轻技术副标）：
    - 入口列：`ChatGPT 对话与生图`、`Codex 编程助手`、`远程控制连接`
    - 本地护航列：`智能指纹中继 (:8943)`、`安全隧道桥接 (:8944)`
    - 出口与云端：`出口代理 (:7890)` → `OpenAI 云端`
  - **画布实时场景播报条**：动态展示当前正在护航的用户动作（如 `💬 接收会话请求 → 响应模型处理结果 (142ms)`、`🎨 响应生图与媒体结果`、`🔗 支撑远程控制连接保持在线`）。
  - 贝塞尔航道连线 + 按真实日志增量解析实时发射的彩色发光粒子：
    - 靛蓝粒子：接收会话请求 / 响应模型处理结果（`/conversation`、`/responses`）
    - 天蓝粒子：Codex 编程请求 / 返回代码结果（`/codex/`）
    - 粉紫粒子：响应生图 / 媒体附件结果（`image` / `dalle` / `files` / `oaiusercontent`）
    - 翠绿粒子：支撑远程控制连接（`/wham/remote/control/` 及 WS 隧道保活）
    - 琥珀粒子：网络抖动自动重试自愈（`retry` / `curl 7/35`）
- **底部实时护航记录流**：每条记录以「时间 + 场景标签 + 用户白话描述（如“响应模型处理结果 · 142ms”）+ 浅色原始摘要」呈现（保留最近 40 条）。
- **数据源**：由公共解析逻辑（`core/traffic.py` 及 Swift 对应解析器）增量读取 `relay-access.log` 与 `tlsproxy.log`（每 1 秒轮询增量偏移），无新流量时保持静默待机脉冲，不伪造业务请求。

### 3.4 实时日志页（Logs）
- 独立全高视图，支持 `Relay 中继` / `TLS 代理` 切换、关键字实时过滤、自动刷新开关、一键复制。
- 深色等宽日志区，按时间戳/状态级别着色（200/101 绿、WARN/4xx 琥珀、ERR/5xx 红）。

### 3.5 配置方案页（Settings）
- 左侧方案列表（新建 / 复制 / 删除 / 当前启用绿点标识）+ 右侧分组卡片表单（上游代理出口、本地监听端口、高级选项 + Windows 独有 ChatGPT 路径选择）+ 底部吸底操作栏（`仅保存` / `保存并启用`）。

### 3.6 弹出面板（macOS 菜单栏 & Windows 托盘浮窗，330px）
- 头部：新品牌图标 + 标题 + 整体状态与当前方案 + `6/6` 徽章。
- 2 × 3 紧凑服务状态胶囊（异常项红框提示，点击直接恢复/重启）。
- 主操作行：左 60% 智能 `启动 / 重启 ChatGPT` 主按钮 + 右 40% `↻ 更新` 按钮。
- 快捷行：`重启服务` / `流量监测` / `诊断`。
- 底部栏：`主窗口`、`配置方案`、右侧 `退出`。
- **Windows 托盘浮窗定位与交互**：左键点击托盘图标时计算屏幕工作区右下角坐标（任务栏上方留 8px 间距）弹出无边框圆角 `Toplevel`，监听 `FocusOut` 自动隐藏；右键托盘图标仍弹出原生 `pystray` 兜底菜单。

---

## 4. 关键交互机制设计

### 4.1 ChatGPT 真正重启（`restart-chatgpt`）
- **macOS (`mac/engine.sh`)**：
  1. `osascript -e 'tell application "ChatGPT" to quit'` 请求优雅退出；
  2. 轮询等待最多 5 秒直到 `pgrep -x ChatGPT` 消失（超时则 `pkill -TERM -x ChatGPT` 再等 2 秒）；
  3. 调用完整 `open -a ChatGPT --env ... --args --proxy-server=...` 冷启动。
- **Windows (`windows/app.py`)**：
  1. 若 `ChatGPT.exe` 运行中，先 `taskkill /IM ChatGPT.exe /T` 请求优雅关闭，等待最多 5 秒，超时追加 `/F`；
  2. 确认进程退出后以完整增强 `env` + `--proxy-server` 参数冷启动。

### 4.2 ChatGPT 更新护航（Update Escort）
- 点击「更新 ChatGPT」后：
  1. 记录当前 ChatGPT 进程 PID（若未运行则先带增强参数启动并拉起窗口方便用户在 App 内点击检查更新）；
  2. 启动后台 **更新护航监视器（5 分钟超时，可随时手动取消）**：
     - 每 2 秒检查 ChatGPT 进程 PID 列表及应用版本（macOS `CFBundleVersion` / Windows 可执行文件版本或新进程命令行）；
     - 一旦检测到新拉起的 ChatGPT 进程 **PID 变化且启动参数中缺少 `--proxy-server=`**（即 App 内更新器自行重启的无注入实例）：
     - 立即自动执行 `restart-chatgpt` 补注全部增强参数，并推送界面 Toast + 状态提示「检测到 ChatGPT 更新重启，已自动重新注入增强参数」。

### 4.3 macOS Dock 图标动态切换
- 应用启动时保持 `NSApp.setActivationPolicy(.accessory)`（仅菜单栏常驻，无 Dock 图标）。
- 主窗口打开（`onAppear` / `NSWindowDelegate`）：调用 `NSApp.setActivationPolicy(.regular)` 并 `NSApp.activate(ignoringOtherApps: true)`，Dock 立即显示新应用图标。
- 主窗口关闭（`windowWillClose` 且无其他可见主窗口）：调用 `NSApp.setActivationPolicy(.accessory)`，Dock 图标隐藏，菜单栏常驻面板不受影响。

---

## 5. 新应用图标资产（「破云领航」）
- **主色**：深靛紫 `#3730A3` → 靛蓝 `#4F46E5` → 晴空蓝 `#0284C7` 圆角底座，微弱白色内描边。
- **图形**：向右上方腾跃的折纸领航翼（柔白渐变）+ 左下柔光尾迹 + 左上青色 AI 四芒星芒 + 右下翠绿在线光点。
- **生成脚本同步更新**：
  - `mac/Assets/gen-icon.swift`：用 CoreGraphics/AppKit 绘制矢量路径并重新生成 `AppIcon.iconset` 与 `AppIcon.icns`；菜单栏状态图标采用简洁单色领航翼模板图（`isTemplate = true` 自动适配深浅色菜单栏）。
  - `windows/build.py`：用 Pillow 超采样抗锯齿（4× supersampling）绘制同一套「破云领航」图标，输出 `assets/icon.ico` 与 `assets/tray.png`。

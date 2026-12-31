# MeiCodexHelper 交互与视觉全面升级实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在 `feat/ui-polish` 分支上完成 macOS 与 Windows 双端现代极简工具风 UI 重构、「破云领航」新应用图标、Windows 托盘弹出面板、ChatGPT 智能重启与更新护航、macOS Dock 图标联动以及用户视角白盒「流量监测」实时可视化页。

**Architecture:**
- 新增跨平台日志语义解析器 `core/traffic.py`，将 `relay-access.log` 与 `tlsproxy.log` 的真实流量增量翻译为用户视角场景事件（接收会话请求、响应模型处理结果、响应生图结果、支撑远程控制连接、网络抖动无感重试）。
- macOS 端拆分为 `Theme.swift`、`TrafficMonitor.swift`、`App.swift`（纯 SwiftUI + AppKit，零第三方依赖，`mac/build.sh` 通过 `swiftc` 一次性编译），并由 `mac/engine.sh` 提供 `restart-chatgpt` 与 `chatgpt-info` 进程检测。
- Windows 端保持单文件 PyInstaller 零膨胀架构，拆分为 `windows/ui_theme.py`、`windows/traffic_view.py`、`windows/tray_popover.py`、`windows/app.py`，使用定制深浅色 Tkinter + 高 DPI + Win11 DWM 标题栏 + 无边框圆角托盘浮窗。

**Tech Stack:** Swift 5 / SwiftUI / AppKit / CoreGraphics (`macOS 13+`), Python 3 / Tkinter / Pillow / pystray / PyInstaller (`Windows 10/11`), Bash (`mac/engine.sh`).

**Spec:** `docs/superpowers/specs/2026-12-31-ui-visual-redesign-design.md`

## Global Constraints
- macOS 最低版本 `LSMinimumSystemVersion = 13.0`，零外部 Swift 包依赖，须能通过 `bash mac/build.sh` 直接编译打包成功。
- Windows 保持 `windows/requirements-build.txt` 零新增重型 GUI 框架（不引入 PyQt/Electron/pywebview）。
- 主窗口默认尺寸 `1080 × 700`，最小尺寸 `960 × 640`，所有按钮与卡片标题不换行。
- 所有入口的 ChatGPT 按钮遵循同一规则：未运行显示「启动 ChatGPT」，运行中显示「重启 ChatGPT」，并配有「更新 ChatGPT」护航入口。
- 不破坏现有工作区中用户未提交的 `core/relay.py`、`core/tlsproxy.py`、`README.md` 与 `mac/engine.sh` 原有修复逻辑。

## Review Focus
- `relay-access.log` / `tlsproxy.log` 不存在、为空、或被日志轮转截断时，流量监测解析器必须安全降级为空状态而不抛出异常或卡死。
- ChatGPT 进程无响应（拒绝优雅退出）时，`restart-chatgpt` 必须在 5s 超时后强制终止并完成重注冷启动，不能无限挂起 UI 线程。
- 更新护航监视器必须在 5 分钟超时或用户手动取消后干净停止，且不可反复死循环重启已经带 `--proxy-server=` 参数的正常 ChatGPT 进程。
- macOS 主窗口关闭后 Dock 图标隐藏，再次从菜单栏打开主窗口时必须正确恢复 `.regular` 并置顶激活，不丢失菜单栏图标。
- Windows 托盘浮窗在高 DPI 缩放或任务栏位于非默认位置时，坐标计算必须钳制在可见屏幕范围内，防止浮窗跑出屏幕外。

---

### Task 1: 公共用户视角流量语义解析器 (`core/traffic.py`) 与单元测试

**Files:**
- Create: `core/traffic.py`
- Create: `tests/test_traffic.py`

**Interfaces:**
- Produces:
  - `classify_line(source: str, line: str) -> dict | None`
  - `TrafficTailer(logs_dir: str)` with `.poll() -> dict` returning `{"events": [...], "stats": {"total": int, "ok": int, "retries": int, "remote_live": bool, "last_latency_ms": int | None, "last_story": str}}`

- [ ] **Step 1: Write failing tests in `tests/test_traffic.py`** covering chat request/response, Codex code response, image/media generation response, remote control WS 101 & tunnel close, retry auto-heal, MITM CONNECT, missing/empty/truncated log files.
- [ ] **Step 2: Run pytest / unittest to verify failure.**
- [ ] **Step 3: Implement `core/traffic.py`** with clean regex/keyword semantic mapping and safe incremental file offset tracking (handling truncation/rotation).
- [ ] **Step 4: Run tests and confirm all pass.**

---

### Task 2: 「破云领航」应用图标双端重制

**Files:**
- Modify: `mac/Assets/gen-icon.swift`
- Regenerate: `mac/Assets/AppIcon.iconset/*`, `mac/Assets/AppIcon.icns`
- Modify: `windows/build.py:33-53` (icon drawing function)

- [ ] **Step 1: Update `mac/Assets/gen-icon.swift`** to draw the「破云领航」vector icon (`#3730A3` → `#4F46E5` → `#0284C7` squircle, soft glow trails, origami escort wing, cyan 4-point AI sparkle, emerald live dot).
- [ ] **Step 2: Run `swift mac/Assets/gen-icon.swift mac/Assets/AppIcon.iconset && iconutil -c icns mac/Assets/AppIcon.iconset -o mac/Assets/AppIcon.icns`** and verify exit code 0 & non-empty `.icns`.
- [ ] **Step 3: Update `draw(size)` in `windows/build.py`** using 4× supersampling Pillow vector drawing matching「破云领航」, and run a quick Pillow smoke script to verify `windows/assets/icon.ico` and `windows/assets/tray.png` generate cleanly.

---

### Task 3: macOS 引擎层增强 (`mac/engine.sh` & `mac/build.sh`)

**Files:**
- Modify: `mac/engine.sh` (add `restart-chatgpt`, `chatgpt-info`)
- Modify: `mac/build.sh` (compile all `MeiCodexHelper/*.swift` files)

**Interfaces:**
- Produces:
  - `engine.sh restart-chatgpt`: gracefully quits running ChatGPT (up to 5s, fallback `pkill -TERM`), then cold-launches with full proxy/CA env injection.
  - `engine.sh chatgpt-info`: outputs JSON `{"running": bool, "pid": int|null, "injected": bool}`.

- [ ] **Step 1: Add `cmd_restart_chatgpt` and `cmd_chatgpt_info` to `mac/engine.sh`** and wire them into the `case` dispatcher without disturbing existing uncommitted edits.
- [ ] **Step 2: Verify `bash -n mac/engine.sh` syntax check and test `bash mac/engine.sh chatgpt-info` outputs valid JSON.**
- [ ] **Step 3: Update `mac/build.sh`** so `swiftc` compiles `MeiCodexHelper/*.swift`.

---

### Task 4: macOS SwiftUI 全面改版 (`Theme.swift`, `TrafficMonitor.swift`, `App.swift`)

**Files:**
- Create: `mac/MeiCodexHelper/Theme.swift`
- Create: `mac/MeiCodexHelper/TrafficMonitor.swift`
- Modify: `mac/MeiCodexHelper/App.swift`

- [ ] **Step 1: Create `Theme.swift`** defining adaptive Dark/Light palette tokens, reusable surface cards, status badges, and vector「破云领航」SwiftUI `BrandIconView` + monochrome menu bar `NSImage` template helper.
- [ ] **Step 2: Create `TrafficMonitor.swift`** with incremental log reader for `relay-access.log` & `tlsproxy.log` translating real lines into user-perspective stories (`接收会话请求`、`响应模型处理结果`、`响应生图 / 媒体结果`、`支撑远程控制连接`、`网络抖动自动重试`) + 60fps SwiftUI `Canvas` + `TimelineView` animated Bezier flow topology + 4 KPI cards + semantic event feed.
- [ ] **Step 3: Refactor `App.swift`**:
  - `1080 × 700` default (`minWidth: 960, minHeight: 640`), 4-item left sidebar (`概览` / `流量监测` / `实时日志` / `配置方案`) + footer (`诊断检查` / `打开日志目录` / `维护与卸载`).
  - Dynamic macOS Dock visibility (`WindowAccessor` / `NSWindowDelegate` switching `.regular` on open and `.accessory` when main window closes).
  - Smart ChatGPT Launch/Restart button everywhere + Update Escort 5-minute watcher (polling `chatgpt-info`, auto-restarting un-injected new PID).
  - Redesigned 330px `MenuBarExtra` popover aligned 1:1 with the v3 spec.
- [ ] **Step 4: Build macOS app via `bash mac/build.sh`** and fix any compiler warnings/errors until it compiles cleanly.

---

### Task 5: Windows 全面改版 (`ui_theme.py`, `traffic_view.py`, `tray_popover.py`, `app.py`, `build.py`)

**Files:**
- Create: `windows/ui_theme.py`
- Create: `windows/traffic_view.py`
- Create: `windows/tray_popover.py`
- Modify: `windows/app.py`
- Modify: `windows/build.py` (ensure `core/traffic.py` is bundled if needed — already copies entire `../core` folder!)

- [ ] **Step 1: Create `windows/ui_theme.py`** with Dark/Light theme palettes matching macOS, DPI awareness helper, Win11 DWM titlebar tinting via `ctypes`, and reusable rounded Canvas card/button/pill helpers.
- [ ] **Step 2: Create `windows/traffic_view.py`** consuming `core/traffic.py` (`TrafficTailer`) to render the 4 user-perspective KPI cards, live story banner, animated Bezier particle flow Tkinter `Canvas`, and semantic event feed.
- [ ] **Step 3: Create `windows/tray_popover.py`** implementing the 330px frameless rounded Windows tray flyout anchored cleanly above the bottom-right taskbar (clamped to screen bounds, auto-hide on `FocusOut`), with 2×3 service pills, smart Launch/Restart + Update Escort row, quick actions, and footer.
- [ ] **Step 4: Refactor `windows/app.py`** to `1080 × 700` (min `960 × 640`), 4-page left sidebar layout, true `restart_chatgpt()`, Update Escort background watcher, diagnostic report modal, maintenance menu, and left-click tray popover + right-click fallback menu.
- [ ] **Step 5: Verify all Python modules with `python3 -m py_compile` and run `tests/test_traffic.py` + smoke tests.**

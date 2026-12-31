import SwiftUI
import AppKit

// MARK: - 引擎桥接

enum Engine {
    static var path: String {
        (Bundle.main.resourcePath ?? "/Applications/MeiCodexHelper.app/Contents/Resources") + "/engine.sh"
    }

    @discardableResult
    static func run(_ args: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [path] + args
        p.environment = ProcessInfo.processInfo.environment
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        try? p.run()
        p.waitUntilExit()
        return String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    }

    static func runAsync(_ args: [String], done: @escaping (String) -> Void) {
        DispatchQueue.global().async {
            let out = run(args)
            DispatchQueue.main.async { done(out) }
        }
    }
}

// MARK: - 状态模型与更新护航

struct SvcState: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let state: String // ok / down
    var isOK: Bool { state == "ok" }
}

struct ChatGPTInfo: Codable {
    let running: Bool
    let pid: Int?
    let injected: Bool
}

final class StatusStore: ObservableObject {
    @Published var services: [SvcState] = []
    @Published var busy = false
    @Published var doctorOutput: String?
    @Published var toastMessage: String?
    @Published var updateEscortActive = false

    private var refreshTimer: Timer?
    private var escortTimer: Timer?
    private var escortDeadline: Date?
    private var escortInitialPID: Int?
    private var escortReinjecting = false

    var okCount: Int { services.filter(\.isOK).count }
    var allOK: Bool { !services.isEmpty && okCount == services.count }
    var chatgptRunning: Bool {
        services.first(where: { $0.id == "chatgpt" })?.isOK ?? false
    }

    init() {
        refresh()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    func showToast(_ msg: String) {
        toastMessage = msg
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.2) { [weak self] in
            if self?.toastMessage == msg { self?.toastMessage = nil }
        }
    }

    func refresh() {
        Engine.runAsync(["status-json"]) { [weak self] out in
            let dec = JSONDecoder()
            if let data = out.data(using: .utf8),
               let list = try? dec.decode([SvcState].self, from: data) {
                self?.services = list
            }
        }
    }

    func act(_ args: [String], label: String) {
        busy = true
        Engine.runAsync(args) { [weak self] out in
            self?.busy = false
            let last = out.split(separator: "\n").last.map(String.init) ?? "已完成"
            self?.showToast("\(label)：\(last)")
            self?.refresh()
        }
    }

    /// 统一智能操作：ChatGPT 已运行则真正重启（退出并重注冷启动），未运行则带增强参数冷启动
    func launchOrRestartChatGPT() {
        if chatgptRunning {
            act(["restart-chatgpt"], label: "重启 ChatGPT")
        } else {
            act(["launch-chatgpt"], label: "启动 ChatGPT")
        }
    }

    /// 开启「更新护航」：监听 ChatGPT App 内更新后的无注入重启，自动补注增强参数
    func startUpdateEscort() {
        if updateEscortActive {
            showToast("更新护航已开启，请在 ChatGPT 内检查并安装更新")
            return
        }
        updateEscortActive = true
        escortDeadline = Date().addingTimeInterval(300) // 5 分钟护航窗口
        escortReinjecting = false

        Engine.runAsync(["chatgpt-info"]) { [weak self] out in
            guard let self = self else { return }
            let info = self.decodeChatGPTInfo(out)
            self.escortInitialPID = info?.pid
            if info?.running != true {
                self.act(["launch-chatgpt"], label: "启动 ChatGPT 准备更新")
            } else {
                self.showToast("更新护航已开启：请在 ChatGPT 内完成更新，重启后将自动重新注入参数")
            }
            self.escortTimer?.invalidate()
            self.escortTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
                self?.pollUpdateEscort()
            }
        }
    }

    func stopUpdateEscort() {
        escortTimer?.invalidate()
        escortTimer = nil
        updateEscortActive = false
        escortDeadline = nil
        escortInitialPID = nil
        escortReinjecting = false
    }

    private func pollUpdateEscort() {
        guard updateEscortActive else { return }
        if let deadline = escortDeadline, Date() > deadline {
            stopUpdateEscort()
            showToast("更新护航已超时自动结束")
            return
        }
        guard !escortReinjecting else { return }

        Engine.runAsync(["chatgpt-info"]) { [weak self] out in
            guard let self = self, self.updateEscortActive, !self.escortReinjecting else { return }
            guard let info = self.decodeChatGPTInfo(out) else { return }
            if info.running && !info.injected {
                // 检测到新拉起且未带 --proxy-server= 参数的 ChatGPT 进程（典型 App 内更新重启）
                self.escortReinjecting = true
                self.showToast("检测到 ChatGPT 更新重启，正在自动重新注入增强参数…")
                Engine.runAsync(["restart-chatgpt"]) { [weak self] _ in
                    self?.stopUpdateEscort()
                    self?.refresh()
                    self?.showToast("ChatGPT 更新护航完成，已重新注入增强参数")
                }
            } else if info.running && info.injected && self.escortInitialPID == nil {
                self.escortInitialPID = info.pid
            }
        }
    }

    private func decodeChatGPTInfo(_ out: String) -> ChatGPTInfo? {
        guard let data = out.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(ChatGPTInfo.self, from: data)
    }

    func runDoctor() {
        busy = true
        Engine.runAsync(["doctor"]) { [weak self] out in
            self?.busy = false
            self?.doctorOutput = out
            self?.refresh()
        }
    }

    static func restartTarget(for id: String) -> String? {
        switch id {
        case "relay", "relayplain": return "relay"
        case "connect": return "tlsproxy"
        case "daemon": return "daemon"
        default: return nil
        }
    }

    static func displayMeta(for svc: SvcState) -> (title: String, badge: String, desc: String) {
        let port: String? = svc.name.split(separator: ":").last.flatMap { raw in
            let digits = String(raw.prefix(while: \.isNumber))
            return digits.isEmpty ? nil : ":\(digits)"
        }
        switch svc.id {
        case "relay":      return ("Relay 中继 · HTTPS", port ?? ":8943", "TLS 指纹伪装主通道")
        case "relayplain": return ("Relay 中继 · 明文", port ?? ":8945", "本地明文回环监听")
        case "connect":    return ("CONNECT 代理", port ?? ":8944", "HTTPS / WS 隧道桥接")
        case "proxy":      return ("上游 SOCKS 代理", port ?? ":7890", "外部 Clash / Surge 出口")
        case "chatgpt":    return ("ChatGPT 桌面端", "进程", "增强参数注入状态")
        case "daemon":     return ("远程控制通道", "WS 隧道", "受控端长连接守护")
        default:           return (svc.name, "服务", "核心组件")
        }
    }

    static func shortName(for svc: SvcState) -> String {
        switch svc.id {
        case "relay":      return "Relay HTTPS"
        case "relayplain": return "Relay 明文"
        case "connect":    return "CONNECT 代理"
        case "proxy":      return "上游 SOCKS"
        case "chatgpt":    return "ChatGPT"
        case "daemon":     return "远程控制"
        default:           return svc.name
        }
    }
}

// MARK: - 配置模型 (多配置)

struct Profile: Codable, Identifiable, Equatable {
    var id: String { name }
    var name: String
    var proxy_socks_host: String
    var proxy_socks_port: Int
    var relay_tls_port: Int
    var relay_plain_port: Int
    var connect_proxy_port: Int
    var impersonate: String
    var upstream_host: String
    var remote_control: Bool
    var watch_interval_sec: Int

    static func blank(name: String) -> Profile {
        Profile(
            name: name, proxy_socks_host: "127.0.0.1", proxy_socks_port: 7890,
            relay_tls_port: 8943, relay_plain_port: 8945, connect_proxy_port: 8944,
            impersonate: "safari17_0", upstream_host: "chatgpt.com",
            remote_control: true, watch_interval_sec: 60
        )
    }

    static func fromConfig(_ name: String) -> Profile {
        var p = Profile.blank(name: name)
        let json = (try? String(contentsOfFile: ProfileStore.configPath, encoding: .utf8)) ?? ""
        if let data = json.data(using: .utf8),
           let d = try? JSONDecoder().decode([String: JSONValue].self, from: data) {
            if let v = d["proxy_socks_host"]?.stringValue ?? d["clash_socks_host"]?.stringValue { p.proxy_socks_host = v }
            if let v = d["proxy_socks_port"]?.intValue ?? d["clash_socks_port"]?.intValue { p.proxy_socks_port = v }
            if let v = d["relay_tls_port"]?.intValue { p.relay_tls_port = v }
            if let v = d["relay_plain_port"]?.intValue { p.relay_plain_port = v }
            if let v = d["connect_proxy_port"]?.intValue { p.connect_proxy_port = v }
            if let v = d["impersonate"]?.stringValue { p.impersonate = v }
            if let v = d["upstream_host"]?.stringValue { p.upstream_host = v }
            if let v = d["remote_control"]?.boolValue { p.remote_control = v }
            if let v = d["watch_interval_sec"]?.intValue { p.watch_interval_sec = v }
        }
        return p
    }
}

enum JSONValue: Codable {
    case string(String), int(Int), bool(Bool), other
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let v = try? c.decode(Bool.self) { self = .bool(v); return }
        if let v = try? c.decode(Int.self) { self = .int(v); return }
        if let v = try? c.decode(String.self) { self = .string(v); return }
        self = .other
    }
    func encode(to encoder: Encoder) throws {}
    var stringValue: String? { if case .string(let v) = self { return v }; return nil }
    var intValue: Int? { if case .int(let v) = self { return v }; return nil }
    var boolValue: Bool? { if case .bool(let v) = self { return v }; return nil }
}

final class ProfileStore: ObservableObject {
    static var dir: String { NSHomeDirectory() + "/Library/Application Support/MeiCodexHelper/profiles" }
    static var configPath: String { NSHomeDirectory() + "/Library/Application Support/MeiCodexHelper/config.json" }
    static var activePath: String { NSHomeDirectory() + "/Library/Application Support/MeiCodexHelper/active_profile" }

    @Published var profiles: [Profile] = []
    @Published var active: String = ""
    @Published var applying = false
    @Published var message: String?

    init() { reload() }

    var activeProfile: Profile {
        profiles.first(where: { $0.name == active }) ?? Profile.blank(name: "默认")
    }

    func reload() {
        let fm = FileManager.default
        try? fm.createDirectory(atPath: Self.dir, withIntermediateDirectories: true)
        var list: [Profile] = []
        if let files = try? fm.contentsOfDirectory(atPath: Self.dir) {
            for f in files.filter({ $0.hasSuffix(".json") }).sorted() {
                if let data = fm.contents(atPath: Self.dir + "/" + f),
                   let p = try? JSONDecoder().decode(Profile.self, from: data) {
                    list.append(p)
                }
            }
        }
        if list.isEmpty {
            let seed = Profile.fromConfig("默认")
            list.append(seed)
            save(seed)
        }
        profiles = list
        active = (try? String(contentsOfFile: Self.activePath, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? list[0].name
    }

    private func file(for p: Profile) -> String { Self.dir + "/" + slug(p.name) + ".json" }

    func slug(_ s: String) -> String {
        s.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
    }

    func save(_ p: Profile) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(p) {
            try? data.write(to: URL(fileURLWithPath: file(for: p)))
        }
    }

    func delete(_ p: Profile) {
        guard profiles.count > 1 else { return }
        try? FileManager.default.removeItem(atPath: file(for: p))
        if active == p.name { activate(profiles.first { $0.id != p.id }!, restart: false) }
        reload()
    }

    func isActive(_ p: Profile) -> Bool { p.name == active }

    func activate(_ p: Profile, restart: Bool = true) {
        applying = true
        message = nil
        DispatchQueue.global().async {
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? enc.encode(p) {
                try? data.write(to: URL(fileURLWithPath: Self.configPath))
            }
            try? p.name.write(toFile: Self.activePath, atomically: true, encoding: .utf8)
            if restart { _ = Engine.run(["restart"]) }
            DispatchQueue.main.async {
                self.applying = false
                self.message = restart ? "已启用「\(p.name)」并重启服务" : "已启用「\(p.name)」"
                self.reload()
            }
        }
    }
}

// MARK: - 应用入口与路由

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ n: Notification) {
        // 默认仅菜单栏常驻；主窗口打开时由 MainWindowDockSync 切为 .regular 显示 Dock 图标
        NSApp.setActivationPolicy(.accessory)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { false }
}

enum MainTab: String, CaseIterable {
    case dashboard, traffic, logs, settings

    var title: String {
        switch self {
        case .dashboard: return "概览"
        case .traffic:   return "流量监测"
        case .logs:      return "实时日志"
        case .settings:  return "配置方案"
        }
    }

    var icon: String {
        switch self {
        case .dashboard: return "square.grid.2x2"
        case .traffic:   return "waveform.path.ecg"
        case .logs:      return "terminal"
        case .settings:  return "slider.horizontal.3"
        }
    }
}

final class TabRouter: ObservableObject {
    @Published var tab: MainTab = .dashboard
}

@main
struct MeiCodexHelperApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var dlg
    @StateObject private var status = StatusStore()
    @StateObject private var profiles = ProfileStore()
    @StateObject private var traffic = TrafficStore()
    @StateObject private var router = TabRouter()

    var body: some Scene {
        MenuBarExtra {
            MenuContent()
                .environmentObject(status)
                .environmentObject(profiles)
                .environmentObject(router)
        } label: {
            Image(nsImage: MenuBarIcon.templateImage(allOK: status.allOK))
        }
        .menuBarExtraStyle(.window)

        Window("MeiCodexHelper", id: "main") {
            MainShellView()
                .environmentObject(status)
                .environmentObject(profiles)
                .environmentObject(traffic)
                .environmentObject(router)
                .background(MainWindowDockSync())
        }
        .defaultSize(width: 1080, height: 700)
    }
}

func activateApp() {
    NSApp.setActivationPolicy(.regular)
    NSApp.activate(ignoringOtherApps: true)
}

// MARK: - 菜单栏弹出面板 (330px 极简工具风)

struct MenuContent: View {
    @EnvironmentObject var status: StatusStore
    @EnvironmentObject var profiles: ProfileStore
    @EnvironmentObject var router: TabRouter
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 12) {
            // 头部
            HStack(spacing: 10) {
                BrandIconView(size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text("MeiCodexHelper")
                        .font(.system(size: 13, weight: .semibold))
                    Text(status.allOK ? "全部服务正常 · \(profiles.active)" : "有 \(status.services.count - status.okCount) 项未运行")
                        .font(.system(size: 11))
                        .foregroundStyle(status.allOK ? Theme.ok : Theme.warn)
                        .lineLimit(1)
                }
                Spacer()
                if status.busy {
                    ProgressView().controlSize(.mini)
                } else {
                    Text("\(status.okCount)/\(status.services.count)")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(status.allOK ? Theme.ok : Theme.warn)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background((status.allOK ? Theme.ok : Theme.warn).opacity(0.14), in: Capsule())
                }
            }

            // 2×3 紧凑服务状态胶囊
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                ForEach(status.services) { svc in
                    Button {
                        if let target = StatusStore.restartTarget(for: svc.id), !svc.isOK {
                            status.act(["restart-service", target], label: "恢复 \(StatusStore.shortName(for: svc))")
                        } else if svc.id == "chatgpt" {
                            status.launchOrRestartChatGPT()
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text(StatusStore.shortName(for: svc))
                                .font(.system(size: 11, weight: .medium))
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Circle()
                                .fill(svc.isOK ? Theme.ok : Theme.err)
                                .frame(width: 7, height: 7)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(svc.isOK ? Theme.border : Theme.err.opacity(0.45), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            // 主操作行：智能启动/重启 ChatGPT + 更新护航
            HStack(spacing: 6) {
                Button {
                    status.launchOrRestartChatGPT()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: status.chatgptRunning ? "arrow.clockwise" : "play.fill")
                            .font(.system(size: 11, weight: .semibold))
                        Text(status.chatgptRunning ? "重启 ChatGPT" : "启动 ChatGPT")
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(Theme.accent, in: RoundedRectangle(cornerRadius: 9))
                }
                .buttonStyle(.plain)

                Button {
                    status.startUpdateEscort()
                    router.tab = .dashboard
                    dismiss()
                    openWindow(id: "main")
                    activateApp()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 11, weight: .medium))
                        Text("更新")
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(Theme.cyan)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Theme.cyan.opacity(0.14), in: RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.cyan.opacity(0.32), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .help("开启更新护航：App 内更新重启后自动补注增强参数")
            }

            // 快捷次级操作行
            HStack(spacing: 6) {
                popoverSecondaryBtn("重启服务", icon: "arrow.triangle.2.circlepath") {
                    status.act(["restart"], label: "重启服务")
                }
                popoverSecondaryBtn("流量监测", icon: "waveform.path.ecg") {
                    router.tab = .traffic; dismiss(); openWindow(id: "main"); activateApp()
                }
                popoverSecondaryBtn("诊断", icon: "stethoscope") {
                    status.runDoctor(); router.tab = .dashboard; dismiss(); openWindow(id: "main"); activateApp()
                }
            }

            Divider().overlay(Theme.border)

            // 底部栏
            HStack {
                Button {
                    router.tab = .dashboard; dismiss(); openWindow(id: "main"); activateApp()
                } label: {
                    Label("主窗口", systemImage: "macwindow")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)

                Spacer().frame(width: 14)

                Button {
                    router.tab = .settings; dismiss(); openWindow(id: "main"); activateApp()
                } label: {
                    Label("配置方案", systemImage: "slider.horizontal.3")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)

                Spacer()

                Button {
                    NSApp.terminate(nil)
                } label: {
                    Label("退出", systemImage: "power")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(width: 332)
        .background(Theme.bg)
        .onAppear { status.refresh() }
    }

    private func popoverSecondaryBtn(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 10))
                Text(title).font(.system(size: 11, weight: .medium)).lineLimit(1)
            }
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 主窗口壳 (1080 × 700, 左侧导航 + 四页切换)

struct MainShellView: View {
    @EnvironmentObject var status: StatusStore
    @EnvironmentObject var profiles: ProfileStore
    @EnvironmentObject var traffic: TrafficStore
    @EnvironmentObject var router: TabRouter

    @State private var showStopConfirm = false
    @State private var showUninstallConfirm = false
    @State private var showMaintPopover = false

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider().overlay(Theme.border)
            ZStack(alignment: .bottomTrailing) {
                Group {
                    switch router.tab {
                    case .dashboard: DashboardView()
                    case .traffic:   TrafficMonitorView(traffic: traffic, profileStore: profiles)
                    case .logs:      LogsView()
                    case .settings:  SettingsView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if let toast = status.toastMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(Theme.accent)
                        Text(toast)
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(2)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.accent.opacity(0.6), lineWidth: 1))
                    .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
                    .padding(18)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
        .frame(minWidth: 960, idealWidth: 1080, minHeight: 640, idealHeight: 700)
        .background(Theme.bg)
        .onAppear {
            status.refresh()
            traffic.start()
        }
        .confirmationDialog("停止全部增强服务？ChatGPT 将无法经代理访问。", isPresented: $showStopConfirm, titleVisibility: .visible) {
            Button("停止服务", role: .destructive) { status.act(["stop"], label: "停止服务") }
        }
        .confirmationDialog("卸载将停止服务、还原 ~/.codex 配置备份。证书与日志保留。", isPresented: $showUninstallConfirm, titleVisibility: .visible) {
            Button("卸载", role: .destructive) { status.act(["uninstall", "--yes"], label: "卸载") }
        }
        .sheet(isPresented: Binding(get: { status.doctorOutput != nil }, set: { if !$0 { status.doctorOutput = nil } })) {
            doctorSheet
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 18) {
            // 品牌头部
            HStack(spacing: 10) {
                BrandIconView(size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text("MeiCodexHelper")
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    HStack(spacing: 5) {
                        Circle().fill(status.allOK ? Theme.ok : Theme.warn).frame(width: 6, height: 6)
                        Text(profiles.active)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 6)
            .padding(.top, 6)

            // 导航项
            VStack(spacing: 4) {
                ForEach(MainTab.allCases, id: \.self) { tab in
                    let selected = router.tab == tab
                    Button {
                        router.tab = tab
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: tab.icon)
                                .font(.system(size: 13, weight: .medium))
                                .frame(width: 18)
                            Text(tab.title)
                                .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                                .lineLimit(1)
                            Spacer()
                            if tab == .dashboard && !status.services.isEmpty {
                                Text("\(status.okCount)/\(status.services.count)")
                                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(status.allOK ? Theme.ok : Theme.warn)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background((status.allOK ? Theme.ok : Theme.warn).opacity(0.14), in: Capsule())
                            } else if tab == .traffic {
                                Circle()
                                    .fill(traffic.remoteLive ? Theme.ok : Theme.cyan)
                                    .frame(width: 7, height: 7)
                            }
                        }
                        .foregroundStyle(selected ? Theme.accent : .secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(selected ? Theme.accent.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                }
            }

            Spacer()

            Divider().overlay(Theme.border)

            // 左下角工具区（纯 SF Symbol 矢量图标，三项严格左对齐且配色一致）
            VStack(alignment: .leading, spacing: 4) {
                sidebarUtilityButton("诊断检查", icon: "stethoscope") {
                    status.runDoctor()
                }
                sidebarUtilityButton("打开日志目录", icon: "folder") {
                    Engine.run(["open-logs"])
                }
                sidebarUtilityButton("维护与卸载", icon: "ellipsis.circle") {
                    showMaintPopover.toggle()
                }
                .popover(isPresented: $showMaintPopover, arrowEdge: .trailing) {
                    VStack(alignment: .leading, spacing: 4) {
                        Button {
                            showMaintPopover = false
                            showStopConfirm = true
                        } label: {
                            Label("停止全部服务…", systemImage: "stop.circle")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.warn)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Divider().overlay(Theme.border)

                        Button {
                            showMaintPopover = false
                            showUninstallConfirm = true
                        } label: {
                            Label("卸载并还原配置…", systemImage: "trash")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.err)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(8)
                    .frame(width: 176)
                    .background(Theme.surface)
                }
            }
        }
        .padding(14)
        .frame(width: 210)
        .background(Theme.sidebar)
    }

    private func sidebarUtilityButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 13))
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 12))
                    .lineLimit(1)
                Spacer()
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var doctorSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("诊断报告", systemImage: "stethoscope")
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
                Button("复制报告") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(status.doctorOutput ?? "", forType: .string)
                    status.showToast("诊断报告已复制")
                }
                .buttonStyle(.bordered)
                Button("完成") { status.doctorOutput = nil }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
            }
            ScrollView {
                Text(status.doctorOutput ?? "")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(Color(white: 0.86))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .background(Theme.logBg, in: RoundedRectangle(cornerRadius: 10))
        }
        .padding(20)
        .frame(width: 600, height: 440)
        .background(Theme.bg)
    }
}

// MARK: - 页面 1: 概览 (Dashboard)

struct DashboardView: View {
    @EnvironmentObject var status: StatusStore
    @EnvironmentObject var profiles: ProfileStore
    @EnvironmentObject var traffic: TrafficStore
    @EnvironmentObject var router: TabRouter

    var body: some View {
        VStack(spacing: 14) {
            heroBanner
            if status.updateEscortActive {
                updateEscortBanner
            }
            HStack {
                Text("核心组件状态")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("每 5 秒自动巡检 · 单卡可独立重启")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 10) {
                ForEach(status.services) { svc in
                    ServiceCard(svc: svc)
                }
            }
            recentActivityStrip
                .frame(maxHeight: .infinity)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.bg)
    }

    private var heroBanner: some View {
        let p = profiles.activeProfile
        return VStack(spacing: 14) {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12)
                        .fill((status.allOK ? Theme.ok : Theme.warn).opacity(0.14))
                        .frame(width: 42, height: 42)
                    Circle()
                        .fill(status.allOK ? Theme.ok : Theme.warn)
                        .frame(width: 12, height: 12)
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(status.allOK ? "全部服务运行正常" : "有 \(status.services.count - status.okCount) 项组件未运行")
                            .font(.system(size: 15, weight: .semibold))
                            .fixedSize(horizontal: true, vertical: false)
                        Text("\(status.okCount) / \(status.services.count) 在线")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(status.allOK ? Theme.ok : Theme.warn)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background((status.allOK ? Theme.ok : Theme.warn).opacity(0.14), in: Capsule())
                            .fixedSize()
                    }
                    Text(status.allOK ? "所有本地中继与隧道均处于健康护航状态" : "可点击下方异常卡片单独启动或重启，或一键恢复")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 10)

                if status.busy {
                    ProgressView().controlSize(.small)
                }

                HStack(spacing: 8) {
                    Button {
                        status.act(["restart"], label: "重启全部服务")
                    } label: {
                        Label("重启服务", systemImage: "arrow.triangle.2.circlepath")
                            .font(.system(size: 12, weight: .medium))
                            .fixedSize()
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7)
                            .background(Theme.surfaceHover, in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.borderStrong, lineWidth: 1))
                    }
                    .buttonStyle(.plain)

                    Button {
                        status.startUpdateEscort()
                    } label: {
                        Label("更新 ChatGPT", systemImage: "arrow.down.circle")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Theme.cyan)
                            .fixedSize()
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7)
                            .background(Theme.cyan.opacity(0.13), in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.cyan.opacity(0.32), lineWidth: 1))
                    }
                    .buttonStyle(.plain)

                    Button {
                        status.launchOrRestartChatGPT()
                    } label: {
                        Label(status.chatgptRunning ? "重启 ChatGPT" : "启动 ChatGPT",
                              systemImage: status.chatgptRunning ? "arrow.clockwise" : "play.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .fixedSize()
                            .padding(.horizontal, 13)
                            .padding(.vertical, 7)
                            .background(Theme.accent, in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                }
            }

            Divider().overlay(Theme.border)

            // 第二行：完整配置元数据胶囊，永不截断、端口无千分位逗号
            HStack(spacing: 14) {
                metaTag(icon: "network", label: "上游代理", value: "\(p.proxy_socks_host):\(String(p.proxy_socks_port))")
                metaTag(icon: "lock.shield", label: "TLS 指纹", value: p.impersonate)
                metaTag(icon: "bolt.horizontal", label: "中继监听", value: ":\(String(p.relay_tls_port)) / :\(String(p.connect_proxy_port))")
                metaTag(icon: "clock.arrow.circlepath", label: "看门狗", value: "\(String(p.watch_interval_sec))s")
                Spacer()
            }
        }
        .padding(16)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.border, lineWidth: 1))
    }

    private func metaTag(icon: String, label: String, value: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Theme.bg, in: RoundedRectangle(cornerRadius: 6))
    }

    private var updateEscortBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "shield.lefthalf.filled.badge.checkmark")
                .foregroundStyle(Theme.cyan)
            Text("更新护航进行中：请在 ChatGPT 桌面端内完成更新并重启，MeiCodexHelper 将自动识别新进程并重新注入增强参数。")
                .font(.system(size: 12))
                .lineLimit(2)
            Spacer()
            Button("结束护航") {
                status.stopUpdateEscort()
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Theme.cyan)
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Theme.cyan.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.cyan.opacity(0.35), lineWidth: 1))
    }

    private var recentActivityStrip: some View {
        HStack(alignment: .top, spacing: 14) {
            // 左侧：最近实时护航动态（填满底部空间，直观可读）
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    HStack(spacing: 6) {
                        Text("LIVE")
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(Theme.ok)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Theme.ok.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
                        Text("最近实时护航动态")
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    Spacer()
                    Button("流量监测 →") { router.tab = .traffic }
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Theme.cyan)
                        .buttonStyle(.plain)
                    Button("日志分析 →") { router.tab = .logs }
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Theme.accent)
                        .buttonStyle(.plain)
                }

                Divider().overlay(Theme.border)

                if traffic.events.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "waveform.path.ecg")
                            .foregroundStyle(.secondary)
                        Text(traffic.lastStory)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    .padding(.vertical, 18)
                } else {
                    VStack(spacing: 7) {
                        ForEach(traffic.events.prefix(5)) { ev in
                            HStack(spacing: 8) {
                                Text(ev.ts.isEmpty ? "--:--:--" : ev.ts)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 56, alignment: .leading)
                                Text(ev.category.label)
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(ev.category.color)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(ev.category.color.opacity(0.14), in: Capsule())
                                    .frame(width: 72)
                                Text(ev.story)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Spacer()
                            }
                        }
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.border, lineWidth: 1))

            // 右侧：护航运行摘要卡片
            VStack(alignment: .leading, spacing: 10) {
                Text("护航运行摘要")
                    .font(.system(size: 12.5, weight: .semibold))

                Divider().overlay(Theme.border)

                summaryRow(
                    icon: "checkmark.seal.fill",
                    color: Theme.ok,
                    title: "本次护航请求",
                    value: "\(traffic.totalCount) 次 · \(traffic.successRateText)"
                )
                summaryRow(
                    icon: "antenna.radiowaves.left.and.right",
                    color: traffic.remoteLive ? Theme.ok : .secondary,
                    title: "远程控制隧道",
                    value: traffic.remoteLive ? "实时在线 (WS 101)" : "待机等待连接"
                )
                summaryRow(
                    icon: "arrow.triangle.2.circlepath",
                    color: Theme.warn,
                    title: "波动无感自愈",
                    value: "\(traffic.retryCount) 次自动重试"
                )
                summaryRow(
                    icon: "bolt.fill",
                    color: Theme.accent,
                    title: "最近模型响应",
                    value: traffic.lastLatencyMs.map { "\($0) ms" } ?? "等待请求"
                )
                Spacer(minLength: 0)
            }
            .padding(14)
            .frame(minWidth: 268, maxWidth: 268, maxHeight: .infinity, alignment: .topLeading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.border, lineWidth: 1))
        }
    }

    private func summaryRow(icon: String, color: Color, title: String, value: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 11))
                .foregroundStyle(color)
                .frame(width: 16)
            Text(title)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
    }
}

struct ServiceCard: View {
    @EnvironmentObject var status: StatusStore
    let svc: SvcState

    var body: some View {
        let meta = StatusStore.displayMeta(for: svc)
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(svc.isOK ? Theme.ok : Theme.err)
                        .frame(width: 8, height: 8)
                    Text(meta.title)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                }
                HStack(spacing: 8) {
                    Text(meta.badge)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Theme.bg, in: RoundedRectangle(cornerRadius: 5))
                    Text(meta.desc)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
                .padding(.leading, 16)
            }

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                Text(svc.isOK ? "运行中" : "已停止")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(svc.isOK ? Theme.ok : Theme.err)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background((svc.isOK ? Theme.ok : Theme.err).opacity(0.13), in: Capsule())
                    .fixedSize()

                cardAction
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(svc.isOK ? Theme.border : Theme.err.opacity(0.4), lineWidth: 1)
        )
    }

    @ViewBuilder
    private var cardAction: some View {
        if let target = StatusStore.restartTarget(for: svc.id) {
            Button {
                status.act(["restart-service", target], label: "重启 \(StatusStore.shortName(for: svc))")
            } label: {
                Text("重启")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(svc.isOK ? .secondary : Theme.err)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(svc.isOK ? Theme.bg : Theme.err.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .fixedSize()
        } else if svc.id == "chatgpt" {
            Button {
                status.launchOrRestartChatGPT()
            } label: {
                Text(svc.isOK ? "重启" : "启动")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Theme.accent, in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .fixedSize()
        }
    }
}

// 页面 3: 实时日志 (LogsView) 位于 LogsInspector.swift

// MARK: - 页面 4: 配置方案 (Settings)

struct SettingsView: View {
    @EnvironmentObject var status: StatusStore
    @EnvironmentObject var store: ProfileStore
    @State private var selection: String?
    @State private var draft: Profile?
    @State private var newProfileName = ""
    @State private var showNew = false

    var body: some View {
        HStack(spacing: 0) {
            profileListColumn
            Divider().overlay(Theme.border)
            if let p = bindingDraft {
                ProfileEditor(profile: p, store: store)
            } else {
                Text("选择或新建一个配置方案")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Theme.bg)
        .onAppear {
            if selection == nil { selection = store.active }
        }
        .onChange(of: selection) { newSel in
            if let sel = newSel, let p = store.profiles.first(where: { $0.name == sel }) {
                draft = p
            }
        }
        .alert("新建配置方案", isPresented: $showNew) {
            TextField("方案名称", text: $newProfileName)
            Button("创建") {
                let name = newProfileName.trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty else { return }
                let p = Profile.blank(name: name)
                store.save(p); store.reload(); selection = name; draft = p; newProfileName = ""
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("基于默认值创建，可随时修改并一键启用")
        }
    }

    private var bindingDraft: Binding<Profile>? {
        guard let sel = selection, let idx = store.profiles.firstIndex(where: { $0.name == sel }) else { return nil }
        return Binding(get: { draft ?? store.profiles[idx] }, set: { draft = $0 })
    }

    private var profileListColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("配置方案")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    showNew = true
                } label: {
                    Label("新建", systemImage: "plus")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.accent)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 4)

            ScrollView {
                VStack(spacing: 4) {
                    ForEach(store.profiles) { p in
                        let sel = selection == p.name
                        Button {
                            selection = p.name
                            draft = p
                        } label: {
                            HStack(spacing: 8) {
                                Text(p.name)
                                    .font(.system(size: 12, weight: sel ? .semibold : .medium))
                                    .lineLimit(1)
                                Spacer()
                                if store.isActive(p) {
                                    Circle().fill(Theme.ok).frame(width: 7, height: 7)
                                }
                            }
                            .foregroundStyle(sel ? Theme.accent : .primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(sel ? Theme.accent.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Divider().overlay(Theme.border)

            HStack(spacing: 6) {
                Button {
                    guard let sel = selection, let p = store.profiles.first(where: { $0.name == sel }) else { return }
                    var c = p; c.name = "\(p.name) 副本"
                    store.save(c); store.reload(); selection = c.name; draft = c
                } label: {
                    Label("复制", systemImage: "doc.on.doc")
                        .font(.system(size: 11))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Theme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)

                Button {
                    guard let sel = selection, let p = store.profiles.first(where: { $0.name == sel }) else { return }
                    store.delete(p); selection = store.profiles.first?.name
                } label: {
                    Label("删除", systemImage: "trash")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.err)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Theme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(store.profiles.count <= 1)
            }
        }
        .padding(14)
        .frame(width: 210)
        .background(Theme.bg)
    }
}

struct ProfileEditor: View {
    @Binding var profile: Profile
    @ObservedObject var store: ProfileStore
    @EnvironmentObject var status: StatusStore

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 14) {
                settingsCard(title: "基本与上游代理出口") {
                    HStack(spacing: 14) {
                        fieldBox("方案名称") {
                            TextField("", text: $profile.name).textFieldStyle(.roundedBorder)
                        }
                        fieldBox("上游 SOCKS 主机") {
                            TextField("", text: $profile.proxy_socks_host).textFieldStyle(.roundedBorder)
                        }
                        fieldBox("SOCKS 端口") {
                            PortField(value: $profile.proxy_socks_port)
                        }
                        .frame(width: 120)
                    }
                }

                settingsCard(title: "本地监听端口") {
                    HStack(spacing: 14) {
                        fieldBox("中继 HTTPS 端口") { PortField(value: $profile.relay_tls_port) }
                        fieldBox("中继明文端口") { PortField(value: $profile.relay_plain_port) }
                        fieldBox("CONNECT 代理端口") { PortField(value: $profile.connect_proxy_port) }
                    }
                }

                settingsCard(title: "高级与指纹选项") {
                    VStack(spacing: 14) {
                        HStack(spacing: 14) {
                            fieldBox("TLS 指纹伪装") {
                                Picker("", selection: $profile.impersonate) {
                                    Text("Safari 17 (推荐)").tag("safari17_0")
                                    Text("Safari 18").tag("safari18_0")
                                    Text("Edge 101").tag("edge101")
                                }
                                .labelsHidden()
                            }
                            fieldBox("上游域名") {
                                TextField("", text: $profile.upstream_host).textFieldStyle(.roundedBorder)
                            }
                            fieldBox("看门狗周期 (秒)") {
                                Stepper(value: $profile.watch_interval_sec, in: 15...600, step: 15) {
                                    Text("\(profile.watch_interval_sec) s")
                                        .font(.system(size: 12, design: .monospaced))
                                }
                            }
                        }
                        HStack {
                            Toggle("启用远程控制支持 (受控端 WS 守护)", isOn: $profile.remote_control)
                                .font(.system(size: 12))
                            Spacer()
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            Divider().overlay(Theme.border)

            HStack {
                if store.applying {
                    ProgressView().controlSize(.small)
                    Text("正在应用并重启服务…").font(.system(size: 12)).foregroundStyle(.secondary)
                } else if let msg = store.message {
                    Label(msg, systemImage: "checkmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.ok)
                } else {
                    Text("保存并启用后将自动重载并重启本地服务")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("仅保存") {
                    store.save(profile)
                    store.reload()
                    status.showToast("已保存配置「\(profile.name)」")
                }
                .buttonStyle(.bordered)
                .disabled(profile.name.isEmpty)

                Button("保存并启用") {
                    store.save(profile)
                    store.activate(profile)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .disabled(profile.name.isEmpty)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
            .background(Theme.sidebar)
        }
    }

    private func settingsCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.system(size: 12.5, weight: .semibold))
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.border, lineWidth: 1))
    }

    private func fieldBox<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct PortField: View {
    @Binding var value: Int
    @State private var text: String = ""

    var body: some View {
        TextField("", text: $text, onEditingChanged: { _ in
            if let n = Int(text), (1...65535).contains(n) { value = n }
        })
        .font(.system(size: 12, design: .monospaced))
        .textFieldStyle(.roundedBorder)
        .onAppear { text = String(value) }
        .onChange(of: value) { v in
            if Int(text) != v { text = String(v) }
        }
    }
}

import SwiftUI
import AppKit

// MARK: - 结构化日志模型

enum LogLevel: String, CaseIterable {
    case all = "全部"
    case ok = "正常"
    case warn = "警告"
    case error = "错误"

    var color: Color {
        switch self {
        case .all:   return Theme.accent
        case .ok:    return Theme.ok
        case .warn:  return Theme.warn
        case .error: return Theme.err
        }
    }
}

enum LogSceneFilter: String, CaseIterable {
    case all = "全部场景"
    case chat = "AI 会话"
    case codex = "Codex"
    case remote = "远程控制"
    case image = "生图/媒体"
    case tunnel = "安全隧道"
}

struct ParsedLogEntry: Identifiable, Equatable {
    let id: Int
    let ts: String
    let method: String       // GET / POST / WS / CONNECT / MITM / SYS
    let path: String
    let statusBadge: String  // 200 / 101 / 401 / ERR / INFO
    let level: LogLevel      // ok / warn / error
    let scene: LogSceneFilter
    let humanTitle: String
    let metaTags: [String]   // e.g. ["142ms", "Bearer", "cookie=323B"]
    let rawLine: String
    var responseBody: String?
}

enum LogParser {
    static func parse(source: String, raw: String) -> [ParsedLogEntry] {
        let lines = raw.components(separatedBy: .newlines)
        var result: [ParsedLogEntry] = []
        var nextId = 0

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }

            // 拆分 HH:MM:SS 前缀
            var ts = ""
            var body = trimmed
            if trimmed.count > 9,
               trimmed[trimmed.index(trimmed.startIndex, offsetBy: 2)] == ":",
               trimmed[trimmed.index(trimmed.startIndex, offsetBy: 5)] == ":",
               trimmed[trimmed.index(trimmed.startIndex, offsetBy: 8)] == " " {
                ts = String(trimmed.prefix(8))
                body = String(trimmed.dropFirst(9)).trimmingCharacters(in: .whitespaces)
            }

            // 归并 `resp ...` 到上一条请求，形成配对卡片
            if body.hasPrefix("resp ") {
                if !result.isEmpty {
                    let cleanResp = String(body.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                    if let prev = result[result.count - 1].responseBody {
                        result[result.count - 1].responseBody = prev + "\n" + cleanResp
                    } else {
                        result[result.count - 1].responseBody = cleanResp
                    }
                }
                continue
            }

            // 识别续行 JSON（如果上一条已有 responseBody 且当前无时间戳）
            if ts.isEmpty && !result.isEmpty && result[result.count - 1].responseBody != nil {
                result[result.count - 1].responseBody! += "\n" + trimmed
                continue
            }

            let entry = buildEntry(id: nextId, source: source, ts: ts, body: body, rawLine: trimmed)
            result.append(entry)
            nextId += 1
        }
        return result
    }

    private static func buildEntry(id: Int, source: String, ts: String, body: String, rawLine: String) -> ParsedLogEntry {
        let low = body.lowercased()

        // 1. 提取方法与路径
        var method = "SYS"
        var path = body
        let prefixes = ["MITM WS ", "MITM POST ", "MITM GET ", "MITM PUT ", "MITM DELETE ", "POST ", "GET ", "PUT ", "DELETE ", "PATCH ", "WS ", "CONNECT "]
        for p in prefixes {
            if body.hasPrefix(p) {
                method = p.trimmingCharacters(in: .whitespaces)
                let rest = String(body.dropFirst(p.count))
                path = rest.split(separator: " ", maxSplits: 1).first.map(String.init) ?? rest
                break
            }
        }

        // 2. 提取状态码与级别
        var statusBadge = "INFO"
        var level: LogLevel = .ok
        if let code = extractStatusCode(body) {
            statusBadge = "\(code)"
            if code >= 500 { level = .error }
            else if code >= 400 { level = .warn }
            else { level = .ok }
        } else if body.contains("101") {
            statusBadge = "101"
            level = .ok
        } else if body.contains("重试成功") {
            statusBadge = "重试"
            level = .warn
        } else if body.contains("熔断") || body.contains("隧道结束") {
            statusBadge = body.contains("熔断") ? "熔断" : "关闭"
            level = .warn
        } else if body.contains("失败") || body.contains("异常") {
            statusBadge = "ERR"
            level = .error
        } else if body.contains("[MITM]") {
            statusBadge = "MITM"
            level = .ok
        }

        // 3. 场景归类与用户白话标题
        let scene: LogSceneFilter
        let humanTitle: String
        let imageHints = ["/estuary/content", "/files/", "/dalle", "/images", "oaiusercontent", "image_gen", ".png", ".webp"]

        if low.contains("/wham/remote/control") || method.contains("WS") {
            scene = .remote
            if body.contains("101") {
                humanTitle = "支撑远程控制连接 · 实时隧道已建立"
            } else if body.contains("refresh") {
                humanTitle = "刷新远程控制受控端会话凭证"
            } else if body.contains("隧道结束") {
                humanTitle = "远程控制隧道断开（等待自动重连）"
            } else if level == .error {
                humanTitle = "远程控制建链受阻"
            } else {
                humanTitle = "远程控制通道通信"
            }
        } else if imageHints.contains(where: { low.contains($0) }) {
            scene = .image
            humanTitle = level == .error ? "拉取生图 / 媒体资源失败" : "响应生图 / 媒体资源结果"
        } else if low.contains("/codex") {
            scene = .codex
            if low.contains("accounts/check") {
                humanTitle = statusBadge == "401" ? "Codex 账号状态探活（未携凭证 401）" : "校验 Codex 账号与权限"
            } else if low.contains("models") {
                humanTitle = "拉取 Codex 可用模型列表"
            } else if body.contains("重试成功") {
                humanTitle = "Codex 上游波动 · 已自动无感重试"
            } else {
                humanTitle = level == .error ? "Codex 编程请求异常" : "响应 Codex 编程模型结果"
            }
        } else if method == "CONNECT" || source == "tlsproxy" {
            scene = .tunnel
            humanTitle = body.contains("[MITM]") ? "建立本地安全隧道（MITM 接管）" : (level == .error ? "安全隧道连接失败" : "安全隧道代理转发")
        } else if low.contains("/conversation") || low.contains("/responses") || low.contains("/backend-api/") {
            scene = .chat
            humanTitle = level == .error ? "AI 会话请求受阻" : "接收会话请求 · 响应模型处理结果"
        } else {
            scene = .chat
            humanTitle = body.hasPrefix("relay TLS") ? "Relay 指纹中继启动就绪" : "本地引擎事件"
        }

        // 4. 提取轻量标签（耗时 / auth / cookie / 隧道时长）
        var tags: [String] = []
        if let lat = extractMatch(body, pattern: #"\[?(\d+)ms\]?"#) {
            tags.append(lat.replacingOccurrences(of: "[", with: "").replacingOccurrences(of: "]", with: ""))
        }
        if body.contains("auth=Bearer") { tags.append("Bearer") }
        if let ck = extractMatch(body, pattern: #"cookie=\d+[BKM]?"#) { tags.append(ck) }
        if let dur = extractMatch(body, pattern: #"隧道结束\s+(\d+s)"#) {
            tags.append(dur.replacingOccurrences(of: "隧道结束", with: "").trimmingCharacters(in: .whitespaces))
        }

        return ParsedLogEntry(
            id: id, ts: ts, method: method, path: path,
            statusBadge: statusBadge, level: level, scene: scene,
            humanTitle: humanTitle, metaTags: tags, rawLine: rawLine,
            responseBody: nil
        )
    }

    private static func extractStatusCode(_ s: String) -> Int? {
        guard let r = s.range(of: #"->\s*(?:HTTP/\S+\s+)?(\d{3})\b"#, options: .regularExpression) else { return nil }
        let last = s[r].split(separator: " ").last.map(String.init) ?? ""
        return Int(last)
    }

    private static func extractMatch(_ s: String, pattern: String) -> String? {
        guard let r = s.range(of: pattern, options: .regularExpression) else { return nil }
        return String(s[r])
    }
}

// MARK: - 可视化日志分析器页面

struct LogsView: View {
    @EnvironmentObject var status: StatusStore
    @State private var logSource = "relay"
    @State private var rawLogText = ""
    @State private var entries: [ParsedLogEntry] = []
    @State private var filterText = ""
    @State private var levelFilter: LogLevel = .all
    @State private var sceneFilter: LogSceneFilter = .all
    @State private var viewMode: Int = 0 // 0 = 结构化可视化, 1 = 原始文本
    @State private var expandedIDs: Set<Int> = []
    @State private var autoRefresh = true
    @State private var timer: Timer?

    private var okTotal: Int { entries.filter { $0.level == .ok }.count }
    private var warnTotal: Int { entries.filter { $0.level == .warn }.count }
    private var errTotal: Int { entries.filter { $0.level == .error }.count }

    private var filteredEntries: [ParsedLogEntry] {
        let q = filterText.trimmingCharacters(in: .whitespaces).lowercased()
        return entries.filter { e in
            if levelFilter != .all && e.level != levelFilter { return false }
            if sceneFilter != .all && e.scene != sceneFilter { return false }
            if !q.isEmpty {
                let hay = "\(e.ts) \(e.method) \(e.path) \(e.humanTitle) \(e.rawLine) \(e.responseBody ?? "")".lowercased()
                if !hay.contains(q) { return false }
            }
            return true
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            topToolbar
            distributionBar
            sceneFilterRow

            if viewMode == 0 {
                structuredList
            } else {
                rawTextConsole
            }
        }
        .padding(22)
        .background(Theme.bg)
        .onAppear {
            loadLog()
            timer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { _ in
                if autoRefresh { loadLog() }
            }
        }
        .onDisappear { timer?.invalidate(); timer = nil }
        .onChange(of: logSource) { _ in
            expandedIDs.removeAll()
            loadLog()
        }
    }

    // 1. 顶部来源、搜索与视图切换工具栏
    private var topToolbar: some View {
        HStack(spacing: 10) {
            Picker("", selection: $logSource) {
                Text("Relay 中继").tag("relay")
                Text("TLS 代理").tag("tlsproxy")
            }
            .pickerStyle(.segmented)
            .frame(width: 190)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                TextField("搜索接口、状态码、关键字…", text: $filterText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                if !filterText.isEmpty {
                    Button { filterText = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.border, lineWidth: 1))
            .frame(maxWidth: 260)

            Picker("", selection: $viewMode) {
                Text("可视化").tag(0)
                Text("原文本").tag(1)
            }
            .pickerStyle(.segmented)
            .frame(width: 132)

            Toggle("自动刷新", isOn: $autoRefresh)
                .controlSize(.small)
                .font(.system(size: 11.5))

            Spacer()

            Button { loadLog() } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12))
                    .padding(6)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(Theme.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .help("立即刷新")

            Button {
                let text = filteredEntries.map { e in
                    e.responseBody != nil ? "\(e.rawLine)\n    resp \(e.responseBody!)" : e.rawLine
                }.joined(separator: "\n")
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                status.showToast("已复制 \(filteredEntries.count) 条筛选日志")
            } label: {
                Label("复制", systemImage: "doc.on.doc")
                    .font(.system(size: 11.5, weight: .medium))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(Theme.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
        }
    }

    // 2. 状态分布可视化比例条 + 一键级别筛选胶囊
    private var distributionBar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                levelPill(.all, count: entries.count)
                levelPill(.ok, count: okTotal)
                levelPill(.warn, count: warnTotal)
                levelPill(.error, count: errTotal)
                Spacer()
                Text("匹配 \(filteredEntries.count) / \(entries.count) 条")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            // 比例彩条
            GeometryReader { geo in
                let total = max(1, entries.count)
                let okW = geo.size.width * CGFloat(okTotal) / CGFloat(total)
                let warnW = geo.size.width * CGFloat(warnTotal) / CGFloat(total)
                let errW = geo.size.width * CGFloat(errTotal) / CGFloat(total)
                HStack(spacing: 1.5) {
                    if okTotal > 0 { RoundedRectangle(cornerRadius: 3).fill(Theme.ok).frame(width: max(4, okW)) }
                    if warnTotal > 0 { RoundedRectangle(cornerRadius: 3).fill(Theme.warn).frame(width: max(4, warnW)) }
                    if errTotal > 0 { RoundedRectangle(cornerRadius: 3).fill(Theme.err).frame(width: max(4, errW)) }
                    if entries.isEmpty { RoundedRectangle(cornerRadius: 3).fill(Theme.border) }
                }
            }
            .frame(height: 6)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(Theme.border, lineWidth: 1))
    }

    private func levelPill(_ lvl: LogLevel, count: Int) -> some View {
        let active = levelFilter == lvl
        return Button {
            levelFilter = lvl
        } label: {
            HStack(spacing: 5) {
                Circle().fill(lvl.color).frame(width: 6, height: 6)
                Text(lvl.rawValue)
                    .font(.system(size: 11, weight: active ? .semibold : .medium))
                Text("\(count)")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(active ? lvl.color : .secondary)
            }
            .foregroundStyle(active ? lvl.color : .primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(active ? lvl.color.opacity(0.16) : Theme.bg, in: Capsule())
            .overlay(Capsule().stroke(active ? lvl.color.opacity(0.45) : Theme.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    // 3. 场景分类筛选胶囊行
    private var sceneFilterRow: some View {
        HStack(spacing: 6) {
            ForEach(LogSceneFilter.allCases, id: \.self) { sc in
                let active = sceneFilter == sc
                Button {
                    sceneFilter = sc
                } label: {
                    Text(sc.rawValue)
                        .font(.system(size: 11, weight: active ? .semibold : .medium))
                        .foregroundStyle(active ? Theme.accent : .secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(active ? Theme.accent.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(active ? Theme.accent.opacity(0.35) : Theme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
    }

    // 4. 结构化配对日志卡片列表
    private var structuredList: some View {
        ScrollView {
            LazyVStack(spacing: 6) {
                if filteredEntries.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "doc.text.magnifyingglass")
                            .font(.system(size: 24))
                            .foregroundStyle(.secondary)
                        Text("当前筛选条件下暂无日志记录")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 48)
                } else {
                    ForEach(filteredEntries.reversed()) { entry in
                        LogEntryCard(
                            entry: entry,
                            expanded: expandedIDs.contains(entry.id),
                            onToggle: {
                                if expandedIDs.contains(entry.id) { expandedIDs.remove(entry.id) }
                                else { expandedIDs.insert(entry.id) }
                            },
                            onCopy: {
                                let txt = entry.responseBody != nil ? "\(entry.rawLine)\nresp \(entry.responseBody!)" : entry.rawLine
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(txt, forType: .string)
                                status.showToast("已复制该条日志详情")
                            }
                        )
                    }
                }
            }
            .padding(2)
        }
    }

    // 5. 原始文本兜底视图
    private var rawTextConsole: some View {
        ScrollView {
            Text(rawLogText.isEmpty ? "暂无日志" : rawLogText)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(Color(white: 0.84))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
        }
        .background(Theme.logBg, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.border, lineWidth: 1))
    }

    private func loadLog() {
        let src = logSource
        Engine.runAsync(["log", src, "350"]) { out in
            rawLogText = out
            entries = LogParser.parse(source: src, raw: out)
        }
    }
}

struct LogEntryCard: View {
    let entry: ParsedLogEntry
    let expanded: Bool
    let onToggle: () -> Void
    let onCopy: () -> Void

    private var methodColor: Color {
        if entry.method.contains("POST") { return Theme.accent }
        if entry.method.contains("WS") { return Theme.ok }
        if entry.method.contains("CONNECT") || entry.method.contains("MITM") { return Theme.cyan }
        return Color(red: 0.58, green: 0.64, blue: 0.72)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onToggle) {
                HStack(spacing: 10) {
                    // 左侧 3px 级别色条
                    RoundedRectangle(cornerRadius: 2)
                        .fill(entry.level.color)
                        .frame(width: 3, height: 28)

                    Text(entry.ts.isEmpty ? "--:--:--" : entry.ts)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(width: 58, alignment: .leading)

                    // 方法徽章
                    Text(entry.method)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(methodColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(methodColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 5))
                        .frame(minWidth: 46)

                    // 状态码徽章
                    Text(entry.statusBadge)
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(entry.level.color)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(entry.level.color.opacity(0.14), in: Capsule())
                        .frame(minWidth: 42)

                    // 用户白话标题 + 路径
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.humanTitle)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(entry.path)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Spacer(minLength: 8)

                    // 轻量元标签
                    HStack(spacing: 5) {
                        ForEach(entry.metaTags.prefix(2), id: \.self) { tag in
                            Text(tag)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Theme.bg, in: RoundedRectangle(cornerRadius: 4))
                        }
                        if entry.responseBody != nil {
                            Text("RESP")
                                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(Theme.cyan)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Theme.cyan.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
                        }
                    }

                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .frame(width: 14)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                Divider().overlay(Theme.border)
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("原始请求记录")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(action: onCopy) {
                            Label("复制本条", systemImage: "doc.on.doc")
                                .font(.system(size: 10.5))
                                .foregroundStyle(Theme.accent)
                        }
                        .buttonStyle(.plain)
                    }
                    Text(entry.rawLine)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Color(white: 0.85))
                        .textSelection(.enabled)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.logBg, in: RoundedRectangle(cornerRadius: 7))

                    if let resp = entry.responseBody {
                        Text("响应体预览")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Text(resp)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Color(red: 0.65, green: 0.90, blue: 0.80))
                            .textSelection(.enabled)
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Theme.logBg, in: RoundedRectangle(cornerRadius: 7))
                    }
                }
                .padding(12)
                .background(Theme.bg.opacity(0.6))
            }
        }
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(expanded ? entry.level.color.opacity(0.45) : Theme.border, lineWidth: 1)
        )
    }
}

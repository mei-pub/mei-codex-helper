import SwiftUI
import Foundation

// MARK: - 流量事件与粒子模型

enum TrafficCategory: String {
    case chat, codex, image, remote, retry, tunnel

    var label: String {
        switch self {
        case .chat:   return "AI 会话"
        case .codex:  return "Codex 编程"
        case .image:  return "生图 / 媒体"
        case .remote: return "远程控制"
        case .retry:  return "自动自愈"
        case .tunnel: return "安全隧道"
        }
    }

    var color: Color {
        switch self {
        case .chat:   return Color(red: 0.506, green: 0.549, blue: 0.973) // 靛蓝
        case .codex:  return Color(red: 0.220, green: 0.741, blue: 0.973) // 天蓝
        case .image:  return Color(red: 0.753, green: 0.518, blue: 0.988) // 紫粉
        case .remote: return Color(red: 0.204, green: 0.827, blue: 0.600) // 翠绿
        case .retry:  return Color(red: 0.984, green: 0.749, blue: 0.141) // 琥珀
        case .tunnel: return Color(red: 0.580, green: 0.639, blue: 0.722) // 浅灰蓝
        }
    }

    var icon: String {
        switch self {
        case .chat:   return "bubble.left.and.bubble.right.fill"
        case .codex:  return "chevron.left.forwardslash.chevron.right"
        case .image:  return "photo.on.rectangle.angled"
        case .remote: return "antenna.radiowaves.left.and.right"
        case .retry:  return "arrow.triangle.2.circlepath"
        case .tunnel: return "lock.shield"
        }
    }
}

struct TrafficEvent: Identifiable {
    let id = UUID()
    let ts: String
    let category: TrafficCategory
    let story: String
    let detail: String
    let sourceNode: Int // 0=ChatGPT, 1=Codex, 2=Remote
    let midNode: Int    // 3=Relay, 4=MITM
    let latencyMs: Int?
    let ok: Bool
}

struct FlowParticle: Identifiable {
    let id = UUID()
    let category: TrafficCategory
    let path: [Int]
    let bornAt: TimeInterval
    let duration: TimeInterval
}

// MARK: - 增量日志解析与流量状态仓库

final class TrafficStore: ObservableObject {
    @Published var events: [TrafficEvent] = []
    @Published var particles: [FlowParticle] = []
    @Published var totalCount: Int = 0
    @Published var okCount: Int = 0
    @Published var retryCount: Int = 0
    @Published var remoteLive: Bool = false
    @Published var lastLatencyMs: Int? = nil
    @Published var lastStory: String = "待机护航中 · 等待智能体发起会话、生图或远程控制连接"
    @Published var lastCategory: TrafficCategory = .chat

    private var offsets: [String: UInt64] = [:]
    private var timer: Timer?
    private let logsDir = NSHomeDirectory() + "/Library/Application Support/MeiCodexHelper/logs"

    var successRateText: String {
        guard totalCount > 0 else { return "100% 就绪" }
        let pct = Double(okCount) / Double(totalCount) * 100.0
        return String(format: "%.1f%% 通畅", pct)
    }

    func start() {
        guard timer == nil else { return }
        poll()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.poll()
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// 供用户手动预览通道效果（不计入真实业务统计，仅发射视觉粒子）
    func emitPreviewFlow(_ category: TrafficCategory) {
        let now = Date().timeIntervalSinceReferenceDate
        let path: [Int]
        switch category {
        case .chat, .image, .retry: path = [0, 3, 5, 6]
        case .codex:                path = [1, 3, 5, 6]
        case .remote:               path = [2, 4, 5, 6]
        case .tunnel:               path = [0, 4, 5, 6]
        }
        particles.append(FlowParticle(category: category, path: path, bornAt: now, duration: 1.85))
        pruneParticles(now: now)
    }

    func poll() {
        let now = Date().timeIntervalSinceReferenceDate
        pruneParticles(now: now)

        var incoming: [TrafficEvent] = []
        for (source, fname) in [("relay", "relay-access.log"), ("tlsproxy", "tlsproxy.log")] {
            let lines = readNewLines(filename: fname)
            for line in lines {
                if let ev = classify(source: source, line: line) {
                    incoming.append(ev)
                }
            }
        }
        guard !incoming.isEmpty else { return }

        // 限制单次脉冲粒子数量，避免首次加载种子日志时刷屏
        let burst = incoming.suffix(6)
        for (idx, ev) in burst.enumerated() {
            let p = FlowParticle(
                category: ev.category,
                path: [ev.sourceNode, ev.midNode, 5, 6],
                bornAt: now + Double(idx) * 0.14,
                duration: 1.9
            )
            particles.append(p)
        }
        for ev in incoming {
            totalCount += 1
            if ev.ok { okCount += 1 }
            if ev.category == .retry { retryCount += 1 }
            if ev.category == .remote {
                if ev.detail.contains("101") { remoteLive = true }
                else if ev.detail.contains("隧道结束") { remoteLive = false }
            }
            if let ms = ev.latencyMs { lastLatencyMs = ms }
            lastStory = ev.story
            lastCategory = ev.category
            events.insert(ev, at: 0)
        }
        if events.count > 40 {
            events.removeLast(events.count - 40)
        }
    }

    private func pruneParticles(now: TimeInterval) {
        particles.removeAll { now - $0.bornAt > $0.duration + 0.3 }
    }

    private func readNewLines(filename: String) -> [String] {
        let path = logsDir + "/" + filename
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let fileSize = attrs[.size] as? UInt64 else { return [] }

        var offset = offsets[filename]
        var dropFirst = false
        if offset == nil {
            let seed: UInt64 = 12288
            offset = fileSize > seed ? (fileSize - seed) : 0
            dropFirst = (offset ?? 0) > 0
        } else if fileSize < (offset ?? 0) {
            offset = 0
        }
        guard let startOff = offset, fileSize > startOff,
              let fh = FileHandle(forReadingAtPath: path) else { return [] }
        defer { try? fh.close() }
        do {
            try fh.seek(toOffset: startOff)
            let data = fh.readDataToEndOfFile()
            guard !data.isEmpty, let lastNL = data.lastIndex(of: 0x0A) else { return [] }
            let slice = data[data.startIndex...lastNL]
            offsets[filename] = startOff + UInt64(slice.count)
            let text = String(decoding: slice, as: UTF8.self)
            var lines = text.components(separatedBy: .newlines).filter { !$0.isEmpty }
            if dropFirst && !lines.isEmpty { lines.removeFirst() }
            return lines
        } catch {
            return []
        }
    }

    private func classify(source: String, line: String) -> TrafficEvent? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var ts = ""
        var body = trimmed
        if trimmed.count > 9,
           trimmed[trimmed.index(trimmed.startIndex, offsetBy: 2)] == ":",
           trimmed[trimmed.index(trimmed.startIndex, offsetBy: 5)] == ":",
           trimmed[trimmed.index(trimmed.startIndex, offsetBy: 8)] == " " {
            ts = String(trimmed.prefix(8))
            body = String(trimmed.dropFirst(9)).trimmingCharacters(in: .whitespaces)
        }

        if body.isEmpty || body.hasPrefix("resp ") || body.hasPrefix("relay TLS :") ||
            body.hasPrefix("tls-adaptive") || body.hasPrefix("MITM direct") {
            return nil
        }

        let low = body.lowercased()
        let lat = extractLatency(body)
        let status = extractStatus(body)
        let latTag = lat.map { " · \($0)ms" } ?? ""
        let detail = String(body.prefix(96))

        if body.contains("重试成功") {
            return TrafficEvent(
                ts: ts, category: .retry,
                story: "检测到上游瞬时波动，已自动重试恢复",
                detail: detail,
                sourceNode: low.contains("/codex") ? 1 : 0, midNode: 3,
                latencyMs: lat, ok: true
            )
        }

        if low.contains("/wham/remote/control") || body.hasPrefix("WS ") || body.hasPrefix("MITM WS ") {
            let isMitm = (source == "tlsproxy") || body.hasPrefix("MITM ")
            let isFail = body.contains("失败")
            let story: String
            if body.contains("101") || status == 101 {
                story = "支撑远程控制连接（实时隧道已建立）"
            } else if body.contains("隧道结束") {
                story = "远程控制隧道已结束，等待客户端重连"
            } else if isFail {
                story = "远程控制连接建链受阻，正在重试"
            } else {
                story = "支撑远程控制连接通道"
            }
            return TrafficEvent(
                ts: ts, category: .remote, story: story + latTag, detail: detail,
                sourceNode: 2, midNode: isMitm ? 4 : 3, latencyMs: lat, ok: !isFail
            )
        }

        let imageHints = ["/estuary/content", "/files/", "/dalle", "/images", "oaiusercontent", "image_gen", "file_img", ".png", ".webp", ".jpg"]
        if imageHints.contains(where: { low.contains($0) }) {
            let ok = (status == nil || (status ?? 200) < 400) && !body.contains("失败") && !body.contains("异常")
            let story = (ok ? "响应生图 / 媒体资源结果" : "拉取生图 / 媒体资源受阻") + latTag
            return TrafficEvent(
                ts: ts, category: .image, story: story, detail: detail,
                sourceNode: 0, midNode: source == "tlsproxy" ? 4 : 3, latencyMs: lat, ok: ok
            )
        }

        if low.contains("/codex") {
            let ok = (status == nil || (status ?? 200) < 400) && !body.contains("失败") && !body.contains("异常")
            let story = (low.contains("accounts")
                ? (ok ? "校验 Codex 账号与会话权限" : "Codex 账号状态校验异常")
                : (ok ? "响应 Codex 模型编码处理结果" : "Codex 模型请求遇到上游异常")) + latTag
            return TrafficEvent(
                ts: ts, category: .codex, story: story, detail: detail,
                sourceNode: 1, midNode: 3, latencyMs: lat, ok: ok
            )
        }

        if low.contains("/conversation") || low.contains("/responses") || low.contains("/backend-api/") ||
            body.hasPrefix("POST ") || body.hasPrefix("GET ") || body.hasPrefix("MITM POST ") || body.hasPrefix("MITM GET ") {
            let ok = (status == nil || (status ?? 200) < 400) && !body.contains("失败") && !body.contains("异常")
            let story: String
            if low.contains("/conversation") || low.contains("/responses") {
                story = (ok ? "接收会话请求 · 响应模型处理结果" : "会话请求上游响应异常") + latTag
            } else if low.contains("auth") || low.contains("session") {
                story = (ok ? "同步账号与会话登录状态" : "账号状态同步异常") + latTag
            } else {
                story = (ok ? "接收会话请求 · 已安全转发云端" : "接口请求转发受阻") + latTag
            }
            return TrafficEvent(
                ts: ts, category: .chat, story: story, detail: detail,
                sourceNode: 0, midNode: source == "tlsproxy" ? 4 : 3, latencyMs: lat, ok: ok
            )
        }

        if body.hasPrefix("CONNECT ") {
            let ok = !body.contains("失败")
            let story = (ok && body.contains("[MITM]")) ? "建立安全隧道直连 OpenAI 服务" : (ok ? "安全隧道代理转发" : "安全隧道建立失败")
            return TrafficEvent(
                ts: ts, category: .tunnel, story: story, detail: detail,
                sourceNode: 0, midNode: 4, latencyMs: lat, ok: ok
            )
        }
        return nil
    }

    private func extractLatency(_ s: String) -> Int? {
        guard let range = s.range(of: #"\[?(\d+)ms\]?"#, options: .regularExpression) else { return nil }
        let digits = s[range].filter(\.isNumber)
        return Int(digits)
    }

    private func extractStatus(_ s: String) -> Int? {
        guard let range = s.range(of: #"->\s*(?:HTTP/\S+\s+)?(\d{3})\b"#, options: .regularExpression) else { return nil }
        let tail = s[range].split(separator: " ").last.map(String.init) ?? ""
        return Int(tail)
    }
}

// MARK: - 白盒流量监测可视化页面

struct TrafficMonitorView: View {
    @ObservedObject var traffic: TrafficStore
    @ObservedObject var profileStore: ProfileStore

    private var activeProfile: Profile {
        profileStore.profiles.first(where: { $0.name == profileStore.active }) ?? Profile.blank(name: "默认")
    }

    var body: some View {
        VStack(spacing: 12) {
            kpiRow
            topologyPanel
            feedPanel
                .frame(maxHeight: .infinity)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.bg)
        .onAppear { traffic.start() }
    }

    private var kpiRow: some View {
        HStack(spacing: 12) {
            kpiCard(
                title: "本次护航请求",
                value: "\(traffic.totalCount)",
                badge: traffic.successRateText,
                badgeColor: Theme.ok,
                icon: "checkmark.circle.fill"
            )
            kpiCard(
                title: "模型 / 编码响应",
                value: traffic.lastLatencyMs.map { "\($0) ms" } ?? "待机中",
                badge: activeProfile.impersonate,
                badgeColor: Theme.accent,
                icon: "bolt.fill"
            )
            kpiCard(
                title: "远程控制支撑",
                value: traffic.remoteLive ? "已连接" : "待机中",
                badge: traffic.remoteLive ? "WS 101 实时在线" : "等待客户端",
                badgeColor: traffic.remoteLive ? Theme.ok : .secondary,
                icon: "antenna.radiowaves.left.and.right"
            )
            kpiCard(
                title: "波动无感自愈",
                value: "\(traffic.retryCount) 次",
                badge: "自动重试兜底",
                badgeColor: Theme.warn,
                icon: "arrow.triangle.2.circlepath"
            )
        }
    }

    private func kpiCard(title: String, value: String, badge: String, badgeColor: Color, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 11))
                    .foregroundStyle(badgeColor)
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(value)
                    .font(.system(size: 19, weight: .bold, design: .monospaced))
                    .lineLimit(1)
                Text(badge)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(badgeColor)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.border, lineWidth: 1))
    }

    private var topologyPanel: some View {
        VStack(spacing: 0) {
            // 顶部实时用户视角播报条
            HStack(spacing: 10) {
                Image(systemName: traffic.lastCategory.icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(traffic.lastCategory.color)
                Text("实时护航播报")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                Text(traffic.lastStory)
                    .font(.system(size: 12))
                    .foregroundStyle(Color(white: 0.78))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer()
                HStack(spacing: 6) {
                    previewChip("会话", .chat)
                    previewChip("Codex", .codex)
                    previewChip("生图", .image)
                    previewChip("远程控制", .remote)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color.white.opacity(0.03))

            Divider().overlay(Color.white.opacity(0.08))

            // 30fps 贝塞尔动态粒子流拓扑画布
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                let now = timeline.date.timeIntervalSinceReferenceDate
                Canvas { ctx, size in
                    drawTopology(ctx: ctx, size: size, now: now)
                }
            }
            .frame(height: 276)
        }
        .background(Theme.logBg, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.borderStrong, lineWidth: 1))
    }

    private func previewChip(_ title: String, _ cat: TrafficCategory) -> some View {
        Button {
            traffic.emitPreviewFlow(cat)
        } label: {
            Text(title)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(cat.color)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(cat.color.opacity(0.14), in: Capsule())
                .overlay(Capsule().stroke(cat.color.opacity(0.32), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .help("演示「\(title)」实时流向")
    }

    private struct TopoNode {
        let pos: CGPoint
        let title: String
        let sub: String
        let color: Color
    }

    private func nodes(in size: CGSize) -> [TopoNode] {
        let w = size.width
        let h = size.height
        let p = activeProfile
        return [
            TopoNode(pos: CGPoint(x: w * 0.13, y: h * 0.21), title: "ChatGPT 对话与生图", sub: "会话 · 生图 · 附件", color: TrafficCategory.chat.color),
            TopoNode(pos: CGPoint(x: w * 0.13, y: h * 0.50), title: "Codex 编程助手", sub: "~/.codex 本地接入", color: TrafficCategory.codex.color),
            TopoNode(pos: CGPoint(x: w * 0.13, y: h * 0.79), title: "远程控制连接", sub: "受控端实时 WS", color: TrafficCategory.remote.color),
            TopoNode(pos: CGPoint(x: w * 0.43, y: h * 0.34), title: "智能指纹中继", sub: ":\(p.relay_tls_port) · \(p.impersonate)", color: Theme.accent),
            TopoNode(pos: CGPoint(x: w * 0.43, y: h * 0.72), title: "安全隧道桥接", sub: ":\(p.connect_proxy_port) · MITM WS", color: Theme.ok),
            TopoNode(pos: CGPoint(x: w * 0.70, y: h * 0.50), title: "出口代理", sub: "\(p.proxy_socks_host):\(p.proxy_socks_port)", color: Theme.warn),
            TopoNode(pos: CGPoint(x: w * 0.90, y: h * 0.50), title: "OpenAI 云端", sub: p.upstream_host, color: Theme.cyan),
        ]
    }

    private func bezierPoint(_ p0: CGPoint, _ p1: CGPoint, t: CGFloat) -> CGPoint {
        let cx1 = p0.x + (p1.x - p0.x) * 0.52
        let cx2 = p1.x - (p1.x - p0.x) * 0.52
        let mt = 1 - t
        let x = mt*mt*mt*p0.x + 3*mt*mt*t*cx1 + 3*mt*t*t*cx2 + t*t*t*p1.x
        let y = mt*mt*mt*p0.y + 3*mt*mt*t*p0.y + 3*mt*t*t*p1.y + t*t*t*p1.y
        return CGPoint(x: x, y: y)
    }

    private func drawTopology(ctx: GraphicsContext, size: CGSize, now: TimeInterval) {
        // 1. 极淡背景网格
        var grid = Path()
        var gx: CGFloat = 32
        while gx < size.width {
            grid.move(to: CGPoint(x: gx, y: 0))
            grid.addLine(to: CGPoint(x: gx, y: size.height))
            gx += 38
        }
        var gy: CGFloat = 24
        while gy < size.height {
            grid.move(to: CGPoint(x: 0, y: gy))
            grid.addLine(to: CGPoint(x: size.width, y: gy))
            gy += 38
        }
        ctx.stroke(grid, with: .color(Color.white.opacity(0.035)), lineWidth: 1)

        let ns = nodes(in: size)
        let edges = [(0, 3), (1, 3), (2, 4), (3, 5), (4, 5), (5, 6)]

        // 2. 静态贝塞尔航道
        for (a, b) in edges {
            let p0 = ns[a].pos
            let p1 = ns[b].pos
            let cx1 = p0.x + (p1.x - p0.x) * 0.52
            let cx2 = p1.x - (p1.x - p0.x) * 0.52
            var path = Path()
            path.move(to: p0)
            path.addCurve(to: p1, control1: CGPoint(x: cx1, y: p0.y), control2: CGPoint(x: cx2, y: p1.y))
            ctx.stroke(path, with: .color(Color.white.opacity(0.14)), lineWidth: 2)
        }

        // 3. 远程控制在线时的常驻微弱心跳光点
        if traffic.remoteLive {
            let phase = CGFloat((now.truncatingRemainder(dividingBy: 2.6)) / 2.6)
            let rcPath = [2, 4, 5, 6]
            let scaled = phase * CGFloat(rcPath.count - 1)
            let seg = min(Int(scaled), rcPath.count - 2)
            let localT = scaled - CGFloat(seg)
            let pt = bezierPoint(ns[rcPath[seg]].pos, ns[rcPath[seg + 1]].pos, t: localT)
            ctx.fill(Path(ellipseIn: CGRect(x: pt.x - 3, y: pt.y - 3, width: 6, height: 6)),
                     with: .color(TrafficCategory.remote.color.opacity(0.65)))
        }

        // 4. 实时流量粒子与发光拖尾
        for p in traffic.particles {
            let elapsed = now - p.bornAt
            if elapsed < 0 || elapsed > p.duration { continue }
            let progress = CGFloat(elapsed / p.duration)
            let segCount = p.path.count - 1
            let scaled = progress * CGFloat(segCount)
            let seg = min(Int(scaled), segCount - 1)
            let t = scaled - CGFloat(seg)

            let p0 = ns[p.path[seg]].pos
            let p1 = ns[p.path[seg + 1]].pos
            let head = bezierPoint(p0, p1, t: t)
            let tail = bezierPoint(p0, p1, t: max(0, t - 0.18))

            var trail = Path()
            trail.move(to: tail)
            trail.addLine(to: head)
            ctx.stroke(
                trail,
                with: .linearGradient(
                    Gradient(colors: [p.category.color.opacity(0), p.category.color]),
                    startPoint: tail, endPoint: head
                ),
                style: StrokeStyle(lineWidth: 3.4, lineCap: .round)
            )
            // 光晕 + 亮核
            ctx.fill(Path(ellipseIn: CGRect(x: head.x - 7, y: head.y - 7, width: 14, height: 14)),
                     with: .color(p.category.color.opacity(0.28)))
            ctx.fill(Path(ellipseIn: CGRect(x: head.x - 3.5, y: head.y - 3.5, width: 7, height: 7)),
                     with: .color(.white))
        }

        // 5. 节点卡片
        for node in ns {
            let cardW: CGFloat = 144
            let cardH: CGFloat = 48
            let rect = CGRect(x: node.pos.x - cardW / 2, y: node.pos.y - cardH / 2, width: cardW, height: cardH)
            let rr = Path(roundedRect: rect, cornerRadius: 10)
            ctx.fill(rr, with: .color(Color(red: 0.082, green: 0.098, blue: 0.145)))
            ctx.stroke(rr, with: .color(node.color.opacity(0.45)), lineWidth: 1.2)

            ctx.fill(Path(ellipseIn: CGRect(x: rect.minX + 10, y: rect.minY + 13, width: 6, height: 6)),
                     with: .color(node.color))

            let titleText = Text(node.title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.white)
            ctx.draw(titleText, at: CGPoint(x: rect.minX + 22, y: rect.minY + 16), anchor: .leading)

            let subText = Text(node.sub)
                .font(.system(size: 10, design: .monospaced))
                .foregroundColor(Color(white: 0.62))
            ctx.draw(subText, at: CGPoint(x: rect.minX + 10, y: rect.minY + 34), anchor: .leading)
        }
    }

    private var feedPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("最近护航记录（用户视角）")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                HStack(spacing: 12) {
                    legendDot("AI 会话", .chat)
                    legendDot("Codex 编程", .codex)
                    legendDot("生图 / 媒体", .image)
                    legendDot("远程控制", .remote)
                    legendDot("自动自愈", .retry)
                }
            }

            if traffic.events.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "waveform.path.ecg")
                        .foregroundStyle(.secondary)
                    Text("当前暂无新请求，使用 ChatGPT 对话、生图、Codex 编码或远程控制时，这里将实时呈现每一条护航流向。")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ScrollView {
                    VStack(spacing: 5) {
                        ForEach(traffic.events.prefix(24)) { ev in
                            HStack(spacing: 10) {
                                Text(ev.ts.isEmpty ? "--:--:--" : ev.ts)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 60, alignment: .leading)
                                Text(ev.category.label)
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(ev.category.color)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(ev.category.color.opacity(0.14), in: Capsule())
                                    .frame(width: 78, alignment: .center)
                                Text(ev.story)
                                    .font(.system(size: 12, weight: .medium))
                                    .lineLimit(1)
                                Spacer()
                                Text(ev.detail)
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                                    .frame(maxWidth: 260, alignment: .trailing)
                            }
                            .padding(.vertical, 3)
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.border, lineWidth: 1))
    }

    private func legendDot(_ title: String, _ cat: TrafficCategory) -> some View {
        HStack(spacing: 4) {
            Circle().fill(cat.color).frame(width: 6, height: 6)
            Text(title).font(.system(size: 10)).foregroundStyle(.secondary)
        }
    }
}

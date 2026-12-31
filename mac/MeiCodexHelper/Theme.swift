import SwiftUI
import AppKit

// MARK: - 主题色板 (自动适配 macOS 深色/浅色模式)

enum Theme {
    static func adaptive(dark: NSColor, light: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }

    static let bg = adaptive(
        dark: NSColor(red: 0.063, green: 0.071, blue: 0.094, alpha: 1),
        light: NSColor(red: 0.961, green: 0.969, blue: 0.980, alpha: 1)
    )
    static let sidebar = adaptive(
        dark: NSColor(red: 0.082, green: 0.094, blue: 0.133, alpha: 1),
        light: NSColor(red: 0.925, green: 0.937, blue: 0.957, alpha: 1)
    )
    static let surface = adaptive(
        dark: NSColor(red: 0.102, green: 0.118, blue: 0.169, alpha: 1),
        light: NSColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1)
    )
    static let surfaceHover = adaptive(
        dark: NSColor(red: 0.129, green: 0.149, blue: 0.212, alpha: 1),
        light: NSColor(red: 0.973, green: 0.980, blue: 0.988, alpha: 1)
    )
    static let inputBg = adaptive(
        dark: NSColor(red: 0.067, green: 0.078, blue: 0.114, alpha: 1),
        light: NSColor(red: 0.973, green: 0.980, blue: 0.988, alpha: 1)
    )
    static let border = adaptive(
        dark: NSColor(white: 1.0, alpha: 0.085),
        light: NSColor(red: 0.059, green: 0.090, blue: 0.165, alpha: 0.085)
    )
    static let borderStrong = adaptive(
        dark: NSColor(white: 1.0, alpha: 0.16),
        light: NSColor(red: 0.059, green: 0.090, blue: 0.165, alpha: 0.16)
    )

    static let accent = adaptive(
        dark: NSColor(red: 0.388, green: 0.400, blue: 0.945, alpha: 1),
        light: NSColor(red: 0.310, green: 0.275, blue: 0.898, alpha: 1)
    )
    static let cyan = adaptive(
        dark: NSColor(red: 0.220, green: 0.741, blue: 0.973, alpha: 1),
        light: NSColor(red: 0.008, green: 0.518, blue: 0.780, alpha: 1)
    )
    static let ok = adaptive(
        dark: NSColor(red: 0.063, green: 0.725, blue: 0.506, alpha: 1),
        light: NSColor(red: 0.020, green: 0.588, blue: 0.412, alpha: 1)
    )
    static let warn = adaptive(
        dark: NSColor(red: 0.961, green: 0.620, blue: 0.043, alpha: 1),
        light: NSColor(red: 0.851, green: 0.467, blue: 0.024, alpha: 1)
    )
    static let err = adaptive(
        dark: NSColor(red: 0.937, green: 0.267, blue: 0.267, alpha: 1),
        light: NSColor(red: 0.863, green: 0.149, blue: 0.149, alpha: 1)
    )
    static let pink = Color(red: 0.753, green: 0.518, blue: 0.988)
    static let logBg = Color(red: 0.039, green: 0.047, blue: 0.071)
}

// MARK: - 「破云领航」矢量品牌图标

struct BrandIconView: View {
    var size: CGFloat = 34

    var body: some View {
        Canvas { ctx, sz in
            let s = min(sz.width, sz.height) / 100.0
            let bgRect = CGRect(x: 2 * s, y: 2 * s, width: 96 * s, height: 96 * s)
            let bgPath = Path(roundedRect: bgRect, cornerRadius: 22 * s)
            ctx.fill(
                bgPath,
                with: .linearGradient(
                    Gradient(colors: [
                        Color(red: 0.216, green: 0.188, blue: 0.639),
                        Color(red: 0.310, green: 0.275, blue: 0.898),
                        Color(red: 0.008, green: 0.518, blue: 0.780)
                    ]),
                    startPoint: CGPoint(x: 12 * s, y: 8 * s),
                    endPoint: CGPoint(x: 88 * s, y: 92 * s)
                )
            )
            ctx.stroke(
                Path(roundedRect: CGRect(x: 3 * s, y: 3 * s, width: 94 * s, height: 94 * s), cornerRadius: 21 * s),
                with: .color(.white.opacity(0.22)),
                lineWidth: max(1, 1.5 * s)
            )

            // 柔光尾迹
            var t1 = Path()
            t1.move(to: CGPoint(x: 23 * s, y: 76 * s))
            t1.addCurve(to: CGPoint(x: 45 * s, y: 57 * s), control1: CGPoint(x: 30 * s, y: 69 * s), control2: CGPoint(x: 37 * s, y: 63 * s))
            ctx.stroke(t1, with: .color(Color(red: 0.404, green: 0.910, blue: 0.976).opacity(0.6)),
                       style: StrokeStyle(lineWidth: max(1.2, 4.0 * s), lineCap: .round))

            var t2 = Path()
            t2.move(to: CGPoint(x: 31 * s, y: 80 * s))
            t2.addCurve(to: CGPoint(x: 47 * s, y: 67 * s), control1: CGPoint(x: 36 * s, y: 75 * s), control2: CGPoint(x: 41 * s, y: 71 * s))
            ctx.stroke(t2, with: .color(Color(red: 0.647, green: 0.706, blue: 0.988).opacity(0.48)),
                       style: StrokeStyle(lineWidth: max(1.0, 2.6 * s), lineCap: .round))

            // 折纸领航翼
            var wing = Path()
            wing.move(to: CGPoint(x: 74 * s, y: 25 * s))
            wing.addLine(to: CGPoint(x: 24 * s, y: 47 * s))
            wing.addLine(to: CGPoint(x: 45 * s, y: 54 * s))
            wing.addLine(to: CGPoint(x: 52 * s, y: 75 * s))
            wing.closeSubpath()
            ctx.fill(
                wing,
                with: .linearGradient(
                    Gradient(colors: [Color(red: 0.647, green: 0.953, blue: 0.988), .white, Color(red: 0.973, green: 0.980, blue: 0.988)]),
                    startPoint: CGPoint(x: 28 * s, y: 74 * s),
                    endPoint: CGPoint(x: 74 * s, y: 24 * s)
                )
            )

            var fold = Path()
            fold.move(to: CGPoint(x: 74 * s, y: 25 * s))
            fold.addLine(to: CGPoint(x: 45 * s, y: 54 * s))
            fold.addLine(to: CGPoint(x: 52 * s, y: 75 * s))
            fold.closeSubpath()
            ctx.fill(fold, with: .color(Color(red: 0.780, green: 0.824, blue: 0.996).opacity(0.55)))

            // 左上青色 AI 四芒星芒
            var star = Path()
            star.move(to: CGPoint(x: 32 * s, y: 23 * s))
            star.addCurve(to: CGPoint(x: 40.5 * s, y: 31.5 * s), control1: CGPoint(x: 33 * s, y: 28.5 * s), control2: CGPoint(x: 35 * s, y: 30.5 * s))
            star.addCurve(to: CGPoint(x: 32 * s, y: 40 * s), control1: CGPoint(x: 35 * s, y: 32.5 * s), control2: CGPoint(x: 33 * s, y: 34.5 * s))
            star.addCurve(to: CGPoint(x: 23.5 * s, y: 31.5 * s), control1: CGPoint(x: 31 * s, y: 34.5 * s), control2: CGPoint(x: 29 * s, y: 32.5 * s))
            star.addCurve(to: CGPoint(x: 32 * s, y: 23 * s), control1: CGPoint(x: 29 * s, y: 30.5 * s), control2: CGPoint(x: 31 * s, y: 28.5 * s))
            star.closeSubpath()
            ctx.fill(star, with: .color(Color(red: 0.404, green: 0.910, blue: 0.976)))

            // 右下翠绿在线点
            let dot = Path(ellipseIn: CGRect(x: 68.8 * s, y: 66.8 * s, width: 6.4 * s, height: 6.4 * s))
            ctx.fill(dot, with: .color(Color(red: 0.204, green: 0.827, blue: 0.600)))
        }
        .frame(width: size, height: size)
    }
}

// MARK: - 菜单栏单色领航翼图标 (自动适配系统深浅色菜单栏)

enum MenuBarIcon {
    static func templateImage(allOK: Bool) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let img = NSImage(size: size, flipped: true) { rect in
            let s = rect.width / 24.0
            let path = NSBezierPath()
            path.move(to: NSPoint(x: 20.5 * s, y: 3.5 * s))
            path.line(to: NSPoint(x: 3.5 * s, y: 10.8 * s))
            path.line(to: NSPoint(x: 10.6 * s, y: 13.2 * s))
            path.line(to: NSPoint(x: 13.0 * s, y: 20.5 * s))
            path.close()
            NSColor.labelColor.setStroke()
            path.lineWidth = 1.8
            path.lineJoinStyle = .round
            path.stroke()

            let crease = NSBezierPath()
            crease.move(to: NSPoint(x: 20.5 * s, y: 3.5 * s))
            crease.line(to: NSPoint(x: 10.6 * s, y: 13.2 * s))
            crease.lineWidth = 1.2
            crease.stroke()

            if !allOK {
                let badge = NSBezierPath(ovalIn: NSRect(x: 15.5 * s, y: 15.5 * s, width: 5.5 * s, height: 5.5 * s))
                NSColor.labelColor.setFill()
                badge.fill()
            }
            return true
        }
        img.isTemplate = true
        return img
    }
}

// MARK: - Dock 图标联动 (主窗口显示时展示 Dock 图标，全部关闭后切回 accessory)

final class DockVisibilityCoordinator {
    static let shared = DockVisibilityCoordinator()
    private var openWindowIDs: Set<ObjectIdentifier> = []

    func registerOpen(_ window: NSWindow) {
        let id = ObjectIdentifier(window)
        openWindowIDs.insert(id)
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func registerClose(_ window: NSWindow) {
        let id = ObjectIdentifier(window)
        openWindowIDs.remove(id)
        if openWindowIDs.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                if self.openWindowIDs.isEmpty {
                    NSApp.setActivationPolicy(.accessory)
                }
            }
        }
    }
}

struct MainWindowDockSync: NSViewRepresentable {
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            if let win = view.window {
                context.coordinator.attach(to: win)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            if let win = nsView.window {
                context.coordinator.attach(to: win)
            }
        }
    }

    final class Coordinator: NSObject {
        private weak var observedWindow: NSWindow?
        private var closeObserver: NSObjectProtocol?

        func attach(to window: NSWindow) {
            if observedWindow === window { return }
            if let old = closeObserver { NotificationCenter.default.removeObserver(old) }
            observedWindow = window
            DockVisibilityCoordinator.shared.registerOpen(window)
            closeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification,
                object: window,
                queue: .main
            ) { [weak window] _ in
                if let w = window {
                    DockVisibilityCoordinator.shared.registerClose(w)
                }
            }
        }

        deinit {
            if let old = closeObserver { NotificationCenter.default.removeObserver(old) }
        }
    }
}

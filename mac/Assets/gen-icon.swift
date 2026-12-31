import AppKit
import CoreGraphics

// 生成 MeiCodexHelper「破云领航」图标:
// 深靛紫到晴空蓝渐变圆角底座 + 流线折纸领航翼 + 柔光尾迹 + AI 四芒星芒 + 翠绿在线点
func render(_ s: CGFloat) -> NSBitmapImageRep? {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: Int(s), pixelsHigh: Int(s),
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ) else { return nil }
    rep.size = NSSize(width: s, height: s)

    NSGraphicsContext.saveGraphicsState()
    guard let gctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
    NSGraphicsContext.current = gctx
    let ctx = gctx.cgContext
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    // 统一映射到 100x100 左上角坐标系 (与设计稿 SVG 完全对齐)
    ctx.translateBy(x: 0, y: s)
    ctx.scaleBy(x: s / 100.0, y: -s / 100.0)

    let cs = CGColorSpaceCreateDeviceRGB()

    // 1. 圆角渐变底座 (#3730A3 -> #4F46E5 -> #0284C7)
    let baseRect = CGRect(x: 2, y: 2, width: 96, height: 96)
    let basePath = CGPath(roundedRect: baseRect, cornerWidth: 22, cornerHeight: 22, transform: nil)
    ctx.saveGState()
    ctx.addPath(basePath)
    ctx.clip()

    let bgColors = [
        CGColor(colorSpace: cs, components: [0.216, 0.188, 0.639, 1.0])!,
        CGColor(colorSpace: cs, components: [0.310, 0.275, 0.898, 1.0])!,
        CGColor(colorSpace: cs, components: [0.008, 0.518, 0.780, 1.0])!
    ] as CFArray
    if let grad = CGGradient(colorsSpace: cs, colors: bgColors, locations: [0.0, 0.55, 1.0]) {
        ctx.drawLinearGradient(grad, start: CGPoint(x: 12, y: 8), end: CGPoint(x: 88, y: 92), options: [])
    }
    ctx.restoreGState()

    // 2. 细腻白色内描边
    let innerRect = CGRect(x: 3, y: 3, width: 94, height: 94)
    let innerPath = CGPath(roundedRect: innerRect, cornerWidth: 21, cornerHeight: 21, transform: nil)
    ctx.setStrokeColor(CGColor(colorSpace: cs, components: [1, 1, 1, 0.22])!)
    ctx.setLineWidth(1.5)
    ctx.addPath(innerPath)
    ctx.strokePath()

    // 3. 柔光尾迹 (双轨航迹)
    ctx.setLineCap(.round)
    ctx.setStrokeColor(CGColor(colorSpace: cs, components: [0.404, 0.910, 0.976, 0.58])!)
    ctx.setLineWidth(4.0)
    ctx.beginPath()
    ctx.move(to: CGPoint(x: 23, y: 76))
    ctx.addCurve(to: CGPoint(x: 45, y: 57), control1: CGPoint(x: 30, y: 69), control2: CGPoint(x: 37, y: 63))
    ctx.strokePath()

    ctx.setStrokeColor(CGColor(colorSpace: cs, components: [0.647, 0.706, 0.988, 0.45])!)
    ctx.setLineWidth(2.6)
    ctx.beginPath()
    ctx.move(to: CGPoint(x: 31, y: 80))
    ctx.addCurve(to: CGPoint(x: 47, y: 67), control1: CGPoint(x: 36, y: 75), control2: CGPoint(x: 41, y: 71))
    ctx.strokePath()

    // 4. 折纸领航翼主体
    let wing = CGMutablePath()
    wing.move(to: CGPoint(x: 74, y: 25))
    wing.addLine(to: CGPoint(x: 24, y: 47))
    wing.addLine(to: CGPoint(x: 45, y: 54))
    wing.addLine(to: CGPoint(x: 52, y: 75))
    wing.closeSubpath()

    ctx.saveGState()
    ctx.addPath(wing)
    ctx.clip()
    let wingColors = [
        CGColor(colorSpace: cs, components: [0.647, 0.953, 0.988, 1.0])!,
        CGColor(colorSpace: cs, components: [1.0, 1.0, 1.0, 1.0])!,
        CGColor(colorSpace: cs, components: [0.973, 0.980, 0.988, 1.0])!
    ] as CFArray
    if let wgrad = CGGradient(colorsSpace: cs, colors: wingColors, locations: [0.0, 0.45, 1.0]) {
        ctx.drawLinearGradient(wgrad, start: CGPoint(x: 28, y: 74), end: CGPoint(x: 74, y: 24), options: [])
    }
    ctx.restoreGState()

    // 翼面折痕阴影 (增强立体感)
    let fold = CGMutablePath()
    fold.move(to: CGPoint(x: 74, y: 25))
    fold.addLine(to: CGPoint(x: 45, y: 54))
    fold.addLine(to: CGPoint(x: 52, y: 75))
    fold.closeSubpath()
    ctx.setFillColor(CGColor(colorSpace: cs, components: [0.780, 0.824, 0.996, 0.52])!)
    ctx.addPath(fold)
    ctx.fillPath()

    ctx.setStrokeColor(CGColor(colorSpace: cs, components: [1, 1, 1, 0.9])!)
    ctx.setLineWidth(1.5)
    ctx.setLineJoin(.round)
    ctx.addPath(wing)
    ctx.strokePath()

    // 5. 左上青色 AI 四芒星芒
    let star = CGMutablePath()
    star.move(to: CGPoint(x: 32, y: 23))
    star.addCurve(to: CGPoint(x: 40.5, y: 31.5), control1: CGPoint(x: 33, y: 28.5), control2: CGPoint(x: 35, y: 30.5))
    star.addCurve(to: CGPoint(x: 32, y: 40), control1: CGPoint(x: 35, y: 32.5), control2: CGPoint(x: 33, y: 34.5))
    star.addCurve(to: CGPoint(x: 23.5, y: 31.5), control1: CGPoint(x: 31, y: 34.5), control2: CGPoint(x: 29, y: 32.5))
    star.addCurve(to: CGPoint(x: 32, y: 23), control1: CGPoint(x: 29, y: 30.5), control2: CGPoint(x: 31, y: 28.5))
    star.closeSubpath()
    ctx.setFillColor(CGColor(colorSpace: cs, components: [0.404, 0.910, 0.976, 1.0])!)
    ctx.addPath(star)
    ctx.fillPath()

    // 6. 右下翠绿在线光点
    ctx.setFillColor(CGColor(colorSpace: cs, components: [0.204, 0.827, 0.600, 1.0])!)
    ctx.fillEllipse(in: CGRect(x: 68.8, y: 66.8, width: 6.4, height: 6.4))

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."
let mapping: [(String, CGFloat)] = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024),
]
for (name, s) in mapping {
    if let rep = render(s), let png = rep.representation(using: .png, properties: [:]) {
        try! png.write(to: URL(fileURLWithPath: outDir + "/" + name))
    }
}
print("icons done: \(mapping.count) files")

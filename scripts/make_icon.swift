// 生成 1024×1024 的 App 图标 PNG：swift scripts/make_icon.swift 输出路径.png
import AppKit

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon-1024.png"
let size = 1024

guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
    fatalError("无法创建位图")
}
rep.size = NSSize(width: size, height: size)   // 1 point = 1 pixel

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
NSColor.clear.set()
NSRect(x: 0, y: 0, width: size, height: size).fill()

// 白色圆角矩形 100…924，圆角 185，下方轻微阴影
let rect = NSRect(x: 100, y: 100, width: 824, height: 824)
let path = NSBezierPath(roundedRect: rect, xRadius: 185, yRadius: 185)
NSGraphicsContext.saveGraphicsState()
let shadow = NSShadow()
shadow.shadowColor = NSColor(white: 0, alpha: 0.18)
shadow.shadowOffset = NSSize(width: 0, height: -12)   // 向下
shadow.shadowBlurRadius = 24
shadow.set()
NSColor.white.setFill()
path.fill()
NSGraphicsContext.restoreGraphicsState()

// 1.5px 浅灰描边 #E1E1E1
NSColor(srgbRed: 0xE1 / 255.0, green: 0xE1 / 255.0, blue: 0xE1 / 255.0, alpha: 1).setStroke()
path.lineWidth = 1.5
path.stroke()

// 文字：红色 "YH"（上，大）+ 近黑「去水印」（下，小），整体在圆角矩形里垂直居中
let red = NSColor(srgbRed: 0xE0 / 255.0, green: 0x20 / 255.0, blue: 0x20 / 255.0, alpha: 1)   // #E02020
let nearBlack = NSColor(srgbRed: 0x1E / 255.0, green: 0x1E / 255.0, blue: 0x1E / 255.0, alpha: 1)   // #1E1E1E

let yhFont = NSFont(name: "Helvetica-Bold", size: 380)
    ?? NSFont(name: "Arial-BoldMT", size: 380)
    ?? NSFont.boldSystemFont(ofSize: 380)
let cnFont = NSFont(name: "PingFangSC-Semibold", size: 150)
    ?? NSFont(name: "PingFangSC-Heavy", size: 150)
    ?? NSFont.systemFont(ofSize: 150, weight: .heavy)

func makeLine(_ string: String, _ font: NSFont, _ color: NSColor) -> (CTLine, CGRect) {
    let text = NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color])
    let line = CTLineCreateWithAttributedString(text)
    // 用字形实际边界（不是字体行高）来定位，视觉上才居中
    return (line, CTLineGetBoundsWithOptions(line, .useGlyphPathBounds))
}

let (yhLine, yhBounds) = makeLine("YH", yhFont, red)
let (cnLine, cnBounds) = makeLine("去水印", cnFont, nearBlack)
let gap: CGFloat = 70                       // YH 底部到「去水印」顶部的距离
let groupHeight = yhBounds.height + gap + cnBounds.height
// 以下 top 为「从上往下」的坐标；整体中心对齐圆角矩形中心
let yhTop = (1024 - groupHeight) / 2
let cnTop = yhTop + yhBounds.height + gap

/// 把一行文字画在：水平居中，字形顶部在 top（从上往下）处
func draw(_ line: CTLine, _ bounds: CGRect, top: CGFloat) {
    guard let ctx = NSGraphicsContext.current?.cgContext else { return }
    let x = rect.midX - bounds.width / 2 - bounds.minX
    let glyphTopY = CGFloat(size) - top          // CoreGraphics 坐标原点在左下角
    ctx.textPosition = CGPoint(x: x, y: glyphTopY - bounds.maxY)
    CTLineDraw(line, ctx)
}
draw(yhLine, yhBounds, top: yhTop)
draw(cnLine, cnBounds, top: cnTop)
print(String(format: "YH: 顶 %.0f 底 %.0f 宽 %.0f；去水印: 顶 %.0f 底 %.0f 宽 %.0f（字体 %@）",
             yhTop, yhTop + yhBounds.height, yhBounds.width,
             cnTop, cnTop + cnBounds.height, cnBounds.width, cnFont.fontName))

NSGraphicsContext.restoreGraphicsState()

guard let png = rep.representation(using: .png, properties: [:]) else { fatalError("PNG 编码失败") }
do {
    try png.write(to: URL(fileURLWithPath: out))
} catch {
    fatalError("写入 \(out) 失败：\(error)")
}
print("图标已生成：\(out)")

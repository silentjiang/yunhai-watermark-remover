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

// 居中红色粗体 YH
let font = NSFont(name: "Helvetica-Bold", size: 430)
    ?? NSFont(name: "Arial-BoldMT", size: 430)
    ?? NSFont.boldSystemFont(ofSize: 430)
let red = NSColor(srgbRed: 0xE0 / 255.0, green: 0x20 / 255.0, blue: 0x20 / 255.0, alpha: 1)
let text = NSAttributedString(string: "YH", attributes: [.font: font, .foregroundColor: red])
// 按字形实际边界视觉居中（大写字母没有下伸部分）
let line = CTLineCreateWithAttributedString(text)
let glyphBounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
let x = rect.midX - glyphBounds.width / 2 - glyphBounds.minX
let y = rect.midY - glyphBounds.height / 2 - glyphBounds.minY
if let ctx = NSGraphicsContext.current?.cgContext {
    ctx.textPosition = CGPoint(x: x, y: y)
    CTLineDraw(line, ctx)
}

NSGraphicsContext.restoreGraphicsState()

guard let png = rep.representation(using: .png, properties: [:]) else { fatalError("PNG 编码失败") }
do {
    try png.write(to: URL(fileURLWithPath: out))
} catch {
    fatalError("写入 \(out) 失败：\(error)")
}
print("图标已生成：\(out)")

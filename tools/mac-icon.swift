// 使用设计系统的原始双星轮廓。AppKit 按各档实际像素绘制，不依赖屏幕分辨率。
import AppKit

let source = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
let output = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
func color(_ hex: Int, _ opacity: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: opacity)
}

func render(_ pixels: Int) throws -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    let graphics = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.current = graphics
    let context = graphics.cgContext
    let scale = CGFloat(pixels) / 1024
    context.scaleBy(x: scale, y: scale)
    let tile = NSBezierPath()
    // 连续转角，四条边在进入弧线之前保持平直。
    tile.move(to: .init(x: 512, y: 924))
    for i in 0..<4 {
        let turn = CGAffineTransform(translationX: 512, y: 512)
            .rotated(by: -.pi / 2 * CGFloat(i)).translatedBy(x: -512, y: -512)
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y).applying(turn) }
        tile.line(to: point(628, 924))
        tile.curve(to: point(924, 628), controlPoint1: point(866, 924), controlPoint2: point(924, 866))
        tile.line(to: point(924, 512))
    }
    tile.close()
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -16 * scale), blur: 22 * scale,
                      color: color(0x0D1D44, 0.30).cgColor)
    color(0x18429A).setFill()
    tile.fill()
    context.restoreGState()
    tile.addClip()
    NSGradient(colors: [color(0x468FFF), color(0x155BD7), color(0x123B9D)])!
        .draw(in: tile, angle: -64)
    let halo = NSGradient(colors: [color(0x9DDAFF, 0.36), color(0x9DDAFF, 0)])!
    halo.draw(fromCenter: CGPoint(x: 292, y: 914), radius: 0,
              toCenter: CGPoint(x: 292, y: 914), radius: 592, options: [])
    tile.lineWidth = 7
    color(0xFFFFFF, 0.32).setStroke()
    tile.stroke()
    let side: CGFloat = pixels <= 32 ? 640 : 600
    let frame = CGRect(x: 512 - side * 0.47, y: 512 - side * 0.5, width: side, height: side)
    let border = pixels <= 32 ? 1.3 : 0.38
    let svg = source.replacingOccurrences(of: "width=\"24\" height=\"24\"", with: "width=\"1600\" height=\"1600\"")
        .replacingOccurrences(of: "fill=\"black\"", with: "fill=\"#FBFAF6\" stroke=\"#FBFAF6\" stroke-linejoin=\"round\" stroke-width=\"\(border)\"")
    let stars = NSImage(data: Data(svg.utf8))!
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -8 * scale), blur: 14 * scale,
                      color: color(0x002662, 0.26).cgColor)
    stars.draw(in: frame)
    context.restoreGState()
    return bitmap.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
        try render(size * scale).write(to: output.appendingPathComponent(name))
    }
}

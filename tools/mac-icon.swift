// 用设计系统导出的一笔成星图生成安装包图标。32 像素及以下使用单独调整过的小图。
import AppKit

let source = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let output = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

func master(_ name: String) throws -> NSImage {
    let data = try Data(contentsOf: source.appendingPathComponent(name))
    guard let image = NSImage(data: data) else { throw CocoaError(.fileReadCorruptFile) }
    return image
}
let large = try master("一笔成星.png")
let small = try master("一笔成星-小.png")

func render(_ pixels: Int) throws -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    let context = NSGraphicsContext(bitmapImageRep: bitmap)!
    context.imageInterpolation = .high
    NSGraphicsContext.current = context
    (pixels <= 32 ? small : large).draw(in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
    return bitmap.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
        try render(size * scale).write(to: output.appendingPathComponent(name))
    }
}

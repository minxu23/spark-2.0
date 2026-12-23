// 给两个启动文件加上各自的图标，并在访达中隐藏后缀，只显示 Spark Team 和 Spark Cloud。
// 这些都存在文件的附加信息里，不改动脚本内容。
import AppKit

let source = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let output = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)

func picture(_ name: String) throws -> NSImage {
    guard let image = NSImage(data: try Data(contentsOf: source.appendingPathComponent(name + ".png"))) else {
        throw CocoaError(.fileReadCorruptFile)
    }
    return image
}

for service in ["Spark Team", "Spark Cloud"] {
    let large = try picture(service), small = try picture(service + "-小")
    let icon = NSImage(size: NSSize(width: 512, height: 512))
    // 要有全部标准尺寸，否则系统会记录故障报告。
    for points in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let pixels = points * scale
            let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            let context = NSGraphicsContext(bitmapImageRep: bitmap)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            context.imageInterpolation = .high
            (pixels <= 32 ? small : large).draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
            NSGraphicsContext.restoreGraphicsState()
            bitmap.size = NSSize(width: points, height: points)
            icon.addRepresentation(bitmap)
        }
    }
    let file = output.appendingPathComponent("\(service).command").path
    guard NSWorkspace.shared.setIcon(icon, forFile: file) else { throw CocoaError(.fileWriteUnknown) }
    try FileManager.default.setAttributes([.extensionHidden: true], ofItemAtPath: file)
}

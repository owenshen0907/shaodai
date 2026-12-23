// 用法：xcrun swift scripts/generate_app_icon.swift <输出.icns>
// 图标「一拨」：一撇把球拨向右上角。菜单栏上的单色版在 Sources/Shunshou/AppIcon.swift，形状要一起改。
import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1])
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("shunshou-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: iconset) }

func color(_ value: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(value >> 16) / 255, green: CGFloat(value >> 8 & 255) / 255, blue: CGFloat(value & 255) / 255, alpha: 1)
}

func draw(_ pixels: Int) -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                                  hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    // 图形按 128 格设计，四周留出系统图标的边距。y 向下。
    let inset: CGFloat = 100, transform = NSAffineTransform()
    transform.scale(by: CGFloat(pixels) / 1024)
    transform.translateX(by: inset, yBy: 1024 - inset)
    transform.scaleX(by: (1024 - inset * 2) / 128, yBy: -(1024 - inset * 2) / 128)
    transform.concat()

    let tile = NSBezierPath(roundedRect: CGRect(x: 0, y: 0, width: 128, height: 128), xRadius: 29, yRadius: 29)
    NSGradient(starting: color(0x24594D), ending: color(0x15382F))!.draw(in: tile, angle: 90)

    let stroke = NSBezierPath()
    stroke.move(to: CGPoint(x: 17, y: 101))
    stroke.curve(to: CGPoint(x: 97.5, y: 71), controlPoint1: CGPoint(x: 52, y: 105), controlPoint2: CGPoint(x: 86, y: 97))
    stroke.curve(to: CGPoint(x: 74, y: 61.5), controlPoint1: CGPoint(x: 103, y: 57), controlPoint2: CGPoint(x: 80, y: 48))
    stroke.curve(to: CGPoint(x: 17, y: 101), controlPoint1: CGPoint(x: 64, y: 84), controlPoint2: CGPoint(x: 46, y: 97))
    stroke.close()
    color(0xFBF1DC).setFill()
    stroke.fill()

    color(0xFF9F2E).setFill()
    NSBezierPath(ovalIn: CGRect(x: 74, y: 11.5, width: 38, height: 38)).fill()
    return bitmap.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    try draw(size).write(to: iconset.appendingPathComponent("icon_\(size)x\(size).png"))
    try draw(size * 2).write(to: iconset.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
let task = try Process.run(URL(fileURLWithPath: "/usr/bin/iconutil"), arguments: ["-c", "icns", iconset.path, "-o", output.path])
task.waitUntilExit()
exit(task.terminationStatus)

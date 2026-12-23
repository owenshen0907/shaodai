import AppKit

/// 「一拨」：一撇把球拨向右上角。应用图标是同一个图形，由 scripts/generate_app_icon.swift 生成。
enum AppIcon {
    /// 菜单栏用的单色图，按需绘制，不带位图资源。
    static let menuBar: NSImage = {
        let image = NSImage(size: CGSize(width: 18, height: 18), flipped: true) { rect in
            draw(in: rect)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "顺手"
        return image
    }()

    /// 小尺寸下一撇更粗，和球之间的缝也更宽，否则会糊成一团。
    private static func draw(in rect: CGRect) {
        let scale = rect.width / 18
        func at(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x * scale, y: y * scale) }
        let stroke = NSBezierPath()
        stroke.move(to: at(1.2, 15.6))
        stroke.curve(to: at(14.4, 10.9), controlPoint1: at(7, 16.6), controlPoint2: at(12.4, 15.4))
        stroke.curve(to: at(10.4, 9.2), controlPoint1: at(15.4, 8.6), controlPoint2: at(11.4, 6.9))
        stroke.curve(to: at(1.2, 15.6), controlPoint1: at(8.8, 13), controlPoint2: at(6, 14.8))
        stroke.close()
        NSColor.black.setFill()
        stroke.fill()
        NSBezierPath(ovalIn: CGRect(x: 10.7 * scale, y: 1.1 * scale, width: 5.9 * scale, height: 5.9 * scale)).fill()
    }
}

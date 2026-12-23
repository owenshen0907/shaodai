import AppKit
import ShunshouCore

/// 指针停在角上、马上要锁屏或睡眠时，在旁边说一声，圈走满就执行。移开就算了。
final class CornerWarning {
    private var panel: FloatingPanel?

    func show(_ title: String, symbol: String, at slot: Slot, of screen: CGRect, for seconds: Double) {
        hide()
        let view = CornerWarningView(title: title, symbol: symbol)
        let size = view.frame.size, gap: CGFloat = 14
        let panel = FloatingPanel()
        panel.ignoresMouseEvents = true
        panel.contentView = view
        let x = [screen.minX + gap, screen.midX - size.width / 2, screen.maxX - size.width - gap][slot.column]
        // 上边让开菜单栏。
        let y = [screen.maxY - size.height - 40, screen.midY - size.height / 2, screen.minY + gap][slot.row]
        panel.setFrame(CGRect(origin: CGPoint(x: x, y: y), size: size), display: true)
        panel.orderFrontRegardless()
        view.run(for: seconds)
        self.panel = panel
    }

    func hide() {
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }
}

final class CornerWarningView: NSView {
    private let ring = CAShapeLayer()

    init(title: String, symbol: String) {
        let text = NSTextField(labelWithAttributedString: {
            let line = NSMutableAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: Palette.label])
            line.append(NSAttributedString(string: "  移开取消", attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: Palette.label.withAlphaComponent(0.6)]))
            return line
        }())
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 13, weight: .semibold)) ?? NSImage())
        icon.contentTintColor = Palette.accent
        text.sizeToFit()
        super.init(frame: CGRect(x: 0, y: 0, width: text.frame.width + 66, height: 48))
        wantsLayer = true
        layer?.backgroundColor = Palette.board.cgColor
        layer?.cornerRadius = 24
        icon.frame = CGRect(x: 9, y: 9, width: 30, height: 30)
        text.frame.origin = CGPoint(x: 48, y: (48 - text.frame.height) / 2)
        addSubview(icon)
        addSubview(text)
        for (shape, color) in [(CAShapeLayer(), Palette.label.withAlphaComponent(0.18)), (ring, Palette.accent)] {
            // 从正上方开始，顺时针走一圈。
            let path = CGMutablePath()
            path.addArc(center: CGPoint(x: 24, y: 24), radius: 15, startAngle: .pi / 2, endAngle: -.pi * 1.5, clockwise: true)
            shape.path = path
            shape.fillColor = nil
            shape.strokeColor = color.cgColor
            shape.lineWidth = 2.5
            shape.lineCap = .round
            layer?.addSublayer(shape)
        }
        setAccessibilityElement(true)
        setAccessibilityLabel("\(title)，移开取消")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func run(for seconds: Double) {
        let animation = CABasicAnimation(keyPath: "strokeEnd")
        animation.fromValue = 0
        animation.toValue = 1
        animation.duration = seconds
        ring.add(animation, forKey: "fill")
    }

    /// 预览图用：停在某个进度。
    func freeze(at part: CGFloat) { ring.strokeEnd = part }
}

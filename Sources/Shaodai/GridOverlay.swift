import AppKit
import ShaodaiCore

/// 手势进行时显示的九宫格。直接绘制，不常驻任何界面对象。
final class GridOverlay {
    struct Content {
        struct Item {
            var title: String
            var symbol: String
            var isGroup = false
            var isAvailable = true
        }
        var items: [Slot: Item] = [:]
        /// 在分组里时，中间一格显示返回。
        var groupTitle: String?
    }

    private var panel: FloatingPanel?
    private var shown: GestureEngine.Overlay?

    var isVisible: Bool { panel != nil }

    func show(_ state: GestureEngine.Overlay, content: @autoclosure () -> Content) {
        guard state != shown else { return }
        let panel = panel ?? {
            let panel = FloatingPanel()
            panel.ignoresMouseEvents = true
            panel.contentView = GridView(frame: CGRect(origin: .zero, size: GridView.size))
            self.panel = panel
            return panel
        }()
        guard let view = panel.contentView as? GridView else { return }
        if shown?.group != state.group || shown == nil { view.content = content() }
        view.highlight = state.highlight
        view.needsDisplay = true
        if shown?.origin != state.origin || shown == nil {
            let size = GridView.size
            let area = (NSScreen.screens.first { $0.frame.contains(state.origin) } ?? NSScreen.main)?.visibleFrame ?? .zero
            let x = min(max(state.origin.x - size.width / 2, area.minX + 4), area.maxX - size.width - 4)
            let y = min(max(state.origin.y - size.height / 2, area.minY + 4), area.maxY - size.height - 4)
            panel.setFrame(CGRect(x: x, y: y, width: size.width, height: size.height), display: true)
        }
        if !panel.isVisible { panel.orderFrontRegardless() }
        shown = state
    }

    func hide() {
        guard panel != nil else { return }
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        shown = nil
    }
}

enum Palette {
    static let board = NSColor(srgbRed: 0x13 / 255, green: 0x20 / 255, blue: 0x1D / 255, alpha: 0.95)
    static let cell = NSColor(srgbRed: 0x22 / 255, green: 0x33 / 255, blue: 0x2F / 255, alpha: 1)
    /// 和图标上那颗球同色。
    static let accent = NSColor(srgbRed: 0xFF / 255, green: 0xA9 / 255, blue: 0x40 / 255, alpha: 1)
    static let onAccent = NSColor(srgbRed: 0x13 / 255, green: 0x20 / 255, blue: 0x1D / 255, alpha: 1)
    static let label = NSColor(srgbRed: 0.93, green: 0.96, blue: 0.95, alpha: 1)
    /// 底板的上下两头和凹下去的地方。`Desk` 也用这几个。
    static let boardTop = NSColor(srgbRed: 0.165, green: 0.255, blue: 0.232, alpha: 1)
    static let boardBottom = NSColor(srgbRed: 0.088, green: 0.146, blue: 0.132, alpha: 1)
    static let well = NSColor(srgbRed: 0.055, green: 0.098, blue: 0.088, alpha: 1)
    static let accentSide = NSColor(srgbRed: 0.74, green: 0.42, blue: 0.08, alpha: 1)
}

final class GridView: NSView {
    private static let cell = CGSize(width: 104, height: 66)
    private static let gap: CGFloat = 5, padding: CGFloat = 8
    static let size = CGSize(width: cell.width * 3 + gap * 2 + padding * 2, height: cell.height * 3 + gap * 2 + padding * 2)

    var content = GridOverlay.Content()
    var highlight: Slot?

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        Palette.board.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 16, yRadius: 16).fill()
        for slot in Slot.allCases { draw(slot) }
    }

    private func draw(_ slot: Slot) {
        let rect = CGRect(x: Self.padding + CGFloat(slot.column) * (Self.cell.width + Self.gap),
                          y: Self.padding + CGFloat(slot.row) * (Self.cell.height + Self.gap), width: Self.cell.width, height: Self.cell.height)
        var item = content.items[slot]
        if slot == .s, content.groupTitle != nil { item = .init(title: "返回", symbol: "arrow.uturn.left") }
        let isOn = slot == highlight && item != nil
        if item == nil {
            Palette.well.withAlphaComponent(0.6).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10).fill()
        } else {
            // 和面板上的键一样有厚度：先画侧面，再画上面。
            (isOn ? Palette.accentSide : Palette.well).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10).fill()
            let face = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height - 3)
            let colors = isOn ? [NSColor(srgbRed: 1, green: 0.76, blue: 0.43, alpha: 1), Palette.accent] : [NSColor(srgbRed: 0.20, green: 0.30, blue: 0.275, alpha: 1), NSColor(srgbRed: 0.145, green: 0.225, blue: 0.205, alpha: 1)]
            NSGradient(colors: colors)?.draw(in: NSBezierPath(roundedRect: face, xRadius: 10, yRadius: 10), angle: 90)
        }

        let ink = (isOn ? Palette.onAccent : Palette.label).withAlphaComponent(item?.isAvailable == false ? 0.4 : 1)
        text(slot.letter, .systemFont(ofSize: 10, weight: .semibold), ink.withAlphaComponent(ink.alphaComponent * 0.6))
            .draw(at: CGPoint(x: rect.minX + 8, y: rect.minY + 6))
        guard let item else { return }
        if let image = NSImage(systemSymbolName: item.symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 17, weight: .medium).applying(.init(paletteColors: [ink]))) {
            image.draw(in: CGRect(x: rect.midX - image.size.width / 2, y: rect.minY + 27 - image.size.height / 2, width: image.size.width, height: image.size.height),
                       from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        let title = text(item.title + (item.isGroup ? " ›" : ""), .systemFont(ofSize: 12, weight: .medium), ink)
        let width = min(title.size().width, rect.width - 12)
        title.draw(with: CGRect(x: rect.midX - width / 2, y: rect.minY + 43, width: width + 1, height: 17), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    private func text(_ string: String, _ font: NSFont, _ color: NSColor) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        return NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
    }
}

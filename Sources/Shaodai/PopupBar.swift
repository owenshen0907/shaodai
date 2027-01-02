import AppKit
import ShaodaiCore
import SwiftUI

/// 不抢焦点的浮窗：弹出时前台应用仍是激活状态，选区和光标都不会丢。
final class FloatingPanel: NSPanel {
    var allowsKey = false
    var onCancel: () -> Void = {}

    init(level: NSWindow.Level = .popUpMenu) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        self.level = level
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { allowsKey }
    override func cancelOperation(_ sender: Any?) { onCancel() }
}

/// 第一次点击就要生效，不能先被用来激活窗口。
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// 工具条和提示用的底板。这两样最常出现，用 AppKit 画，不为它们启动 SwiftUI。和 `DeskSurface` 一个样子。
final class SurfaceView: NSView {
    private let shine = CAGradientLayer()

    init(radius: CGFloat, content: NSView, insets: NSEdgeInsets) {
        super.init(frame: .zero)
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        layer?.cornerRadius = radius
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.16).cgColor
        shine.colors = [Palette.boardTop.cgColor, Palette.boardBottom.cgColor]
        // 图层的原点在左下角，上面那头才是亮的。
        shine.startPoint = CGPoint(x: 0.5, y: 1)
        shine.endPoint = CGPoint(x: 0.5, y: 0)
        layer?.addSublayer(shine)
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: insets.left),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -insets.right),
            content.topAnchor.constraint(equalTo: topAnchor, constant: insets.top),
            content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -insets.bottom),
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shine.frame = bounds
        CATransaction.commit()
    }
}

/// 工具条上的一项。
struct BarItem {
    enum Role {
        case action(ActionItem), more([ActionShelf])
        /// 和执行动作无关的按钮，例如「以后这里只留小图标」。
        case command(() -> Void)
    }
    var role: Role
    var title: String
    var symbol: String
    var hint: String?
}

final class BarView: NSView {
    private let hoverChanged: (Bool) -> Void

    init(items: [BarItem], press: @escaping (BarItem, NSView) -> Void, hoverChanged: @escaping (Bool) -> Void = { _ in }) {
        self.hoverChanged = hoverChanged
        super.init(frame: .zero)
        let stack = NSStackView(views: items.map { item in BarButton(item) { press(item, $0) } })
        stack.spacing = 0
        let surface = SurfaceView(radius: 9, content: stack, insets: .init(top: 3, left: 3, bottom: 3, right: 3))
        surface.translatesAutoresizingMaskIntoConstraints = false
        addSubview(surface)
        NSLayoutConstraint.activate([
            surface.leadingAnchor.constraint(equalTo: leadingAnchor), surface.trailingAnchor.constraint(equalTo: trailingAnchor),
            surface.topAnchor.constraint(equalTo: topAnchor), surface.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override func mouseEntered(with event: NSEvent) { hoverChanged(true) }
    override func mouseExited(with event: NSEvent) { hoverChanged(false) }
}

private final class BarButton: NSButton {
    private let press: (NSView) -> Void
    private var hovering = false { didSet { style() } }
    private let label: String

    init(_ item: BarItem, press: @escaping (NSView) -> Void) {
        self.press = press
        label = item.title
        super.init(frame: .zero)
        image = NSImage(systemSymbolName: item.symbol, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
        imagePosition = label.isEmpty ? .imageOnly : .imageLeading
        imageHugsTitle = true
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = 6
        toolTip = item.hint
        setAccessibilityLabel(label.isEmpty ? item.hint : label)
        target = self
        action = #selector(pressed)
        translatesAutoresizingMaskIntoConstraints = false
        style()
        heightAnchor.constraint(equalToConstant: 28).isActive = true
        widthAnchor.constraint(equalToConstant: ceil(intrinsicContentSize.width) + 16).isActive = true
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private func style() {
        let color = hovering ? Palette.onAccent : Palette.label
        contentTintColor = color
        attributedTitle = NSAttributedString(string: label.isEmpty ? "" : " \(label)", attributes: [.font: NSFont.systemFont(ofSize: 12.5), .foregroundColor: color])
        layer?.backgroundColor = hovering ? Palette.accent.cgColor : nil
    }

    @objc private func pressed() { press(self) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
}

final class PopupController {
    private var panel: FloatingPanel?
    private var hideTask: Task<Void, Never>?
    private var menuTarget: MenuTarget?

    var isVisible: Bool { panel != nil }

    /// `perform` 的第二个参数：是不是在「更多」里找到的。
    func show(_ items: [BarItem], at point: CGPoint, perform: @escaping (ActionItem, Bool) -> Void) {
        guard !items.isEmpty else { return hide() }
        let view = BarView(items: items, press: { [weak self] item, button in
            guard let self else { return }
            switch item.role {
            case .action(let action): hide(); perform(action, false)
            case .more(let shelves): showMenu(shelves, below: button, perform: perform)
            case .command(let run): hide(); run()
            }
        }, hoverChanged: { [weak self] inside in
            inside ? self?.hideTask?.cancel() : self?.scheduleHide()
        })
        let panel = panel ?? FloatingPanel()
        self.panel = panel
        panel.contentView = view
        let size = view.fittingSize
        let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
        let origin = PopupPlacement.origin(for: size, near: point, in: screen?.visibleFrame ?? .zero)
        panel.setFrame(CGRect(origin: origin, size: size), display: true)
        panel.orderFrontRegardless()
        scheduleHide()
    }

    /// 用户说过这里只留小图标：放在指针右下方，不挡住网站自己弹在选区旁边的按钮。点了才展开。
    func showIcon(at point: CGPoint, open: @escaping () -> Void) {
        let view = DotView(hoverChanged: { [weak self] inside in
            inside ? self?.hideTask?.cancel() : self?.scheduleHide(after: 4)
        }, press: { [weak self] in self?.hide(); open() })
        let panel = panel ?? FloatingPanel()
        self.panel = panel
        panel.contentView = view
        let area = (NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main)?.visibleFrame ?? .zero
        panel.setFrame(CGRect(origin: PopupPlacement.corner(for: DotView.size, near: point, in: area), size: DotView.size), display: true)
        panel.orderFrontRegardless()
        scheduleHide(after: 4)
    }

    func hide() {
        hideTask?.cancel()
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }

    /// 动作有几十个，按用途分成子菜单；只有几个时直接列出来。没有名字的那一组不进子菜单，摆在最上面。
    private func showMenu(_ shelves: [ActionShelf], below button: NSView, perform: @escaping (ActionItem, Bool) -> Void) {
        hideTask?.cancel()
        let menu = NSMenu(), target = MenuTarget(), actions = shelves.flatMap(\.actions)
        func add(_ action: ActionItem, to menu: NSMenu) {
            let item = NSMenuItem(title: action.title, action: #selector(MenuTarget.pick), keyEquivalent: "")
            item.image = NSImage(systemSymbolName: action.symbol, accessibilityDescription: nil)
            item.representedObject = action.id
            item.target = target
            menu.addItem(item)
        }
        if actions.count <= 10 { actions.forEach { add($0, to: menu) } } else {
            for shelf in shelves {
                if shelf.title.isEmpty {
                    shelf.actions.forEach { add($0, to: menu) }
                    menu.addItem(.separator())
                    continue
                }
                let holder = NSMenuItem(title: shelf.title, action: nil, keyEquivalent: ""), submenu = NSMenu()
                shelf.actions.forEach { add($0, to: submenu) }
                holder.submenu = submenu
                menu.addItem(holder)
            }
        }
        menuTarget = target
        menu.popUp(positioning: nil, at: CGPoint(x: 0, y: button.isFlipped ? button.bounds.maxY + 6 : -6), in: button)
        menuTarget = nil
        guard let picked = actions.first(where: { $0.id == target.picked }) else { return scheduleHide() }
        hide()
        perform(picked, true)
    }

    /// 弹出后没人理就自己收走，不留在屏幕上挡内容。
    private func scheduleHide(after seconds: Double = 6) {
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.hide() }
        }
    }
}

private final class MenuTarget: NSObject {
    var picked: String?
    @objc func pick(_ sender: NSMenuItem) { picked = sender.representedObject as? String }
}

/// 收起来的工具条：一个小圆点，平时半透明。
final class DotView: NSView {
    static let size = CGSize(width: 26, height: 26)
    private let hoverChanged: (Bool) -> Void
    private let press: () -> Void

    init(hoverChanged: @escaping (Bool) -> Void = { _ in }, press: @escaping () -> Void = {}) {
        self.hoverChanged = hoverChanged
        self.press = press
        super.init(frame: CGRect(origin: .zero, size: Self.size))
        let icon = NSImageView(image: AppIcon.menuBar)
        icon.contentTintColor = Palette.accent
        icon.imageScaling = .scaleProportionallyDown
        // 图标原本比这里大，不让它把圆撑成方的。
        for axis in [NSLayoutConstraint.Orientation.horizontal, .vertical] { icon.setContentCompressionResistancePriority(.init(1), for: axis) }
        let surface = SurfaceView(radius: Self.size.width / 2, content: icon, insets: .init(top: 6, left: 6, bottom: 6, right: 6))
        surface.frame = bounds
        surface.autoresizingMask = [.width, .height]
        addSubview(surface)
        alphaValue = 0.72
        toolTip = "展开「捎带」的工具条"
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("展开「捎带」的工具条")
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize { Self.size }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { alphaValue = 1; hoverChanged(true) }
    override func mouseExited(with event: NSEvent) { alphaValue = 0.72; hoverChanged(false) }
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { press() } }
    override func accessibilityPerformPress() -> Bool { press(); return true }
}

/// 屏幕下方的提示，用在没有界面可以反馈的地方。可以带按钮，例如「撤销」。
final class Toast {
    struct Button {
        var title: String
        var action: () -> Void
        init(_ title: String, _ action: @escaping () -> Void) { self.title = title; self.action = action }
    }

    private var panel: FloatingPanel?
    private var task: Task<Void, Never>?
    private var expired: (() -> Void)?

    /// `onExpire` 在提示自己消失、或被下一条提示顶掉时调用一次；用户点了按钮就不调用。
    func show(_ message: String, buttons: [Button] = [], seconds: Double = 2.6, onExpire: (() -> Void)? = nil) {
        finish()
        expired = onExpire
        let view = Self.view(message, buttons: buttons.map { button in Button(button.title) { [weak self] in self?.expired = nil; self?.close(); button.action() } })
        let panel = panel ?? FloatingPanel()
        self.panel = panel
        panel.ignoresMouseEvents = buttons.isEmpty
        panel.contentView = view
        let size = view.fittingSize
        let area = (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?.visibleFrame ?? .zero
        panel.setFrame(CGRect(x: area.midX - size.width / 2, y: area.minY + 80, width: size.width, height: size.height), display: true)
        panel.orderFrontRegardless()
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: message])
        task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.close(); self?.finish() }
        }
    }

    /// 退出前调用：还在等的事立刻做完，不能因为退出就丢了。
    func finish() {
        task?.cancel()
        let body = expired
        expired = nil
        body?()
    }

    /// 立刻收起，免得被截进图里。
    func dismiss() { finish(); close() }

    private func close() {
        task?.cancel()
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }

    static func view(_ message: String, buttons: [Button]) -> NSView {
        let label = NSTextField(labelWithString: message)
        label.font = .systemFont(ofSize: 13)
        label.textColor = Palette.label
        label.lineBreakMode = .byTruncatingTail
        label.widthAnchor.constraint(lessThanOrEqualToConstant: 460).isActive = true
        let stack = NSStackView(views: [label] + buttons.map { ToastButton($0) })
        stack.spacing = 6
        if !buttons.isEmpty { stack.setCustomSpacing(14, after: label) }
        return SurfaceView(radius: 11, content: stack, insets: .init(top: buttons.isEmpty ? 9 : 6, left: 14, bottom: buttons.isEmpty ? 9 : 6, right: buttons.isEmpty ? 14 : 6))
    }
}

private final class ToastButton: NSButton {
    private let run: () -> Void
    private var isHovering = false { didSet { needsDisplay = true } }

    init(_ button: Toast.Button) {
        run = button.action
        super.init(frame: .zero)
        title = button.title
        font = .systemFont(ofSize: 13, weight: .medium)
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = 7
        contentTintColor = Palette.label
        target = self
        action = #selector(pressed)
        heightAnchor.constraint(equalToConstant: 26).isActive = true
        widthAnchor.constraint(equalToConstant: ceil(intrinsicContentSize.width) + 20).isActive = true
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    @objc private func pressed() { run() }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = (isHovering ? Palette.accent : NSColor.white.withAlphaComponent(0.13)).cgColor }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { isHovering = true; contentTintColor = Palette.onAccent }
    override func mouseExited(with event: NSEvent) { isHovering = false; contentTintColor = Palette.label }
}

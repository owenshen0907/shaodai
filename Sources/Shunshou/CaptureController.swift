import AppKit
import ShunshouCore

/// 一次截图：每块屏幕盖一层，选好、标注好以后把结果交出去。
final class CaptureController {
    struct Result {
        var image: CGImage
        var scale: CGFloat
        /// 在屏幕上的位置，钉住时放回原处。
        var place: CGRect
    }

    private var panels: [FloatingPanel] = []
    private var isStarting = false
    /// 盖着屏幕的时候，手势和自己的快捷键都要让开。
    var onActive: (Bool) -> Void = { _ in }
    var isActive: Bool { !panels.isEmpty || isStarting }

    /// `finish` 只调用一次。取消时没有结果。
    func start(settings: AppSettings, recognising: Bool, finish: @escaping (CaptureOutcome, Result?) -> Void) async throws {
        guard !isActive else { return }
        isStarting = true
        defer { isStarting = false }
        let frames = try await ScreenAccess.frames()
        guard !frames.isEmpty else { throw CocoaError(.featureUnsupported) }
        show(frames, settings: settings, recognising: recognising, finish: finish)
    }

    func show(_ frames: [CaptureFrame], settings: AppSettings, recognising: Bool, finish: @escaping (CaptureOutcome, Result?) -> Void) {
        let views = frames.map { CaptureView($0, ink: settings.captureInk, weight: settings.captureWeight, finishesAtOnce: recognising) }
        for view in views {
            // 不能直接抓着这几个视图：它们互相引用，整屏的大图就永远放不掉了。
            view.onClaim = { [weak self] claimed in for other in self?.panels.compactMap({ $0.contentView as? CaptureView }) ?? [] where other !== claimed { other.yield() } }
            view.onFinish = { [weak self] outcome, view in
                guard let self, !panels.isEmpty else { return }
                settings.captureInk = view.model.ink
                settings.captureWeight = view.model.weight
                let rect = view.selection.rect ?? .zero, frame = view.frameInfo
                let image = outcome == .cancel ? nil : view.result()
                close()
                finish(image == nil ? .cancel : outcome, image.map { Result(image: $0, scale: frame.scale, place: CGRect(x: frame.frame.minX + rect.minX, y: frame.frame.maxY - rect.maxY, width: rect.width, height: rect.height)) })
            }
            let panel = FloatingPanel(level: .screenSaver)
            panel.allowsKey = true
            panel.hasShadow = false
            panel.isOpaque = true
            panel.acceptsMouseMovedEvents = true
            // 光标由 CaptureView 自己管，不让系统按默认规则改回箭头。
            panel.disableCursorRects()
            panel.contentView = view
            panel.setFrame(view.frameInfo.frame, display: true)
            panels.append(panel)
        }
        onActive(true)
        let mouse = NSEvent.mouseLocation
        for (panel, view) in zip(panels, views) {
            panel.orderFrontRegardless()
            guard panel.frame.contains(mouse) else { continue }
            panel.makeKey()
            panel.makeFirstResponder(view)
            view.hover(view.convert(panel.convertPoint(fromScreen: mouse), from: nil))
        }
        takeKeyboard()
        // 窗口刚成为键盘焦点时，系统会把光标重置回箭头，而 AppKit 以为还是十字、不再重发。所以稍等一下，换一次再换回来。
        Task { [weak self] in
            for wait in [0, 40, 120] {
                try? await Task.sleep(for: .milliseconds(wait))
                guard let self, !panels.isEmpty else { return }
                // 别的窗口正好同时弹出来会抢走键盘，Esc 就不管用了，要拿回来。
                takeKeyboard()
                guard panels.allSatisfy({ ($0.contentView as? CaptureView)?.selection.isSelected == false }) else { return }
                NSCursor.arrow.set()
                NSCursor.crosshair.set()
            }
        }
    }

    private func takeKeyboard() {
        guard !panels.contains(where: \.isKeyWindow) else { return }
        let mouse = NSEvent.mouseLocation
        (panels.first { $0.frame.contains(mouse) } ?? panels.first)?.makeKey()
    }

    /// 屏幕接上、拔掉时定格的画面已经对不上了。
    func cancel() { if !panels.isEmpty { close() } }

    private func close() {
        for panel in panels {
            panel.orderOut(nil)
            panel.contentView = nil
        }
        panels = []
        NSCursor.arrow.set()
        onActive(false)
        Memory.relieve()
    }
}

/// 钉在屏幕上的一张截图：能拖、能滚轮缩放，双击关掉。
final class PinnedImage: NSObject {
    private static var open: [PinnedImage] = []
    private let panel = FloatingPanel(level: .floating)
    private let result: CaptureController.Result
    private let copy: (CaptureController.Result) -> Void
    private let save: (CaptureController.Result) -> Void

    static func show(_ result: CaptureController.Result, copy: @escaping (CaptureController.Result) -> Void, save: @escaping (CaptureController.Result) -> Void) {
        let pin = PinnedImage(result, copy: copy, save: save)
        open.append(pin)
        pin.panel.orderFrontRegardless()
    }

    private init(_ result: CaptureController.Result, copy: @escaping (CaptureController.Result) -> Void, save: @escaping (CaptureController.Result) -> Void) {
        self.result = result
        self.copy = copy
        self.save = save
        super.init()
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let view = PinView(image: result.image)
        view.close = { [weak self] in self?.close() }
        view.zoom = { [weak self] in self?.zoom($0) }
        view.menu = menu()
        panel.contentView = view
        panel.setFrame(result.place, display: true)
    }

    private func menu() -> NSMenu {
        let menu = NSMenu()
        for (title, action) in [("复制", #selector(copyImage)), ("保存", #selector(saveImage)), ("关闭", #selector(close))] {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        return menu
    }

    @objc private func copyImage() { copy(result) }
    @objc private func saveImage() { save(result) }
    @objc private func close() {
        panel.orderOut(nil)
        panel.contentView = nil
        Self.open.removeAll { $0 === self }
        Memory.relieve()
    }

    /// 以中心为准缩放，太小看不见、太大挡住屏幕都不行。
    private func zoom(_ delta: CGFloat) {
        let old = panel.frame, factor = min(max(old.width * (1 + delta) / result.place.width, 0.25), 3)
        let size = CGSize(width: result.place.width * factor, height: result.place.height * factor)
        guard min(size.width, size.height) >= 24 else { return }
        panel.setFrame(CGRect(x: old.midX - size.width / 2, y: old.midY - size.height / 2, width: size.width, height: size.height), display: true)
    }
}

private final class PinView: NSView {
    var close: () -> Void = {}
    var zoom: (CGFloat) -> Void = { _ in }

    init(image: CGImage) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.contents = image
        layer?.contentsGravity = .resize
        layer?.cornerRadius = 6
        layer?.masksToBounds = true
        layer?.borderWidth = 1.5
        layer?.borderColor = Palette.accent.cgColor
        setAccessibilityLabel("钉住的截图")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { event.clickCount == 2 ? close() : window?.performDrag(with: event) }
    override func scrollWheel(with event: NSEvent) { zoom(event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.004 : 0.04)) }
    override func magnify(with event: NSEvent) { zoom(event.magnification) }
}

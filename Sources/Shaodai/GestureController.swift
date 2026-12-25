import AppKit
import ShaodaiCore

/// 手势的主线程一侧：送指针位置、画浮层、看屏幕角。
final class GestureController {
    struct Options: Equatable {
        var config = GestureEngine.Config()
        var hold = HoldKey.leftOption
        /// 屏幕角和边上放了动作的位置；空的就不看指针。
        var edges: Set<Slot> = []
        /// 其中会打断手上事情的，多停一会儿，并在旁边显示要做什么。
        var slowEdges: Set<Slot> = []
        /// 连点两下才算的位置。
        var taps: Set<Slot> = []
        var intercepted: Set<KeyCombo> = []
        var grabbed: [KeyCombo: String] = [:]
        var owned: Set<KeyCombo> = []
        var frontPID: pid_t = 0
    }

    private lazy var tap = InputTap(onActive: { [weak self] in self?.follow() }, onShortcut: { [weak self] in self?.onShortcut($0) }, onOutput: { [weak self] in self?.receive($0) })
    private let overlay = GridOverlay()
    private var options = Options()
    private var running: InputTap.Wanted?
    private var isRecording = false
    private var frames: Timer?
    private var cornerMonitor: Any?
    private var cornerCheck: Task<Void, Never>?
    private var edges = EdgeDetector()
    private let warning = CornerWarning()

    var onPerform: (_ slot: Slot, _ group: String?, _ trigger: Trigger, _ at: CGPoint) -> Void = { _, _, _, _ in }
    var onShortcut: (_ action: String) -> Void = { _ in }
    var onShowGroup: (_ group: String, _ at: CGPoint) -> Void = { _, _ in }
    var onOverlay: () -> Void = {}
    /// 屏幕角上那个位置放的是什么，倒计时的时候写给人看。
    var edgeLabel: (Slot) -> (title: String, symbol: String)? = { _ in nil }
    var content: (GestureEngine.Overlay) -> GridOverlay.Content = { _ in .init() }
    /// 拦截层正在工作。
    var isRunning: Bool { running != nil }
    /// 系统不允许拦截事件时为 true，设置页据此提示。
    private(set) var isRefused = false

    func apply(_ options: Options) {
        self.options = options
        let config = options.config
        tap.update(config, hold: options.hold, intercepted: options.intercepted, grabbed: options.grabbed, owned: options.owned, frontPID: options.frontPID, mainScreenHeight: NSScreen.screens.first?.frame.height ?? 0,
                   clickZones: EdgeDetector.zones(for: options.taps, screens: NSScreen.screens.map(\.frame)))
        let wanted = InputTap.Wanted(gestureKeys: config.keys || config.holdMove, rightButton: config.rightSwipe, shortcuts: isRecording || !options.intercepted.isEmpty || !options.grabbed.isEmpty, cornerClicks: !options.taps.isEmpty)
        if AXIsProcessTrusted(), running != wanted {
            isRefused = !tap.start(wanted)
            running = isRefused ? nil : wanted
        }
        edges.active = options.edges
        edges.slow = options.slowEdges
        watchEdges(!options.edges.isEmpty)
    }

    /// 设置页录快捷键用。在拦截层收，别的应用抢着用的键也录得到。
    func record(_ body: (@Sendable (KeyCombo) -> Bool)?) {
        isRecording = body != nil
        tap.record(body)
        apply(options)
    }

    /// 重新授权后要整个重来。
    func restart() {
        stop()
        apply(options)
    }

    func stop() {
        guard running != nil else { return }
        tap.stop()
        running = nil
    }

    // MARK: 浮层

    private func follow() {
        guard frames == nil else { return }
        let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.frame() }
        }
        RunLoop.main.add(timer, forMode: .common)
        frames = timer
    }

    private func frame() {
        autoreleasepool {
            let state = tap.tick(at: NSEvent.mouseLocation)
            if let shown = state.overlay {
                if !overlay.isVisible { onOverlay() }
                overlay.show(shown, content: content(shown))
            } else { overlay.hide() }
            if !state.isActive {
                overlay.hide()
                frames?.invalidate()
                frames = nil
            }
        }
    }

    private func receive(_ outputs: [GestureEngine.Output]) {
        for output in outputs {
            switch output {
            case .perform(let slot, let group, let trigger, let point):
                // 同一个角上可能还放着「停一下」的动作，点过了就不再等它。
                if trigger == .tap { settle() }
                onPerform(slot, group, trigger, point)
            case .showGroup(let id, let point): onShowGroup(id, point)
            case .releaseRightClick: break
            }
        }
    }

    // MARK: 屏幕的角和边

    private func watchEdges(_ on: Bool) {
        if on, cornerMonitor == nil {
            cornerMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown, .rightMouseDown]) { [weak self] event in
                autoreleasepool {
                    // 推到角上是为了点那里的时钟、苹果菜单，不是要锁屏。
                    if event.type == .mouseMoved { self?.checkEdge() } else if self?.edges.waiting != nil { self?.settle() }
                }
            }
        } else if !on, let monitor = cornerMonitor {
            NSEvent.removeMonitor(monitor)
            cornerMonitor = nil
            cornerCheck?.cancel()
            warning.hide()
        }
    }

    private func checkEdge() {
        let point = NSEvent.mouseLocation
        // 拖着东西经过不算。
        guard NSEvent.pressedMouseButtons == 0 else { return }
        let wasWaiting = edges.waiting != nil, wasWarning = edges.warning != nil
        let slot = edges.update(point, screens: NSScreen.screens.map(\.frame), time: ProcessInfo.processInfo.systemUptime)
        if wasWarning, edges.warning == nil { warning.hide() }
        if let slot { return onPerform(slot, nil, .corner, point) }
        if !wasWarning, let next = edges.warning, let label = edgeLabel(next.slot) {
            warning.show(label.title, symbol: label.symbol, at: next.slot, of: next.screen, for: EdgeDetector.slowDwell)
        }
        // 推到头就不会再有移动事件，得自己回来看一眼。
        guard let wait = edges.waiting, !wasWaiting else { return }
        cornerCheck?.cancel()
        cornerCheck = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait + 0.02))
            if !Task.isCancelled { self?.checkEdge() }
        }
    }

    /// 刚解锁、刚唤醒：指针多半还停在角上，等它离开再说。
    func settle() {
        warning.hide()
        edges.settle(at: NSEvent.mouseLocation, screens: NSScreen.screens.map(\.frame))
    }
}

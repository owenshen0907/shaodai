import AppKit
import ShunshouCore

/// 拦截按键和右键。跑在自己的线程上：主线程再忙，也不能拖慢整个系统的输入。
/// 状态机由锁保护，系统线程和主线程（定时送指针位置）都会用到。
nonisolated final class InputTap: @unchecked Sendable {
    private let lock = NSLock()
    private var engine = GestureEngine()
    private var hold = HoldKey.leftOption
    /// 事件坐标原点在主屏左上角，换算成界面用的左下角。
    private var mainScreenHeight: CGFloat = 0
    private var heldRight: CGEvent?
    /// 屏幕角上连点两下。第一下先扣在这里，第二下没来就补发。
    private var clicks = CornerClicks()
    private var heldClicks: [CGEvent] = []
    /// 从别的应用那里清理掉的快捷键：拦下来，直接交给最前面的应用。
    private var intercepted: Set<KeyCombo> = []
    /// 顺手自己的、但被别的应用独占注册了的快捷键：在这里抢先收下。
    private var grabbed: [KeyCombo: String] = [:]
    /// 顺手自己的、已经向系统注册好的快捷键。放它过去就会触发，九宫格不能抢：
    /// 例如截图设成 ⌥A，而按住左 ⌥ 再按 A 又是九宫格的一格。
    private var owned: Set<KeyCombo> = []
    private var frontPID: pid_t = 0
    /// 设置页正在等用户按键。`true` 表示这次按键不往下传。
    private var recorder: (@Sendable (KeyCombo) -> Bool)?
    private var port: CFMachPort?
    private var loop: CFRunLoop?

    private let onActive: @MainActor @Sendable () -> Void
    private let onOutput: @MainActor @Sendable ([GestureEngine.Output]) -> Void
    private let onShortcut: @MainActor @Sendable (String) -> Void

    init(onActive: @escaping @MainActor @Sendable () -> Void, onShortcut: @escaping @MainActor @Sendable (String) -> Void,
         onOutput: @escaping @MainActor @Sendable ([GestureEngine.Output]) -> Void) {
        self.onActive = onActive
        self.onShortcut = onShortcut
        self.onOutput = onOutput
    }

    func update(_ config: GestureEngine.Config, hold: HoldKey, intercepted: Set<KeyCombo>, grabbed: [KeyCombo: String], owned: Set<KeyCombo>, frontPID: pid_t, mainScreenHeight: CGFloat, clickZones: [ClickZone] = []) {
        lock.withLock {
            clicks.zones = clickZones
            engine.config = config
            self.intercepted = intercepted
            self.grabbed = grabbed
            self.owned = owned
            self.frontPID = frontPID
            self.hold = hold
            self.mainScreenHeight = mainScreenHeight
        }
    }

    func record(_ body: (@Sendable (KeyCombo) -> Bool)?) { lock.withLock { recorder = body } }

    struct Wanted: Equatable {
        var gestureKeys = false, rightButton = false
        /// 只为清理快捷键或录入按键时，只看按键按下。
        var shortcuts = false
        /// 屏幕角上放了连点的动作。
        var cornerClicks = false
    }

    /// 返回 false 说明系统没有允许拦截事件。
    func start(_ wanted: Wanted) -> Bool {
        stop()
        var types: Set<CGEventType> = []
        if wanted.gestureKeys { types.formUnion([.flagsChanged, .keyDown, .keyUp, .leftMouseDown, .otherMouseDown, .scrollWheel, .rightMouseDown]) }
        if wanted.rightButton { types.formUnion([.rightMouseDown, .rightMouseDragged, .rightMouseUp]) }
        if wanted.shortcuts { types.insert(.keyDown) }
        if wanted.cornerClicks { types.formUnion([.leftMouseDown, .leftMouseUp, .leftMouseDragged]) }
        if types.isEmpty { return true }
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask, callback: { proxy, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let tap = Unmanaged<InputTap>.fromOpaque(context).takeUnretainedValue()
            return autoreleasepool { tap.handle(proxy, type, event) } ? nil : Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        self.port = port

        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [self] in
            guard let port = self.port else { ready.signal(); return }
            loop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)
            CGEvent.tapEnable(tap: port, enable: true)
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "shunshou.input"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        return true
    }

    func stop() {
        if let port { CFMachPortInvalidate(port) }
        if let loop { CFRunLoopStop(loop) }
        port = nil
        loop = nil
        // 正扣着的那一下要还给应用，不然它就凭空没了。
        flushClick(force: true)
        lock.withLock { engine.reset(); heldRight = nil }
    }

    /// 主线程按帧调用。返回要画的浮层，以及手势是否还在进行。
    func tick(at point: CGPoint) -> (overlay: GestureEngine.Overlay?, isActive: Bool) {
        lock.lock()
        let response = engine.handle(.moved, at: point, time: ProcessInfo.processInfo.systemUptime)
        let released = response.outputs.contains(.releaseRightClick) ? heldRight : nil
        if released != nil { heldRight = nil }
        let result = (engine.overlay, engine.isActive)
        lock.unlock()
        if let released {
            Keyboard.tag(released)
            released.post(tap: .cgSessionEventTap)
        }
        return result
    }

    /// 第二下没有来：把扣住的那一下补发出去。
    private func flushClick(force: Bool = false) {
        let held = lock.withLock { () -> [CGEvent] in
            guard clicks.expire(at: force ? .infinity : ProcessInfo.processInfo.systemUptime) else { return [] }
            defer { heldClicks = [] }
            return heldClicks
        }
        for event in held {
            Keyboard.tag(event)
            event.post(tap: .cgSessionEventTap)
        }
    }

    /// 返回 true 表示这一下归屏幕角，不交给应用。
    private func handleClick(_ proxy: CGEventTapProxy?, _ type: CGEventType, _ event: CGEvent) -> Bool {
        let kind: CornerClicks.Event = type == .leftMouseDown ? .down : type == .leftMouseUp ? .up : .dragged
        lock.lock()
        let wasHolding = clicks.isHolding
        let response = clicks.handle(kind, at: CGPoint(x: event.location.x, y: mainScreenHeight - event.location.y), time: ProcessInfo.processInfo.systemUptime)
        let released = response.release ? heldClicks : []
        if response.release || response.fired != nil { heldClicks = [] }
        if clicks.isHolding, response.swallow, kind != .dragged, let copy = event.copy() { heldClicks.append(copy) }
        let isWaiting = !wasHolding && clicks.isHolding
        lock.unlock()
        for old in released {
            Keyboard.tag(old)
            if let proxy { old.tapPostEvent(proxy) }
        }
        if isWaiting || (response.release && response.swallow) {
            DispatchQueue.main.asyncAfter(deadline: .now() + CornerClicks.gap + 0.03) { [weak self] in self?.flushClick() }
        }
        if let slot = response.fired {
            let point = CGPoint(x: event.location.x, y: lock.withLock { mainScreenHeight } - event.location.y)
            DispatchQueue.main.async { [onOutput] in MainActor.assumeIsolated { onOutput([.perform(slot: slot, group: nil, trigger: .tap, at: point)]) } }
        }
        return response.swallow
    }

    func cancel() { lock.withLock { _ = engine.handle(.interrupted, at: .zero, time: 0) } }

    /// 返回 true 表示拦下，不交给应用。
    func handle(_ proxy: CGEventTapProxy?, _ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            lock.withLock { engine.reset(); heldRight = nil }
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            return false
        }
        if Keyboard.isOurs(event) { return false }
        if [.leftMouseDown, .leftMouseUp, .leftMouseDragged].contains(type) {
            if handleClick(proxy, type, event) { return true }
            // 抬起和拖动只有屏幕角要看，手势那边只在意按下。
            if type != .leftMouseDown { return false }
        }
        // 惯性滚动和手指搭在触控板上的微小滚动，不算用户在做别的事。
        if type == .scrollWheel {
            let distance = abs(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)) + abs(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2))
            if distance <= 2 || event.getIntegerValueField(.scrollWheelEventMomentumPhase) != 0 { return false }
        }

        let code = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        if type == .keyDown {
            let combo = KeyCombo(code, .init(event.flags))
            let (recorder, action, target) = lock.withLock { (self.recorder, grabbed[combo], intercepted.contains(combo) ? frontPID : 0) }
            if let recorder { return recorder(combo) }
            if let action {
                if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 { DispatchQueue.main.async { [onShortcut] in MainActor.assumeIsolated { onShortcut(action) } } }
                return true
            }
            if target > 0 {
                event.postToPid(target)
                return true
            }
        }
        lock.lock()
        let input: GestureEngine.Event
        switch type {
        case .flagsChanged:
            let state = hold.state(of: event.flags)
            input = .modifiers(held: state.held, others: state.others)
        case .keyDown where owned.contains(KeyCombo(code, .init(event.flags))): input = .interrupted
        case .keyDown: input = .keyDown(code, isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0)
        case .keyUp: input = .keyUp(code)
        case .rightMouseDown:
            heldRight = event.copy()
            input = .rightDown
        case .rightMouseDragged: input = .rightDragged
        case .rightMouseUp: input = .rightUp
        default: input = .interrupted
        }
        let wasActive = engine.isActive
        let point = CGPoint(x: event.location.x, y: mainScreenHeight - event.location.y)
        let response = engine.handle(input, at: point, time: ProcessInfo.processInfo.systemUptime)
        let becameActive = !wasActive && engine.isActive
        var outputs = response.outputs
        var released: CGEvent?
        if let index = outputs.firstIndex(of: .releaseRightClick) {
            outputs.remove(at: index)
            released = heldRight
            heldRight = nil
        }
        lock.unlock()

        // 从拦截点往后补发，按下一定排在接下来放行的抬起之前。
        if let proxy { released?.tapPostEvent(proxy) }
        if becameActive { DispatchQueue.main.async { [onActive] in MainActor.assumeIsolated { onActive() } } }
        if !outputs.isEmpty { DispatchQueue.main.async { [onOutput, outputs] in MainActor.assumeIsolated { onOutput(outputs) } } }
        return response.swallow
    }
}

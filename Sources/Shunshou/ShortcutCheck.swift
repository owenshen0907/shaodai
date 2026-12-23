import AppKit
import Carbon.HIToolbox
import ShunshouCore

/// 开发用：`Shunshou --check-shortcuts`，真的往系统里发按键，验证抢占、清理、恢复、录制和检查。
/// 另起一个自己的进程冒充「别的应用」占住快捷键。用 ⌃⌥⇧⌘ 加 F18 / F19，正常没有人用。要有辅助功能授权。
enum ShortcutCheck {
    private static let taken = KeyCombo(UInt16(kVK_F18), [.control, .option, .shift, .command])
    private static let free = KeyCombo(UInt16(kVK_F19), [.control, .option, .shift, .command])
    private static let hotKeys = HotKeyCenter()

    /// 冒充的那一方：每被叫出来一次就往标准输出写一个字节。
    static func occupy() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)), reference: EventHotKeyRef?
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            FileHandle.standardOutput.write(Data([1]))
            return noErr
        }, 1, &spec, nil, nil)
        let options = CommandLine.arguments.contains("exclusive") ? kEventHotKeyExclusive : kEventHotKeyNoOptions
        let status = RegisterEventHotKey(UInt32(taken.keyCode), taken.modifiers.carbon, EventHotKeyID(signature: 1, id: 1), GetApplicationEventTarget(), OptionBits(options), &reference)
        FileHandle.standardOutput.write(Data([status == noErr ? 0 : 2]))
    }

    static func run() {
        Task {
            var problems = 0
            func check(_ what: String, _ ok: Bool) {
                print("\(ok ? "通过" : "没通过")\t\(what)")
                if !ok { problems += 1 }
            }
            if AXIsProcessTrusted() {
                await verifyOwnShortcutBeatsGrid(check)
                for isExclusive in [false, true] { await verify(isExclusive) { check((isExclusive ? "对方独占：" : "对方普通：") + $0, $1) } }
            } else { check("辅助功能授权", false) }
            fflush(stdout)
            exit(problems == 0 ? 0 : 1)
        }
    }

    private nonisolated final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var bytes: [UInt8] = []
        private var combos: [KeyCombo] = []
        func add(_ data: Data) { lock.withLock { bytes += data } }
        func add(_ combo: KeyCombo) { lock.withLock { combos.append(combo) } }
        var started: Bool { lock.withLock { bytes.first == 0 } }
        var calls: Int { lock.withLock { bytes.count { $0 == 1 } } }
        var recorded: [KeyCombo] { lock.withLock { combos } }
    }

    private static func verify(_ isExclusive: Bool, _ check: (String, Bool) -> Void) async {
        let other = Process(), pipe = Pipe(), log = Log()
        other.executableURL = Bundle.main.executableURL
        other.arguments = ["--occupy-shortcut"] + (isExclusive ? ["exclusive"] : [])
        other.standardOutput = pipe
        pipe.fileHandleForReading.readabilityHandler = { log.add($0.availableData) }
        do { try other.run() } catch { return check("启动冒充的应用", false) }
        defer { other.terminate() }
        for _ in 0..<50 where !log.started { try? await Task.sleep(for: .milliseconds(100)) }
        check("别的应用占住了快捷键", log.started)

        await press(taken)
        check("没清理时叫得出别的应用", log.calls == 1)

        let gestures = GestureController()
        var options = GestureController.Options()
        options.intercepted = [taken]
        options.frontPID = getpid()
        gestures.apply(options)
        await press(taken)
        check("清理后叫不出来", !gestures.isRefused && log.calls == 1)
        gestures.apply(.init())
        await press(taken)
        check("关掉清理就恢复", log.calls == 2)

        gestures.record { log.add($0); return true }
        await press(taken)
        // 录制时收的是全系统的按键，用户正好在打字也会混进来，所以只数这一个键。
        let hits = log.recorded.count { $0 == taken }
        check("录制时收得到这个键，也不触发别人", hits == 1 && log.calls == 2)
        if hits != 1 || log.calls != 2 { print("　　录到 \(log.recorded.count) 个键，其中这个键 \(hits) 个；别的应用被叫出 \(log.calls) 次") }
        gestures.record(nil)

        var ours = 0
        hotKeys.onPress = { _ in ours += 1 }
        gestures.onShortcut = { _ in ours += 1 }
        let failed = hotKeys.apply([.init(actionID: "ours", combo: taken)])
        check("注册结果说得准", failed.isEmpty != isExclusive)
        options = .init()
        if !failed.isEmpty { options.grabbed = [taken: "ours"] }
        gestures.apply(options)
        await press(taken)
        check("同一个键以顺手为准", ours == 1 && log.calls == 2)
        hotKeys.apply([])
        gestures.apply(.init())
        await press(taken)
        check("顺手放开后别的应用恢复", ours == 1 && log.calls == 3)

        let probe = ShortcutProbe()
        for (combo, expected, name) in [(taken, ShortcutProbe.Result.taken, "查得出有人占"), (free, .free, "查得出没人占")] {
            guard probe.start() else { check(name, false); continue }
            post(combo)
            check(name, await probe.finish(combo) == expected)
        }
    }

    /// 截图设成 ⌥A 时，按住左 ⌥ 再按 A 同时也是九宫格的一格。要执行的是快捷键，不是那一格。
    /// 这里按住键换成 ⌃⌥：正在用的那份顺手只认左 ⌥，真按 ⌥A 会被它当成「粘贴」，打进用户手上的应用。
    private static func verifyOwnShortcutBeatsGrid(_ check: (String, Bool) -> Void) async {
        let combo = KeyCombo(UInt16(kVK_ANSI_A), [.control, .option]), gestures = GestureController()
        var shortcuts = 0, cells = 0
        hotKeys.onPress = { _ in shortcuts += 1 }
        gestures.onPerform = { _, _, _, _ in cells += 1 }
        guard hotKeys.apply([.init(actionID: "screenshot", combo: combo)]).isEmpty else { return check("⌃⌥A 正被别的应用独占，这一项没验", false) }
        var options = GestureController.Options()
        options.hold = .controlOption
        options.config.keys = true
        options.config.keyCells = [.a: .action]
        options.owned = [combo]
        gestures.apply(options)
        await hold(andPress: combo)
        check("快捷键和九宫格同一个键：执行的是快捷键", !gestures.isRefused && shortcuts == 1 && cells == 0)
        hotKeys.apply([])
        options.owned = []
        gestures.apply(options)
        await hold(andPress: combo)
        check("没设快捷键时，九宫格照常", shortcuts == 1 && cells == 1)
        gestures.apply(.init())
    }

    private static func hold(andPress combo: KeyCombo) async {
        let held = combo.modifiers.flags
        for (code, down, flags) in [(UInt16(kVK_Option), true, held), (combo.keyCode, true, held), (combo.keyCode, false, held), (UInt16(kVK_Option), false, CGEventFlags())] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
            if code == UInt16(kVK_Option) { event?.type = .flagsChanged }
            event?.flags = flags
            event?.post(tap: .cghidEventTap)
            try? await Task.sleep(for: .milliseconds(40))
        }
        try? await Task.sleep(for: .milliseconds(350))
    }

    private static func press(_ combo: KeyCombo) async {
        post(combo)
        try? await Task.sleep(for: .milliseconds(350))
    }

    /// 不打「自己发的」标记，让拦截层当成用户按的。
    private static func post(_ combo: KeyCombo) {
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: combo.keyCode, keyDown: down) else { continue }
            event.flags = combo.flags
            event.post(tap: .cghidEventTap)
        }
    }
}

import AppKit
import Carbon.HIToolbox
import ShunshouCore

/// 系统自带的快捷键，只读。
enum SystemShortcuts {
    /// 系统设置里开着的全部组合。系统不提供名字，常见的几个另外对照。
    static func enabled() -> Set<KeyCombo> {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr, let items = list?.takeRetainedValue() as? [[String: Any]] else { return [] }
        return Set(items.compactMap { item in
            guard item[kHISymbolicHotKeyEnabled as String] as? Bool == true, let code = item[kHISymbolicHotKeyCode as String] as? Int, (0..<128).contains(code),
                  let modifiers = item[kHISymbolicHotKeyModifiers as String] as? Int else { return nil }
            let combo = KeyCombo(UInt16(code), .init(carbon: modifiers))
            return combo.isUsable ? combo : nil
        })
    }

    static func name(_ combo: KeyCombo) -> String {
        let names: [(Int, KeyCombo.Modifiers, String)] = [
            (kVK_Space, .command, "聚焦搜索"), (kVK_Space, [.option, .command], "访达搜索"), (kVK_Space, .control, "切换输入法"), (kVK_Space, [.control, .option], "切换输入法"),
            (kVK_ANSI_3, [.shift, .command], "全屏截图"), (kVK_ANSI_4, [.shift, .command], "框选截图"), (kVK_ANSI_5, [.shift, .command], "截屏工具"),
            (kVK_ANSI_3, [.control, .shift, .command], "全屏截图到剪贴板"), (kVK_ANSI_4, [.control, .shift, .command], "框选截图到剪贴板"),
            (kVK_UpArrow, .control, "调度中心"), (kVK_DownArrow, .control, "应用窗口"), (kVK_LeftArrow, .control, "切换桌面"), (kVK_RightArrow, .control, "切换桌面"),
            (kVK_ANSI_D, [.option, .command], "隐藏程序坞"), (kVK_ANSI_Q, [.control, .command], "锁定屏幕"),
        ]
        return names.first { KeyCombo(UInt16($0.0), $0.1) == combo }?.2 ?? "系统快捷键"
    }

    /// 「拷贝所选区域的截屏到剪贴板」现在是哪个键；用户在系统设置里关了就是 nil。
    static var screenshotToClipboard: KeyCombo? {
        let standard = KeyCombo(UInt16(kVK_ANSI_4), [.control, .shift, .command])
        guard let all = UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(forKey: "AppleSymbolicHotKeys"), let item = all["31"] as? [String: Any] else { return standard }
        guard item["enabled"] as? Bool ?? true else { return nil }
        guard let parameters = (item["value"] as? [String: Any])?["parameters"] as? [Int], parameters.count == 3, (0..<128).contains(parameters[1]) else { return standard }
        return KeyCombo(UInt16(parameters[1]), .init(CGEventFlags(rawValue: UInt64(parameters[2]))))
    }

    static func openSettings() { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension?Shortcuts")!) }
}

/// 查一个组合键现在有没有人占用。
/// 做法：让这次按键照常传下去。被全局快捷键吃掉的按键，不会再送到任何应用面前；能送到，就是没人占。
/// 只在用户点了「查一下」之后监听一次按键，得到结果就撤掉。
final class ShortcutProbe {
    enum Result: Equatable { case free, system(String), taken, unavailable }
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private var expected: KeyCombo?
    private var delivered = false

    /// 开始等按键。拿不到系统许可时返回 false。
    func start() -> Bool {
        stop()
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        guard let port = CGEvent.tapCreate(tap: .cgAnnotatedSessionEventTap, place: .headInsertEventTap, options: .listenOnly, eventsOfInterest: mask, callback: { _, _, event, context in
            if let context {
                let combo = KeyCombo(UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode)), .init(event.flags))
                let address = Int(bitPattern: context)
                MainActor.assumeIsolated { Unmanaged<ShortcutProbe>.fromOpaque(UnsafeRawPointer(bitPattern: address)!).takeUnretainedValue().saw(combo) }
            }
            return Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        self.port = port
        source = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        return true
    }

    private func saw(_ combo: KeyCombo) {
        lastSeen = combo
        if combo == expected { delivered = true }
    }
    private var lastSeen: KeyCombo?

    /// 拦截层看到了这个键，等一小会儿看它有没有送到。
    func finish(_ combo: KeyCombo) async -> Result {
        guard port != nil else { return .unavailable }
        expected = combo
        delivered = lastSeen == combo
        try? await Task.sleep(for: .milliseconds(300))
        let result: Result = delivered ? .free : SystemShortcuts.enabled().contains(combo) ? .system(SystemShortcuts.name(combo)) : .taken
        stop()
        return result
    }

    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let port { CFMachPortInvalidate(port) }
        port = nil
        source = nil
        expected = nil
        lastSeen = nil
        delivered = false
    }
}

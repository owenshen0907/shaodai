import AppKit
import Carbon.HIToolbox
import ShunshouCore

/// 模拟 ⌘C / ⌘X / ⌘V / ⌘Z。事件标志位的写法来自 Clipy、Maccy（MIT）。
enum Keyboard {
    /// 打在我们自己发出的按键上。全局监听也会收到这些按键，不区分就会把自己当成用户打断。
    nonisolated static let marker: Int64 = 0x5353_4F55

    static func isOurs(_ event: NSEvent) -> Bool {
        event.cgEvent?.getIntegerValueField(.eventSourceUserData) == marker
    }

    nonisolated static func isOurs(_ event: CGEvent) -> Bool { event.getIntegerValueField(.eventSourceUserData) == marker }

    nonisolated static func tag(_ event: CGEvent) { event.setIntegerValueField(.eventSourceUserData, value: marker) }

    static func send(command character: Character) {
        let source = CGEventSource(stateID: .combinedSessionState)
        source?.setLocalEventsFilterDuringSuppressionState([.permitLocalMouseEvents, .permitSystemDefinedEvents],
                                                           state: .eventSuppressionStateSuppressionInterval)
        // 0x8 表示左侧 Command，少数应用只认带左右标记的修饰键。
        let flags = CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | 0x8)
        let code = keyCode(for: character)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            event?.flags = flags
            if let event { tag(event) }
            event?.post(tap: .cgSessionEventTap)
        }
    }

    /// 触发系统自带的快捷键（截屏）。系统的快捷键只认从最底层送进去的按键。
    static func send(_ combo: KeyCombo) {
        let source = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: combo.keyCode, keyDown: down) else { continue }
            event.flags = combo.flags
            tag(event)
            event.post(tap: .cghidEventTap)
        }
    }

    private static let fallback: [Character: Int] = ["c": kVK_ANSI_C, "v": kVK_ANSI_V, "x": kVK_ANSI_X, "z": kVK_ANSI_Z]

    /// 键位随布局变化（Dvorak、AZERTY），按当前拉丁布局反查；中文、日文输入法下同样有效。
    private static func keyCode(for character: Character) -> CGKeyCode {
        let standard = CGKeyCode(fallback[character] ?? 0)
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return standard }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        return data.withUnsafeBytes { buffer -> CGKeyCode in
            guard let layout = buffer.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return standard }
            let command = UInt32(cmdKey >> 8)
            for code in 0..<UInt16(128) {
                var dead: UInt32 = 0, length = 0
                var characters = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), command, UInt32(LMGetKbdType()),
                                            OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &length, &characters)
                if status == noErr, length == 1, String(utf16CodeUnits: characters, count: 1) == String(character) { return code }
            }
            return standard
        }
    }
}

/// 按住哪个键出九宫格。
nonisolated enum HoldKey: String, CaseIterable, Identifiable, Sendable {
    case leftOption, rightOption, controlOption
    var id: String { rawValue }

    var label: String {
        switch self {
        case .leftOption: "左 ⌥"
        case .rightOption: "右 ⌥"
        case .controlOption: "⌃⌥"
        }
    }

    var modifiers: KeyCombo.Modifiers { self == .controlOption ? [.control, .option] : .option }

    /// 区分左右要看事件里的设备位（IOKit 的 NX_DEVICELALTKEYMASK / NX_DEVICERALTKEYMASK）。
    func state(of flags: CGEventFlags) -> (held: Bool, others: Bool) {
        let left = flags.rawValue & 0x20 != 0, right = flags.rawValue & 0x40 != 0
        let control = flags.contains(.maskControl)
        let rest = flags.contains(.maskCommand) || flags.contains(.maskShift) || flags.contains(.maskSecondaryFn)
        return switch self {
        case .leftOption: (left, rest || right || control)
        case .rightOption: (right, rest || left || control)
        case .controlOption: (control && flags.contains(.maskAlternate), rest)
        }
    }
}

/// 全局快捷键。用 Carbon 注册，不需要额外权限。
/// 以独占方式注册：别的应用用普通方式注册了同一个键时，只有我们收到。
/// 对方也是独占的话会注册失败；这时不能退回普通方式，那样看似成功，其实按了没反应。改由 `InputTap` 去拦。
final class HotKeyCenter {
    private var references: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?
    private var applied: [ShortcutBook.Binding] = []
    private var failed: Set<String> = []
    var onPress: (String) -> Void = { _ in }

    /// 返回没有注册成功的动作编号。
    @discardableResult
    func apply(_ bindings: [ShortcutBook.Binding]) -> Set<String> {
        guard bindings != applied else { return failed }
        references.forEach { UnregisterEventHotKey($0) }
        references = []
        applied = bindings
        failed = []
        if !bindings.isEmpty { installHandler() }
        for (index, binding) in bindings.enumerated() {
            let id = EventHotKeyID(signature: OSType(0x5353_4F55), id: UInt32(index))
            var reference: EventHotKeyRef?
            let status = RegisterEventHotKey(UInt32(binding.combo.keyCode), binding.combo.modifiers.carbon, id, GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &reference)
            if status == noErr, let reference { references.append(reference) } else { failed.insert(binding.actionID) }
        }
        return failed
    }

    private func installHandler() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            var id = EventHotKeyID()
            guard let context, let event, GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                                            MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr else { return OSStatus(eventNotHandledErr) }
            let address = Int(bitPattern: context), index = Int(id.id)
            MainActor.assumeIsolated {
                let center = Unmanaged<HotKeyCenter>.fromOpaque(UnsafeRawPointer(bitPattern: address)!).takeUnretainedValue()
                if center.applied.indices.contains(index) { center.onPress(center.applied[index].actionID) }
            }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }
}

nonisolated extension KeyCombo {
    /// 真键盘上按功能键、方向键时会多带标记，少了它系统不认。
    var flags: CGEventFlags {
        switch Int(keyCode) {
        case kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow: modifiers.flags.union([.maskSecondaryFn, .maskNumericPad])
        case kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20,
             kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown, kVK_ForwardDelete, kVK_Help: modifiers.flags.union(.maskSecondaryFn)
        default: modifiers.flags
        }
    }
}

nonisolated extension KeyCombo.Modifiers {
    var carbon: UInt32 {
        [(KeyCombo.Modifiers.control, controlKey), (.option, optionKey), (.shift, shiftKey), (.command, cmdKey)].reduce(0) { contains($1.0) ? $0 | UInt32($1.1) : $0 }
    }

    init(carbon: Int) {
        self = [(controlKey, KeyCombo.Modifiers.control), (optionKey, .option), (shiftKey, .shift), (cmdKey, .command)].reduce(into: []) { if carbon & $1.0 != 0 { $0.insert($1.1) } }
    }

    init(_ flags: CGEventFlags) {
        self = [(CGEventFlags.maskControl, KeyCombo.Modifiers.control), (.maskAlternate, .option), (.maskShift, .shift), (.maskCommand, .command)].reduce(into: []) { if flags.contains($1.0) { $0.insert($1.1) } }
    }

    init(_ flags: NSEvent.ModifierFlags) { self.init(CGEventFlags(rawValue: UInt64(flags.rawValue))) }

    var flags: CGEventFlags {
        [(KeyCombo.Modifiers.control, CGEventFlags.maskControl), (.option, .maskAlternate), (.shift, .maskShift), (.command, .maskCommand)].reduce(into: []) { if contains($1.0) { $0.insert($1.1) } }
    }
}

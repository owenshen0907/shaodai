import Foundation

/// 一个组合键。按物理键位记，换输入法后仍是同一个键。
public struct KeyCombo: Codable, Hashable, Sendable {
    public struct Modifiers: OptionSet, Codable, Hashable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let control = Modifiers(rawValue: 1), option = Modifiers(rawValue: 2)
        public static let shift = Modifiers(rawValue: 4), command = Modifiers(rawValue: 8)
    }

    public var keyCode: UInt16
    public var modifiers: Modifiers

    public init(_ keyCode: UInt16, _ modifiers: Modifiers) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// 按字母写，只给代码里的固定组合用。
    init(_ letter: Character, _ modifiers: Modifiers) {
        self.init(Self.letters.first { $0.value == String(letter) }!.key, modifiers)
    }

    /// 单独一个字母或只加 ⇧ 会挡住正常打字，不能当全局快捷键；F1–F20 可以单用。
    public var isUsable: Bool { !modifiers.isDisjoint(with: [.control, .option, .command]) || Self.functionKeys[keyCode] != nil }

    public var label: String { keys.joined() }

    /// 逐个键帽，界面上分开画。
    public var keys: [String] {
        [(Modifiers.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")].filter { modifiers.contains($0.0) }.map(\.1) + [Self.name(of: keyCode)]
    }

    static func name(of code: UInt16) -> String { letters[code] ?? functionKeys[code] ?? special[code] ?? "键 \(code)" }

    private static let letters: [UInt16: String] = [
        0: "A", 11: "B", 8: "C", 2: "D", 14: "E", 3: "F", 5: "G", 4: "H", 34: "I", 38: "J", 40: "K", 37: "L", 46: "M", 45: "N", 31: "O", 35: "P",
        12: "Q", 15: "R", 1: "S", 17: "T", 32: "U", 9: "V", 13: "W", 7: "X", 16: "Y", 6: "Z",
        29: "0", 18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7", 28: "8", 25: "9",
        27: "-", 24: "=", 33: "[", 30: "]", 42: "\\", 41: ";", 39: "'", 43: ",", 47: ".", 44: "/", 50: "`",
    ]
    private static let functionKeys: [UInt16: String] = [
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
        105: "F13", 107: "F14", 113: "F15", 106: "F16", 64: "F17", 79: "F18", 80: "F19", 90: "F20",
    ]
    private static let special: [UInt16: String] = [
        49: "空格", 36: "↩", 76: "⌅", 48: "⇥", 51: "⌫", 117: "⌦", 53: "⎋", 123: "←", 124: "→", 125: "↓", 126: "↑",
        115: "↖", 119: "↘", 116: "⇞", 121: "⇟",
    ]
}

/// 用户的全局快捷键，以及从别的应用那里清理掉的快捷键。
public struct ShortcutBook: Codable, Equatable, Sendable {
    public struct Binding: Codable, Equatable, Sendable {
        public var actionID: String
        public var combo: KeyCombo
        public init(actionID: String, combo: KeyCombo) {
            self.actionID = actionID
            self.combo = combo
        }
    }

    public var version = 1
    public var bindings: [Binding]
    /// 按下后不再叫出别的应用，直接交给最前面的应用。
    public var cleared: Set<KeyCombo> = []
    /// 用户自己加进列表的，不在 `KnownShortcut` 里。
    public var custom: [KeyCombo] = []

    public init(bindings: [Binding] = []) { self.bindings = bindings }

    public static let standard = ShortcutBook(bindings: [Binding(actionID: "history", combo: KeyCombo("V", [.control, .command]))])

    public func combo(for actionID: String) -> KeyCombo? { bindings.first { $0.actionID == actionID }?.combo }
    public func actionID(for combo: KeyCombo) -> String? { bindings.first { $0.combo == combo }?.actionID }

    /// 一个动作一个键，一个键一个动作。返回因此失去快捷键的动作。
    @discardableResult
    public mutating func assign(_ combo: KeyCombo?, to actionID: String) -> String? {
        let previous = combo.flatMap(self.actionID(for:)).flatMap { $0 == actionID ? nil : $0 }
        bindings.removeAll { $0.actionID == actionID || $0.combo == combo }
        if let combo { bindings.append(Binding(actionID: actionID, combo: combo)) }
        return previous
    }

    /// 交给拦截线程的名单。自己用的键走独占注册，不在这里拦。
    public var intercepted: Set<KeyCombo> { cleared.subtracting(bindings.map(\.combo)) }
}

/// 常见应用默认会占用的全局快捷键。用户可能改过，也可能关了，所以界面上只说「可能」。
public struct KnownShortcut: Equatable, Sendable {
    public var bundleIDs: [String]
    public var app: String
    public var purpose: String
    public var combo: KeyCombo
    /// 官方帮助页写明的为 true。
    public var isOfficial: Bool

    public static let all: [KnownShortcut] = [
        // feishu.cn/hc/zh-CN/articles/894529368028
        .init(bundleIDs: ["com.electron.lark", "com.larksuite.larkApp"], app: "飞书", purpose: "截图", combo: .init("A", [.shift, .command]), isOfficial: true),
        .init(bundleIDs: ["com.electron.lark", "com.larksuite.larkApp"], app: "飞书", purpose: "录屏", combo: .init("R", [.option, .shift]), isOfficial: true),
        .init(bundleIDs: ["com.electron.lark", "com.larksuite.larkApp"], app: "飞书", purpose: "显示或隐藏窗口", combo: .init("W", [.shift, .command]), isOfficial: true),
        .init(bundleIDs: ["com.tencent.xinWeChat"], app: "微信", purpose: "截图", combo: .init("A", [.control, .command]), isOfficial: false),
        .init(bundleIDs: ["com.tencent.xinWeChat"], app: "微信", purpose: "截图", combo: .init("A", [.shift, .command]), isOfficial: false),
        .init(bundleIDs: ["com.tencent.qq"], app: "QQ", purpose: "截图", combo: .init("A", [.control, .command]), isOfficial: false),
        .init(bundleIDs: ["com.alibaba.DingTalkMac"], app: "钉钉", purpose: "截图", combo: .init("A", [.shift, .command]), isOfficial: false),
        .init(bundleIDs: ["com.tencent.WeWorkMac"], app: "企业微信", purpose: "截图", combo: .init("A", [.shift, .command]), isOfficial: false),
    ]

    /// 按组合键归并：几个应用抢同一个键时，一行说清楚。顺序固定，不随安装情况跳动。
    public static func grouped(_ items: [KnownShortcut]) -> [(combo: KeyCombo, items: [KnownShortcut])] {
        var order: [KeyCombo] = []
        for item in items where !order.contains(item.combo) { order.append(item.combo) }
        return order.map { combo in (combo, items.filter { $0.combo == combo }) }
    }
}

public struct ShortcutStore: Sendable {
    public let fileURL: URL
    public init(fileURL: URL) { self.fileURL = fileURL }
    /// 还没有文件时返回 nil，由调用方决定从旧设置迁移还是用默认。
    public func load() -> ShortcutBook? { JSONFile.load(from: fileURL) }
    public func save(_ book: ShortcutBook) throws { try JSONFile.save(book, to: fileURL) }
}

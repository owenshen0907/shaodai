import Foundation

/// 一条快捷键建议：哪个键、出了什么问题、点一下会怎么改。
public struct ShortcutAdvice: Identifiable, Equatable, Sendable {
    public enum Fix: Equatable, Sendable {
        /// 别的应用按不出来了，直接交给正在用的应用。
        case clear(KeyCombo)
        case assign(KeyCombo, to: String)
    }

    public var combo: KeyCombo
    public var title: String
    public var detail: String
    public var fix: Fix
    /// 真的会互相影响。为 false 时只是「可以更顺手」。
    public var isConflict: Bool

    public var id: String {
        switch fix {
        case .clear(let combo): "clear-\(combo.label)"
        case .assign(_, let action): "assign-\(action)"
        }
    }
}

/// 判断冲突要用到的全部事实。读系统的部分在应用里，这里只做判断。
public struct ShortcutSituation: Sendable {
    public var book: ShortcutBook
    /// 动作编号对应的名字。
    public var names: [String: String]
    public var installed: Set<String>
    /// 系统设置里开着的键和它的用途。
    public var system: [KeyCombo: String]
    /// 按住键再按字母会执行的格子。
    public var grid: [KeyCombo: String]
    /// 抢不到的：别的应用独占注册，又没有授权可以拦截。
    public var failed: Set<String>

    public init(book: ShortcutBook, names: [String: String], installed: Set<String>, system: [KeyCombo: String] = [:],
                grid: [KeyCombo: String] = [:], failed: Set<String> = []) {
        self.book = book
        self.names = names
        self.installed = installed
        self.system = system
        self.grid = grid
        self.failed = failed
    }
}

public enum ShortcutAdvisor {
    /// 常用应用自己的菜单键。全局快捷键占了它们，应用里就按不出来。
    /// 出处：support.google.com/chrome/answer/157179（Mac）。
    static let everyday: [KeyCombo: String] = [
        KeyCombo("A", [.shift, .command]): "Chrome 的「搜索标签页」",
        KeyCombo("W", [.shift, .command]): "浏览器的「关闭窗口」",
    ]

    public static func advice(_ situation: ShortcutSituation) -> [ShortcutAdvice] {
        let own = situation.book.bindings.compactMap { advice(for: $0, situation) }
        return own + others(situation) + missing(situation)
    }

    /// 把真冲突一次改完。每改一条，后面的推荐键会跟着变，所以逐条重算。
    public static func resolved(_ situation: ShortcutSituation) -> ShortcutBook {
        var situation = situation
        for _ in 0..<40 {
            guard let next = advice(situation).first(where: \.isConflict) else { break }
            situation.book.apply(next.fix)
            if case .assign(_, let action) = next.fix { situation.failed.remove(action) }
        }
        return situation.book
    }

    // MARK: 捎带自己的键

    private static func advice(for binding: ShortcutBook.Binding, _ situation: ShortcutSituation) -> ShortcutAdvice? {
        let combo = binding.combo, name = situation.names[binding.actionID] ?? "这个动作"
        let problem: String
        if let use = situation.system[combo] { problem = "系统的「\(use)」也用它，会先被系统拿走。" }
        else if situation.failed.contains(binding.actionID) { problem = "被别的应用占死了，按下去不会到「捎带」这里。" }
        else if let cell = situation.grid[combo] { problem = "它也是九宫格里的「\(cell)」。现在按下去只会执行「\(name)」，那一格就按不到了。" }
        else if isPlainCommand(combo) { problem = "很多应用自己也用这个键，占成全局之后它们就收不到了。" }
        else { return nil }
        guard let better = suggestion(for: binding.actionID, situation) else { return nil }
        return ShortcutAdvice(combo: combo, title: "「\(name)」的 \(combo.label) 撞键了", detail: problem, fix: .assign(better, to: binding.actionID), isConflict: true)
    }

    /// 只加 ⌘，或者 ⇧⌘Z 这种几乎每个应用都有的。
    static func isPlainCommand(_ combo: KeyCombo) -> Bool {
        combo.modifiers == .command || combo == KeyCombo("Z", [.shift, .command])
    }

    // MARK: 别的应用

    private static func others(_ situation: ShortcutSituation) -> [ShortcutAdvice] {
        let known = KnownShortcut.all.filter { $0.bundleIDs.contains(where: situation.installed.contains) }
        return KnownShortcut.grouped(known).compactMap { combo, items in
            guard !situation.book.cleared.contains(combo), situation.book.actionID(for: combo) == nil else { return nil }
            var apps: [String] = []
            for item in items where !apps.contains(item.app) { apps.append(item.app) }
            let purpose = items[0].purpose, isSure = items.allSatisfy(\.isOfficial), who = apps.joined(separator: "、")
            if apps.count > 1 {
                return ShortcutAdvice(combo: combo, title: "\(who)\(isSure ? "" : "可能")都用它\(purpose)",
                                      detail: "按一次叫出来的是谁说不准。" + (everyday[combo].map { "它还是\($0)。" } ?? ""), fix: .clear(combo), isConflict: true)
            }
            if let use = everyday[combo] {
                return ShortcutAdvice(combo: combo, title: "\(who)\(isSure ? "" : "可能")用它\(purpose)", detail: "\(use)也是这个键，\(who)开着时就按不出来。", fix: .clear(combo), isConflict: true)
            }
            return ShortcutAdvice(combo: combo, title: "\(who)\(isSure ? "" : "可能")用它\(purpose)", detail: "用不上就清掉，免得误按。", fix: .clear(combo), isConflict: false)
        }
    }

    // MARK: 还没设的

    private static func missing(_ situation: ShortcutSituation) -> [ShortcutAdvice] {
        var result: [ShortcutAdvice] = []
        for (action, reason) in [("history", "设一个，随时能唤出刚复制的内容。"), ("screenshot", "清理出来的键正好给截图用。")] where situation.book.combo(for: action) == nil {
            guard let name = situation.names[action], let combo = suggestion(for: action, situation) else { continue }
            if action == "screenshot", !situation.book.cleared.contains(combo) { continue }
            result.append(ShortcutAdvice(combo: combo, title: "「\(name)」还没有快捷键", detail: reason, fix: .assign(combo, to: action), isConflict: false))
        }
        return result
    }

    // MARK: 推荐一个没人用的键

    public static func suggestion(for actionID: String, _ situation: ShortcutSituation) -> KeyCombo? {
        let preferred: [KeyCombo] = switch actionID {
        case "history": [KeyCombo("V", [.control, .command]), KeyCombo("V", [.option, .command]), KeyCombo("V", [.control, .option])]
        // 用惯了截图键的人，最想要回的就是这两个；别的应用还占着时不推荐。
        case "screenshot": [KeyCombo("A", [.shift, .command]), KeyCombo("A", [.control, .command]), KeyCombo("A", [.control, .shift]), KeyCombo("S", [.control, .option])]
        case "screenshot-text": [KeyCombo("T", [.control, .shift]), KeyCombo("T", [.control, .option])]
        default: []
        }
        let rest = "SDFGERTYUIOPJKLNMBXZCVQWAH".map { KeyCombo($0, [.control, .option]) }
        return (preferred + rest).first { isFree($0, for: actionID, situation) }
    }

    private static func isFree(_ combo: KeyCombo, for actionID: String, _ situation: ShortcutSituation) -> Bool {
        guard situation.book.actionID(for: combo) == nil, situation.system[combo] == nil, situation.grid[combo] == nil, !isPlainCommand(combo) else { return false }
        if situation.book.cleared.contains(combo) { return true }
        return everyday[combo] == nil && !KnownShortcut.all.contains { $0.combo == combo && $0.bundleIDs.contains(where: situation.installed.contains) }
    }
}

extension ShortcutBook {
    public mutating func apply(_ fix: ShortcutAdvice.Fix) {
        switch fix {
        case .clear(let combo): cleared.insert(combo)
        case .assign(let combo, let action): assign(combo, to: action)
        }
    }
}

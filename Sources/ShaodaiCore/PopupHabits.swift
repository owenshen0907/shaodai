import Foundation

/// 工具条在每个应用里好不好用。只记次数，不记选了什么，也不记是哪个网站。
public struct PopupHabits: Codable, Equatable, Sendable {
    public struct Tally: Codable, Equatable, Sendable {
        /// 像是在选字，取到了几次、没取到几次。
        public internal(set) var read = 0
        public internal(set) var missed = 0
        /// 整条弹出来几次，点了几次，其中几次是在「更多」里找的。
        public internal(set) var shown = 0
        public internal(set) var used = 0
        public internal(set) var fromMore = 0
        /// 连着几次弹出来没人点。
        var idle = 0
        /// 用户要求过照常弹出，以后不再自动缩小。
        var stays = false
        /// 是自动缩小的，不是用户自己设的。
        public internal(set) var isShrunk = false
        public init() {}
    }

    /// 连着这么多次没人点，就缩成小图标。
    public static let patience = 20
    /// 试得太少时说明不了问题。
    static let enough = 10
    /// 攒到这么多就都减半，看的始终是最近的情况。
    static let ceiling = 400

    public private(set) var apps: [String: Tally] = [:]
    /// 上次弹出来是什么时候。只在内存里。
    private var last: (app: String, date: Date)?
    private enum CodingKeys: CodingKey { case apps }

    public init() {}
    public static func == (a: PopupHabits, b: PopupHabits) -> Bool { a.apps == b.apps }

    public mutating func read(in app: String) { change(app) { $0.read += 1 } }
    public mutating func missed(in app: String) { change(app) { $0.missed += 1 } }

    /// 返回 true 表示该缩成小图标了。`canShrink` 是用户关没关自动缩小。
    public mutating func shown(in app: String, at date: Date = Date(), canShrink: Bool = true) -> Bool {
        // 反复调整同一段选区，只算一次。
        if let last, last.app == app, date.timeIntervalSince(last.date) < 5 { return false }
        last = (app, date)
        change(app) { tally in
            tally.shown += 1
            tally.idle += 1
        }
        guard canShrink, let tally = apps[app], !tally.stays, tally.idle >= Self.patience else { return false }
        apps[app]?.isShrunk = true
        apps[app]?.idle = 0
        return true
    }

    public mutating func used(in app: String, fromMore: Bool) {
        // 点过就算用完了，接着再选是新的一次。
        last = nil
        change(app) { tally in
            tally.used += 1
            if fromMore { tally.fromMore += 1 }
            tally.idle = 0
        }
    }

    /// 用户要这里照常弹出。
    public mutating func stay(in app: String) {
        change(app) { tally in
            tally.stays = true
            tally.isShrunk = false
            tally.idle = 0
        }
    }

    /// 用户自己选过怎么收，就不再算是自动缩小的。
    public mutating func settled(in app: String) { if apps[app] != nil { apps[app]?.isShrunk = false } }

    /// 次数清零，用户说过照常弹出的地方仍然记着。
    public mutating func reset() {
        apps = apps.compactMapValues { old in
            guard old.stays || old.isShrunk else { return nil }
            var tally = Tally()
            tally.stays = old.stays
            tally.isShrunk = old.isShrunk
            return tally
        }
    }

    public var total: Tally {
        apps.values.reduce(into: Tally()) { sum, tally in
            sum.read += tally.read
            sum.missed += tally.missed
            sum.shown += tally.shown
            sum.used += tally.used
            sum.fromMore += tally.fromMore
        }
    }

    /// 多半取不到文字的应用，最严重的在前。
    public var unreadable: [String] {
        apps.filter { $0.value.missed + $0.value.read >= Self.enough && $0.value.missed * 10 >= ($0.value.missed + $0.value.read) * 6 }
            .sorted { ($0.value.missed, $1.key) > ($1.value.missed, $0.key) }.map(\.key)
    }

    private mutating func change(_ app: String, _ body: (inout Tally) -> Void) {
        guard !app.isEmpty else { return }
        var tally = apps[app] ?? Tally()
        body(&tally)
        if tally.read + tally.missed >= Self.ceiling {
            tally.read /= 2
            tally.missed /= 2
            tally.shown /= 2
            tally.used /= 2
            tally.fromMore /= 2
        }
        apps[app] = tally
    }
}

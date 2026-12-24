import Foundation
import Testing
@testable import ShaodaiCore

struct ShortcutAdvisorTests {
    private static let names = ["history": "剪贴板历史", "screenshot": "截图", "translate": "翻译"]
    private func situation(_ bindings: [ShortcutBook.Binding], cleared: Set<KeyCombo> = [], installed: Set<String> = []) -> ShortcutSituation {
        var book = ShortcutBook(bindings: bindings)
        book.cleared = cleared
        return ShortcutSituation(book: book, names: Self.names, installed: installed)
    }

    @Test func gridKeyClashMovesToTheClearedKey() throws {
        // 真实遇到的情况：截图设成 ⌥A，而按住左 ⌥ 再按 A 是九宫格的「粘贴」。
        var now = situation([.init(actionID: "history", combo: KeyCombo("A", [.control, .command])), .init(actionID: "screenshot", combo: KeyCombo("A", .option))],
                            cleared: [KeyCombo("A", [.shift, .command]), KeyCombo("A", [.control, .command])], installed: ["com.tencent.xinWeChat", "com.alibaba.DingTalkMac"])
        now.grid = [KeyCombo("A", .option): "粘贴"]
        let advice = ShortcutAdvisor.advice(now)
        #expect(advice.count == 1)
        let first = try #require(advice.first)
        #expect(first.isConflict && first.detail.contains("粘贴"))
        #expect(first.fix == .assign(KeyCombo("A", [.shift, .command]), to: "screenshot"))

        now.book = ShortcutAdvisor.resolved(now)
        #expect(ShortcutAdvisor.advice(now).isEmpty)
        #expect(now.book.combo(for: "history") == KeyCombo("A", [.control, .command]))
    }

    @Test func appsFightingOverOneKey() throws {
        let installed: Set<String> = ["com.tencent.xinWeChat", "com.tencent.qq"]
        let advice = ShortcutAdvisor.advice(situation(ShortcutBook.standard.bindings, installed: installed))
        let both = try #require(advice.first { $0.combo == KeyCombo("A", [.control, .command]) })
        #expect(both.isConflict && both.title == "微信、QQ可能都用它截图" && both.fix == .clear(both.combo))
        // 只有微信一家，但浏览器里这个键也有用。
        let one = try #require(advice.first { $0.combo == KeyCombo("A", [.shift, .command]) })
        #expect(one.isConflict && one.detail.contains("Chrome"))
        // 没装的应用不提。
        #expect(!advice.contains { $0.title.contains("飞书") })
        #expect(ShortcutAdvisor.advice(situation(ShortcutBook.standard.bindings)).allSatisfy { !$0.isConflict })
    }

    @Test func soleOwnerIsOnlyASuggestion() throws {
        let advice = ShortcutAdvisor.advice(situation(ShortcutBook.standard.bindings, installed: ["com.electron.lark"]))
        let record = try #require(advice.first { $0.combo == KeyCombo("R", [.option, .shift]) })
        #expect(!record.isConflict)
        // 一键处理只动真冲突。
        let book = ShortcutAdvisor.resolved(situation(ShortcutBook.standard.bindings, installed: ["com.electron.lark"]))
        #expect(!book.cleared.contains(record.combo) && book.cleared.contains(KeyCombo("W", [.shift, .command])))
    }

    @Test func systemAndPlainCommandKeysAreFlagged() {
        var now = situation([.init(actionID: "history", combo: KeyCombo("V", .command)), .init(actionID: "translate", combo: KeyCombo(49, .command))])
        now.system = [KeyCombo(49, .command): "聚焦搜索", KeyCombo("V", [.control, .command]): "别的"]
        let fixes = ShortcutAdvisor.advice(now).filter(\.isConflict).map(\.fix)
        #expect(fixes.contains(.assign(KeyCombo("V", [.option, .command]), to: "history")))
        #expect(fixes.count == 2)
        #expect(ShortcutAdvisor.advice(ShortcutSituation(book: ShortcutAdvisor.resolved(now), names: Self.names, installed: [], system: now.system)).allSatisfy { !$0.isConflict })
    }

    @Test func clearedKeyIsOfferedForScreenshots() {
        let advice = ShortcutAdvisor.advice(situation(ShortcutBook.standard.bindings, cleared: [KeyCombo("A", [.shift, .command])]))
        #expect(advice.map(\.fix) == [.assign(KeyCombo("A", [.shift, .command]), to: "screenshot")])
        #expect(ShortcutAdvisor.advice(situation(ShortcutBook.standard.bindings)).isEmpty)
    }
}

struct DayDigestTests {
    // 系统认「今天」时看的是真实的钟，所以这里不能写死日期。
    private let now = Calendar.current.date(bySettingHour: 18, minute: 0, second: 0, of: Date())!
    /// 相对今天的某一天，写成中文日期。
    private func day(_ offset: Int) -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: Calendar.current.date(byAdding: .day, value: offset, to: now)!)
        return "\(parts.year!)年\(parts.month!)月\(parts.day!)日"
    }
    private func clip(_ id: Int64, _ text: String, minutesAgo: Double = 30, kind: ClipKind = .text, source: String? = "com.apple.Safari") -> DigestClip {
        DigestClip(id: id, kind: kind, title: text, text: kind == .image ? "" : text, source: source, usedAt: now.addingTimeInterval(-minutesAgo * 60))
    }

    @Test func sortsCluesIntoPendingAndWorthKeeping() {
        let digest = DayDigest.build([
            clip(1, "\(day(16)) 14:00 和设计评审新版首页"), clip(2, "麻烦你确认一下报价单里的税率"), clip(3, "13800138000 张师傅"),
            clip(4, "上海市徐汇区漕溪北路 88 号 3 楼"), clip(5, "ghp_" + String(repeating: "a1B2", count: 9)), clip(6, "今天天气不错"),
            clip(7, "https://example.com", kind: .link), clip(8, "图片 640×400", kind: .image),
        ], now: now)
        #expect(digest.total == 8 && digest.links == 1 && digest.images == 1)
        #expect(digest.pending.map(\.clipID) == [1, 2])
        #expect(digest.pending[0].reason == .event && digest.pending[0].hasTime && digest.pending[0].line == "和设计评审新版首页")
        #expect(Set(digest.worth.map(\.reason)) == [.contact, .address, .secret])
        #expect(digest.worth.first { $0.reason == .secret }?.line.contains("a1B2a1B2a1B2") == false)
    }

    @Test func leavesOutWhatIsDonePastOrNotForPeople() {
        let digest = DayDigest.build([
            clip(1, "\(day(16)) 14:00 评审"), clip(2, "\(day(-300)) 14:00 开过的会"),
            clip(3, "func load() { // TODO 记得处理错误\n return cache }"), clip(4, "请确认收货", minutesAgo: 20), clip(5, "请确认收货", minutesAgo: 90),
        ], handled: [1], now: now)
        #expect(digest.pending.map(\.clipID) == [4])
        #expect(digest.worth.isEmpty)
    }

    @Test func groupsTheDayIntoMoments() {
        let digest = DayDigest.build([
            clip(1, "早上看的", minutesAgo: 500, source: "com.apple.Notes"), clip(2, "一", minutesAgo: 60), clip(3, "二", minutesAgo: 50), clip(4, "三", minutesAgo: 45, source: "com.apple.dt.Xcode"),
        ], now: now)
        #expect(digest.moments.map(\.count) == [1, 3])
        #expect(digest.moments[1].apps == ["com.apple.Safari", "com.apple.dt.Xcode"] && digest.moments[1].sample == "三")
        let text = digest.plainText(day: "今天", appName: { $0 })
        #expect(text.contains("复制了 4 条") && text.contains("三（3 条）"))
    }

    @Test func secretsNeverReachTheModel() {
        let prompt = DayDigest.prompt(for: [
            clip(1, "周报先写背景"), clip(2, "ghp_" + String(repeating: "a1B2", count: 9)), clip(3, "测试环境密码：hunter2，别外传"),
            clip(4, "export KEY=sk-proj-" + String(repeating: "Ab1", count: 12)), clip(5, String(repeating: "长", count: 900)),
        ], appName: { _ in "浏览器" })
        #expect(prompt.contains("[浏览器] 周报先写背景"))
        #expect(!prompt.contains("ghp_") && !prompt.contains("hunter2") && !prompt.contains("sk-proj"))
        #expect(prompt.count { $0 == "长" } == 200)
    }

    @Test func clearDatesCanSkipTheCard() {
        #expect(EventDraft.parse("2027年1月8日 14:00 评审首页").isClear(now: now))
        #expect(!EventDraft.parse("2027年1月8日 交周报").isClear(now: now))
        #expect(!EventDraft.parse("14:00 开会").isClear(now: now))
        #expect(!EventDraft.parse("2026年1月8日 14:00 去年的会").isClear(now: now))
        #expect(!EventDraft.parse("买牛奶").isClear(now: now))
    }

    /// 系统会把「明年」丢掉、把「下下周三」认成下周三。直接写进日历之前，这些都得拦住。
    @Test func neverWritesTheWrongDaySilently() throws {
        let calendar = Calendar.current, today = Date(), year = calendar.component(.year, from: today)
        for (word, offset) in [("明年", 1), ("后年", 2)] {
            let draft = EventDraft.parse("\(word)12月30日 14:00 年终评审")
            #expect(try calendar.component(.year, from: #require(draft.start)) == year + offset)
            #expect(draft.title == "年终评审" && draft.isClear())
        }
        #expect(!EventDraft.parse("去年12月30日 14:00 年终评审").isClear())
        #expect(!EventDraft.parse("下下周三下午3点 评审").isClear())
        let name = ["日", "一", "二", "三", "四", "五", "六"][calendar.component(.weekday, from: today) - 1]
        #expect(!EventDraft.parse("周\(name) 23:59 评审").isClear())
        #expect(EventDraft.parse("明天下午3点 评审").isClear())
        #expect(EventDraft.parse("买牛奶").isClearReminder())
        #expect(!EventDraft.parse("下午3点 打电话").isClearReminder())
    }

    @Test func storeRemembersWhatWasHandledAndDone() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ClipStore(directory: directory)
        let first = try await store.save(ClipDraftBuilder.build(items: [[PasteType.string: Data("请确认收货".utf8)]], sourceBundleID: "a")!, at: now)
        let second = try await store.save(ClipDraftBuilder.build(items: [[PasteType.string: Data("昨天的".utf8)]], sourceBundleID: "a")!, at: now.addingTimeInterval(-86400))
        let day = now.addingTimeInterval(-3600)
        #expect(try await store.digestClips(from: day, to: now.addingTimeInterval(1)).map(\.id) == [first])
        try await store.markHandled(text: "请确认收货")
        try await store.markHandled(id: second)
        try await store.markHandled(id: 999)
        #expect(try await store.handled() == [first, second])
        try await store.log(action: "translate", at: now)
        try await store.log(action: "translate", at: now)
        try await store.log(action: "copy", at: now.addingTimeInterval(-90000))
        #expect(try await store.activity(from: day, to: now.addingTimeInterval(1)) == ["translate": 2])
        try await store.clear(keepPinned: false)
        #expect(try await store.handled().isEmpty)
        #expect(try await store.activity(from: .distantPast, to: .distantFuture).isEmpty)
    }
}

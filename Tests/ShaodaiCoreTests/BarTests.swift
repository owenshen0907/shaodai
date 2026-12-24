import Foundation
import Testing
@testable import ShaodaiCore

struct TranslationPlanTests {
    @Test(arguments: [
        ("選択したテキストを翻訳する", "ja"), ("見積書の税率確認", "ja"), ("APIをテストする", "ja"), ("東京都渋谷区渋谷2丁目", "ja"), ("コーヒー", "ja"),
        ("把提醒时间改到周五下午三点", "zh-Hans"), ("这个 PR 里的 API 先不要合并", "zh-Hans"), ("会议", "zh-Hans"), ("奶茶の店今天开门，满二十减五", "zh-Hans"),
        ("The meeting has been moved to Friday afternoon.", "en"), ("Save", "en"), ("安녕하세요 회의는 금요일입니다", "ko"),
        ("La réunion est reportée à vendredi après-midi.", "fr"),
    ])
    func recognisesTheLanguage(text: String, expected: String) { #expect(TranslationPlan.language(of: text) == expected) }

    @Test func picksTheTargetThePromptPromises() throws {
        let plain = try #require(ActionItem.defaults.first { $0.id == "translate" }), english = try #require(ActionItem.defaults.first { $0.id == "translate-en" })
        #expect(TranslationPlan.answer(for: plain, text: "The meeting was moved.") == .translate(.init(source: "en", target: "zh-Hans")))
        #expect(TranslationPlan.answer(for: plain, text: "会议改到周五下午") == .translate(.init(source: "zh-Hans", target: "ja")))
        #expect(TranslationPlan.answer(for: english, text: "会议改到周五下午") == .translate(.init(source: "zh-Hans", target: "en")))
        #expect(TranslationPlan.answer(for: english, text: "The meeting was moved.") == .alreadyThere)
        #expect(TranslationPlan.answer(for: plain, text: "2027-01-08 14:00") == .unknown)
    }

    /// 改过提示词的翻译，说明要的不只是翻译。
    @Test func editedPromptStillGoesToTheModel() throws {
        var action = try #require(ActionItem.defaults.first { $0.id == "translate" })
        #expect(TranslationPlan.covers(action))
        action.template = "翻译成法语，语气正式"
        #expect(!TranslationPlan.covers(action))
        #expect(!TranslationPlan.covers(try #require(ActionItem.defaults.first { $0.id == "polish" })))
    }
}

struct BarPlanTests {
    /// 九宫格的顺序，复制本来排在最后。
    private let available = ["search", "paste", "translate", "copy", "polish", "calendar"]

    @Test func startsWithTheUsualThree() {
        #expect(BarPlan.pick(from: available, counts: [:]) == ["copy", "translate", "search"])
        #expect(BarPlan.pick(from: ["search", "polish"], counts: [:]) == ["search"], "用不了的不摆")
    }

    @Test func habitsMoveForwardButOneClickDoesNot() {
        #expect(BarPlan.pick(from: available, counts: ["calendar": 2, "copy": 1]) == ["copy", "translate", "search"])
        #expect(BarPlan.pick(from: available, counts: ["calendar": 5, "copy": 6]) == ["copy", "calendar", "translate", "search"])
        #expect(BarPlan.pick(from: available, counts: ["calendar": 5, "polish": 9, "search": 1]) == ["polish", "calendar", "search", "copy"], "最多四个")
    }

    @Test func theObviousNextStepLeads() {
        #expect(BarPlan.pick(from: available + ["open-link"], counts: [:], lead: "open-link") == ["open-link", "copy", "translate", "search"])
        #expect(BarPlan.pick(from: available, counts: ["polish": 9, "calendar": 5], lead: "copy") == ["copy", "polish", "calendar", "translate"], "不能摆两遍")
    }
}

struct PopupHabitsTests {
    private let app = "com.example.reader", start = Date(timeIntervalSince1970: 1_800_000_000)
    private func show(_ habits: inout PopupHabits, times: Int, from minute: Int = 0) -> [Bool] {
        (0..<times).map { habits.shown(in: app, at: start.addingTimeInterval(Double(minute + $0) * 60)) }
    }

    @Test func shrinksOnceAfterBeingIgnored() {
        var habits = PopupHabits()
        #expect(show(&habits, times: PopupHabits.patience) == Array(repeating: false, count: PopupHabits.patience - 1) + [true])
        #expect(habits.apps[app]?.isShrunk == true)
        #expect(!show(&habits, times: 1, from: 100)[0], "不会每次都提示")
    }

    @Test func aSingleUseStartsTheCountOver() {
        var habits = PopupHabits()
        _ = show(&habits, times: PopupHabits.patience - 1)
        habits.used(in: app, fromMore: true)
        #expect(!show(&habits, times: PopupHabits.patience - 1, from: 100).contains(true))
        #expect(habits.total.used == 1 && habits.total.fromMore == 1)
    }

    @Test func adjustingOneSelectionCountsOnce() {
        var habits = PopupHabits()
        for second in 0..<4 { _ = habits.shown(in: app, at: start.addingTimeInterval(Double(second))) }
        #expect(habits.total.shown == 1)
    }

    @Test func neverShrinksAgainOnceToldToStay() throws {
        var habits = PopupHabits()
        _ = show(&habits, times: PopupHabits.patience)
        habits.stay(in: app)
        habits = try JSONDecoder().decode(PopupHabits.self, from: JSONEncoder().encode(habits))
        #expect(!show(&habits, times: 60, from: 200).contains(true))
        habits.reset()
        #expect(habits.total.shown == 0 && !show(&habits, times: 60, from: 400).contains(true), "清零之后也记得")
    }

    @Test func listsAppsWhereTextRarelyArrives() {
        var habits = PopupHabits()
        for _ in 0..<4 { habits.read(in: "a") }
        for _ in 0..<8 { habits.missed(in: "a") }
        for _ in 0..<20 { habits.read(in: "b") }
        for _ in 0..<9 { habits.missed(in: "b") }
        for _ in 0..<9 { habits.missed(in: "c") }
        #expect(habits.unreadable == ["a"], "b 多半取得到；c 试得太少")
    }

    @Test func onlyCountsAreStored() throws {
        var habits = PopupHabits()
        habits.read(in: app)
        _ = habits.shown(in: app, at: start)
        let saved = try JSONSerialization.jsonObject(with: JSONEncoder().encode(habits)) as? [String: [String: [String: Any]]]
        #expect(saved?.keys.map { $0 } == ["apps"] && saved?["apps"]?.keys.map { $0 } == [app])
        #expect(saved?["apps"]?[app]?.values.allSatisfy { $0 is NSNumber } == true)
    }

    @Test func oldCountsFade() {
        var habits = PopupHabits()
        for _ in 0..<PopupHabits.ceiling { habits.missed(in: "a") }
        #expect(habits.apps["a"]?.missed == PopupHabits.ceiling / 2)
    }

    @Test func neverCountsMoreClicksThanPopups() {
        var habits = PopupHabits()
        let now = Date()
        for step in 0..<3 {
            _ = habits.shown(in: "a", at: now.addingTimeInterval(Double(step)))
            habits.used(in: "a", fromMore: false)
        }
        #expect(habits.total.shown == 3 && habits.total.used == 3, "刚点完又选了一段，是新的一次")
    }
}

import Foundation
import Testing
@testable import ShunshouCore

struct PopupRulesTests {
    private let chrome = "com.google.Chrome"

    @Test func excludingASiteLeavesOtherSitesAlone() {
        var rules = PopupRules()
        rules.set(.icon, for: PopupRules.place(app: chrome, host: "www.Example.com"))
        #expect(rules.rules.map(\.place) == [.site("example.com")])
        #expect(rules.rule(app: chrome, host: "example.com")?.style == .icon)
        #expect(rules.rule(app: "com.apple.Safari", host: "docs.example.com")?.style == .icon)
        #expect(rules.rule(app: chrome, host: "notexample.com") == nil)
        #expect(rules.rule(app: chrome, host: nil) == nil)
    }

    @Test func appIsUsedWhenThereIsNoSite() {
        var rules = PopupRules()
        rules.set(.icon, for: PopupRules.place(app: "com.apple.Notes", host: nil))
        #expect(rules.rule(app: "com.apple.Notes", host: nil)?.place == .app("com.apple.Notes"))
        // 整个浏览器都收着，但单独把一个网站完全关掉。
        rules.set(.icon, for: .app(chrome))
        rules.set(.hidden, for: .site("a.example.com"))
        #expect(rules.rule(app: chrome, host: "a.example.com")?.style == .hidden)
        #expect(rules.rule(app: chrome, host: "b.example.com")?.style == .icon)
    }

    @Test func mostSpecificSiteWinsAndRulesSurviveSaving() throws {
        var rules = PopupRules()
        rules.set(.hidden, for: .site("example.com"))
        rules.set(.icon, for: .site("docs.example.com"))
        rules = try JSONDecoder().decode(PopupRules.self, from: JSONEncoder().encode(rules))
        #expect(rules.rule(app: chrome, host: "docs.example.com")?.style == .icon)
        rules.set(nil, for: .site("docs.example.com"))
        #expect(rules.rule(app: chrome, host: "docs.example.com")?.style == .hidden)
        #expect(PopupRules.site("localhost:3000") == "localhost:3000")
    }
}

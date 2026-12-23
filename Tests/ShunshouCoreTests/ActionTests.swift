import Foundation
import Testing
@testable import ShunshouCore

@Suite struct ActionTests {
    private func ids(_ text: String, editable: Bool, clipboard: Bool = true) -> [String] {
        ActionFilter.visible(ActionItem.defaults, in: SelectionContext(text: text, isEditable: editable, clipboardHasContent: clipboard)).map(\.id)
    }

    @Test func readOnlyTextHidesCutAndPaste() {
        let shown = Set(ids("你好", editable: false))
        #expect(shown.isSuperset(of: ["copy", "search", "ask-claude", "codex", "translate", "calendar", "secret"]))
        #expect(shown.isDisjoint(with: ["cut", "paste"]))
        #expect(shown.isDisjoint(with: ["undo", "history", "screenshot", "screenshot-text"]), "与选中内容无关的不占工具条")
    }

    @Test func textToolsShowOnlyWhenTheyCanHandleTheText() {
        #expect(!ids("你好", editable: false).contains("text-jsonPretty"))
        #expect(ids(#"{"a":1,"b":[2,3]}"#, editable: false).contains("text-jsonPretty"))
    }

    @Test func editableTextShowsPasteOnlyWhenClipboardHasContent() {
        #expect(ids("你好", editable: true).contains("paste"))
        #expect(!ids("你好", editable: true, clipboard: false).contains("paste"))
        #expect(ids("你好", editable: true).contains("cut"))
    }

    @Test func openLinkOnlyWhenWholeSelectionIsALink() {
        #expect(ids(" https://example.com/a?b=1 ", editable: false).contains("open-link"))
        #expect(!ids("看看 https://example.com", editable: false).contains("open-link"))
        #expect(LinkDetector.singleLink(in: "mailto:a@b.com") == nil)
    }

    @Test func templateEncodesReservedCharacters() {
        #expect(URLTemplate.expand("https://g.cn/s?q={text}", text: "a&b=c #中 +") ==
            .ready(URL(string: "https://g.cn/s?q=a%26b%3Dc%20%23%E4%B8%AD%20%2B")!))
    }

    @Test func templateRejectsDangerousOrBrokenAddresses() {
        for bad in ["javascript:alert({text})", "file:///{text}", "data:text/html,{text}", "没有协议", "https://", ""] {
            #expect(URLTemplate.expand(bad, text: "x") == .invalid, "\(bad)")
        }
        #expect(URLTemplate.isValid("claude://claude.ai/new?q={text}"))
    }

    @Test func overlongTextFallsBackToEmptyPage() {
        #expect(URLTemplate.expand("https://claude.ai/new?q={text}", text: String(repeating: "长", count: 3000)) ==
            .tooLong(URL(string: "https://claude.ai/new?q=")!))
    }

    /// 官方文档写明的参数名。写错了对方只会打开一个空窗口，不会报错。
    @Test func assistantLinksCarryTextAndFolder() throws {
        func link(_ id: String, folder: String?) throws -> String {
            let item = try #require(ActionItem.defaults.first { $0.id == id })
            guard case .ready(let url) = URLTemplate.expand(item.template, text: "修一下 a&b", folder: folder) else { return "" }
            return url.absoluteString
        }
        let text = "%E4%BF%AE%E4%B8%80%E4%B8%8B%20a%26b"
        #expect(try link("claude-code", folder: "/Users/me/my repo") == "claude://code/new?q=\(text)&folder=%2FUsers%2Fme%2Fmy%20repo")
        #expect(try link("claude-code-terminal", folder: "/r") == "claude-cli://open?q=\(text)&cwd=%2Fr")
        #expect(try link("codex", folder: "/r") == "codex://new?prompt=\(text)&path=%2Fr")
        #expect(try link("codex", folder: nil) == "codex://new?prompt=\(text)")
        #expect(try link("codex", folder: "相对路径") == "codex://new?prompt=\(text)")
    }

    @Test func appLinksCountCharactersNotEncodedBytes() {
        let template = "codex://new?prompt={text}&path={folder}"
        guard case .ready = URLTemplate.expand(template, text: String(repeating: "长", count: 5000)) else { Issue.record("5000 字应该放得下"); return }
        guard case .tooLong(let url) = URLTemplate.expand(template, text: String(repeating: "长", count: 5001)) else { Issue.record("超过 5000 字应该改为粘贴"); return }
        // 提示词为空时 Codex 不会打开新会话。
        #expect(url.absoluteString.hasPrefix("codex://new?prompt=%E5"))
    }

    @Test func destinationsTellWhereContentGoes() {
        func text(_ kind: ActionItem.Kind, _ template: String = "") -> String { ActionItem(title: "x", symbol: "x", kind: kind, template: template).destination }
        #expect(text(.url, "https://chatgpt.com/?q={text}") == "内容放进网址，发到 chatgpt.com")
        #expect(text(.url, "codex://new?prompt={text}") == "交给能打开 codex:// 的应用")
        #expect(text(.shortcut, "存到 Things").contains("存到 Things"))
    }

    @Test func migratesOldActionsWithoutTouchingThem() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let old = dir.appendingPathComponent("actions.json")
        let written = Data(#"[{"id":"search","title":"必应","symbol":"magnifyingglass","kind":"url","template":"https://cn.bing.com/search?q={text}","enabled":true},{"id":"mine","title":"我的","symbol":"star","kind":"ai","template":"润色","enabled":false}]"#.utf8)
        try written.write(to: old)
        let store = ActionStore(fileURL: dir.appendingPathComponent("library.json"), legacyURL: old)
        let items = store.load()
        #expect(items.first { $0.id == "search" }?.title == "必应")
        #expect(items.contains { $0.id == "mine" })
        #expect(items.contains { $0.id == "calendar" } && items.count == ActionItem.defaults.count + 1)
        try store.save(items)
        #expect(try Data(contentsOf: old) == written)
        #expect(store.load() == items)
    }

    @Test func storeRoundTripsAndKeepsBrokenFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ActionStore(fileURL: dir.appendingPathComponent("actions.json"))
        #expect(store.load() == ActionItem.defaults)
        let custom = [ActionItem(title: "查词", symbol: "book", kind: .url, template: "https://x.com/{text}")]
        try store.save(custom)
        #expect(store.load() == custom + ActionItem.defaults)
        try Data("{坏的".utf8).write(to: store.fileURL)
        #expect(store.load() == ActionItem.defaults)
        #expect(try Data(contentsOf: dir.appendingPathComponent("actions.broken.json")) == Data("{坏的".utf8))
    }
}

@Suite struct GestureTests {
    private func trigger(from: CGPoint, to: CGPoint, clicks: Int = 1, shift: Bool = false,
                         before: CGRect? = nil, after: CGRect? = nil) -> SelectionGesture.Trigger? {
        var gesture = SelectionGesture()
        gesture.mouseDown(at: from, shift: shift, windowFrame: before)
        return gesture.mouseUp(at: to, clickCount: clicks, windowFrame: after)
    }

    @Test func recognisesSelections() {
        #expect(trigger(from: .zero, to: CGPoint(x: 40, y: 0)) == .drag)
        #expect(trigger(from: .zero, to: CGPoint(x: 1, y: 1), clicks: 2) == .doubleClick)
        #expect(trigger(from: .zero, to: .zero, clicks: 3) == .tripleClick)
        #expect(trigger(from: .zero, to: .zero, shift: true) == .shiftClick)
    }

    @Test func ignoresPlainClicksAndWindowDrags() {
        #expect(trigger(from: .zero, to: CGPoint(x: 3, y: 3)) == nil)
        let a = CGRect(x: 0, y: 0, width: 100, height: 100)
        #expect(trigger(from: .zero, to: CGPoint(x: 80, y: 0), before: a, after: a.offsetBy(dx: 80, dy: 0)) == nil)
        #expect(trigger(from: .zero, to: CGPoint(x: 80, y: 0), before: a, after: a) == .drag)
        var gesture = SelectionGesture()
        #expect(gesture.mouseUp(at: .zero, clickCount: 2, windowFrame: nil) == nil)
    }

    @Test func popupStaysOnScreen() {
        let screen = CGRect(x: -1000, y: 0, width: 1000, height: 800), size = CGSize(width: 300, height: 40)
        #expect(PopupPlacement.origin(for: size, near: CGPoint(x: -500, y: 400), in: screen) == CGPoint(x: -650, y: 414))
        for anchor in [CGPoint(x: -1000, y: 0), CGPoint(x: 0, y: 800), CGPoint(x: -1000, y: 800), CGPoint(x: 0, y: 0)] {
            #expect(screen.contains(CGRect(origin: PopupPlacement.origin(for: size, near: anchor, in: screen), size: size)))
        }
        #expect(PopupPlacement.origin(for: size, near: CGPoint(x: -500, y: 790), in: screen).y == 736)
    }
}

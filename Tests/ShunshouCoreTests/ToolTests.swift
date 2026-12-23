import Foundation
import Testing
@testable import ShunshouCore

@Suite struct ShortcutTests {
    @Test func labelsReadLikeMenus() {
        #expect(KeyCombo("A", [.command, .shift]).label == "⇧⌘A")
        #expect(KeyCombo(49, [.option]).keys == ["⌥", "空格"])
        #expect(KeyCombo(122, []).isUsable && !KeyCombo("A", [.shift]).isUsable && !KeyCombo("A", []).isUsable)
    }

    @Test func oneKeyBelongsToOneAction() {
        var book = ShortcutBook.standard
        let combo = KeyCombo("A", [.shift, .command])
        #expect(book.assign(combo, to: "screenshot") == nil)
        #expect(book.assign(combo, to: "history") == "screenshot", "被抢走的动作要告诉用户")
        #expect(book.combo(for: "screenshot") == nil && book.actionID(for: combo) == "history" && book.bindings.count == 1)
        #expect(book.assign(combo, to: "history") == nil)
        book.assign(nil, to: "history")
        #expect(book.bindings.isEmpty)
    }

    @Test func ownKeysAreNotIntercepted() {
        var book = ShortcutBook.standard
        let first = KeyCombo("A", [.shift, .command]), second = KeyCombo("A", [.control, .command])
        book.cleared = [first, second]
        book.assign(first, to: "screenshot")
        #expect(book.intercepted == [second], "自己要用的键不能先被自己拦掉")
    }

    @Test func fileRoundTrips() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ShortcutStore(fileURL: dir.appendingPathComponent("shortcuts.json"))
        #expect(store.load() == nil)
        var book = ShortcutBook.standard
        book.cleared = [KeyCombo("A", [.shift, .command])]
        try store.save(book)
        #expect(store.load() == book)
    }

    @Test func knownShortcutsAreGroupedByKey() {
        let groups = KnownShortcut.grouped(KnownShortcut.all)
        #expect(Set(groups.map(\.combo)).count == groups.count)
        #expect(groups.first?.items.map(\.app).contains("飞书") == true && groups.first!.items.count > 1)
        #expect(KnownShortcut.all.allSatisfy { $0.combo.isUsable })
    }
}

@Suite struct TextTransformTests {
    private func run(_ transform: TextTransform, _ text: String) -> String? { transform.apply(to: text, timeZone: TimeZone(identifier: "Asia/Shanghai")!) }

    @Test func jsonKeepsOrderNumbersAndStrings() {
        let source = #"{"b":1.10,"a":[1,2,{}],"s":"x, {y: \"z\"}","e":[]}"#
        let pretty = run(.jsonPretty, source)
        #expect(pretty == """
        {
          "b": 1.10,
          "a": [
            1,
            2,
            {}
          ],
          "s": "x, {y: \\"z\\"}",
          "e": []
        }
        """)
        #expect(run(.jsonCompact, pretty!) == source, "排版再压回去要一字不差")
        #expect(run(.jsonPretty, "{坏的") == nil && run(.jsonPretty, "12") == nil)
    }

    @Test func convertsTimeBothWays() {
        #expect(run(.timestamp, "1700000000")?.hasPrefix("2023-11-15 06:13:20（Asia/Shanghai）") == true)
        #expect(run(.timestamp, "1700000000000")?.hasPrefix("2023-11-15 06:13:20") == true)
        #expect(run(.timestamp, "2023-11-15 06:13:20") == "1700000000\n1700000000000")
        #expect(run(.timestamp, "你好") == nil)
    }

    @Test func encodings() {
        #expect(run(.urlEncode, "a b/中") == "a%20b%2F%E4%B8%AD")
        #expect(run(.urlDecode, "a%20b%2F%E4%B8%AD") == "a b/中")
        #expect(run(.base64Encode, "顺手") == "6aG65omL" && run(.base64Decode, "6aG65omL") == "顺手")
        #expect(run(.base64Decode, "eyJhIjoxfQ") == #"{"a":1}"#, "没补等号的也要能解")
        #expect(run(.base64Decode, "不是") == nil)
    }

    @Test func namesAndSpacing() {
        #expect(run(.snakeCase, "parseHTTPResponse code") == "parse_http_response_code")
        #expect(run(.camelCase, "user_login-count") == "userLoginCount")
        #expect(run(.joinLines, "第一行\n第二行\nhello\nworld") == "第一行第二行hello world")
        #expect(run(.spaceCJK, "用Swift写了3个工具") == "用 Swift 写了 3 个工具")
        #expect(run(.tidySpaces, "a   b　c\n\n\n\nd ") == "a b c\n\nd")
        #expect(run(.uniqueLines, "a\nb\na\nb") == "a\nb" && run(.sortLines, "10\n9\n1") == "1\n9\n10")
    }

    @Test func linksAndCounts() {
        #expect(run(.extractLinks, "看 https://a.com/x 和 https://b.com，还有 https://a.com/x") == "https://a.com/x\nhttps://b.com")
        #expect(run(.extractLinks, "没有") == nil)
        #expect(run(.count, "你好 hello world")?.hasPrefix("汉字和假名 2\n西文单词和数字 2\n") == true)
        #expect(TextTransform.allCases.allSatisfy { run($0, "  \n ") == nil })
    }

    @Test func suggestsOnlyWhenObvious() {
        #expect(TextTransform.suggestion(for: #"{"a": 1, "b": 2}"#) == .jsonPretty)
        #expect(TextTransform.suggestion(for: "1700000000") == .timestamp)
        #expect(TextTransform.suggestion(for: "%E4%BD%A0%E5%A5%BD") == .urlDecode)
        #expect(TextTransform.suggestion(for: "一段普通的话") == nil && TextTransform.suggestion(for: "13800138000") == nil, "手机号不是时间戳")
    }
}

@Suite struct SecretTests {
    /// 样例都是按格式现拼的，不是真的密钥。
    private let fake = String(repeating: "aB3", count: 14)

    @Test func recognisesCommonFormats() {
        #expect(SecretDetector.name(for: "sk-ant-" + fake) == "Anthropic 密钥")
        #expect(SecretDetector.name(for: "sk-proj-" + fake) == "OpenAI 密钥")
        #expect(SecretDetector.name(for: "ghp_" + fake) == "GitHub 令牌")
        #expect(SecretDetector.name(for: "普通的一句话，不是密钥，只是稍微长了一点") == nil)
        #expect(SecretDetector.name(for: "https://example.com/" + fake) == nil)
        #expect(SecretDetector.name(for: "看这个 sk-ant-" + fake) == nil, "一段话里夹着的不算")
    }

    @Test func listNeverShowsTheWholeSecret() throws {
        let secret = "sk-ant-" + fake
        let draft = try #require(ClipDraftBuilder.build(items: [[PasteType.string: Data(secret.utf8)]], sourceBundleID: nil))
        #expect(!draft.title.contains(fake) && draft.title.contains("Anthropic 密钥") && draft.text == secret)
    }
}

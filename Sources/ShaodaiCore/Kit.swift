import Foundation

/// 按岗位配好的一套九宫格。只摆动作的位置，不带新动作。
public struct Kit: Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var symbol: String
    /// 三件这一行最常做的事，选的时候给人看。
    public var examples: [String]
    public var base: [Slot: Cell]
    public var groups: [ActionGroup]

    public var layout: GridLayout { GridLayout(base: base, groups: groups, overrides: [Self.edges], kit: id) }

    public static func find(_ id: String?) -> Kit? { all.first { $0.id == id } }

    /// 左手最常用的几格每一套都一样，换了模板手感不变：A 粘贴、S 历史、Z 撤销、C 复制。
    private init(_ id: String, _ title: String, _ symbol: String, _ examples: [String], q: Cell, w: Cell, e: Cell = .group("apple"), d: Cell, x: Cell = .action("screenshot"),
                 groups: [ActionGroup]) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.examples = examples
        base = [.q: q, .w: w, .e: e, .a: .action("paste"), .s: .action("history"), .d: d, .z: .action("undo"), .x: x, .c: .action("copy")]
        self.groups = groups + [Self.system]
    }

    /// 屏幕的角和边单独摆，不跟九宫格走：推到角上就执行「粘贴」没有意义。
    static let edges = GridLayout.Override(scope: LayoutScope(trigger: .corner), cells: [
        .q: .empty, .w: .empty, .e: .action(SystemAction.lock.id), .a: .empty, .d: .empty, .z: .group("apple"), .x: .empty, .c: .action("history"),
    ])

    static let system = group("system", "系统", "power", [
        .q: SystemAction.lock.id, .w: SystemAction.displaySleep.id, .e: SystemAction.sleep.id, .a: SystemAction.keepAwake.id, .d: SystemAction.appearance.id,
        .z: SystemAction.mute.id, .x: SystemAction.muteMicrophone.id, .c: SystemAction.pickColor.id,
    ])
    private static let assistants = group("assistants", "交给助手", "sparkles", [
        .q: "claude-code", .w: "ask-claude", .e: "codex", .a: "claude-code-terminal", .d: "ask-chatgpt", .z: "workbuddy", .x: "explain",
    ])
    private static let apple = group("apple", "记下来", "tray.and.arrow.down", [.q: "calendar", .w: "reminder", .e: "note", .a: "document", .d: "sticky", .x: "secret"])

    public static let all: [Kit] = [
        Kit("general", "通用", "square.grid.3x3", ["交给 Claude、Codex", "搜索和翻译", "记进日历、备忘录"],
            q: .group("assistants"), w: .action("search"), d: .action("translate"), groups: [assistants, apple]),
        Kit("developer", "开发", "chevron.left.forwardslash.chevron.right", ["报错直接交给 Claude Code", "查 GitHub 和文档", "JSON、时间戳当场处理"],
            q: .group("assistants"), w: .group("dev-search"), e: .group("dev-text"), d: .group("dev-code"),
            groups: [assistants, apple,
                     group("dev-search", "查资料", "magnifyingglass", [.q: "search-code", .w: "search", .e: "search-stackoverflow", .a: "search-mdn", .d: "translate"]),
                     group("dev-text", "处理文字", "curlybraces", [.q: "text-jsonPretty", .w: "text-timestamp", .e: "text-urlDecode", .a: "text-base64Decode", .d: "text-camelCase",
                                                                 .z: "text-jsonCompact", .x: "secret", .c: "text-snakeCase"]),
                     group("dev-code", "看代码", "text.magnifyingglass", [.q: "explain-code", .w: "find-bugs", .e: "write-tests", .d: "commit-message", .x: "note"])]),
        Kit("product", "产品", "square.and.pencil", ["零散想法整理成需求", "写验收标准、提取待办", "查竞品和用户反馈"],
            q: .group("assistants"), w: .group("product-search"), d: .group("product-write"),
            groups: [assistants, apple,
                     group("product-search", "查一查", "magnifyingglass", [.q: "search-xiaohongshu", .w: "search", .e: "search-zhihu", .a: "search-weibo", .d: "search-images"]),
                     group("product-write", "写产品", "doc.text", [.q: "requirements", .w: "acceptance", .e: "action-items", .a: "summarise", .d: "button-copy", .z: "polish", .x: "translate", .c: "shorten"])]),
        Kit("design", "设计", "paintpalette", ["找参考图、图标和字体", "写界面文案", "截图识字"],
            q: .group("assistants"), w: .group("design-search"), d: .group("design-copy"),
            groups: [assistants, apple,
                     group("design-search", "找素材", "photo.stack", [.q: "search-huaban", .w: "search-images", .e: "search-figma", .a: "search-iconfont", .d: "search-fonts", .x: "search"]),
                     group("design-copy", "写文案", "textformat", [.q: "button-copy", .w: "shorten", .e: "headline", .a: "translate", .d: "translate-en", .x: "screenshot-text", .c: "text-spaceCJK"])]),
        Kit("media", "运营和新媒体", "megaphone", ["起标题、改成小红书", "查热点和同行", "去换行、数字数"],
            q: .group("media-write"), w: .group("media-search"), d: .group("media-text"), x: .action("screenshot-text"),
            groups: [assistants, apple,
                     group("media-write", "写内容", "square.and.pencil", [.q: "headline", .w: "polish", .e: "social-post", .a: "shorten", .d: "proofread", .x: "ask-claude"]),
                     group("media-search", "找选题", "magnifyingglass", [.q: "search-xiaohongshu", .w: "search", .e: "search-weibo", .a: "search-zhihu", .d: "search-images"]),
                     group("media-text", "整理文字", "text.alignleft", [.q: "text-joinLines", .w: "text-count", .e: "text-spaceCJK", .a: "text-tidySpaces", .d: "text-extractLinks", .x: "translate"])]),
        Kit("office", "办公", "briefcase", ["写回复、改正式、写周报", "消息变成日程和提醒", "图片里的字直接复制"],
            q: .group("office-write"), w: .action("search"), d: .action("translate"), x: .action("screenshot-text"),
            groups: [assistants, apple,
                     group("office-write", "帮我写", "square.and.pencil", [.q: "reply", .w: "formal", .e: "weekly", .a: "shorten", .d: "polish", .z: "action-items", .x: "summarise", .c: "translate-en"])]),
        Kit("study", "学生和研究", "graduationcap", ["查论文、百科和词典", "提炼要点、出题自测", "截图识字"],
            q: .group("assistants"), w: .group("study-search"), d: .group("study-read"), x: .action("screenshot-text"),
            groups: [assistants, apple,
                     group("study-search", "查资料", "magnifyingglass", [.q: "search-scholar", .w: "search", .e: "search-wikipedia", .a: "dictionary-en", .d: "search-zhihu"]),
                     group("study-read", "读懂", "book", [.q: "summarise", .w: "translate", .e: "explain", .a: "quiz", .d: "polish", .x: "text-joinLines"])]),
        Kit("japanese", "学日语", "character.book.closed.ja", ["查词、拆句子、注假名", "改成敬语"],
            q: .group("assistants"), w: .group("japanese-dictionary"), d: .group("japanese-read"), x: .action("screenshot-text"),
            groups: [assistants, apple,
                     group("japanese-dictionary", "查词", "character.book.closed.ja", [.q: "dictionary-moji", .w: "dictionary-jisho", .e: "dictionary-weblio", .d: "search"]),
                     group("japanese-read", "学句子", "text.word.spacing", [.q: "parse-japanese", .w: "furigana", .e: "keigo", .d: "translate", .x: "explain"])]),
    ]

    private static func group(_ id: String, _ title: String, _ symbol: String, _ cells: [Slot: String]) -> ActionGroup {
        ActionGroup(id: id, title: title, symbol: symbol, cells: cells.mapValues(Cell.action))
    }
}

extension GridLayout {
    /// 用户在当前这一套上亲手改过的格子。
    public var editedSlots: [Slot] {
        let original = (Kit.find(kit) ?? Kit.all[0]).base
        return Slot.allCases.filter { (base[$0] ?? .empty) != (original[$0] ?? .empty) }
    }

    /// 换成另一套。`keepsEdits` 时，改过的格子、改过和自建的分组、单独给某个应用改的都留着。
    public func applying(_ kit: Kit, keepsEdits: Bool = true) -> GridLayout {
        var result = kit.layout
        guard keepsEdits else { return result }
        for slot in editedSlots { result.base[slot] = base[slot] ?? .empty }
        result.overrides = overrides
        let shipped = Kit.find(self.kit) ?? Kit.all[0]
        let needed = Set((Array(result.base.values) + overrides.flatMap { Array($0.cells.values) }).compactMap { cell -> String? in
            if case .group(let id) = cell { id } else { nil }
        })
        for group in groups {
            let isEdited = shipped.groups.first { $0.id == group.id } != group
            guard isEdited || needed.contains(group.id) else { continue }
            result.groups.removeAll { $0.id == group.id }
            result.groups.append(group)
        }
        return result
    }
}

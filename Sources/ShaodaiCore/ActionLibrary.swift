import Foundation

/// 内置动作，按用途分组。岗位模板只引用这里的编号，换模板不会增删动作。
public struct ActionShelf: Equatable, Sendable {
    public var title: String
    public var actions: [ActionItem]

    public init(title: String, actions: [ActionItem]) {
        self.title = title
        self.actions = actions
    }

    public static let builtIn: [ActionShelf] = [
        .init(title: "常用", actions: [
            ActionItem(id: "copy", title: "复制", symbol: "doc.on.doc", kind: .copy),
            ActionItem(id: "cut", title: "剪切", symbol: "scissors", kind: .cut),
            ActionItem(id: "paste", title: "粘贴", symbol: "doc.on.clipboard", kind: .paste),
            ActionItem(id: "undo", title: "撤销", symbol: "arrow.uturn.backward", kind: .undo),
            ActionItem(id: "history", title: "剪贴板历史", symbol: "clipboard", kind: .history),
            ActionItem(id: "panel", title: "小面板", symbol: "menubar.rectangle", kind: .panel),
            ActionItem(id: "screenshot", title: "截图", symbol: "camera.viewfinder", kind: .screenshot),
            ActionItem(id: "screenshot-text", title: "截图识字", symbol: "text.viewfinder", kind: .screenshotText),
            ActionItem(id: "open-link", title: "打开链接", symbol: "safari", kind: .openLink),
        ]),
        .init(title: "系统", actions: SystemAction.allCases.map { ActionItem($0) }),
        .init(title: "记下来", actions: [
            ActionItem(id: "calendar", title: "加到日历", symbol: "calendar.badge.plus", kind: .calendar),
            ActionItem(id: "reminder", title: "加到提醒事项", symbol: "checklist", kind: .reminder),
            ActionItem(id: "note", title: "记到备忘录", symbol: "note.text", kind: .note),
            ActionItem(id: "document", title: "新建文稿", symbol: "doc.badge.plus", kind: .document),
            ActionItem(id: "sticky", title: "贴成便笺", symbol: "note", kind: .sticky),
            ActionItem(id: "secret", title: "存进钥匙串", symbol: "key", kind: .secret),
        ]),
        .init(title: "交给助手", actions: [
            ActionItem(id: "ask-claude", title: "问 Claude", symbol: "bubble.left.and.text.bubble.right", kind: .url, template: "https://claude.ai/new?q={text}"),
            ActionItem(id: "ask-chatgpt", title: "问 ChatGPT", symbol: "ellipsis.bubble", kind: .url, template: "https://chatgpt.com/?q={text}"),
            // 参数见 support.claude.com/en/articles/14729294 与 code.claude.com/docs/en/deep-links。都只预填，不会自动发送。
            ActionItem(id: "claude-code", title: "Claude Code", symbol: "chevron.left.forwardslash.chevron.right", kind: .url, template: "claude://code/new?q={text}&folder={folder}"),
            ActionItem(id: "claude-code-terminal", title: "Claude 终端版", symbol: "terminal", kind: .url, template: "claude-cli://open?q={text}&cwd={folder}"),
            // 参数见 developers.openai.com/codex/app/commands，同样只预填。
            ActionItem(id: "codex", title: "Codex", symbol: "curlybraces", kind: .url, template: "codex://new?prompt={text}&path={folder}"),
            // 没有查到公开的链接或命令行入口，只能复制后打开。
            ActionItem(id: "workbuddy", title: "WorkBuddy", symbol: "briefcase", kind: .app, template: "com.tencent.workbuddy.mac"),
        ]),
        .init(title: "读懂", actions: [
            ai("translate", "翻译", "character.bubble", "把内容翻译成简体中文；如果内容本来就是中文，翻译成日语。只输出译文。"),
            ai("translate-en", "翻成英文", "globe.americas", "把内容翻译成自然、地道的英文。只输出译文。"),
            ai("explain", "解释", "lightbulb", "用简体中文简明解释这段内容，先给结论，再补必要的背景。"),
            ai("summarise", "提炼要点", "list.bullet", "用简体中文提炼这段内容的要点，最多 5 条，每条一句话。不补充原文没有的内容。"),
            ai("quiz", "出题自测", "questionmark.circle", "根据这段内容出 3 道简短的自测题，先列题目，再在最后给答案。用简体中文。"),
        ]),
        .init(title: "写作", actions: [
            ai("polish", "润色", "wand.and.stars", "润色这段文字，让它更通顺简洁，保持原意、语气和原来的语言。只输出修改后的文字。"),
            ai("formal", "改正式", "person.crop.square", "把这段话改得正式、得体，适合发给客户或上级。保持原意和原来的语言，不增加承诺。只输出修改后的文字。"),
            ai("shorten", "改短", "arrow.down.right.and.arrow.up.left", "把这段文字压缩到一半以内，保留关键信息、数字和专有名词。只输出结果。"),
            ai("proofread", "找错别字", "text.badge.checkmark", "检查这段文字的错别字、标点和语病。逐条列出「原文 → 改为」，没有问题就回答没有发现问题。"),
            ai("reply", "帮我回复", "arrowshape.turn.up.left", "替我写一条得体的回复，语气自然，两三句话以内，使用对方的语言。不替我答应原文没提到的事。只输出回复。"),
            ai("weekly", "写成周报", "calendar", "把这些零散记录整理成周报：本周完成、进行中、下周计划、需要支持。没有的部分省略，不编造。用简体中文。"),
            ai("headline", "起标题", "textformat", "根据这段内容起 5 个标题，风格各不相同，不夸大、不用感叹号堆砌。每行一个。"),
            ai("social-post", "改成小红书", "heart.text.square", "把这段内容改写成一篇小红书笔记：开头一句抓住注意，正文分短段，结尾给 3 到 5 个话题标签。不编造体验和数据。"),
            ai("button-copy", "写界面文案", "rectangle.and.text.magnifyingglass", "为这段描述写界面文案：标题、说明、主按钮、次按钮。每项给 2 个选择，短、具体、说人话。"),
        ]),
        .init(title: "产品和开发", actions: [
            ai("requirements", "整理成需求", "doc.text", "把这段内容整理成需求说明：背景、目标用户、要解决的问题、范围、不做什么、待确认的问题。只写原文支持的内容，推测要标注。用简体中文。"),
            ai("acceptance", "写验收标准", "checkmark.square", "为这个需求写验收标准，用「当…时，应该…」的句式，覆盖正常、异常和边界情况。用简体中文。"),
            ai("action-items", "提取待办", "checklist.checked", "从这段会议记录或聊天里提取待办：谁、做什么、什么时候。没说清楚的写「未定」，不猜。用简体中文列表。"),
            ai("explain-code", "解释代码", "text.magnifyingglass", "用简体中文解释这段代码或报错：先一句话说它做什么或错在哪，再说关键步骤，最后指出明显的风险。"),
            ai("find-bugs", "找问题", "ladybug", "检查这段代码的错误、边界情况和安全问题，按严重程度列出，每条说明会在什么情况下出错、怎么改。没有问题就直说。用简体中文。"),
            ai("write-tests", "写测试", "testtube.2", "为这段代码写单元测试，使用它所在语言最常见的测试框架，覆盖正常和边界情况。只输出代码。"),
            ai("commit-message", "写提交说明", "arrow.triangle.branch", "根据这段改动写一条提交说明：第一行不超过 50 字说做了什么，空一行后说明为什么。只输出提交说明。"),
        ]),
        .init(title: "学日语", actions: [
            ai("furigana", "注假名", "character.textbox", "给这段日语里的汉字注上平假名，格式为 漢字（かんじ），其余原样保留。只输出结果。"),
            ai("parse-japanese", "拆句子", "text.word.spacing", "拆解这句日语：逐个列出单词、读音、词性、原形和中文意思，再说明用到的语法，最后给整句中文翻译。"),
            ai("keigo", "改成敬语", "person.2", "把这段日语改成适合工作邮件的敬语；如果是中文，先翻成日语再改。给出结果，再用中文说明改了哪里。"),
        ]),
        .init(title: "搜索", actions: [
            web("search", "搜索", "magnifyingglass", "https://www.google.com/search?q={text}"),
            web("search-images", "搜图片", "photo.on.rectangle", "https://cn.bing.com/images/search?q={text}"),
            web("search-code", "搜 GitHub 代码", "chevron.left.forwardslash.chevron.right", "https://github.com/search?type=code&q={text}"),
            web("search-stackoverflow", "Stack Overflow", "square.stack.3d.up", "https://stackoverflow.com/search?q={text}"),
            web("search-mdn", "MDN 文档", "book", "https://developer.mozilla.org/zh-CN/search?q={text}"),
            web("search-xiaohongshu", "小红书", "heart", "https://www.xiaohongshu.com/search_result?keyword={text}"),
            web("search-zhihu", "知乎", "questionmark.bubble", "https://www.zhihu.com/search?type=content&q={text}"),
            web("search-weibo", "微博", "antenna.radiowaves.left.and.right", "https://s.weibo.com/weibo?q={text}"),
            web("search-huaban", "花瓣", "photo.stack", "https://huaban.com/search?q={text}"),
            web("search-iconfont", "Iconfont", "star.square", "https://www.iconfont.cn/search/index?searchType=icon&q={text}"),
            web("search-figma", "Figma 社区", "paintpalette", "https://www.figma.com/community/search?query={text}"),
            web("search-fonts", "Google 字体", "textformat.abc", "https://fonts.google.com/?query={text}"),
            web("search-scholar", "谷歌学术", "graduationcap", "https://scholar.google.com/scholar?q={text}"),
            web("search-wikipedia", "维基百科", "globe", "https://zh.wikipedia.org/w/index.php?search={text}"),
            web("dictionary-en", "英汉词典", "character.book.closed", "https://cn.bing.com/dict/search?q={text}"),
            web("dictionary-moji", "MOJi 辞書", "character.book.closed.ja", "https://www.mojidict.com/searchText/{text}"),
            web("dictionary-jisho", "Jisho", "text.book.closed", "https://jisho.org/search/{text}"),
            web("dictionary-weblio", "Weblio", "books.vertical", "https://www.weblio.jp/content/{text}"),
        ]),
        .init(title: "处理文字（不联网）", actions: TextTransform.allCases.map {
            ActionItem(id: "text-\($0.rawValue)", title: $0.title, symbol: $0.symbol, kind: .transform, template: $0.rawValue)
        }),
    ]

    private static func ai(_ id: String, _ title: String, _ symbol: String, _ prompt: String) -> ActionItem {
        ActionItem(id: id, title: title, symbol: symbol, kind: .ai, template: prompt)
    }

    private static func web(_ id: String, _ title: String, _ symbol: String, _ template: String) -> ActionItem {
        ActionItem(id: id, title: title, symbol: symbol, kind: .url, template: template)
    }
}

extension ActionItem {
    public static let defaults: [ActionItem] = ActionShelf.builtIn.flatMap(\.actions)
}

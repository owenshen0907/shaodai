import Foundation

/// 一个动作。整份配置存成 JSON，方便手改和备份。
public struct ActionItem: Codable, Identifiable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case copy, cut, paste, undo
        /// 打开剪贴板历史。
        case history
        case openLink
        /// 用 `template` 拼网址再打开，`{text}` 换成内容，`{folder}` 换成 `folder`。
        case url
        /// 把 `template` 当提示词，连同内容发给已配置的模型。
        case ai
        /// 写进系统自带的日历、提醒事项、备忘录。
        case calendar, reminder, note
        /// 用系统自带的文本编辑、便笺新建一份，不经过文件。
        case document, sticky
        /// 打开菜单栏上的小面板。
        case panel
        /// 运行名叫 `template` 的快捷指令，内容作为输入。
        case shortcut
        /// 复制内容，再打开 Bundle ID 为 `template` 的应用。给没有公开接口的应用用。
        case app
        /// 选窗口或框一块，标注后复制、保存；第二个直接把图里的字认出来。
        case screenshot, screenshotText
        /// 本机处理文字，`template` 是 `TextTransform` 的名字。
        case transform
        /// 存进钥匙串，并从历史里删掉。
        case secret
        /// 锁屏、睡眠一类，`template` 是 `SystemAction` 的名字。
        case system

        /// 能让用户改内容的动作；其余的行为写死在应用里。
        public var isEditable: Bool { [.url, .ai, .shortcut, .app].contains(self) }
        /// 直接写进系统自带的应用。
        public var createsNatively: Bool { [.calendar, .reminder, .note, .document, .sticky].contains(self) }
        /// 需要一段内容才能执行。其余的直接作用于前台应用。
        public var needsContent: Bool { ![.copy, .cut, .paste, .undo, .history, .panel, .screenshot, .screenshotText, .system].contains(self) }
    }

    public var id: String
    public var title: String
    public var symbol: String
    public var kind: Kind
    public var template: String
    public var enabled: Bool
    /// 编程助手打开时用的项目文件夹（绝对路径）。
    public var folder: String?

    public init(id: String = UUID().uuidString, title: String, symbol: String, kind: Kind,
                template: String = "", enabled: Bool = true, folder: String? = nil) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.kind = kind
        self.template = template
        self.enabled = enabled
        self.folder = folder
    }

    public var usesFolder: Bool { kind == .url && template.contains("{folder}") }

    /// 用一句话说清楚内容会去哪里。安装扩展和外发确认时给用户看。
    public var destination: String {
        switch kind {
        case .copy, .cut, .paste, .undo: "只在当前应用里操作"
        case .history: "打开「捎带」自己的历史"
        case .openLink: "在浏览器打开选中的网址"
        case .url:
            if let url = URL(string: template.prefix { $0 != "{" && $0 != "?" }.description), let scheme = url.scheme {
                scheme == "http" || scheme == "https" ? "内容放进网址，发到 \(url.host ?? scheme)" : "交给能打开 \(scheme):// 的应用"
            } else { "网址不完整" }
        case .ai: "内容发给你设置的 AI 服务"
        case .calendar: "写进系统日历"
        case .reminder: "写进系统提醒事项"
        case .note: "写进系统备忘录"
        case .document: "在「文本编辑」里新建一份文稿"
        case .sticky: "在桌面贴一张系统便笺"
        case .panel: "打开「捎带」的小面板"
        case .shortcut: "内容交给快捷指令「\(template)」"
        case .app: "复制内容并打开应用 \(template)"
        case .screenshot: "选窗口或框一块，标注后复制或保存"
        case .screenshotText: "选窗口或框一块，在本机认出文字并复制"
        case .transform: "在本机处理，不联网"
        case .secret: "只存进这台电脑的钥匙串"
        case .system: system?.detail ?? "这个版本里没有的系统动作"
        }
    }
}

/// 选中内容所处的环境，决定哪些动作该出现。
public struct SelectionContext: Equatable, Sendable {
    public var text: String
    public var isEditable: Bool
    public var clipboardHasContent: Bool

    public init(text: String, isEditable: Bool, clipboardHasContent: Bool) {
        self.text = text
        self.isEditable = isEditable
        self.clipboardHasContent = clipboardHasContent
    }
}

public enum ActionFilter {
    public static func visible(_ actions: [ActionItem], in context: SelectionContext) -> [ActionItem] {
        actions.filter { action in
            switch action.kind {
            // 这些与选中的文字无关，工具条上不占位置。
            case .undo, .history, .panel, .screenshot, .screenshotText, .system: return false
            case .copy, .url, .ai, .calendar, .reminder, .note, .document, .sticky, .shortcut, .app, .secret: return true
            case .transform: return TextTransform(rawValue: action.template)?.apply(to: context.text) != nil
            case .cut: return context.isEditable
            case .paste: return context.isEditable && context.clipboardHasContent
            case .openLink: return LinkDetector.singleLink(in: context.text) != nil
            }
        }
    }
}

public enum LinkDetector {
    /// 整段文字就是一个网址时才返回，避免一大段话里带个链接也冒出「打开链接」。
    public static func singleLink(in text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf16.count <= 4096,
              let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        else { return nil }
        let full = NSRange(trimmed.startIndex..., in: trimmed)
        guard let match = detector.firstMatch(in: trimmed, range: full), match.range == full,
              let url = match.url, let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https"
        else { return nil }
        return url
    }
}

public enum URLTemplate {
    public enum Expansion: Equatable, Sendable {
        case ready(URL)
        /// 内容太长塞不进网址：打开不带内容的页面，由调用方把文字放进剪贴板。
        case tooLong(URL)
        case invalid
    }

    /// 浏览器和服务端普遍能接受的保守上限，按编码后的字节算。
    public static let maxLength = 6000
    /// 应用链接按原文字数算：Claude Code 终端版的上限是 5000 字，其余更宽或没写明，统一取最小的。
    public static let maxAppCharacters = 5000
    static let blockedSchemes: Set<String> = ["file", "javascript", "data"]
    /// 应用链接的提示词留空时，有的应用不会打开新会话。
    static let pasteHint = "内容较长，我粘贴在下面："

    public static func expand(_ template: String, text: String, folder: String? = nil) -> Expansion {
        let base = fillFolder(template.trimmingCharacters(in: .whitespacesAndNewlines), folder)
        guard let empty = url(from: base.replacingOccurrences(of: "{text}", with: "")) else { return .invalid }
        let isWeb = ["http", "https"].contains(empty.scheme?.lowercased())
        let content = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let encoded = encode(content), let hint = encode(pasteHint) else { return .invalid }
        let full = base.replacingOccurrences(of: "{text}", with: encoded)
        guard isWeb ? full.utf8.count <= maxLength : content.count <= maxAppCharacters else {
            return .tooLong(isWeb ? empty : url(from: base.replacingOccurrences(of: "{text}", with: hint)) ?? empty)
        }
        guard let result = url(from: full) else { return .invalid }
        return .ready(result)
    }

    private static func encode(_ value: String) -> String? {
        value.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn:
            "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"))
    }

    /// 没设文件夹就连参数一起去掉，不给对方留一个空路径。
    private static func fillFolder(_ template: String, _ folder: String?) -> String {
        guard template.contains("{folder}") else { return template }
        if let folder, folder.hasPrefix("/"), let path = encode(folder) { return template.replacingOccurrences(of: "{folder}", with: path) }
        guard let mark = template.firstIndex(of: "?") else { return template.replacingOccurrences(of: "{folder}", with: "") }
        let query = template[template.index(after: mark)...].split(separator: "&").filter { !$0.contains("{folder}") }.joined(separator: "&")
        return String(template[..<mark]) + (query.isEmpty ? "" : "?" + query)
    }

    public static func isValid(_ template: String) -> Bool {
        if case .ready = expand(template, text: "x") { return true }
        return false
    }

    private static func url(from string: String) -> URL? {
        guard let url = URL(string: string), let scheme = url.scheme?.lowercased(),
              !blockedSchemes.contains(scheme) else { return nil }
        if scheme == "http" || scheme == "https" { guard url.host?.isEmpty == false else { return nil } }
        return url
    }
}

/// 动作库的读写。文件坏了就保留原件、退回默认，不静默覆盖用户改过的内容。
public struct ActionStore: Sendable {
    public let fileURL: URL
    /// 0.1.0 的配置。新版只读它一次，不改动，退回旧版还能用。
    private let legacyURL: URL?
    public init(fileURL: URL, legacyURL: URL? = nil) {
        self.fileURL = fileURL
        self.legacyURL = legacyURL
    }

    public func load() -> [ActionItem] {
        let items: [ActionItem]? = JSONFile.load(from: fileURL) ?? legacyURL.flatMap { JSONFile.load(from: $0) }
        guard let items else { return ActionItem.defaults }
        // 新版本增加的内置动作补在后面，用户改过的保持原样。
        let known = Set(items.map(\.id))
        return items + ActionItem.defaults.filter { !known.contains($0.id) }
    }

    public func save(_ items: [ActionItem]) throws { try JSONFile.save(items, to: fileURL) }
}

enum JSONFile {
    /// 不存在返回 nil；读不懂时把原件备份成 `.broken.json` 再返回 nil。
    static func load<Value: Decodable>(from url: URL) -> Value? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        if let value = try? JSONDecoder().decode(Value.self, from: data) { return value }
        let backup = url.deletingPathExtension().appendingPathExtension("broken.json")
        try? FileManager.default.removeItem(at: backup)
        try? FileManager.default.copyItem(at: url, to: backup)
        return nil
    }

    static func save(_ value: some Encodable, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(value).write(to: url, options: .atomic)
    }
}

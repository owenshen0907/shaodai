import Foundation

/// 别人写的动作包。只是一份声明，不带代码：能做的事限于打开网址、交给 AI、运行快捷指令、打开应用。
public struct ActionExtension: Codable, Identifiable, Equatable, Sendable {
    public struct Item: Codable, Equatable, Sendable {
        public var id: String
        public var title: String
        public var symbol: String
        public var kind: ActionItem.Kind
        public var template: String
    }

    public var format: Int
    public var id: String
    public var name: String
    public var version: String
    public var author: String
    public var homepage: String?
    public var summary: String?
    public var actions: [Item]

    public static let currentFormat = 1
    static let allowedKinds: Set<ActionItem.Kind> = [.url, .ai, .shortcut, .app]

    /// 布局里引用扩展动作时用的编号，和内置、自建的动作不会重名。
    public func actionID(_ item: Item) -> String { "ext:\(id)/\(item.id)" }

    public var items: [ActionItem] {
        actions.map { ActionItem(id: actionID($0), title: $0.title, symbol: $0.symbol, kind: $0.kind, template: $0.template) }
    }

    public struct Problem: Error, Equatable, CustomStringConvertible, LocalizedError {
        public let description: String
        public var errorDescription: String? { description }
    }

    static let maxFileBytes = 256 * 1024

    /// 读取并检查。任何一处不对就整个拒绝，说明是哪里。
    public static func parse(_ data: Data) throws -> ActionExtension {
        func fail(_ message: String) -> Problem { Problem(description: message) }
        guard data.count <= maxFileBytes else { throw fail("文件太大，扩展不应超过 256 KB") }
        struct Header: Decodable { var format: Int }
        guard let header = try? JSONDecoder().decode(Header.self, from: data) else { throw fail("这不是「捎带」的扩展文件") }
        guard header.format == currentFormat else { throw fail("扩展格式是第 \(header.format) 版，当前只认识第 \(currentFormat) 版") }
        guard let value = try? JSONDecoder().decode(ActionExtension.self, from: data) else { throw fail("扩展文件缺少必要的字段，或动作类型不认识") }

        guard value.id.range(of: "^[a-z0-9]+([.-][a-z0-9]+)+$", options: .regularExpression) != nil, value.id.count <= 80 else {
            throw fail("扩展编号要像 com.example.tool，只用小写字母、数字、点和横线")
        }
        guard isLabel(value.name, 40), isLabel(value.author, 40) else { throw fail("扩展名称和作者要填，最多 40 个字，不能换行") }
        if let homepage = value.homepage {
            guard let url = URL(string: homepage), url.scheme == "https", url.host?.isEmpty == false else { throw fail("主页要用 https 网址") }
        }
        guard (1...30).contains(value.actions.count) else { throw fail("一个扩展要有 1 到 30 个动作") }
        guard Set(value.actions.map(\.id)).count == value.actions.count else { throw fail("动作编号重复") }
        for item in value.actions {
            guard item.id.range(of: "^[a-z0-9-]{1,40}$", options: .regularExpression) != nil else { throw fail("动作编号只用小写字母、数字和横线") }
            guard isLabel(item.title, 20) else { throw fail("动作名称要填，最多 20 个字，不能换行") }
            guard allowedKinds.contains(item.kind) else { throw fail("「\(item.title)」的类型不能由扩展提供") }
            guard !item.template.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, item.template.count <= 4000 else { throw fail("「\(item.title)」的内容是空的或太长") }
            if item.kind == .url, !URLTemplate.isValid(item.template) { throw fail("「\(item.title)」的网址不能用") }
            // 明文网址会把选中的内容暴露在网络上。
            if item.kind == .url, item.template.lowercased().hasPrefix("http://") { throw fail("「\(item.title)」要用 https 网址") }
        }
        return value
    }

    private static func isLabel(_ text: String, _ limit: Int) -> Bool {
        !text.trimmingCharacters(in: .whitespaces).isEmpty && text.count <= limit
            && text.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0) }
    }
}

public struct ExtensionStore: Sendable {
    public let directory: URL
    public init(directory: URL) { self.directory = directory }

    /// 目录里被手改坏的文件会跳过，不影响其他扩展。
    public func load() -> [ActionExtension] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? ActionExtension.parse(Data(contentsOf: $0)) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public func install(_ item: ActionExtension) throws { try JSONFile.save(item, to: file(item.id)) }

    public func remove(_ id: String) throws { try FileManager.default.removeItem(at: file(id)) }

    private func file(_ id: String) -> URL { directory.appendingPathComponent("\(id).json") }
}

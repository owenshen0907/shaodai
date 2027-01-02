import Foundation
import UniformTypeIdentifiers

/// 命令行 `shaodai` 的全部行为，格式见 `docs/cli.md`。只读历史，唯一会写的是 `image --out` 指定的新文件。
/// 报错只说哪个参数不对，不带参数的内容：里面可能是搜的词。
public struct ShareCommand {
    /// 输出格式的版本。以后只加字段；改了已有字段的意思才加一。
    public static let format = 1

    /// 运行环境都从外面给，测试才不会碰到真实的历史和设置。
    public struct Host {
        public var settings: ShareSettings
        public var directory: URL
        /// 历史的密钥从哪里拿。正式的命令行只认钥匙串里给它的那一份，用户关掉开关时那一份就没了。
        public var keys: HistoryKeySource
        public var appVersion: String
        public var appBuild: String?
        public var appName: (String) -> String?
        public var timeZone: TimeZone
        /// 历史库被占着时最多等多少毫秒。
        public var patience: Int32
        public init(settings: ShareSettings, directory: URL, keys: HistoryKeySource, appVersion: String, appBuild: String? = nil, timeZone: TimeZone = .current, patience: Int32 = 2000, appName: @escaping (String) -> String? = { _ in nil }) {
            self.settings = settings
            self.directory = directory
            self.keys = keys
            self.appVersion = appVersion
            self.appBuild = appBuild
            self.timeZone = timeZone
            self.patience = patience
            self.appName = appName
        }
    }

    public struct Output: Equatable, Sendable {
        public var status: Int32
        public var stdout = Data()
        public var stderr = Data()
    }

    enum Failure: String, Error, CaseIterable {
        case badArgs = "bad-args", off, notFound = "not-found", notAllowed = "not-allowed", busy, exists, unavailable, failed
        /// 1 留给没料到的情况。
        var status: Int32 { Int32(Self.allCases.firstIndex(of: self)!) + 2 }
    }

    private struct Problem: Error {
        let failure: Failure
        let message: String
        init(_ failure: Failure, _ message: String) { self.failure = failure; self.message = message }
    }

    private static let usage = [
        "shaodai status --json",
        "shaodai clips list --json [--since 时间] [--until 时间] [--kind text|link|image|file] [--app 应用标识] [--query 词] [--limit 1-500] [--cursor 位置]",
        "shaodai clips show <id> --json",
        "shaodai clips image <id> --out <文件.png 或 .jpg>",
    ]

    private let host: Host

    public static func run(_ arguments: [String], host: Host) -> Output {
        do {
            return Output(status: 0, stdout: try ShareCommand(host: host).answer(arguments))
        } catch {
            let problem = switch error {
            case let problem as Problem: problem
            case let error as StoreError where error.isBusy: Problem(.busy, "剪贴板历史正被占用，稍后再试")
            case is StoreError: Problem(.unavailable, "剪贴板历史读不了。先打开一次「捎带」，或把它更新到最新版；系统问要不要让 shaodai 用钥匙串里的密钥时要点允许；还不行，就在设置里把这个开关关掉再打开一次")
            default: Problem(.failed, "没有做成")
            }
            let body = try? encode(["error": ["code": problem.failure.rawValue, "message": problem.message]])
            return Output(status: problem.failure.status, stderr: body ?? Data())
        }
    }

    private func answer(_ arguments: [String]) throws -> Data {
        switch arguments.first {
        case "status":
            _ = try Options(arguments.dropFirst(), allowed: [], positional: 0, offset: 1)
            return try status()
        case "help", "--help", "-h": return try Self.encode(Help(usage: Self.usage))
        case "clips": break
        default: throw Problem(.badArgs, "用法：" + Self.usage.joined(separator: "；"))
        }
        let rest = arguments.dropFirst(2)
        switch arguments.dropFirst().first {
        case "list": return try list(Options(rest, allowed: ["--since", "--until", "--kind", "--app", "--query", "--limit", "--cursor"], positional: 0, offset: 2))
        case "show": return try show(Options(rest, allowed: [], positional: 1, offset: 2))
        case "image": return try image(Options(rest, allowed: ["--out"], positional: 1, offset: 2))
        default: throw Problem(.badArgs, "clips 后面只能是 list、show 或 image")
        }
    }

    // MARK: 参数

    private struct Options {
        private(set) var values: [String: String] = [:]
        private(set) var positional: [String] = []

        init(_ arguments: ArraySlice<String>, allowed: Set<String>, positional count: Int, offset: Int) throws {
            let list = Array(arguments)
            var index = 0
            while index < list.count {
                let item = list[index]
                index += 1
                if item == "--json" { continue }
                if allowed.contains(item) {
                    guard index < list.count else { throw Problem(.badArgs, "\(item) 后面少了内容") }
                    guard values.updateValue(list[index], forKey: item) == nil else { throw Problem(.badArgs, "\(item) 只能写一次") }
                    index += 1
                } else if !item.hasPrefix("-"), positional.count < count {
                    positional.append(item)
                } else {
                    throw Problem(.badArgs, "第 \(offset + index) 个参数不认识。内容里有空格时要加引号")
                }
            }
            guard positional.count == count else { throw Problem(.badArgs, "要写明是哪一条的 id") }
        }

        func id() throws -> Int64 {
            guard let id = Int64(positional[0]), id > 0 else { throw Problem(.badArgs, "id 要是 list 给出的数字") }
            return id
        }
    }

    /// 2026-12-26、2026-12-26T09:30、2026-12-26T09:30:00+09:00。没写时区就按这台电脑的。
    private func date(_ value: String?, _ name: String) throws -> Date? {
        guard let value else { return nil }
        guard let match = value.wholeMatch(of: /(\d{4}-\d{2}-\d{2})(?:[T ](\d{2}:\d{2})(?::(\d{2})(\.\d{1,9})?)?(Z|[+-]\d{2}:?\d{2})?)?/) else { throw Problem(.badArgs, "\(name) 看不懂，写成 2026-12-26 或 2026-12-26T09:30:00+09:00") }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = host.timeZone
        formatter.isLenient = false
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss" + (match.5 == nil ? "" : "XXXXX")
        let zone = match.5.map { $0 == "Z" || $0.contains(":") ? String($0) : "\($0.prefix(3)):\($0.suffix(2))" } ?? ""
        guard let date = formatter.date(from: "\(match.1) \(match.2 ?? "00:00"):\(match.3 ?? "00")\(zone)") else { throw Problem(.badArgs, "\(name) 不是一个真实的时间") }
        return date.addingTimeInterval(match.4.flatMap { Double("0\($0)") } ?? 0)
    }

    // MARK: 四个命令

    /// 先看开关。关着时历史库和密钥都不碰。
    private func reader() throws -> ShareReader {
        guard host.settings.isEnabled else { throw Problem(.off, "没有打开。要由用户自己在「捎带」的设置 → 剪贴板里打开「让这台电脑上别的软件读剪贴板历史」") }
        return try ShareReader(directory: host.directory, blockedApps: host.settings.blockedApps, keys: host.keys.readOnly, patience: host.patience)
    }

    private func status() throws -> Data {
        var status = Status(appVersion: host.appVersion, appBuild: host.appBuild, sharing: host.settings.isEnabled)
        if host.settings.isEnabled {
            var count = 0, oldest = Date.distantFuture, newest = Date.distantPast
            status.withheld = try reader().scan { clip in
                count += 1
                oldest = min(oldest, clip.usedAt)
                newest = max(newest, clip.usedAt)
            }
            status.count = count
            if count > 0 { (status.oldest, status.newest) = (stamp(oldest), stamp(newest)) }
        }
        return try Self.encode(status)
    }

    private func list(_ options: Options) throws -> Data {
        let values = options.values
        let since = try date(values["--since"], "--since"), until = try date(values["--until"], "--until")
        let kind = try values["--kind"].map { value -> ClipKind in
            guard let kind = ClipKind(rawValue: value) else { throw Problem(.badArgs, "--kind 只能是 text、link、image 或 file") }
            return kind
        }
        guard let limit = values["--limit"].map(Int.init) ?? 100, (1...500).contains(limit) else { throw Problem(.badArgs, "--limit 要在 1 到 500 之间") }
        let start = try values["--cursor"].map { value -> Position in
            guard let position = Position(value) else { throw Problem(.badArgs, "--cursor 要原样用上一页给的 nextCursor") }
            return position
        }
        let app = values["--app"]?.lowercased(), words = (values["--query"] ?? "").split(whereSeparator: \.isWhitespace).map(String.init)

        // 只留这一页要用的，历史再多也不会都堆在内存里。
        var page: [SharedClip] = []
        func trim() {
            page.sort { Position($0) > Position($1) }
            page.removeLast(max(0, page.count - limit - 1))
        }
        // 不给的条数不跟着筛选变。不然换着词和应用去试，就能猜出不给的是什么。
        let withheld = try reader().scan { clip in
            if let since, clip.usedAt < since { return }
            if let until, clip.usedAt >= until { return }
            if let kind, clip.kind != kind { return }
            if let app, clip.app.lowercased() != app { return }
            if let start, Position(clip) >= start { return }
            guard words.allSatisfy({ clip.text.range(of: $0, options: .caseInsensitive) != nil }) else { return }
            page.append(clip)
            if page.count >= (limit + 1) * 2 { trim() }
        }
        trim()
        let hasMore = page.count > limit
        page.removeLast(max(0, page.count - limit))
        return try Self.encode(List(clips: page.map { item($0) }, nextCursor: hasMore ? page.last.map { Position($0).description } : nil, withheld: withheld))
    }

    private func find(_ id: Int64, in reader: ShareReader) throws -> SharedClip {
        switch try reader.clip(id) {
        case .missing: throw Problem(.notFound, "没有这一条，可能已经删掉或过期清理了")
        case .withheld: throw Problem(.notAllowed, "这一条不给别的软件看")
        case .clip(let clip): return clip
        }
    }

    private func show(_ options: Options) throws -> Data {
        let id = try options.id(), clip = try find(id, in: reader())
        var item = item(clip, isWhole: true)
        if clip.kind == .text || clip.kind == .link {
            let text = Self.prefix(clip.text, ShareReader.maxText)
            item.text = text
            item.truncated = clip.characters > ShareReader.maxText
        }
        return try Self.encode(Show(clip: item))
    }

    private func image(_ options: Options) throws -> Data {
        let id = try options.id()
        guard let path = options.values["--out"], !path.isEmpty else { throw Problem(.badArgs, "要用 --out 写明存到哪个文件") }
        let file = URL(fileURLWithPath: path)
        let types: [String: (name: String, type: UTType)] = ["png": ("png", .png), "jpg": ("jpg", .jpeg), "jpeg": ("jpg", .jpeg)]
        guard let format = types[file.pathExtension.lowercased()] else { throw Problem(.badArgs, "--out 的文件名要以 .png 或 .jpg 结尾") }
        let reader = try reader(), clip = try find(id, in: reader)
        guard clip.kind == .image else { throw Problem(.badArgs, "这一条不是图片") }
        guard let stored = try reader.image(id) else { throw Problem(.notFound, "这张图的数据已经不在了") }
        guard let data = ImageCodec.exported(stored, as: format.type), let size = ImageCodec.pixelSize(of: data) else { throw Problem(.failed, "这张图转换不了") }
        try Self.create(file, with: data)
        return try Self.encode(Image(id: id, file: file.path, format: format.name, width: Int(size.width), height: Int(size.height), bytes: data.count, reduced: clip.isReduced))
    }

    /// 只新建，不覆盖，也不顺着替身写到别处。内容可能是隐私的，只给本人读。
    private static func create(_ file: URL, with data: Data) throws {
        let handle = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard handle >= 0 else {
            if errno == EEXIST { throw Problem(.exists, "目标文件已经在了，不会覆盖") }
            throw Problem(.failed, "目标文件建不了，看看文件夹在不在、能不能写")
        }
        do {
            let output = FileHandle(fileDescriptor: handle, closeOnDealloc: true)
            try output.write(contentsOf: data)
            try output.close()
        } catch {
            unlink(file.path)
            throw Problem(.failed, "没有写完，已经删掉写了一半的文件")
        }
    }

    // MARK: 格式

    /// 从新到旧排的位置：先比时间，再比 id。
    private struct Position: Comparable, CustomStringConvertible {
        let time: Double
        let id: Int64
        init(_ clip: SharedClip) { (time, id) = (clip.usedAt.timeIntervalSince1970, clip.id) }
        init?(_ text: String) {
            let parts = text.split(separator: "-", omittingEmptySubsequences: false)
            guard parts.count == 2, let bits = UInt64(parts[0], radix: 16), let id = Int64(parts[1]), Double(bitPattern: bits).isFinite else { return nil }
            (time, self.id) = (Double(bitPattern: bits), id)
        }
        var description: String { "\(String(time.bitPattern, radix: 16))-\(id)" }
        static func < (a: Position, b: Position) -> Bool { (a.time, a.id) < (b.time, b.id) }
    }

    private struct Help: Encodable { var version = ShareCommand.format; let usage: [String] }
    private struct Status: Encodable {
        var version = ShareCommand.format
        let appVersion: String
        let appBuild: String?
        let sharing: Bool
        var count: Int?, withheld: Int?
        var oldest: String?, newest: String?
    }
    private struct List: Encodable { var version = ShareCommand.format; let clips: [Item]; let nextCursor: String?; let withheld: Int }
    private struct Show: Encodable { var version = ShareCommand.format; let clip: Item }
    private struct Image: Encodable {
        var version = ShareCommand.format
        let id: Int64
        let file: String, format: String
        let width: Int, height: Int, bytes: Int
        let reduced: Bool
    }
    private struct App: Encodable { let id: String, name: String }
    private struct Item: Encodable {
        let id: Int64
        let kind: String, usedAt: String
        let app: App
        let pinned: Bool
        var bytes: Int?
        var characters: Int?, preview: String?, text: String?, truncated: Bool?
        var width: Int?, height: Int?, original: Bool?
        var files: [String]?, fileCount: Int?
    }

    private func item(_ clip: SharedClip, isWhole: Bool = false) -> Item {
        var item = Item(id: clip.id, kind: clip.kind.rawValue, usedAt: stamp(clip.usedAt), app: App(id: clip.app, name: host.appName(clip.app) ?? clip.app), pinned: clip.isPinned)
        switch clip.kind {
        case .text, .link:
            item.bytes = clip.bytes
            item.characters = clip.characters
            if !isWhole { item.preview = Self.prefix(clip.text, 200) }
        case .image:
            item.bytes = clip.bytes
            item.width = clip.pixels?.width
            item.height = clip.pixels?.height
            item.original = !clip.isReduced
        case .file:
            // 历史里只记了文件在哪，没有内容。字节数只反映路径多长，不给；也不去看文件还在不在，免得系统弹窗问权限。
            let files = clip.files
            item.fileCount = files.count
            item.files = isWhole ? files : Array(files.prefix(20))
        }
        return item
    }

    /// 前面这么多个码位，不把一个表情切成两半。
    private static func prefix(_ text: String, _ count: Int) -> String {
        guard let end = text.unicodeScalars.index(text.startIndex, offsetBy: count, limitedBy: text.endIndex), end < text.endIndex else { return text }
        return String(text[..<text.rangeOfComposedCharacterSequence(at: end).lowerBound])
    }

    private func stamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = host.timeZone
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    private static func encode(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value) + Data("\n".utf8)
    }
}

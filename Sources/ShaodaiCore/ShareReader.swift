import Foundation

/// 给别的软件看的一条，已经判断过能给。
struct SharedClip: Sendable {
    let id: Int64
    let kind: ClipKind
    let usedAt: Date
    let app: String
    let isPinned: Bool
    let bytes: Int
    let pixels: (width: Int, height: Int)?
    let isReduced: Bool
    /// 文字、链接的前面一段；文件只有名字。
    let text: String
    /// 一共多少字，和 Python 的 `len` 一样按 Unicode 码位数。
    var characters: Int
    var files: [String] { kind == .file ? text.components(separatedBy: "\n") : [] }
}

/// 只读地看剪贴板历史，和应用互不打扰：不建表、不改库；分小批读，不长时间占着，不然应用清理时要等。
///
/// 库里是密文，密钥由外面给。命令行拿到的是用户打开开关时才放进钥匙串的那一份，开关关着就没有。
final class ShareReader {
    /// 最多给出去这么多字。
    static let maxText = 200_000
    /// 判断时多看一点，免得刚好截在一串密钥中间。
    private static let judged = maxText + 8192
    /// 这么多字在密文里最多占几块：一个字最多 4 个字节。只读、只解这几块。
    private static let headChunks = (judged * 4 + HistoryKey.chunk - 1) / HistoryKey.chunk
    private static let head = 1 + headChunks * (HistoryKey.chunk + HistoryKey.overhead)
    private static let batch = 64
    private static let columns = """
        id,kind,source,apps,used_at,pinned,bytes,width,height,substr(text,1,\(head)),length(text),
        (SELECT original_bytes FROM clip_reduced WHERE clip_id=clip.id)
        """

    private let db: Database?
    private let key: HistoryKey?
    private let rules: ShareGuard

    /// 还没有历史库时当成空的，密钥也不去取。
    init(directory: URL, blockedApps: Set<String>, keys: HistoryKeySource, patience: Int32 = 2000) throws {
        rules = ShareGuard(blockedApps: blockedApps)
        let file = directory.appendingPathComponent(ClipStore.fileName)
        guard FileManager.default.fileExists(atPath: file.path) else { (db, key) = (nil, nil); return }
        let db = try Database(path: file.path, isReadOnly: true, patience: patience)
        try db.execute("PRAGMA query_only=ON")
        // 旧版留下的明文库不在这里读：等应用把它换成加密的。
        guard try db.userVersion() == ClipStore.schema else { throw StoreError(description: "历史库的版本不认识") }
        guard let key = try keys.read() else { throw StoreError(description: "没有拿到历史的密钥") }
        guard try db.query("SELECT value FROM vault WHERE name='check'", [], { $0.blob(0) }).first == key.check else { throw StoreError(description: "密钥和这份历史对不上") }
        (self.db, self.key) = (db, key)
    }

    /// 从库里读出来、还没解开的一行。
    private struct Raw: Sendable {
        let id: Int64
        let kind: String
        let source: Data, apps: Data
        let usedAt: Double
        let isPinned: Bool
        let bytes: Int
        let pixels: (width: Int, height: Int)?
        /// 正文密文开头的一段，和整段密文多长。
        let text: Data
        let total: Int
        let isReduced: Bool

        init(_ row: SQLRow) {
            id = row.int64(0)
            kind = row.text(1) ?? ""
            (source, apps) = (row.blob(2), row.blob(3))
            usedAt = row.double(4)
            isPinned = row.int(5) != 0
            bytes = row.int(6)
            pixels = row.isNull(7) ? nil : (row.int(7), row.int(8))
            (text, total) = (row.blob(9), row.int(10))
            isReduced = row.int(11) > 0
        }

        /// 正文比读出来的那一段长，一共多少字要另外数。
        var isLong: Bool { total > text.count }
    }

    /// 有几个码位：数不是「接着上一个字节」的字节。
    private static func scalars(_ text: Data) -> Int {
        text.withUnsafeBytes { bytes in bytes.reduce(into: 0) { count, byte in if byte & 0xC0 != 0x80 { count += 1 } } }
    }

    /// 解开，再判断给不给。解不开的和不该给的一样不给，也不说是哪一种。
    private static func judge(_ raw: Raw, _ key: HistoryKey, _ rules: ShareGuard) -> SharedClip? {
        // 不认识的种类可能是以后的版本加的，说不清是什么，就不给。
        guard let kind = ClipKind(rawValue: raw.kind),
              let source = try? key.open(raw.source, context: Sealed.source(raw.id)),
              let joined = try? key.open(raw.apps, context: Sealed.apps(raw.id)),
              let head = try? key.open(raw.text, total: raw.total, context: Sealed.text(raw.id, raw.kind)) else { return nil }
        let app = String(decoding: source, as: UTF8.self)
        let apps = ClipStore.apps(String(decoding: joined, as: UTF8.self)).union([app])
        var text = String(decoding: head, as: UTF8.self)
        // 字节数不超过的，字数更不会超过，不用数。
        if head.count > judged { text = String(String.UnicodeScalarView(text.unicodeScalars.prefix(judged))) }
        let shown = kind == .file ? names(text) : text
        guard !rules.withholds(apps: apps, text: shown, kind: kind) else { return nil }
        return SharedClip(
            id: raw.id, kind: kind, usedAt: Date(timeIntervalSince1970: raw.usedAt), app: app, isPinned: raw.isPinned, bytes: raw.bytes,
            pixels: raw.pixels, isReduced: raw.isReduced, text: shown, characters: kind == .file ? shown.unicodeScalars.count : scalars(head))
    }

    /// 很长的正文一共多少字：后面的也一块块解开数完，不留在内存里。
    private func characters(of raw: Raw) throws -> Int {
        guard let db, let key, let layout = HistoryKey.layout(raw.total) else { throw HistoryKey.unreadable }
        return try db.withBlob("clip", "text", rowID: raw.id) { blob in
            guard blob.count == raw.total else { throw HistoryKey.unreadable }
            var count = 0
            for index in 0..<layout.chunks {
                count += Self.scalars(try key.open(chunk: blob.read(HistoryKey.range(ofChunk: index, total: raw.total)), index: index, of: layout.chunks, context: Sealed.text(raw.id, raw.kind)))
            }
            return count
        }
    }

    private func finished(_ clip: SharedClip, _ raw: Raw) -> SharedClip? {
        guard raw.isLong, clip.kind != .file else { return clip }
        guard let count = try? characters(of: raw) else { return nil }
        var clip = clip
        clip.characters = count
        return clip
    }

    /// 库里存的是完整路径，一行一个。文件夹名字里可能有换行，不是「/」开头的都算上一行的。
    private static func names(_ paths: String) -> String {
        paths.components(separatedBy: "\n").reduce(into: [String]()) { result, line in
            if line.hasPrefix("/") || result.isEmpty { result.append(line) } else { result[result.count - 1] += " " + line }
        }.map { ($0 as NSString).lastPathComponent }.joined(separator: "\n")
    }

    /// 从头到尾看一遍，能给的交给 `visit`。返回不给的一共几条。
    /// 解密和判断用上所有核：一条要零点几毫秒，几千条就得几秒。
    func scan(_ visit: (SharedClip) -> Void) throws -> Int {
        guard let db, let key else { return 0 }
        var last: Int64 = 0, withheld = 0
        while true {
            let rows = try db.query("SELECT \(Self.columns) FROM clip WHERE id>? ORDER BY id LIMIT \(Self.batch)", [.int(last)]) { Raw($0) }
            guard let end = rows.last?.id else { return withheld }
            last = end
            let results = Results(count: rows.count), rules = rules
            DispatchQueue.concurrentPerform(iterations: rows.count) { index in
                guard let clip = Self.judge(rows[index], key, rules) else { return }
                results.set(clip, at: index)
            }
            for (index, clip) in results.values.enumerated() {
                if let clip, let whole = finished(clip, rows[index]) { visit(whole) } else { withheld += 1 }
            }
        }
    }

    /// 几个线程各写各的格子，用锁保证安全。
    private final class Results: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var values: [SharedClip?]
        init(count: Int) { values = Array(repeating: nil, count: count) }
        func set(_ clip: SharedClip, at index: Int) { lock.withLock { values[index] = clip } }
    }

    enum Found { case missing, withheld, clip(SharedClip) }

    func clip(_ id: Int64) throws -> Found {
        guard let db, let key, let raw = try db.query("SELECT \(Self.columns) FROM clip WHERE id=?", [.int(id)], { Raw($0) }).first else { return .missing }
        return Self.judge(raw, key, rules).flatMap { finished($0, raw) }.map(Found.clip) ?? .withheld
    }

    /// 库里现在留着的那一张：原图，或者缩小过的。解不开的当成没有。
    func image(_ id: Int64) throws -> Data? {
        guard let db, let key else { return nil }
        let row = try db.query("SELECT rowid,item_index,type FROM clip_data WHERE clip_id=? AND type IN (?,?) ORDER BY item_index LIMIT 1", [.int(id), .text(PasteType.png), .text(PasteType.jpeg)]) {
            (rowID: $0.int64(0), index: $0.int(1), type: $0.text(2) ?? "")
        }.first
        guard let row else { return nil }
        return try db.withBlob("clip_data", "data", rowID: row.rowID) { blob in
            try? key.open(total: blob.count, context: Sealed.data(id, row.index, row.type), read: blob.read)
        }
    }
}

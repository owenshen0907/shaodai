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
    let characters: Int
    var files: [String] { kind == .file ? text.components(separatedBy: "\n") : [] }
}

/// 只读地看剪贴板历史，和应用互不打扰：不建表、不改库；分小批读，不长时间占着，不然应用清理时要等。
final class ShareReader {
    /// 最多给出去这么多字。
    static let maxText = 200_000
    /// 判断时多看一点，免得刚好截在一串密钥中间。
    private static let judged = maxText + 8192
    private static let batch = 64

    private let db: Database?
    private let rules: ShareGuard
    private let columns: String

    /// 还没有历史库时当成空的。
    init(directory: URL, blockedApps: Set<String>, patience: Int32 = 2000) throws {
        rules = ShareGuard(blockedApps: blockedApps)
        let file = directory.appendingPathComponent("clips.sqlite")
        guard FileManager.default.fileExists(atPath: file.path) else { (db, columns) = (nil, ""); return }
        let db = try Database(path: file.path, isReadOnly: true, patience: patience)
        try db.execute("PRAGMA query_only=ON")
        let version = try db.query("PRAGMA user_version") { $0.int(0) }.first ?? 0
        guard version == 1 else { throw StoreError(description: "历史库的版本不认识") }
        // 旧版应用建的库里没有这张表，那就只看最后一次的来源。
        let hasSources = try !db.query("SELECT 1 FROM sqlite_master WHERE type='table' AND name='clip_source'") { $0.int(0) }.isEmpty
        columns = """
            id,kind,source,used_at,pinned,bytes,width,height,substr(text,1,\(Self.judged)),length(text),
            (SELECT original_bytes FROM clip_reduced WHERE clip_id=clip.id),
            \(hasSources ? "(SELECT group_concat(app,char(10)) FROM clip_source WHERE clip_id=clip.id)" : "NULL")
            """
        self.db = db
    }

    private struct Row: Sendable {
        let clip: SharedClip?
        let apps: Set<String>
    }

    private func row(_ row: SQLRow) -> Row {
        let source = row.text(2) ?? ""
        var apps: Set<String> = [source]
        if !row.isNull(11) { apps.formUnion((row.text(11) ?? "").components(separatedBy: "\n")) }
        // 不认识的种类可能是以后的版本加的，说不清是什么，就不给。
        guard let kind = ClipKind(rawValue: row.text(1) ?? "") else { return Row(clip: nil, apps: apps) }
        let text = row.text(8) ?? "", names = kind == .file ? Self.names(text) : text
        return Row(clip: SharedClip(
            id: row.int64(0), kind: kind, usedAt: Date(timeIntervalSince1970: row.double(3)), app: source, isPinned: row.int(4) != 0, bytes: row.int(5),
            pixels: row.isNull(6) ? nil : (row.int(6), row.int(7)), isReduced: row.int(10) > 0,
            text: names, characters: kind == .file ? names.unicodeScalars.count : row.int(9)), apps: apps)
    }

    /// 库里存的是完整路径，一行一个。文件夹名字里可能有换行，不是「/」开头的都算上一行的。
    private static func names(_ paths: String) -> String {
        paths.components(separatedBy: "\n").reduce(into: [String]()) { result, line in
            if line.hasPrefix("/") || result.isEmpty { result.append(line) } else { result[result.count - 1] += " " + line }
        }.map { ($0 as NSString).lastPathComponent }.joined(separator: "\n")
    }

    private func allowed(_ row: Row) -> SharedClip? {
        guard let clip = row.clip, !rules.withholds(apps: row.apps, text: clip.text, kind: clip.kind) else { return nil }
        return clip
    }

    /// 从头到尾看一遍，能给的交给 `visit`。返回不给的一共几条。
    /// 判断用上所有核：一条要零点几毫秒，几千条就得几秒。
    func scan(_ visit: (SharedClip) -> Void) throws -> Int {
        guard let db else { return 0 }
        var last: Int64 = 0, withheld = 0
        while true {
            let rows = try db.query("SELECT \(columns) FROM clip WHERE id>? ORDER BY id LIMIT \(Self.batch)", [.int(last)]) { (id: $0.int64(0), row: self.row($0)) }
            guard let end = rows.last?.id else { return withheld }
            last = end
            let results = Results(count: rows.count), rules = rules
            let items = rows.map(\.row)
            DispatchQueue.concurrentPerform(iterations: items.count) { index in
                guard let clip = items[index].clip, !rules.withholds(apps: items[index].apps, text: clip.text, kind: clip.kind) else { return }
                results.set(clip, at: index)
            }
            for clip in results.values { if let clip { visit(clip) } else { withheld += 1 } }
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
        guard let row = try db?.query("SELECT \(columns) FROM clip WHERE id=?", [.int(id)], { self.row($0) }).first else { return .missing }
        return allowed(row).map(Found.clip) ?? .withheld
    }

    /// 库里现在留着的那一张：原图，或者缩小过的。
    func image(_ id: Int64) throws -> Data? {
        guard let db else { return nil }
        let row = try db.query("SELECT rowid FROM clip_data WHERE clip_id=? AND type IN (?,?) ORDER BY item_index LIMIT 1", [.int(id), .text(PasteType.png), .text(PasteType.jpeg)]) { $0.int64(0) }.first
        return try row.map(db.clipData)
    }
}

import CoreGraphics
import Foundation
import SQLite3

/// 列表看哪一段。存档不是另一个库，只是超过天数、平时不再摆出来的那部分；置顶的永远算近期。
public enum ClipRange: Equatable, Sendable {
    case all, recent(since: Date), archived(before: Date)
}

public struct RetentionPolicy: Equatable, Sendable {
    public var maxItems: Int
    public var maxBytes: Int
    /// 0 表示不按时间清理。
    public var maxAgeDays: Int
    /// 原图留几天，之后只剩缩影。0 是一进来就缩，nil 是一直留原图。
    public var originalImageDays: Int?
    public init(maxItems: Int = 5000, maxBytes: Int = 500 * 1024 * 1024, maxAgeDays: Int = 365, originalImageDays: Int? = nil) {
        self.maxItems = maxItems
        self.maxBytes = maxBytes
        self.maxAgeDays = maxAgeDays
        self.originalImageDays = originalImageDays
    }
}

public struct StoreError: Error, CustomStringConvertible {
    public let description: String
    /// 别的程序正占着，等一会儿再来就行。
    var isBusy = false
}

/// 剪贴板历史。条目和它的数据在同一个库里，靠外键级联删除，不会留下没人认领的大文件。
public actor ClipStore {
    private let db: Database

    public init(directory: URL) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        // 历史里可能有隐私内容：目录和库文件都只允许本人读写。
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let file = directory.appendingPathComponent("clips.sqlite")
        db = try Database(path: file.path)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        try Self.migrate(db)
    }

    /// 把另一个目录里的历史复制过来，那边只读。刚记下的内容可能还只在 `-wal` 里，直接拷文件会丢，要用 SQLite 自己的备份。
    static func copy(from old: URL, to new: URL) throws {
        let source = old.appendingPathComponent("clips.sqlite"), target = new.appendingPathComponent("clips.sqlite")
        guard FileManager.default.fileExists(atPath: source.path) else { return }
        try Database(path: source.path, isReadOnly: true).backUp(to: Database(path: target.path))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
    }

    /// 别处的历史有几条，只读、只数。
    public static func count(in directory: URL) throws -> Int {
        try Database(path: directory.appendingPathComponent("clips.sqlite").path, isReadOnly: true).query("SELECT COUNT(*) FROM clip") { $0.int(0) }.first ?? 0
    }

    private static func migrate(_ db: Database) throws {
        try db.execute("PRAGMA auto_vacuum=INCREMENTAL")
        try db.execute("PRAGMA journal_mode=WAL")
        try db.execute("PRAGMA foreign_keys=ON")
        try db.execute("PRAGMA secure_delete=ON")
        // 页缓存默认 2 MB，这里的查询用不到那么多。
        try db.execute("PRAGMA cache_size=-512")
        let version = try db.query("PRAGMA user_version") { $0.int(0) }.first ?? 0
        guard version <= 1 else { throw StoreError(description: "历史库来自更新的版本（schema \(version)），为避免损坏已停止读取") }
        defer { try? addSideTables(db) }
        guard version == 0 else { return }
        try db.transaction {
            try db.execute("""
                CREATE TABLE clip(
                  id INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT NOT NULL, title TEXT NOT NULL, text TEXT NOT NULL,
                  source TEXT, fingerprint TEXT NOT NULL UNIQUE, used_at REAL NOT NULL, pinned INTEGER NOT NULL DEFAULT 0,
                  bytes INTEGER NOT NULL, width INTEGER, height INTEGER)
                """)
            try db.execute("CREATE INDEX clip_order ON clip(pinned DESC, used_at DESC)")
            try db.execute("""
                CREATE TABLE clip_data(
                  clip_id INTEGER NOT NULL REFERENCES clip(id) ON DELETE CASCADE,
                  item_index INTEGER NOT NULL, type TEXT NOT NULL, data BLOB NOT NULL,
                  PRIMARY KEY(clip_id, item_index, type))
                """)
            try db.execute("PRAGMA user_version=1")
        }
    }

    /// 只是多几张表，不升库版本：旧版打开同一个库照常能用。
    private static func addSideTables(_ db: Database) throws {
        try db.execute("CREATE TABLE IF NOT EXISTS clip_thumb(clip_id INTEGER PRIMARY KEY REFERENCES clip(id) ON DELETE CASCADE, data BLOB NOT NULL)")
        // 只剩缩影的图片，以及原图本来多大。缩不小的也记一笔，免得每次都重试。
        try db.execute("CREATE TABLE IF NOT EXISTS clip_reduced(clip_id INTEGER PRIMARY KEY REFERENCES clip(id) ON DELETE CASCADE, original_bytes INTEGER NOT NULL)")
        // 小结里已经处理过、不用再提的。
        try db.execute("CREATE TABLE IF NOT EXISTS clip_handled(clip_id INTEGER PRIMARY KEY REFERENCES clip(id) ON DELETE CASCADE)")
        // 用过哪些动作。只记动作编号和时间，不记内容。
        try db.execute("CREATE TABLE IF NOT EXISTS activity(at REAL NOT NULL, action TEXT NOT NULL)")
        // 这条内容曾经从哪些应用复制过，空的表示有一次没认出来。`clip.source` 只留最后一次，判断能不能给别的软件看时不够用。
        try db.execute("CREATE TABLE IF NOT EXISTS clip_source(clip_id INTEGER NOT NULL REFERENCES clip(id) ON DELETE CASCADE, app TEXT NOT NULL, PRIMARY KEY(clip_id, app)) WITHOUT ROWID")
    }

    /// 重复内容不新增，只提到最前面，置顶状态保留。
    @discardableResult
    public func save(_ draft: ClipDraft, at date: Date = Date()) throws -> Int64 {
        try db.transaction {
            let existing = try db.query("SELECT id FROM clip WHERE fingerprint=?", [.text(draft.fingerprint)]) { $0.int64(0) }.first
            if let id = existing {
                // 先留下原来那个，再换成这次的。
                try db.run("INSERT OR IGNORE INTO clip_source(clip_id,app) SELECT id,COALESCE(source,'') FROM clip WHERE id=?", [.int(id)])
                try addSource(draft.sourceBundleID, to: id)
                try db.run("UPDATE clip SET used_at=?, source=COALESCE(?, source) WHERE id=?",
                           [.real(date.timeIntervalSince1970), .optionalText(draft.sourceBundleID), .int(id)])
                try restoreOriginal(of: id, from: draft)
                return id
            }
            try db.run("""
                INSERT INTO clip(kind,title,text,source,fingerprint,used_at,bytes,width,height) VALUES(?,?,?,?,?,?,?,?,?)
                """, [.text(draft.kind.rawValue), .text(draft.title), .text(draft.text), .optionalText(draft.sourceBundleID),
                      .text(draft.fingerprint), .real(date.timeIntervalSince1970), .int(Int64(draft.byteSize)),
                      draft.pixelSize.map { .int(Int64($0.width)) } ?? .null,
                      draft.pixelSize.map { .int(Int64($0.height)) } ?? .null])
            let id = db.lastInsertID
            try insert(draft.representations, id: id)
            try addSource(draft.sourceBundleID, to: id)
            return id
        }
    }

    private func addSource(_ app: String?, to id: Int64) throws {
        try db.run("INSERT OR IGNORE INTO clip_source(clip_id,app) VALUES(?,?)", [.int(id), .text(app ?? "")])
    }

    private func insert(_ parts: [ClipRepresentation], id: Int64) throws {
        for part in parts {
            try db.run("INSERT INTO clip_data(clip_id,item_index,type,data) VALUES(?,?,?,?)",
                       [.int(id), .int(Int64(part.itemIndex)), .text(part.type), .blob(part.data)])
        }
    }

    /// 又复制了同一张图，而库里只剩缩影：把原图补回来。
    private func restoreOriginal(of id: Int64, from draft: ClipDraft) throws {
        guard draft.kind == .image, try !db.query("SELECT 1 FROM clip_reduced WHERE clip_id=?", [.int(id)], { $0.int(0) }).isEmpty else { return }
        try replaceData(of: id, with: draft.representations)
        try db.run("DELETE FROM clip_reduced WHERE clip_id=?", [.int(id)])
    }

    private func replaceData(of id: Int64, with parts: [ClipRepresentation]) throws {
        try db.run("DELETE FROM clip_data WHERE clip_id=?", [.int(id)])
        try insert(parts, id: id)
        try db.run("UPDATE clip SET bytes=? WHERE id=?", [.int(Int64(parts.reduce(0) { $0 + $1.data.count })), .int(id)])
    }

    public func items(matching query: String = "", filter: ClipFilter = .all, in range: ClipRange = .all, limit: Int = 500) throws -> [ClipItem] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let (rangeFilter, rangeValues): ([String], [SQLValue]) = switch range {
        case .all: ([], [])
        case .recent(let date): (["(pinned=1 OR used_at>=?)"], [.real(date.timeIntervalSince1970)])
        case .archived(let date): (["pinned=0", "used_at<?"], [.real(date.timeIntervalSince1970)])
        }
        let conditions = (words.map { _ in "(text LIKE ? ESCAPE '\\' OR title LIKE ? ESCAPE '\\')" } + [filter.condition].compactMap { $0 } + rangeFilter).joined(separator: " AND ")
        let bindings = words.flatMap { word -> [SQLValue] in
            let escaped = word.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_")
            return [.text("%\(escaped)%"), .text("%\(escaped)%")]
        } + rangeValues
        let sql = "SELECT id,kind,title,source,used_at,pinned,bytes,width,height,(SELECT original_bytes FROM clip_reduced WHERE clip_id=clip.id) FROM clip "
            + (conditions.isEmpty ? "" : "WHERE \(conditions) ") + "ORDER BY pinned DESC, used_at DESC, id DESC LIMIT ?"
        return try db.query(sql, bindings + [.int(Int64(limit))]) { row in
            ClipItem(id: row.int64(0), kind: ClipKind(rawValue: row.text(1) ?? "") ?? .text, title: row.text(2) ?? "",
                     sourceBundleID: row.text(3), usedAt: Date(timeIntervalSince1970: row.double(4)),
                     pinned: row.int(5) != 0, byteSize: row.int(6),
                     pixelSize: row.isNull(7) ? nil : CGSize(width: row.int(7), height: row.int(8)), isReduced: row.int(9) > 0)
        }
    }

    public func text(of id: Int64) throws -> String? {
        try db.query("SELECT text FROM clip WHERE id=?", [.int(id)]) { $0.text(0) ?? "" }.first
    }

    public func representations(of id: Int64) throws -> [ClipRepresentation] {
        try db.query("SELECT item_index,type,rowid FROM clip_data WHERE clip_id=? ORDER BY item_index", [.int(id)]) {
            ClipRepresentation(itemIndex: $0.int(0), type: $0.text(1) ?? "", data: try db.clipData(rowID: $0.int64(2)))
        }
    }

    /// 列表用的小图。第一次要时生成并存下来，之后不再读原图。
    public func thumbnail(of id: Int64, maxPixel: Int = 64) throws -> Data? {
        if let saved = try db.query("SELECT data FROM clip_thumb WHERE clip_id=?", [.int(id)], { $0.blob(0) }).first { return saved }
        guard let small = try image(of: id, { ImageCodec.downscaledPNG($0, maxPixel: maxPixel) }) else { return nil }
        try db.run("INSERT OR REPLACE INTO clip_thumb(clip_id,data) VALUES(?,?)", [.int(id), .blob(small)])
        return small
    }

    /// 显示用的图，缩小到够看就行。
    public func preview(of id: Int64, maxPixel: Int) throws -> CGImage? {
        try image(of: id) { ImageCodec.downscaled($0, maxPixel: maxPixel) }
    }

    /// 发给模型用的图。
    public func previewPNG(of id: Int64, maxPixel: Int) throws -> Data? {
        try image(of: id) { ImageCodec.downscaledPNG($0, maxPixel: maxPixel) }
    }

    /// 原图可能有几十兆，用完马上放掉。
    private func image<T>(of id: Int64, _ make: (Data) -> T?) throws -> T? {
        try autoreleasepool {
            defer { db.releaseMemory() }
            let row = try db.query("SELECT rowid FROM clip_data WHERE clip_id=? AND type IN (?,?) ORDER BY item_index LIMIT 1", [.int(id), .text(PasteType.png), .text(PasteType.jpeg)]) { $0.int64(0) }.first
            return try row.map(db.clipData).flatMap(make)
        }
    }

    public func setPinned(_ pinned: Bool, id: Int64) throws {
        try db.run("UPDATE clip SET pinned=? WHERE id=?", [.int(pinned ? 1 : 0), .int(id)])
    }

    /// 再次使用的内容提到最前面。
    public func touch(id: Int64, at date: Date = Date()) throws {
        try db.run("UPDATE clip SET used_at=? WHERE id=?", [.real(date.timeIntervalSince1970), .int(id)])
    }

    public func delete(id: Int64) throws {
        try db.run("DELETE FROM clip WHERE id=?", [.int(id)])
        try reclaim()
    }

    public func clear(keepPinned: Bool = true) throws {
        try db.execute(keepPinned ? "DELETE FROM clip WHERE pinned=0" : "DELETE FROM clip")
        try db.execute("DELETE FROM activity")
        try reclaim()
    }

    /// 存进钥匙串之后，把历史里同样的内容清掉。
    public func delete(text: String) throws {
        try db.run("DELETE FROM clip WHERE text=?", [.text(text)])
        try reclaim()
    }

    /// 换成这套规则会删掉几条，改设置前先告诉用户。
    public func expiredCount(_ policy: RetentionPolicy, now: Date = Date()) throws -> Int { try expired(policy, now).count }

    /// 置顶的不参与任何清理。返回删掉的条数。
    @discardableResult
    public func prune(_ policy: RetentionPolicy, now: Date = Date()) throws -> Int {
        let expired = try expired(policy, now)
        guard !expired.isEmpty else { return 0 }
        try db.transaction { for id in expired { try db.run("DELETE FROM clip WHERE id=?", [.int(id)]) } }
        try reclaim()
        return expired.count
    }

    private func expired(_ policy: RetentionPolicy, _ now: Date) throws -> [Int64] {
        let rows = try db.query("SELECT id,used_at,bytes FROM clip WHERE pinned=0 ORDER BY used_at DESC, id DESC") {
            (id: $0.int64(0), usedAt: $0.double(1), bytes: $0.int(2))
        }
        let oldest = policy.maxAgeDays > 0 ? now.timeIntervalSince1970 - Double(policy.maxAgeDays) * 86400 : -.infinity
        var total = 0
        var expired: [Int64] = []
        for (index, row) in rows.enumerated() {
            total += row.bytes
            // 最新一条永远保留，否则刚复制的大图会立刻消失。
            if index > 0, index >= policy.maxItems || total > policy.maxBytes || row.usedAt < oldest { expired.append(row.id) }
        }
        return expired
    }

    // MARK: 图片缩影

    /// 过了期的原图换成缩影，置顶的不动。一次只做几张，不长时间占着库。返回省下的字节数，nil 表示没有要缩的了。
    @discardableResult
    public func reduceImages(_ policy: RetentionPolicy, now: Date = Date(), limit: Int = 6) throws -> Int? {
        guard let days = policy.originalImageDays else { return nil }
        let due = try db.query("""
            SELECT c.id,c.bytes FROM clip c WHERE c.kind='image' AND c.pinned=0 AND c.used_at<=?
              AND NOT EXISTS(SELECT 1 FROM clip_reduced r WHERE r.clip_id=c.id) ORDER BY c.used_at LIMIT ?
            """, [.real(now.timeIntervalSince1970 - Double(days) * 86400), .int(Int64(limit))]) { (id: $0.int64(0), bytes: $0.int(1)) }
        guard !due.isEmpty else { return nil }
        var saved = 0
        for item in due {
            let small = try image(of: item.id) { ImageCodec.reduced($0) }
            try db.transaction {
                if let small {
                    try replaceData(of: item.id, with: [ClipRepresentation(type: small.type, data: small.data)])
                    saved += item.bytes - small.data.count
                }
                // 0 表示看过了，不值得缩，原样留着。
                try db.run("INSERT OR REPLACE INTO clip_reduced(clip_id,original_bytes) VALUES(?,?)", [.int(item.id), .int(small == nil ? 0 : Int64(item.bytes))])
            }
        }
        if saved > 0 { try reclaim() }
        return saved
    }

    /// 缩影一共省了多少。
    public func bytesSaved() throws -> Int {
        try db.query("SELECT COALESCE(SUM(r.original_bytes-c.bytes),0) FROM clip_reduced r JOIN clip c ON c.id=r.clip_id WHERE r.original_bytes>0") { $0.int(0) }.first ?? 0
    }

    // MARK: 小结

    public func digestClips(from start: Date, to end: Date, limit: Int = 600) throws -> [DigestClip] {
        try db.query("SELECT id,kind,title,substr(text,1,2000),source,used_at FROM clip WHERE used_at>=? AND used_at<? ORDER BY used_at DESC LIMIT ?",
                     [.real(start.timeIntervalSince1970), .real(end.timeIntervalSince1970), .int(Int64(limit))]) { row in
            DigestClip(id: row.int64(0), kind: ClipKind(rawValue: row.text(1) ?? "") ?? .text, title: row.text(2) ?? "", text: row.text(3) ?? "",
                       source: row.text(4), usedAt: Date(timeIntervalSince1970: row.double(5)))
        }
    }

    public func handled() throws -> Set<Int64> { Set(try db.query("SELECT clip_id FROM clip_handled") { $0.int64(0) }) }
    public func markHandled(id: Int64) throws { try db.run("INSERT OR IGNORE INTO clip_handled(clip_id) SELECT id FROM clip WHERE id=?", [.int(id)]) }
    /// 已经建过日程或待办的内容，小结里不再提。
    public func markHandled(text: String) throws { try db.run("INSERT OR IGNORE INTO clip_handled(clip_id) SELECT id FROM clip WHERE text=?", [.text(text)]) }

    public func log(action: String, at date: Date = Date()) throws {
        try db.run("INSERT INTO activity(at,action) VALUES(?,?)", [.real(date.timeIntervalSince1970), .text(action)])
        try db.run("DELETE FROM activity WHERE at<?", [.real(date.timeIntervalSince1970 - 30 * 86400)])
    }

    /// 这段时间里每个动作用了几次。
    public func activity(from start: Date, to end: Date) throws -> [String: Int] {
        Dictionary(try db.query("SELECT action,COUNT(*) FROM activity WHERE at>=? AND at<? GROUP BY action",
                                [.real(start.timeIntervalSince1970), .real(end.timeIntervalSince1970)]) { ($0.text(0) ?? "", $0.int(1)) }, uniquingKeysWith: +)
    }

    public func archivedCount(before date: Date) throws -> Int {
        try db.query("SELECT COUNT(*) FROM clip WHERE pinned=0 AND used_at<?", [.real(date.timeIntervalSince1970)]) { $0.int(0) }.first ?? 0
    }

    public func usage() throws -> (count: Int, bytes: Int) {
        try db.query("SELECT COUNT(*), COALESCE(SUM(bytes),0) FROM clip") { ($0.int(0), $0.int(1)) }.first ?? (0, 0)
    }

    private func reclaim() throws {
        try db.execute("PRAGMA incremental_vacuum")
        try db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    }
}

// MARK: - 最小 SQLite 封装

enum SQLValue {
    case text(String), blob(Data), int(Int64), real(Double), null
    static func optionalText(_ value: String?) -> SQLValue { value.map(SQLValue.text) ?? .null }
}

struct SQLRow {
    let statement: OpaquePointer
    func isNull(_ i: Int32) -> Bool { sqlite3_column_type(statement, i) == SQLITE_NULL }
    func int(_ i: Int32) -> Int { Int(sqlite3_column_int64(statement, i)) }
    func int64(_ i: Int32) -> Int64 { sqlite3_column_int64(statement, i) }
    func double(_ i: Int32) -> Double { sqlite3_column_double(statement, i) }
    func text(_ i: Int32) -> String? { sqlite3_column_text(statement, i).map { String(cString: $0) } }
    func blob(_ i: Int32) -> Data {
        guard let bytes = sqlite3_column_blob(statement, i) else { return Data() }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, i)))
    }
}

/// 只在 ClipStore 这个 actor 内部使用，不跨线程共享。
final class Database {
    private var handle: OpaquePointer?
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(path: String, isReadOnly: Bool = false, patience: Int32 = 2000) throws {
        let mode = isReadOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        guard sqlite3_open_v2(path, &handle, mode | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "无法打开"
            sqlite3_close_v2(handle)
            throw StoreError(description: "历史库打不开：\(message)")
        }
        sqlite3_busy_timeout(handle, patience)
    }

    deinit { sqlite3_close_v2(handle) }

    func backUp(to target: Database) throws {
        guard let backup = sqlite3_backup_init(target.handle, "main", handle, "main") else { throw target.failure("复制历史") }
        let step = sqlite3_backup_step(backup, -1)
        guard sqlite3_backup_finish(backup) == SQLITE_OK, step == SQLITE_DONE else { throw target.failure("复制历史") }
    }

    func releaseMemory() { sqlite3_db_release_memory(handle) }

    /// 读一份剪贴板数据。大的分块读进直接向系统要的内存，用完当场归还：
    /// 走普通查询会在 SQLite 和 Data 里各复制一份，释放后分配器还留着，看几张截图就多占二十几兆。
    func clipData(rowID: Int64) throws -> Data {
        var blob: OpaquePointer?
        guard sqlite3_blob_open(handle, "main", "clip_data", "data", rowID, 0, &blob) == SQLITE_OK, let blob else { throw failure("读取数据") }
        defer { sqlite3_blob_close(blob) }
        let count = Int(sqlite3_blob_bytes(blob))
        guard count > 0 else { return Data() }
        guard count >= 256 * 1024 else {
            var small = Data(count: count)
            guard small.withUnsafeMutableBytes({ sqlite3_blob_read(blob, $0.baseAddress, Int32(count), 0) }) == SQLITE_OK else { throw failure("读取数据") }
            return small
        }
        guard let pages = mmap(nil, count, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0), pages != MAP_FAILED else { throw StoreError(description: "内存不够，读不出这条内容") }
        let data = Data(bytesNoCopy: pages, count: count, deallocator: .unmap)
        guard sqlite3_blob_read(blob, pages, Int32(count), 0) == SQLITE_OK else { throw failure("读取数据") }
        return data
    }

    var lastInsertID: Int64 { sqlite3_last_insert_rowid(handle) }

    func execute(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw failure(sql) }
    }

    func run(_ sql: String, _ values: [SQLValue] = []) throws { _ = try query(sql, values) { _ in () } }

    func query<T>(_ sql: String, _ values: [SQLValue] = [], _ map: (SQLRow) throws -> T) throws -> [T] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw failure(sql) }
        // 绑定的大数据只借指针，留到语句结束再放。
        var borrowed: [NSData] = []
        defer { withExtendedLifetime(borrowed) { _ = sqlite3_finalize(statement) } }
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            let code: Int32 = switch value {
            case .text(let text): sqlite3_bind_text(statement, index, text, -1, Self.transient)
            case .int(let number): sqlite3_bind_int64(statement, index, number)
            case .real(let number): sqlite3_bind_double(statement, index, number)
            case .null: sqlite3_bind_null(statement, index)
            case .blob(let data):
                if data.isEmpty { sqlite3_bind_zeroblob(statement, index, 0) } else {
                    { (bytes: NSData) in
                        borrowed.append(bytes)
                        return sqlite3_bind_blob64(statement, index, bytes.bytes, UInt64(bytes.length), nil)
                    }(data as NSData)
                }
            }
            guard code == SQLITE_OK else { throw failure(sql) }
        }
        var rows: [T] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: rows.append(try map(SQLRow(statement: statement)))
            case SQLITE_DONE: return rows
            default: throw failure(sql)
            }
        }
    }

    func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    /// 只带 SQL 语句本身，不带绑定的值，剪贴板内容不会进日志。
    private func failure(_ sql: String) -> StoreError {
        StoreError(description: "历史库出错：\(String(cString: sqlite3_errmsg(handle)))（\(sql.prefix(60))）", isBusy: [SQLITE_BUSY, SQLITE_LOCKED].contains(sqlite3_errcode(handle) & 0xFF))
    }
}

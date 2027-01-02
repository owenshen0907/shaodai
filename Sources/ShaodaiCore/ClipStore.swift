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
    public var isBusy = false
    /// 这份历史是加密的，钥匙串里却没有它的密钥，或者有一把但对不上。等多久都不会好，要用户自己决定怎么办。
    public var keyIsGone = false
}

/// 库里每一项密文各自的名字，加密时写进去、解密时核对：密文被挪到别的条目、别的栏里，或者种类被改过，就解不开。
enum Sealed {
    static func title(_ id: Int64, _ kind: String) -> String { "clip/\(id)/title/\(kind)" }
    static func text(_ id: Int64, _ kind: String) -> String { "clip/\(id)/text/\(kind)" }
    static func source(_ id: Int64) -> String { "clip/\(id)/source" }
    static func apps(_ id: Int64) -> String { "clip/\(id)/apps" }
    static func data(_ id: Int64, _ index: Int, _ type: String) -> String { "clip/\(id)/data/\(index)/\(type)" }
    static func thumb(_ id: Int64) -> String { "clip/\(id)/thumb" }
}

/// 剪贴板历史。条目和它的数据在同一个库里，靠外键级联删除，不会留下没人认领的大文件。
///
/// 内容落盘前都加密：标题、正文、文件路径、各种格式的原始数据、缩略图、来自哪些应用。
/// 不加密的只有排序和清理要用的：编号、种类、时间、是否置顶、大小、图片宽高、数据的类型名，以及用过哪些动作。
public actor ClipStore {
    public static let fileName = "clips.sqlite"
    /// 1 是 0.9.0 及以前的明文库，2 是加密的。
    static let schema = 2
    /// 正式的数据目录。
    public static let standardDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Shaodai", isDirectory: true)

    private let db: Database
    private let key: HistoryKey

    /// 旧版留下的明文库在这里换成加密的，可能要几秒，不要放在主线程上。
    public init(directory: URL, keys: HistoryKeySource) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        // 历史里可能有隐私内容：目录和库文件都只允许本人读写。
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        (db, key) = try Self.open(directory, keys)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: directory.appendingPathComponent(Self.fileName).path)
    }

    /// 给测试、预览和示例数据用：密钥就放在数据旁边的文件里，什么都防不住。正式的数据目录不认这个入口。
    public init(directory: URL) throws {
        guard directory.standardizedFileURL.path != Self.standardDirectory.standardizedFileURL.path else { throw StoreError(description: "正式的历史要用钥匙串里的密钥打开") }
        try self.init(directory: directory, keys: .sample(in: directory))
    }

    /// 把另一个目录里的历史复制过来，那边只读。刚记下的内容可能还只在 `-wal` 里，直接拷文件会丢，要用 SQLite 自己的备份。
    /// 「顺手」的库是明文的，复制过来的也是；下一步打开时才换成加密的。
    static func copy(from old: URL, to new: URL) throws {
        let source = old.appendingPathComponent(fileName), target = new.appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: source.path) else { return }
        try Database(path: source.path, isReadOnly: true).backUp(to: Database(path: target.path))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
    }

    /// 别处的历史有几条，只读、只数。
    public static func count(in directory: URL) throws -> Int {
        try Database(path: directory.appendingPathComponent(fileName).path, isReadOnly: true).query("SELECT COUNT(*) FROM clip") { $0.int(0) }.first ?? 0
    }

    /// 读不了的历史放到一边，腾出位置重新开始。只改名，不删：哪天密钥找回来了还能换回去。返回放到了哪里。
    @discardableResult
    public static func setAside(in directory: URL, now: Date = Date()) throws -> URL? {
        let manager = FileManager.default, file = directory.appendingPathComponent(fileName)
        guard manager.fileExists(atPath: file.path) else { return nil }
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        var target = directory.appendingPathComponent("clips.unreadable-\(stamp.string(from: now)).sqlite"), copy = 1
        while manager.fileExists(atPath: target.path) {
            copy += 1
            target = directory.appendingPathComponent("clips.unreadable-\(stamp.string(from: now))-\(copy).sqlite")
        }
        // 还没并进主文件的那一截先并进去，免得改名后对不上。
        do {
            let db = try Database(path: file.path)
            _ = try? db.query("PRAGMA wal_checkpoint(TRUNCATE)") { $0.int(0) }
            db.close()
        }
        try manager.moveItem(at: file, to: target)
        for suffix in ["-wal", "-shm"] where manager.fileExists(atPath: file.path + suffix) { try manager.moveItem(atPath: file.path + suffix, toPath: target.path + suffix) }
        return target
    }

    private static func open(_ directory: URL, _ keys: HistoryKeySource) throws -> (Database, HistoryKey) {
        let file = directory.appendingPathComponent(fileName)
        var db = try Database(path: file.path)
        let version = try db.userVersion()
        // 先要有密钥。拿不到就停在这里，库文件一个字节都不动。
        let key: HistoryKey
        switch version {
        case 0:
            key = try obtain(keys)
        case 1:
            // 0.9.0 及以前留下的明文库：换成加密的，换好了再接着打开。
            key = try obtain(keys)
            try Sealing(directory: directory, key: key).run(plain: db)
            db = try Database(path: file.path)
            guard try db.userVersion() == schema else { throw StoreError(description: "历史加密后没有换上，旧的历史没有动，下次打开会再试") }
        case schema:
            // 库在、密钥不在：不能新建一把顶上，那样旧内容就永远解不开了。也不动库文件，等用户决定。
            guard let found = try keys.read() else {
                throw StoreError(description: "钥匙串里找不到这份历史的密钥，历史现在读不了。库文件没有动，可以在「设置 → 剪贴板」里选择重新开始", keyIsGone: true)
            }
            guard try db.query("SELECT value FROM vault WHERE name='check'", [], { $0.blob(0) }).first == found.check else {
                throw StoreError(description: "钥匙串里的密钥和这份历史对不上，历史现在读不了。库文件没有动，可以在「设置 → 剪贴板」里选择重新开始", keyIsGone: true)
            }
            key = found
        default:
            throw StoreError(description: "历史库来自更新的版本（schema \(version)），为避免损坏已停止读取")
        }
        // 上次换到一半留下的，到这里已经用不上了。
        Sealing.discardPartial(in: directory)
        try db.execute("PRAGMA auto_vacuum=INCREMENTAL")
        try db.execute("PRAGMA journal_mode=WAL")
        try db.execute("PRAGMA foreign_keys=ON")
        try db.execute("PRAGMA secure_delete=ON")
        // 页缓存默认 2 MB，这里的查询用不到那么多。
        try db.execute("PRAGMA cache_size=-512")
        if version == 0 {
            try db.transaction {
                // 旧版第一次建库没建成时，可能只留下几张空的附表；不清掉，这里就永远建不成。
                for table in ["clip_thumb", "clip_reduced", "clip_handled", "activity", "clip_source"] { try db.execute("DROP TABLE IF EXISTS \(table)") }
                try createTables(db, key)
            }
        }
        // 都就绪以后再认一遍：这个库确实是这把密钥的。
        // 这一读也让 -wal、-shm 两个文件就位：只读的命令行自己建不了它们，缺了就打不开库。
        guard try db.query("SELECT value FROM vault WHERE name='check'", [], { $0.blob(0) }).first == key.check else {
            throw StoreError(description: "历史库和密钥对不上，已停止读取。库文件没有动")
        }
        return (db, key)
    }

    /// 现成的密钥，没有就新建一把。只在库还没加密时用。
    private static func obtain(_ keys: HistoryKeySource) throws -> HistoryKey {
        if let found = try keys.read() { return found }
        let made = try keys.create()
        // 新建的要能原样读回来才用：宁可这次没有历史，也不能拿一把下次取不到的密钥去加密。
        guard try keys.read() == made else { throw StoreError(description: "刚存进钥匙串的密钥读不回来，这次先不加密。以前的历史没有动，下次打开会再试") }
        return made
    }

    /// 新建一个加密的空库。要在事务里调用。
    static func createTables(_ db: Database, _ key: HistoryKey) throws {
        // title、text、source、apps 是密文；fingerprint 是带密钥算的记号，不是内容的哈希。
        try db.execute("""
            CREATE TABLE clip(
              id INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT NOT NULL, title BLOB NOT NULL, text BLOB NOT NULL,
              source BLOB NOT NULL, apps BLOB NOT NULL, fingerprint BLOB NOT NULL UNIQUE, used_at REAL NOT NULL,
              pinned INTEGER NOT NULL DEFAULT 0, bytes INTEGER NOT NULL, width INTEGER, height INTEGER)
            """)
        try db.execute("CREATE INDEX clip_order ON clip(pinned DESC, used_at DESC)")
        try db.execute("""
            CREATE TABLE clip_data(
              clip_id INTEGER NOT NULL REFERENCES clip(id) ON DELETE CASCADE,
              item_index INTEGER NOT NULL, type TEXT NOT NULL, data BLOB NOT NULL,
              PRIMARY KEY(clip_id, item_index, type))
            """)
        try db.execute("CREATE TABLE clip_thumb(clip_id INTEGER PRIMARY KEY REFERENCES clip(id) ON DELETE CASCADE, data BLOB NOT NULL)")
        // 只剩缩影的图片，以及原图本来多大。缩不小的也记一笔，免得每次都重试。
        try db.execute("CREATE TABLE clip_reduced(clip_id INTEGER PRIMARY KEY REFERENCES clip(id) ON DELETE CASCADE, original_bytes INTEGER NOT NULL)")
        // 小结里已经处理过、不用再提的。
        try db.execute("CREATE TABLE clip_handled(clip_id INTEGER PRIMARY KEY REFERENCES clip(id) ON DELETE CASCADE)")
        // 用过哪些动作。只记动作编号和时间，不记内容。
        try db.execute("CREATE TABLE activity(at REAL NOT NULL, action TEXT NOT NULL)")
        // 这个库是哪把密钥的。
        try db.execute("CREATE TABLE vault(name TEXT PRIMARY KEY, value BLOB NOT NULL) WITHOUT ROWID")
        try db.run("INSERT INTO vault(name,value) VALUES('check',?)", [.blob(key.check)])
        try db.execute("PRAGMA user_version=\(schema)")
    }

    // MARK: 加密和解密

    private func seal(_ text: String, _ context: String) throws -> SQLValue { .blob(try key.seal(Data(text.utf8), context: context)) }
    private func string(_ sealed: Data, _ context: String) throws -> String { String(decoding: try key.open(sealed, context: context), as: UTF8.self) }

    /// 一份密文的明文。大的一块一块读、一块一块解，不把密文整个搬进内存。
    private func opened(_ table: String, _ column: String, rowID: Int64, context: String) throws -> Data {
        try db.withBlob(table, column, rowID: rowID) { blob in try key.open(total: blob.count, context: context, read: blob.read) }
    }

    /// 这条内容从哪些应用复制过，空字符串表示有一次没认出来。一行一个。
    static func apps(_ joined: String) -> Set<String> { Set(joined.components(separatedBy: "\n")) }
    static func joined(_ apps: Set<String>) -> String { apps.sorted().joined(separator: "\n") }

    // MARK: 存

    /// 重复内容不新增，只提到最前面，置顶状态保留。
    @discardableResult
    public func save(_ draft: ClipDraft, at date: Date = Date()) throws -> Int64 {
        let mark = key.mark(draft.fingerprint), app = draft.sourceBundleID ?? ""
        return try db.transaction {
            if let id = try db.query("SELECT id FROM clip WHERE fingerprint=?", [.blob(mark)], { $0.int64(0) }).first {
                // 来源只留最后一次认出来的；从哪些应用复制过，每一个都记着。
                var apps = Self.apps(try string(try db.query("SELECT apps FROM clip WHERE id=?", [.int(id)]) { $0.blob(0) }.first ?? Data(), Sealed.apps(id)))
                apps.insert(app)
                try db.run("UPDATE clip SET used_at=?, apps=? WHERE id=?", [.real(date.timeIntervalSince1970), try seal(Self.joined(apps), Sealed.apps(id)), .int(id)])
                if !app.isEmpty { try db.run("UPDATE clip SET source=? WHERE id=?", [try seal(app, Sealed.source(id)), .int(id)]) }
                try restoreOriginal(of: id, from: draft)
                return id
            }
            // 密文里要写上编号，所以先占个位置，拿到编号再填。
            try db.run("""
                INSERT INTO clip(kind,title,text,source,apps,fingerprint,used_at,bytes,width,height) VALUES(?,zeroblob(0),zeroblob(0),zeroblob(0),zeroblob(0),?,?,?,?,?)
                """, [.text(draft.kind.rawValue), .blob(mark), .real(date.timeIntervalSince1970), .int(Int64(draft.byteSize)),
                      draft.pixelSize.map { .int(Int64($0.width)) } ?? .null,
                      draft.pixelSize.map { .int(Int64($0.height)) } ?? .null])
            let id = db.lastInsertID, kind = draft.kind.rawValue
            try db.run("UPDATE clip SET title=?, text=?, source=?, apps=? WHERE id=?", [
                try seal(draft.title, Sealed.title(id, kind)), try seal(draft.text, Sealed.text(id, kind)),
                try seal(app, Sealed.source(id)), try seal(app, Sealed.apps(id)), .int(id),
            ])
            try insert(draft.representations, id: id)
            return id
        }
    }

    private func insert(_ parts: [ClipRepresentation], id: Int64) throws {
        for part in parts {
            try db.run("INSERT INTO clip_data(clip_id,item_index,type,data) VALUES(?,?,?,?)",
                       [.int(id), .int(Int64(part.itemIndex)), .text(part.type), .blob(try key.seal(part.data, context: Sealed.data(id, part.itemIndex, part.type)))])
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

    // MARK: 列和搜

    /// 解不开的条目照样列出来，好让用户删掉。
    static let unreadableTitle = "这一条读不出来"

    /// 库里是密文，搜索只能解开了在内存里找：从新到旧一条条解，凑够 `limit` 条就停。不搜的时候只解要列的那几条的标题。
    /// 规矩和以前用 LIKE 时一样：几个词都要有，英文字母不分大小写，标题和正文都算。
    public func items(matching query: String = "", filter: ClipFilter = .all, in range: ClipRange = .all, limit: Int = 500) throws -> [ClipItem] {
        let words = query.split(whereSeparator: \.isWhitespace).map { Match.folded(Array($0.utf8)) }
        let (rangeFilter, rangeValues): ([String], [SQLValue]) = switch range {
        case .all: ([], [])
        case .recent(let date): (["(pinned=1 OR used_at>=?)"], [.real(date.timeIntervalSince1970)])
        case .archived(let date): (["pinned=0", "used_at<?"], [.real(date.timeIntervalSince1970)])
        }
        let conditions = ([filter.condition].compactMap { $0 } + rangeFilter).joined(separator: " AND ")
        // 要看正文的：搜索，以及从文件名判断是不是多媒体。小的跟着这一行读出来，大的另外一块块读。
        let readsText = !words.isEmpty || filter == .media
        let sql = "SELECT id,kind,title,source,used_at,pinned,bytes,width,height,(SELECT original_bytes FROM clip_reduced WHERE clip_id=clip.id),"
            + (readsText ? "CASE WHEN length(text)<\(Pages.threshold) THEN text END" : "NULL") + " FROM clip "
            + (conditions.isEmpty ? "" : "WHERE \(conditions) ") + "ORDER BY pinned DESC, used_at DESC, id DESC" + (readsText ? "" : " LIMIT ?")
        var result: [ClipItem] = []
        guard limit > 0 else { return result }
        try db.scan(sql, rangeValues + (readsText ? [] : [.int(Int64(limit))])) { row in
            // 用户接着打字，上一次的搜索就不用做完了：要结果的人已经不等了。
            if readsText, Task.isCancelled { return false }
            let id = row.int64(0), kind = row.text(1) ?? ""
            let title = try? key.open(row.blob(2), context: Sealed.title(id, kind))
            if readsText {
                guard let title, let text = try? (row.isNull(10) ? opened("clip", "text", rowID: id, context: Sealed.text(id, kind)) : key.open(row.blob(10), context: Sealed.text(id, kind))) else { return true }
                if filter == .media, kind == ClipKind.file.rawValue, !ClipFilter.isMedia(paths: String(decoding: text, as: UTF8.self)) { return true }
                guard words.allSatisfy({ Match.contains(text, $0) || Match.contains(title, $0) }) else { return true }
            }
            let source = (try? string(row.blob(3), Sealed.source(id))) ?? ""
            result.append(ClipItem(id: id, kind: ClipKind(rawValue: kind) ?? .text, title: title.map { String(decoding: $0, as: UTF8.self) } ?? Self.unreadableTitle,
                                   sourceBundleID: source.isEmpty ? nil : source, usedAt: Date(timeIntervalSince1970: row.double(4)),
                                   pinned: row.int(5) != 0, byteSize: row.int(6),
                                   pixelSize: row.isNull(7) ? nil : CGSize(width: row.int(7), height: row.int(8)), isReduced: row.int(9) > 0))
            return result.count < limit
        }
        return result
    }

    private func kind(of id: Int64) throws -> String? {
        try db.query("SELECT kind FROM clip WHERE id=?", [.int(id)]) { $0.text(0) ?? "" }.first
    }

    public func text(of id: Int64) throws -> String? {
        guard let kind = try kind(of: id) else { return nil }
        return String(decoding: try opened("clip", "text", rowID: id, context: Sealed.text(id, kind)), as: UTF8.self)
    }

    public func representations(of id: Int64) throws -> [ClipRepresentation] {
        try db.query("SELECT item_index,type,rowid FROM clip_data WHERE clip_id=? ORDER BY item_index", [.int(id)]) {
            let index = $0.int(0), type = $0.text(1) ?? ""
            return ClipRepresentation(itemIndex: index, type: type, data: try opened("clip_data", "data", rowID: $0.int64(2), context: Sealed.data(id, index, type)))
        }
    }

    /// 列表用的小图。第一次要时生成并存下来，之后不再读原图。
    public func thumbnail(of id: Int64, maxPixel: Int = 64) throws -> Data? {
        if let saved = try db.query("SELECT data FROM clip_thumb WHERE clip_id=?", [.int(id)], { $0.blob(0) }).first,
           let small = try? key.open(saved, context: Sealed.thumb(id)) { return small }
        guard let small = try image(of: id, { ImageCodec.downscaledPNG($0, maxPixel: maxPixel) }) else { return nil }
        try db.run("INSERT OR REPLACE INTO clip_thumb(clip_id,data) VALUES(?,?)", [.int(id), .blob(try key.seal(small, context: Sealed.thumb(id)))])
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
            let row = try db.query("SELECT rowid,item_index,type FROM clip_data WHERE clip_id=? AND type IN (?,?) ORDER BY item_index LIMIT 1", [.int(id), .text(PasteType.png), .text(PasteType.jpeg)]) {
                (rowID: $0.int64(0), index: $0.int(1), type: $0.text(2) ?? "")
            }.first
            return try row.map { try opened("clip_data", "data", rowID: $0.rowID, context: Sealed.data(id, $0.index, $0.type)) }.flatMap(make)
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

    /// 正文正好是这段字的条目。密文比不出来，先按长度挑出可能的几条，再解开比。
    private func ids(withText text: String) throws -> [Int64] {
        let wanted = Data(text.utf8)
        return try db.query("SELECT id,kind FROM clip WHERE length(text)=?", [.int(Int64(HistoryKey.sealedCount(wanted.count)))]) { (id: $0.int64(0), kind: $0.text(1) ?? "") }
            .filter { (try? opened("clip", "text", rowID: $0.id, context: Sealed.text($0.id, $0.kind))) == wanted }.map(\.id)
    }

    /// 存进钥匙串之后，把历史里同样的内容清掉。
    public func delete(text: String) throws {
        for id in try ids(withText: text) { try db.run("DELETE FROM clip WHERE id=?", [.int(id)]) }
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
            // 解不开的当成不值得缩，记一笔，下次不再试。
            let small = (try? image(of: item.id) { ImageCodec.reduced($0) }) ?? nil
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
        // 小结只看每条的前 2000 个字，解第一块就够了：一块 64 KB，一个字最多 4 个字节。
        let head = HistoryKey.sealedCount(HistoryKey.chunk)
        return try db.query("SELECT id,kind,title,substr(text,1,\(head)),length(text),source,used_at FROM clip WHERE used_at>=? AND used_at<? ORDER BY used_at DESC LIMIT ?",
                            [.real(start.timeIntervalSince1970), .real(end.timeIntervalSince1970), .int(Int64(limit))]) { row -> DigestClip? in
            let id = row.int64(0), kind = row.text(1) ?? ""
            guard let title = try? string(row.blob(2), Sealed.title(id, kind)),
                  let text = try? key.open(row.blob(3), total: row.int(4), context: Sealed.text(id, kind)) else { return nil }
            let source = (try? string(row.blob(5), Sealed.source(id))) ?? ""
            return DigestClip(id: id, kind: ClipKind(rawValue: kind) ?? .text, title: title, text: String(String.UnicodeScalarView(String(decoding: text, as: UTF8.self).unicodeScalars.prefix(2000))),
                              source: source.isEmpty ? nil : source, usedAt: Date(timeIntervalSince1970: row.double(6)))
        }.compactMap { $0 }
    }

    public func handled() throws -> Set<Int64> { Set(try db.query("SELECT clip_id FROM clip_handled") { $0.int64(0) }) }
    public func markHandled(id: Int64) throws { try db.run("INSERT OR IGNORE INTO clip_handled(clip_id) SELECT id FROM clip WHERE id=?", [.int(id)]) }
    /// 已经建过日程或待办的内容，小结里不再提。
    public func markHandled(text: String) throws { for id in try ids(withText: text) { try markHandled(id: id) } }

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

/// 在字节上找词。英文字母不分大小写，别的要一模一样，和 SQLite 的 LIKE 是同一个规矩。
enum Match {
    @inline(__always) private static func fold(_ byte: UInt8) -> UInt8 { byte >= 65 && byte <= 90 ? byte | 0x20 : byte }

    /// 要找的词先把大写字母换成小写。
    static func folded(_ word: [UInt8]) -> [UInt8] { word.map(fold) }

    static func contains(_ text: Data, _ word: [UInt8]) -> Bool {
        guard !word.isEmpty else { return true }
        return text.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Bool in
            guard let base = bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count >= word.count else { return false }
            let last = bytes.count - word.count
            return word.withUnsafeBufferPointer { word in
                func matches(at start: Int) -> Bool {
                    var offset = 0
                    while offset < word.count, fold(base[start + offset]) == word[offset] { offset += 1 }
                    return offset == word.count
                }
                guard let anchor = anchor(word) else {
                    // 全是英文字母：大小写都要认，只能一个个位置看。
                    var index = 0
                    while index <= last {
                        if fold(base[index]) == word[0], matches(at: index) { return true }
                        index += 1
                    }
                    return false
                }
                // 拿词里最少见的那个字节，让系统一次跳到下一个可能的位置，再从那里往回对整个词。
                var index = anchor
                let end = last + anchor
                while index <= end {
                    guard let found = memchr(base + index, Int32(word[anchor]), end - index + 1) else { return false }
                    index = base.distance(to: found.assumingMemoryBound(to: UInt8.self))
                    if matches(at: index - anchor) { return true }
                    index += 1
                }
                return false
            }
        }
    }

    /// 词里哪个字节最少见：中文这类字的最后一个字节（开头那个字节只有几种，满篇都是）；没有就用数字、标点。全是英文字母的没有。
    private static func anchor(_ word: UnsafeBufferPointer<UInt8>) -> Int? {
        var other: Int?
        for index in 0..<word.count {
            let byte = word[index]
            if byte >= 0x80, byte < 0xC0, index + 1 == word.count || word[index + 1] < 0x80 || word[index + 1] >= 0xC0 { return index }
            if other == nil, byte < 0x80, !(byte >= 65 && byte <= 90), !(byte >= 97 && byte <= 122) { other = index }
        }
        return other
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
    /// 文字的栏也可以这样读，拿到的是原样的字节。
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
            handle = nil
            throw StoreError(description: "历史库打不开：\(message)")
        }
        sqlite3_busy_timeout(handle, patience)
    }

    deinit { sqlite3_close_v2(handle) }

    /// 马上放手，不等对象释放。换文件之前要先关。
    func close() {
        sqlite3_close_v2(handle)
        handle = nil
    }

    func userVersion() throws -> Int { try query("PRAGMA user_version") { $0.int(0) }.first ?? 0 }

    func hasTable(_ name: String) throws -> Bool {
        try !query("SELECT 1 FROM sqlite_master WHERE type='table' AND name=?", [.text(name)]) { $0.int(0) }.isEmpty
    }

    func backUp(to target: Database) throws {
        guard let backup = sqlite3_backup_init(target.handle, "main", handle, "main") else { throw target.failure("复制历史") }
        let step = sqlite3_backup_step(backup, -1)
        guard sqlite3_backup_finish(backup) == SQLITE_OK, step == SQLITE_DONE else { throw target.failure("复制历史") }
    }

    func releaseMemory() { sqlite3_db_release_memory(handle) }

    /// 一格里的数据，可以只读其中一段。
    struct Blob {
        fileprivate let handle: OpaquePointer
        fileprivate let owner: Database
        let count: Int

        func read(_ range: Range<Int>) throws -> Data {
            guard range.lowerBound >= 0, range.upperBound <= count else { throw owner.failure("读取数据") }
            guard !range.isEmpty else { return Data() }
            var piece = Data(count: range.count)
            guard piece.withUnsafeMutableBytes({ sqlite3_blob_read(handle, $0.baseAddress, Int32(range.count), Int32(range.lowerBound)) }) == SQLITE_OK else { throw owner.failure("读取数据") }
            return piece
        }
    }

    /// 打开一格数据分段读，不整个搬进内存。文字的栏也可以。
    func withBlob<T>(_ table: String, _ column: String, rowID: Int64, _ body: (Blob) throws -> T) throws -> T {
        var blob: OpaquePointer?
        guard sqlite3_blob_open(handle, "main", table, column, rowID, 0, &blob) == SQLITE_OK, let blob else {
            sqlite3_blob_close(blob)
            throw failure("读取数据")
        }
        defer { sqlite3_blob_close(blob) }
        return try body(Blob(handle: blob, owner: self, count: Int(sqlite3_blob_bytes(blob))))
    }

    /// 读一整格数据。大的直接读进向系统要的内存页，用完当场归还：
    /// 走普通查询会在 SQLite 和 Data 里各复制一份，释放后分配器还留着，看几张截图就多占二十几兆。
    func blob(_ table: String, _ column: String, rowID: Int64) throws -> Data {
        try withBlob(table, column, rowID: rowID) { blob in
            try Pages.make(count: blob.count) { pages in
                guard blob.count > 0 else { return }
                guard sqlite3_blob_read(blob.handle, pages.baseAddress, Int32(blob.count), 0) == SQLITE_OK else { throw failure("读取数据") }
            }
        }
    }

    var lastInsertID: Int64 { sqlite3_last_insert_rowid(handle) }

    func execute(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw failure(sql) }
    }

    func run(_ sql: String, _ values: [SQLValue] = []) throws { try scan(sql, values) { _ in true } }

    func query<T>(_ sql: String, _ values: [SQLValue] = [], _ map: (SQLRow) throws -> T) throws -> [T] {
        var rows: [T] = []
        try scan(sql, values) { rows.append(try map($0)); return true }
        return rows
    }

    /// 一行一行看，`visit` 返回 false 就停，后面的不再读。
    func scan(_ sql: String, _ values: [SQLValue] = [], _ visit: (SQLRow) throws -> Bool) throws {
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
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: guard try visit(SQLRow(statement: statement)) else { return }
            case SQLITE_DONE: return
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
    fileprivate func failure(_ sql: String) -> StoreError {
        StoreError(description: "历史库出错：\(String(cString: sqlite3_errmsg(handle)))（\(sql.prefix(60))）", isBusy: [SQLITE_BUSY, SQLITE_LOCKED].contains(sqlite3_errcode(handle) & 0xFF))
    }
}

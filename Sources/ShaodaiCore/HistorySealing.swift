import Foundation

/// 把 0.9.0 及以前留下的明文历史库换成加密的。
///
/// 旧库从头到尾只读。加密的那一份在旁边另起一个文件，一批一批抄；抄完核对过条数，才一步换到旧库的位置上，明文的那个文件也就没有了。
/// 中途断电、退出、出错，旧库都原样还在；下次打开接着上次抄到的地方往下抄。
struct Sealing {
    static let partialName = "clips.sealing.sqlite"

    let directory: URL
    let key: HistoryKey
    /// 一批抄几条。每批一个事务，断在哪一批，那一批就整个不算。
    var batch = 40
    /// 每抄完一批叫一次，告诉它一共抄了几条。测试用它在中途打断。
    var afterBatch: (Int) throws -> Void = { _ in }

    private var partial: URL { directory.appendingPathComponent(Self.partialName) }
    private var live: URL { directory.appendingPathComponent(ClipStore.fileName) }

    /// 抄到一半留下的文件。库已经是加密的了还留着，就是没用的。
    static func discardPartial(in directory: URL) {
        for suffix in ["", "-journal", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: directory.appendingPathComponent(partialName).path + suffix) }
    }

    /// `plain` 是已经打开的明文库，换完以后它会被关掉。
    func run(plain: Database) throws {
        var attempt = 0
        while true {
            let next = try openPartial(discarding: attempt > 0)
            // 抄和核对看的是旧库同一个时刻的样子。
            try plain.execute("BEGIN")
            let isSame: Bool
            do {
                try copy(from: plain, to: next)
                isSame = try Self.census(plain) == Self.census(next)
                try plain.execute("COMMIT")
            } catch {
                try? plain.execute("ROLLBACK")
                next.close()
                throw error
            }
            next.close()
            if isSame { break }
            // 上次抄到一半以后旧库又变过，比如中间用旧版打开过：把那一半扔掉，从头抄一遍。
            attempt += 1
            guard attempt < 2 else { throw StoreError(description: "历史加密后条数核对不上，这次没有换。旧的历史没有动，下次打开会再试") }
        }
        try swap(plain)
    }

    /// 接着用上次抄到一半的那个文件；不是这把密钥的，或者不完整的，就重新起一个。
    private func openPartial(discarding: Bool) throws -> Database {
        if discarding { Self.discardPartial(in: directory) }
        if FileManager.default.fileExists(atPath: partial.path) {
            if let db = try? Database(path: partial.path), (try? db.userVersion()) == ClipStore.schema,
               (try? db.query("SELECT value FROM vault WHERE name='check'") { $0.blob(0) })?.first == key.check {
                try db.execute("PRAGMA foreign_keys=ON")
                return db
            }
            Self.discardPartial(in: directory)
        }
        let db = try Database(path: partial.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: partial.path)
        try db.execute("PRAGMA auto_vacuum=INCREMENTAL")
        try db.execute("PRAGMA foreign_keys=ON")
        try db.transaction { try ClipStore.createTables(db, key) }
        return db
    }

    /// 加密后马上解开比一遍，和原来的一个字节不差才写进去。
    private func sealed(_ plain: Data, _ context: String) throws -> SQLValue {
        let sealed = try key.seal(plain, context: context)
        guard try key.open(sealed, context: context) == plain else { throw HistoryKey.unreadable }
        return .blob(sealed)
    }

    private func copy(from plain: Database, to next: Database) throws {
        // 很早的版本建的库里没有后面几张表。
        let hasSources = try plain.hasTable("clip_source"), hasThumbs = try plain.hasTable("clip_thumb")
        let hasReduced = try plain.hasTable("clip_reduced"), hasHandled = try plain.hasTable("clip_handled"), hasActivity = try plain.hasTable("activity")
        var last = try next.query("SELECT COALESCE(MAX(id),0) FROM clip") { $0.int64(0) }.first ?? 0
        var done = try next.query("SELECT COUNT(*) FROM clip") { $0.int(0) }.first ?? 0
        while true {
            let ids = try plain.query("SELECT id FROM clip WHERE id>? ORDER BY id LIMIT ?", [.int(last), .int(Int64(batch))]) { $0.int64(0) }
            guard let end = ids.last else { break }
            try next.transaction {
                for id in ids {
                    try autoreleasepool { try copyClip(id, from: plain, to: next, hasSources: hasSources, hasThumbs: hasThumbs, hasReduced: hasReduced, hasHandled: hasHandled) }
                }
            }
            last = end
            done += ids.count
            try afterBatch(done)
        }
        // 不带内容的记录整张抄；重跑时先清掉，不会抄成两份。
        try next.transaction {
            try next.execute("DELETE FROM activity")
            if hasActivity {
                try plain.scan("SELECT at,action FROM activity") { row in
                    try next.run("INSERT INTO activity(at,action) VALUES(?,?)", [.real(row.double(0)), .text(row.text(1) ?? "")])
                    return true
                }
            }
            // 编号接着旧库往下排：删掉的编号不会再给别的内容用。
            if let sequence = try plain.query("SELECT seq FROM sqlite_sequence WHERE name='clip'", [], { $0.int64(0) }).first {
                try next.run("DELETE FROM sqlite_sequence WHERE name='clip'")
                try next.run("INSERT INTO sqlite_sequence(name,seq) VALUES('clip',?)", [.int(sequence)])
            }
        }
    }

    private func copyClip(_ id: Int64, from plain: Database, to next: Database, hasSources: Bool, hasThumbs: Bool, hasReduced: Bool, hasHandled: Bool) throws {
        // 标题和正文按原样的字节读，不经过字符串，免得哪里被悄悄改写。正文大的另外读。
        let columns = "kind,title,CASE WHEN length(CAST(text AS BLOB))<\(Pages.threshold) THEN text END,source,fingerprint,used_at,pinned,bytes,width,height"
        guard let values = try plain.query("SELECT \(columns) FROM clip WHERE id=?", [.int(id)], { row -> [SQLValue] in
            let kind = row.text(0) ?? "", source = row.text(3) ?? ""
            let text = row.isNull(2) ? try plain.blob("clip", "text", rowID: id) : row.blob(2)
            var apps: Set<String> = [source]
            if hasSources { apps.formUnion(try plain.query("SELECT app FROM clip_source WHERE clip_id=?", [.int(id)]) { $0.text(0) ?? "" }) }
            return [
                .int(id), .text(kind), try sealed(row.blob(1), Sealed.title(id, kind)), try sealed(text, Sealed.text(id, kind)),
                try sealed(Data(source.utf8), Sealed.source(id)), try sealed(Data(ClipStore.joined(apps).utf8), Sealed.apps(id)),
                // 旧库里是内容的哈希，换成带密钥的记号。同样的内容以后再复制，还是认得出是同一条。
                .blob(key.mark(row.text(4) ?? "")), .real(row.double(5)), .int(row.int64(6)), .int(row.int64(7)),
                row.isNull(8) ? .null : .int(row.int64(8)), row.isNull(9) ? .null : .int(row.int64(9)),
            ]
        }).first else { return }
        try next.run("INSERT INTO clip(id,kind,title,text,source,apps,fingerprint,used_at,pinned,bytes,width,height) VALUES(?,?,?,?,?,?,?,?,?,?,?,?)", values)

        for part in try plain.query("SELECT rowid,item_index,type FROM clip_data WHERE clip_id=? ORDER BY item_index,type", [.int(id)], { (rowID: $0.int64(0), index: $0.int(1), type: $0.text(2) ?? "") }) {
            let data = try plain.blob("clip_data", "data", rowID: part.rowID)
            try next.run("INSERT INTO clip_data(clip_id,item_index,type,data) VALUES(?,?,?,?)", [.int(id), .int(Int64(part.index)), .text(part.type), try sealed(data, Sealed.data(id, part.index, part.type))])
        }
        if hasThumbs, let small = try plain.query("SELECT data FROM clip_thumb WHERE clip_id=?", [.int(id)], { $0.blob(0) }).first {
            try next.run("INSERT INTO clip_thumb(clip_id,data) VALUES(?,?)", [.int(id), try sealed(small, Sealed.thumb(id))])
        }
        if hasReduced, let original = try plain.query("SELECT original_bytes FROM clip_reduced WHERE clip_id=?", [.int(id)], { $0.int64(0) }).first {
            try next.run("INSERT INTO clip_reduced(clip_id,original_bytes) VALUES(?,?)", [.int(id), .int(original)])
        }
        if hasHandled, try !plain.query("SELECT 1 FROM clip_handled WHERE clip_id=?", [.int(id)], { $0.int(0) }).isEmpty {
            try next.run("INSERT INTO clip_handled(clip_id) VALUES(?)", [.int(id)])
        }
    }

    /// 两边各数一遍：几条、编号到哪、置顶几条、一共多大、各附表几行。只数还挂在条目上的，旧库里万一有没人认领的行，不算。
    static func census(_ db: Database) throws -> [Int64] {
        func numbers(_ sql: String, table: String) throws -> [Int64] {
            guard try db.hasTable(table) else { return [0, 0] }
            return try db.query(sql) { [$0.int64(0), $0.int64(1)] }.first ?? [0, 0]
        }
        let owned = "WHERE clip_id IN (SELECT id FROM clip)"
        return try db.query("SELECT COUNT(*),COALESCE(MAX(id),0),COALESCE(SUM(pinned),0),COALESCE(SUM(bytes),0),COALESCE(SUM(CAST(used_at AS INTEGER)),0),COUNT(width) FROM clip") { row in (0..<6).map { row.int64(Int32($0)) } }.first ?? []
            + numbers("SELECT COUNT(*),COALESCE(SUM(clip_id+item_index),0) FROM clip_data \(owned)", table: "clip_data")
            + numbers("SELECT COUNT(*),COALESCE(SUM(clip_id),0) FROM clip_thumb \(owned)", table: "clip_thumb")
            + numbers("SELECT COUNT(*),COALESCE(SUM(original_bytes),0) FROM clip_reduced \(owned)", table: "clip_reduced")
            + numbers("SELECT COUNT(*),COALESCE(SUM(clip_id),0) FROM clip_handled \(owned)", table: "clip_handled")
            + numbers("SELECT COUNT(*),0 FROM activity", table: "activity")
            + (try db.query("SELECT COALESCE(MAX(seq),0) FROM sqlite_sequence WHERE name='clip'") { [$0.int64(0)] }.first ?? [0])
    }

    /// 核对过了，把加密的那一份换到旧库的位置上。
    private func swap(_ plain: Database) throws {
        // 旧库刚记下、还没并进主文件的那一截先并进去。有别的程序正读着就并不完，这次先不换。
        let busy = try plain.query("PRAGMA wal_checkpoint(TRUNCATE)") { $0.int(0) }.first ?? 1
        guard busy == 0 else { throw StoreError(description: "旧的历史库正被别的程序占着，这次没有换，下次打开会再试", isBusy: true) }
        plain.close()
        let manager = FileManager.default
        // 旧库的这两个附属文件不能留给新库：名字一样，留着会被当成新库没写完的内容。
        let log = live.path + "-wal"
        guard ((try? manager.attributesOfItem(atPath: log))?[.size] as? Int ?? 0) == 0 else { throw StoreError(description: "旧的历史库还有没写完的内容，这次没有换，下次打开会再试", isBusy: true) }
        for side in [log, live.path + "-shm"] where manager.fileExists(atPath: side) { try manager.removeItem(atPath: side) }
        // 加密的那一份要先确实写到盘上：换过去以后明文的文件就没有了，这时断电不能两头落空。
        guard Self.flush(partial.path) else { throw StoreError(description: "加密好的历史没能确认写到盘上，这次没有换。旧的历史没有动，下次打开会再试") }
        // 一步到位：要么还是旧的明文库，要么已经是加密的，中间没有两个都不在的时候。
        guard rename(partial.path, live.path) == 0 else { throw StoreError(description: "加密好的历史没有换上（\(errno)），旧的历史没有动，下次打开会再试") }
        // 改名也要落盘。
        _ = Self.flush(directory.path)
    }

    /// 让系统把这个文件（或目录）真的写到盘上，不只是交给磁盘的缓存。
    private static func flush(_ path: String) -> Bool {
        let handle = Darwin.open(path, O_RDONLY)
        guard handle >= 0 else { return false }
        defer { Darwin.close(handle) }
        // 有的盘不支持彻底落盘，退而求其次。
        return fcntl(handle, F_FULLFSYNC) == 0 || fsync(handle) == 0
    }
}

import CoreGraphics
import CryptoKit
import Foundation
@testable import ShaodaiCore

/// 0.9.0 及以前的明文历史库，照那时的建表和保存语句造。只给测试用，内容都是编的。
struct LegacyLibrary {
    let db: Database
    let file: URL

    /// `sideTables` 关掉，就是最早那几版建的库：只有两张表。
    init(directory: URL, sideTables: Bool = true) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        file = directory.appendingPathComponent("clips.sqlite")
        db = try Database(path: file.path)
        try db.execute("PRAGMA auto_vacuum=INCREMENTAL")
        try db.execute("PRAGMA journal_mode=WAL")
        try db.execute("PRAGMA foreign_keys=ON")
        try db.execute("PRAGMA secure_delete=ON")
        guard try db.userVersion() == 0 else { return }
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
        guard sideTables else { return }
        try db.execute("CREATE TABLE IF NOT EXISTS clip_thumb(clip_id INTEGER PRIMARY KEY REFERENCES clip(id) ON DELETE CASCADE, data BLOB NOT NULL)")
        try db.execute("CREATE TABLE IF NOT EXISTS clip_reduced(clip_id INTEGER PRIMARY KEY REFERENCES clip(id) ON DELETE CASCADE, original_bytes INTEGER NOT NULL)")
        try db.execute("CREATE TABLE IF NOT EXISTS clip_handled(clip_id INTEGER PRIMARY KEY REFERENCES clip(id) ON DELETE CASCADE)")
        try db.execute("CREATE TABLE IF NOT EXISTS activity(at REAL NOT NULL, action TEXT NOT NULL)")
        try db.execute("CREATE TABLE IF NOT EXISTS clip_source(clip_id INTEGER NOT NULL REFERENCES clip(id) ON DELETE CASCADE, app TEXT NOT NULL, PRIMARY KEY(clip_id, app)) WITHOUT ROWID")
    }

    private var hasSources: Bool { (try? db.hasTable("clip_source")) == true }

    /// 和 0.9.0 的 `save` 一样：重复的内容只更新时间和来源。
    @discardableResult
    func save(_ draft: ClipDraft, at date: Date) throws -> Int64 {
        try db.transaction {
            if let id = try db.query("SELECT id FROM clip WHERE fingerprint=?", [.text(draft.fingerprint)], { $0.int64(0) }).first {
                if hasSources {
                    try db.run("INSERT OR IGNORE INTO clip_source(clip_id,app) SELECT id,COALESCE(source,'') FROM clip WHERE id=?", [.int(id)])
                    try db.run("INSERT OR IGNORE INTO clip_source(clip_id,app) VALUES(?,?)", [.int(id), .text(draft.sourceBundleID ?? "")])
                }
                try db.run("UPDATE clip SET used_at=?, source=COALESCE(?, source) WHERE id=?", [.real(date.timeIntervalSince1970), .optionalText(draft.sourceBundleID), .int(id)])
                return id
            }
            try db.run("INSERT INTO clip(kind,title,text,source,fingerprint,used_at,bytes,width,height) VALUES(?,?,?,?,?,?,?,?,?)", [
                .text(draft.kind.rawValue), .text(draft.title), .text(draft.text), .optionalText(draft.sourceBundleID), .text(draft.fingerprint),
                .real(date.timeIntervalSince1970), .int(Int64(draft.byteSize)),
                draft.pixelSize.map { .int(Int64($0.width)) } ?? .null, draft.pixelSize.map { .int(Int64($0.height)) } ?? .null,
            ])
            let id = db.lastInsertID
            for part in draft.representations {
                try db.run("INSERT INTO clip_data(clip_id,item_index,type,data) VALUES(?,?,?,?)", [.int(id), .int(Int64(part.itemIndex)), .text(part.type), .blob(part.data)])
            }
            if hasSources { try db.run("INSERT OR IGNORE INTO clip_source(clip_id,app) VALUES(?,?)", [.int(id), .text(draft.sourceBundleID ?? "")]) }
            return id
        }
    }

    func count() throws -> Int { try db.query("SELECT COUNT(*) FROM clip") { $0.int(0) }.first ?? 0 }

    /// 把还在 `-wal` 里的并进主文件再关掉，像应用正常退出那样。
    func close() {
        _ = try? db.query("PRAGMA wal_checkpoint(TRUNCATE)") { $0.int(0) }
        db.close()
    }
}

/// 目录里所有文件的内容。`except` 里的不看（示例密钥就放在旁边）。
func everyByte(in directory: URL, except: Set<String> = ["sample.key"]) -> [String: Data] {
    var result: [String: Data] = [:]
    for name in (try? FileManager.default.subpathsOfDirectory(atPath: directory.path)) ?? [] where !except.contains(name) {
        var isFolder: ObjCBool = false
        let path = directory.appendingPathComponent(name).path
        if FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), !isFolder.boolValue { result[name] = (try? Data(contentsOf: URL(fileURLWithPath: path))) ?? Data() }
    }
    return result
}

/// 目录里有哪些文件。SQLite 的 -wal、-shm 关掉以后也留着，不算。
func fileNames(in directory: URL) -> Set<String> {
    Set(((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).filter { !$0.hasSuffix("-wal") && !$0.hasSuffix("-shm") })
}

/// 这些明文有没有原样出现在磁盘上的任何一个文件里。返回找到的。
func plaintextLeft(in directory: URL, _ marks: [Data]) -> [String] {
    everyByte(in: directory).flatMap { name, bytes in marks.filter { !$0.isEmpty && bytes.range(of: $0) != nil }.map { "\(name)：\(String(decoding: $0.prefix(24), as: UTF8.self))" } }
}

func digest(_ file: URL) -> String { SHA256.hash(data: (try? Data(contentsOf: file)) ?? Data()).description }

/// 数着密钥被问了几次、被要求新建了几次。
final class KeyUse: @unchecked Sendable {
    private let lock = NSLock()
    private var counts = (reads: 0, creates: 0)
    var reads: Int { lock.withLock { counts.reads } }
    var creates: Int { lock.withLock { counts.creates } }

    func watching(_ source: HistoryKeySource) -> HistoryKeySource {
        HistoryKeySource(read: {
            self.lock.withLock { self.counts.reads += 1 }
            return try source.read()
        }, create: {
            self.lock.withLock { self.counts.creates += 1 }
            return try source.create()
        })
    }
}

/// 压不小的假图，几百 KB，加密时要分成好几块。
func noisyImage(_ width: Int, _ height: Int, seed: UInt32 = 7) -> Data {
    var state = seed
    let bytes = Data((0..<width * height * 4).map { index -> UInt8 in
        state = state &* 1_664_525 &+ 1_013_904_223
        return index % 4 == 3 ? 255 : UInt8(truncatingIfNeeded: state >> 24)
    })
    let picture = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: CGDataProvider(data: bytes as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    return ImageCodec.png(picture, scale: 1)!
}

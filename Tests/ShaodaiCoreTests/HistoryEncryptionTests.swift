import CoreGraphics
import CryptoKit
import Foundation
import Testing
@testable import ShaodaiCore

// 这里的历史、密钥都是编的，放在临时目录里：不碰真实的历史，也不碰钥匙串。

private func words(_ value: String, _ app: String? = "com.example.notes") -> ClipDraft { ClipDraftBuilder.build(items: [[PasteType.string: Data(value.utf8)]], sourceBundleID: app)! }
private func picture(_ data: Data, _ app: String? = "com.example.viewer") -> ClipDraft { ClipDraftBuilder.build(items: [[PasteType.png: data]], sourceBundleID: app)! }
private func paths(_ values: [String]) -> ClipDraft { ClipDraftBuilder.build(items: values.map { [PasteType.fileURL: URL(fileURLWithPath: $0).dataRepresentation] }, sourceBundleID: "com.example.files")! }
private func scratch(_ name: String) -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("shaodai-\(name)-\(UUID().uuidString)") }
private func version(_ file: URL) throws -> Int { try Database(path: file.path).userVersion() }
private func hex(_ text: String) -> Data { Data(stride(from: 0, to: text.count - 1, by: 2).compactMap { UInt8(text.dropFirst($0).prefix(2), radix: 16) }) }

// MARK: - 加密和解密

@Suite struct HistoryKeyTests {
    private let key = HistoryKey.random()
    private let whole = HistoryKey.chunk + HistoryKey.overhead

    private func bytes(_ count: Int) -> Data { Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 / 251) }) }

    @Test func roundTripsEverySize() throws {
        for count in [0, 1, 27, 28, 65535, 65536, 65537, 131_072, 131_073, 300_000] {
            let plain = bytes(count), sealed = try key.seal(plain, context: "clip/1/text/text")
            #expect(sealed.count == HistoryKey.sealedCount(count), "\(count)")
            #expect(try key.open(sealed, context: "clip/1/text/text") == plain, "\(count)")
            let layout = try #require(HistoryKey.layout(sealed.count))
            #expect(layout.plain == count && layout.chunks == max(1, (count + 65535) / 65536), "\(count)")
            if count >= 28 { #expect(sealed.range(of: plain.prefix(28)) == nil, "密文里找不到原文") }
        }
    }

    @Test func sameContentLooksDifferentEveryTime() throws {
        let plain = bytes(100)
        let first = try key.seal(plain, context: "a"), second = try key.seal(plain, context: "a")
        #expect(first != second && first.count == second.count)
    }

    @Test func opensOnlyWithTheSameKeyInTheSamePlaceUntouched() throws {
        let place = "clip/7/text/text", plain = bytes(200_000), sealed = try key.seal(plain, context: place)
        #expect(throws: StoreError.self) { _ = try HistoryKey.random().open(sealed, context: place) }
        // 挪到别的条目、别的栏，或者条目的种类被改过。
        for other in ["clip/8/text/text", "clip/7/title/text", "clip/7/text/link", ""] { #expect(throws: StoreError.self) { _ = try key.open(sealed, context: other) } }
        // 改一个字节：版本、随机数、密文、校验。
        for index in [0, 1, 20, 70_000, sealed.count - 1] {
            var broken = sealed
            broken[index] ^= 1
            #expect(throws: StoreError.self, "第 \(index) 个字节") { _ = try key.open(broken, context: place) }
        }
        // 截掉最后一块、截掉一点、多出一截、两块对调。
        #expect(throws: StoreError.self) { _ = try key.open(Data(sealed.prefix(1 + 3 * whole)), context: place) }
        #expect(throws: StoreError.self) { _ = try key.open(Data(sealed.dropLast(5)), context: place) }
        #expect(throws: StoreError.self) { _ = try key.open(sealed + Data([0]), context: place) }
        var swapped = Data(sealed.prefix(1))
        swapped += sealed[1 + whole..<1 + 2 * whole] + sealed[1..<1 + whole] + sealed[(1 + 2 * whole)...]
        #expect(swapped.count == sealed.count)
        #expect(throws: StoreError.self) { _ = try key.open(swapped, context: place) }
        #expect(throws: StoreError.self) { _ = try key.open(Data(), context: place) }
    }

    /// 命令行和小结只要开头一段：只读、只解前面几块。
    @Test func opensJustTheBeginning() throws {
        let plain = bytes(200_000), sealed = try key.seal(plain, context: "c")
        #expect(try key.open(Data(sealed.prefix(1 + whole)), total: sealed.count, context: "c") == plain.prefix(65536))
        #expect(try key.open(Data(sealed.prefix(1 + 2 * whole + 100)), total: sealed.count, context: "c") == plain.prefix(131_072), "不完整的那一块不算")
        #expect(try key.open(Data(sealed.prefix(1)), total: sealed.count, context: "c").isEmpty)
        #expect(try key.open(sealed, total: sealed.count, context: "c") == plain)
        // 不是从 0 开始数的切片也一样。
        let slice = (Data([9, 9, 9]) + sealed).dropFirst(3)
        #expect(try key.open(slice, context: "c") == plain)
        // 大的内容一块一块要，不用整段密文都在手上。
        var asked: [Range<Int>] = []
        let opened = try key.open(total: sealed.count, context: "c") { range in
            asked.append(range)
            return sealed[range]
        }
        #expect(opened == plain && asked.count == 5 && asked.allSatisfy { $0.count <= whole })
    }

    @Test func marksAndChecksNeedTheKey() {
        let other = HistoryKey.random()
        #expect(key.mark("abc") == key.mark("abc") && key.mark("abc") != key.mark("abd") && key.mark("abc") != other.mark("abc"))
        #expect(key.mark("abc").count == 32 && key.check != other.check && key.check != key.mark("check"))
        #expect(key.check.range(of: key.data.prefix(8)) == nil)
        #expect(HistoryKey(Data(count: 31)) == nil && HistoryKey(Data(count: 33)) == nil && HistoryKey(Data()) == nil && HistoryKey(key.data) == key)
    }

    @Test func impossibleLengthsAreRejected() {
        for count in [0, 1, 28, 1 + whole + 10, 1 + whole + 28] { #expect(HistoryKey.layout(count) == nil, "\(count)") }
        #expect(HistoryKey.layout(29)?.plain == 0 && HistoryKey.layout(1 + whole)?.chunks == 1 && HistoryKey.layout(1 + whole + 29)?.plain == 65537)
    }

    /// 放在文件里的密钥（测试、预览、示例数据用）：只建一次，不覆盖，坏了不当成没有。
    @Test func fileKeysAreMadeOnceAndNeverReplaced() throws {
        let directory = scratch("key"), file = directory.appendingPathComponent("sample.key")
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = HistoryKeySource.sample(in: directory)
        #expect(try source.read() == nil)
        #expect(throws: StoreError.self) { _ = try source.readOnly.create() }
        #expect(!FileManager.default.fileExists(atPath: file.path), "只读的来源建不出密钥")
        let key = try source.create()
        #expect(try source.read() == key && source.readOnly.read() == key)
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
        #expect(throws: (any Error).self) { _ = try source.create() }
        #expect(try source.read() == key, "已经有的不会被换掉")
        try Data(count: 5).write(to: file)
        #expect(throws: StoreError.self) { _ = try source.read() }
        #expect(try Data(contentsOf: file) == Data(count: 5))
    }
}

// MARK: - 落盘的是密文

@Suite struct EncryptedStoreTests {
    let directory = scratch("sealed")
    private let base = Date(timeIntervalSince1970: 1_798_000_000)
    private var file: URL { directory.appendingPathComponent("clips.sqlite") }

    @Test func nothingReadableIsLeftOnDisk() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = HistoryKey.random(), image = noisyImage(400, 300)
        let long = String(repeating: "一段很长的假内容，用来占满好几块。", count: 12_000)
        let drafts = [words("假的会议纪要：周四三点"), words("https://example.com/fake-path?token=fake", "com.example.browser"), paths(["/Users/fake/合同/报价单.pdf"]), picture(image), words(long)]
        #expect(image.count > Pages.threshold && long.utf8.count > 3 * HistoryKey.chunk)
        var marks = [
            "假的会议纪要", "周四三点", "example.com/fake-path", "报价单", "/Users/fake", "com.example.browser", "com.example.notes", "com.example.viewer", "用来占满好几块",
        ].map { Data($0.utf8) } + [image.subdata(in: 2000..<2064), image.subdata(in: image.count - 200..<image.count - 136), key.data]
        // 以前库里放的是内容的哈希，现在没有了：十六进制的、原始字节的都找不到。
        for draft in drafts { marks += [Data(draft.fingerprint.utf8), hex(draft.fingerprint)] }
        var ids: [Int64] = []
        do {
            let store = try ClipStore(directory: directory, keys: .fixed(key))
            for (index, draft) in drafts.enumerated() { ids.append(try await store.save(draft, at: base.addingTimeInterval(Double(index)))) }
            let small = try #require(try await store.thumbnail(of: ids[3]))
            marks.append(small.subdata(in: 100..<164))
            try await store.log(action: "translate")
            #expect(try await store.save(drafts[0], at: base.addingTimeInterval(50)) == ids[0], "同样的内容再复制，还认得出是同一条")
            // 应用开着时，刚记下的还在 -wal 里，那里面也只有密文。
            #expect(everyByte(in: directory).keys.contains("clips.sqlite-wal"))
            #expect(plaintextLeft(in: directory, marks) == [])
        }
        #expect(plaintextLeft(in: directory, marks) == [])
        // 特意不加密的：种类、数据的类型名、用过哪个动作。
        let stored = try Data(contentsOf: file)
        for plain in ["translate", PasteType.png, "image"] { #expect(stored.range(of: Data(plain.utf8)) != nil, "\(plain)") }

        // 换一个连接、同一把密钥，都读得回来。
        let store = try ClipStore(directory: directory, keys: .fixed(key))
        let items = try await store.items()
        #expect(items.map(\.id) == [ids[0], ids[4], ids[3], ids[2], ids[1]])
        #expect(items.map(\.title) == [drafts[0], drafts[4], drafts[3], drafts[2], drafts[1]].map(\.title))
        #expect(items.map(\.sourceBundleID) == ["com.example.notes", "com.example.notes", "com.example.viewer", "com.example.files", "com.example.browser"])
        for (id, draft) in zip(ids, drafts) {
            #expect(try await store.text(of: id) == draft.text)
            #expect(try await store.representations(of: id) == draft.representations)
        }
        #expect(try await store.items(matching: "报价单").map(\.id) == [ids[2]])
        #expect(try await store.items(matching: "FAKE-path").map(\.id) == [ids[1]])
        #expect(try await store.items(matching: "好几块 假内容").map(\.id) == [ids[4]])
        #expect(try await store.items(matching: "没有这个词").isEmpty)
        #expect(try await store.activity(from: .distantPast, to: .distantFuture) == ["translate": 1])
    }

    /// 搜索是解开了在内存里找的，规矩和以前用 LIKE 时一样。
    @Test func searchesAfterDecrypting() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ClipStore(directory: directory)
        let long = try await store.save(words(String(repeating: "填", count: 400_000) + " 压在最后的Needle"), at: base)
        let upper = try await store.save(words("Ünïcode ÀB 大写 HELLO"), at: base.addingTimeInterval(1))
        let file = try await store.save(paths(["/Users/fake/图/海边.JPG"]), at: base.addingTimeInterval(2))
        let other = try await store.save(paths(["/Users/fake/表/预算.xlsx"]), at: base.addingTimeInterval(3))
        let image = try await store.save(picture(makeImage(8, 8)), at: base.addingTimeInterval(4))
        #expect(try await store.items(matching: "needle").map(\.id) == [long], "几十万字的正文也搜得到最后一个词")
        #expect(try await store.items(matching: "hello").map(\.id) == [upper])
        #expect(try await store.items(matching: "àb").isEmpty, "只有英文字母不分大小写")
        #expect(try await store.items(matching: "海边 fake").map(\.id) == [file], "文件搜的是完整路径")
        #expect(try await store.items(filter: .media).map(\.id) == [image, file], "多媒体要解开路径看后缀")
        #expect(try await store.items(filter: .media, limit: 1).map(\.id) == [image])
        #expect(try await store.items(limit: 2).map(\.id) == [image, other])
        #expect(try await store.items(matching: "填", limit: 0).isEmpty)
        // 接着打字时上一次的搜索被取消：不把整个库解完，马上停下。不搜的时候照常列。
        let dropped = try await Task { withUnsafeCurrentTask { $0?.cancel() }; return try await (store.items(matching: "hello").count, store.items().count) }.value
        #expect(dropped == (0, 5))
        // 正好是这段字的才删，长度一样、内容不一样的留着。
        try await store.save(words("甲乙丙丁"), at: base.addingTimeInterval(5))
        try await store.save(words("戊己庚辛"), at: base.addingTimeInterval(6))
        try await store.delete(text: "甲乙丙丁")
        #expect(try await store.items(matching: "甲乙丙丁").isEmpty)
        #expect(try await store.items(matching: "戊己庚辛").count == 1)
    }

    /// 找词的办法是跳着找的，结果要和一个个位置老实看的一模一样。
    @Test func findsWordsLikeLookingAtEveryPosition() {
        var state: UInt64 = 99
        func next(_ bound: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(bound))
        }
        func plain(_ text: [UInt8], _ word: [UInt8]) -> Bool {
            guard text.count >= word.count else { return false }
            let lower = text.map { $0 >= 65 && $0 <= 90 ? $0 | 0x20 : $0 }
            return (0...(text.count - word.count)).contains { Array(lower[$0..<$0 + word.count]) == word }
        }
        let pieces = ["a", "B", "z", "Q", "1", ".", "会", "议", "改", "伙", "é", "😀", "/", "x"]
        var wrong = 0, found = 0
        for _ in 0..<4000 {
            let text = Array((0..<next(40)).map { _ in pieces[next(pieces.count)] }.joined().utf8)
            let word = Match.folded(Array((0..<1 + next(3)).map { _ in pieces[next(pieces.count)] }.joined().utf8))
            // 放在一段更长的数据中间，从不是 0 的位置开始。
            let data = (Data([0x41, 0xE4]) + Data(text) + Data([0xBC]))[2..<2 + text.count]
            let expected = plain(text, word)
            if Match.contains(data, word) != expected { wrong += 1 }
            if expected { found += 1 }
        }
        #expect(wrong == 0 && found > 400 && found < 3600)
        #expect(Match.contains(Data("任何字".utf8), []) && !Match.contains(Data(), Array("a".utf8)) && !Match.contains(Data("短".utf8), Array("短一点".utf8)))
    }

    /// 库里被改过、挪过的条目解不开，别的照常用，这一条还删得掉。
    @Test func tamperedRowsDoNotBreakTheRest() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ClipStore(directory: directory)
        for (index, value) in ["第一句假话", "第二句假话", "第三句假话", "第四句假话"].enumerated() { try await store.save(words(value), at: base.addingTimeInterval(Double(index))) }
        do {
            let db = try Database(path: file.path)
            // 2：正文改了一个字节。3：换成了 1 的正文。4：种类被改了。
            var text = try #require(try db.query("SELECT text FROM clip WHERE id=2") { $0.blob(0) }.first)
            text[text.count / 2] ^= 1
            try db.run("UPDATE clip SET text=? WHERE id=2", [.blob(text)])
            try db.execute("UPDATE clip SET text=(SELECT text FROM clip WHERE id=1) WHERE id=3")
            try db.execute("UPDATE clip SET kind='link' WHERE id=4")
        }
        let items = try await store.items()
        #expect(items.map(\.id) == [4, 3, 2, 1] && items.map(\.title) == [ClipStore.unreadableTitle, "第三句假话", "第二句假话", "第一句假话"])
        #expect(try await store.items(matching: "假话").map(\.id) == [1], "搜的时候跳过解不开的")
        #expect(try await store.text(of: 1) == "第一句假话")
        for id in [2, 3, 4] as [Int64] { await #expect(throws: StoreError.self) { _ = try await store.text(of: id) } }
        #expect(try await store.digestClips(from: .distantPast, to: .distantFuture).map(\.id) == [1])
        for id in [2, 3, 4] as [Int64] { try await store.delete(id: id) }
        #expect(try await store.items().map(\.id) == [1])
    }
}

// MARK: - 密钥不在、不对、拿不到

@Suite struct LostKeyTests {
    let directory = scratch("lost")
    private let base = Date(timeIntervalSince1970: 1_798_000_000)
    private var file: URL { directory.appendingPathComponent("clips.sqlite") }
    private var keyFile: URL { directory.appendingPathComponent("sample.key") }

    private func fill(_ keys: HistoryKeySource) async throws {
        let store = try ClipStore(directory: directory, keys: keys)
        try await store.save(words("一句假的旧内容"), at: base)
        try await store.save(picture(makeImage(20, 10)), at: base.addingTimeInterval(1))
    }

    private func failure(_ keys: HistoryKeySource) -> StoreError? {
        do {
            _ = try ClipStore(directory: directory, keys: keys)
            return nil
        } catch { return error as? StoreError }
    }

    /// 库在、密钥不在：不新建一把顶上，库文件不动，等用户决定。
    @Test func missingKeyLeavesEverythingAlone() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try await fill(.sample(in: directory))
        try FileManager.default.removeItem(at: keyFile)
        let before = digest(file), use = KeyUse()
        let error = try #require(failure(use.watching(.sample(in: directory))))
        #expect(error.keyIsGone && !error.isBusy && use.creates == 0)
        #expect(!FileManager.default.fileExists(atPath: keyFile.path) && digest(file) == before)
        #expect(!error.description.contains("假的"))
    }

    @Test func wrongKeyIsNotAccepted() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = HistoryKey.random()
        try await fill(.fixed(key))
        let before = digest(file)
        #expect(failure(.fixed(.random()))?.keyIsGone == true && digest(file) == before)
        #expect(try await ClipStore(directory: directory, keys: .fixed(key)).items().count == 2, "原来那把还开得了")
    }

    /// 钥匙串拒绝、锁着、里面的东西坏了：都不是「没有」，不能新建，也不说成密钥丢了。
    @Test func unavailableOrBrokenKeyIsNotTreatedAsMissing() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let use = KeyUse(), refused = use.watching(HistoryKeySource(read: { throw StoreError(description: "钥匙串没有给") }, create: { .random() }))
        // 还没有历史。
        #expect(failure(refused)?.keyIsGone == false && use.creates == 0)
        #expect((try? Data(contentsOf: file))?.isEmpty != false, "没拿到密钥，什么都没写")
        // 已经有加密的历史。
        try FileManager.default.removeItem(at: directory)
        try await fill(.sample(in: directory))
        let before = digest(file)
        #expect(failure(refused)?.keyIsGone == false && use.creates == 0 && digest(file) == before)
        try Data(count: 7).write(to: keyFile)
        #expect(failure(.sample(in: directory))?.keyIsGone == false && digest(file) == before)
        #expect(try Data(contentsOf: keyFile) == Data(count: 7), "坏了的密钥不会被悄悄换成新的")
    }

    /// 用户决定重新开始：旧的只改名，不删；哪天密钥找回来了，换回去还能读。
    @Test func startingOverKeepsTheOldFile() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let lost = HistoryKey.random(), now = Date(timeIntervalSince1970: 1_798_000_000)
        try await fill(.fixed(lost))
        let before = digest(file)
        #expect(failure(.sample(in: directory))?.keyIsGone == true)

        let aside = try #require(try ClipStore.setAside(in: directory, now: now))
        #expect(aside.lastPathComponent.hasPrefix("clips.unreadable-") && aside.pathExtension == "sqlite" && digest(aside) == before)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        do {
            let fresh = try ClipStore(directory: directory, keys: .sample(in: directory))
            #expect(try await fresh.items().isEmpty)
            try await fresh.save(words("重新开始后的第一句"), at: base)
        }
        #expect(try HistoryKeySource.sample(in: directory).read() != nil && digest(aside) == before)
        // 同一秒里再来一次，也不会盖掉上一份。
        let second = try #require(try ClipStore.setAside(in: directory, now: now))
        #expect(second != aside && digest(aside) == before)
        #expect(try ClipStore.setAside(in: directory, now: now) == nil, "没有历史库时什么都不做")

        let restored = scratch("restored")
        defer { try? FileManager.default.removeItem(at: restored) }
        try FileManager.default.createDirectory(at: restored, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: aside, to: restored.appendingPathComponent("clips.sqlite"))
        #expect(try await ClipStore(directory: restored, keys: .fixed(lost)).items().map(\.title).contains("一句假的旧内容"))
    }

    @Test func newerLibrariesAreLeftAlone() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try await fill(.sample(in: directory))
        try Database(path: file.path).execute("PRAGMA user_version=3")
        let before = digest(file)
        #expect(failure(.sample(in: directory))?.keyIsGone == false && digest(file) == before)
    }

    /// 给测试和示例数据用的入口，不认正式的数据目录。
    @Test func sampleKeysAreRefusedForTheRealLibrary() {
        #expect(throws: StoreError.self) { _ = try ClipStore(directory: ClipStore.standardDirectory) }
    }
}

// MARK: - 旧版的明文库换成加密的

@Suite struct HistorySealingTests {
    let directory = scratch("upgrade")
    private let base = Date(timeIntervalSince1970: 1_798_000_000)
    private var file: URL { directory.appendingPathComponent("clips.sqlite") }
    private var partial: URL { directory.appendingPathComponent(Sealing.partialName) }
    private struct Stop: Error {}

    // 造一次就够，每个测试都用同一份。
    private static let image = noisyImage(400, 300), thumb = makeImage(64, 48), small = makeImage(30, 20, gray: 0.2)
    private static let long = String(repeating: "旧版里一段很长的假内容，够分成好几块。", count: 14_000)
    private static let drafts = [
        words("假的第一条：置顶的地址"), words("https://example.com/old-link", "com.example.browser"), paths(["/Users/fake/旧资料/纪要.pdf", "/Users/fake/旧资料/草图.png"]),
        picture(image, nil), words(long), picture(small), words("先在群里复制的假话", "com.example.workchat"), words("已经处理过的假待办"), words("后来删掉的假话"),
    ]
    private var image: Data { Self.image }
    private var thumb: Data { Self.thumb }
    private var small: Data { Self.small }
    private var drafts: [ClipDraft] { Self.drafts }
    private var marks: [Data] {
        ["假的第一条", "example.com/old-link", "旧资料", "纪要.pdf", "够分成好几块", "群里复制的假话", "假待办", "com.example.workchat", "com.example.browser", "com.example.notes"].map { Data($0.utf8) }
            + [image.subdata(in: 2000..<2064), thumb.subdata(in: 40..<thumb.count - 20), small.subdata(in: 40..<small.count - 20)] + drafts.flatMap { [Data($0.fingerprint.utf8), hex($0.fingerprint)] }
    }

    /// 0.9.0 用过一阵子的库：置顶、图片和缩略图、只剩缩影的、处理过的、从两个应用复制过的、来历不明的、删掉过的。
    @discardableResult
    private func makeOld(sideTables: Bool = true, close: Bool = true) throws -> LegacyLibrary {
        let old = try LegacyLibrary(directory: directory, sideTables: sideTables)
        for (index, draft) in drafts.enumerated() { #expect(try old.save(draft, at: base.addingTimeInterval(Double(index) * 10)) == Int64(index + 1)) }
        try old.db.execute("UPDATE clip SET pinned=1 WHERE id=1")
        try old.db.execute("DELETE FROM clip WHERE id=9")
        if sideTables {
            try old.save(words("先在群里复制的假话", "com.example.notes"), at: base.addingTimeInterval(100))
            try old.db.run("INSERT INTO clip_thumb(clip_id,data) VALUES(4,?)", [.blob(thumb)])
            try old.db.execute("INSERT INTO clip_reduced(clip_id,original_bytes) VALUES(6,123456)")
            try old.db.execute("INSERT INTO clip_handled(clip_id) VALUES(8)")
            for (at, action) in [(5.0, "translate"), (6.0, "translate"), (7.0, "copy")] { try old.db.run("INSERT INTO activity(at,action) VALUES(?,?)", [.real(base.timeIntervalSince1970 + at), .text(action)]) }
        }
        if close { old.close() }
        return old
    }

    /// 换完以后，应用里看到的和旧库里的一样。
    private func expectEverythingCameOver(_ store: ClipStore, sideTables: Bool = true, in directory: URL? = nil, keys: HistoryKeySource? = nil) async throws {
        let directory = directory ?? self.directory, items = try await store.items(), drafts = drafts
        #expect(items.map(\.id) == (sideTables ? [1, 7, 8, 6, 5, 4, 3, 2] : [1, 8, 7, 6, 5, 4, 3, 2]))
        for item in items {
            let draft = drafts[Int(item.id) - 1]
            #expect(item.kind == draft.kind && item.title == draft.title && item.pixelSize == draft.pixelSize && item.byteSize == draft.byteSize, "第 \(item.id) 条")
            #expect(item.usedAt == base.addingTimeInterval(item.id == 7 && sideTables ? 100 : Double(item.id - 1) * 10) && item.pinned == (item.id == 1))
            #expect(try await store.text(of: item.id) == draft.text, "第 \(item.id) 条")
            #expect(try await store.representations(of: item.id) == draft.representations, "第 \(item.id) 条")
        }
        #expect(items.map(\.sourceBundleID) == (sideTables ? ["com.example.notes", "com.example.notes", "com.example.notes", "com.example.viewer", "com.example.notes", nil, "com.example.files", "com.example.browser"]
                                                          : ["com.example.notes", "com.example.notes", "com.example.workchat", "com.example.viewer", "com.example.notes", nil, "com.example.files", "com.example.browser"]))
        if sideTables {
            #expect(try await store.thumbnail(of: 4) == thumb, "存过的缩略图原样带过来")
            #expect(items.filter(\.isReduced).map(\.id) == [6])
            #expect(try await store.bytesSaved() == 123_456 - drafts[5].byteSize)
            #expect(try await store.handled() == [8])
            #expect(try await store.activity(from: .distantPast, to: .distantFuture) == ["translate": 2, "copy": 1])
        }
        // 同样的内容再复制，认得出是原来那一条；新的内容接着旧的编号往下排，删掉的 9 不再用。
        #expect(try await store.save(drafts[1], at: base.addingTimeInterval(500)) == 2)
        #expect(try await store.save(words("换成加密以后新记的一句"), at: base.addingTimeInterval(501)) == 10)
        // 从名单里的应用复制过、来历不明的，命令照样不给。
        let list = ShareCommand.run(["clips", "list", "--limit", "500"], host: .init(settings: .init(isEnabled: true, blockedApps: ["com.example.workchat"]), directory: directory, keys: keys ?? .sample(in: directory), appVersion: "9.9.9"))
        let json = try #require(try JSONSerialization.jsonObject(with: list.stdout) as? [String: Any])
        #expect(Set((json["clips"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? Int }) == [1, 2, 3, 5, 6, 8, 10] && json["withheld"] as? Int == 2)
    }

    @Test func oldLibraryBecomesEncryptedWithNothingLost() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try makeOld()
        #expect(try version(file) == 1 && !plaintextLeft(in: directory, marks).isEmpty, "旧库是明文的")
        do {
            let store = try ClipStore(directory: directory)
            #expect(try version(file) == 2)
            try await expectEverythingCameOver(store)
            #expect(plaintextLeft(in: directory, marks) == [])
        }
        // 核对过才换上去，换完明文的那个文件就没有了：目录里只剩加密的库和（测试用的）密钥。
        #expect(fileNames(in: directory) == ["clips.sqlite", "sample.key"])
        #expect(plaintextLeft(in: directory, marks) == [])
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
        // 再打开就是普通的打开，不会再换一遍。
        #expect(try await ClipStore(directory: directory).items().count == 9)
        #expect(try version(file) == 2 && fileNames(in: directory) == ["clips.sqlite", "sample.key"])
    }

    /// 很早的版本只有两张表。
    @Test func veryOldLibrariesWithoutSideTables() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try makeOld(sideTables: false)
        try await expectEverythingCameOver(try ClipStore(directory: directory), sideTables: false)
    }

    /// 旧版第一次建库没建成，只留下几张空的附表：照样能从头建一个加密的。
    @Test func halfMadeOldLibraryStartsFresh() async throws {
        let directory = scratch("half-made")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("clips.sqlite")
        do {
            let db = try Database(path: file.path)
            try db.execute("CREATE TABLE clip_thumb(clip_id INTEGER PRIMARY KEY, data BLOB NOT NULL)")
            try db.execute("CREATE TABLE activity(at REAL NOT NULL, action TEXT NOT NULL)")
            db.close()
        }
        let store = try ClipStore(directory: directory)
        try await store.save(words("建好以后存的第一条假话"))
        #expect(try await store.items().map(\.title) == ["建好以后存的第一条假话"])
        #expect(try version(file) == 2 && plaintextLeft(in: directory, [Data("建好以后存的第一条假话".utf8)]) == [])
    }

    @Test func emptyOldLibrary() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try LegacyLibrary(directory: directory).close()
        let store = try ClipStore(directory: directory)
        #expect(try await store.items().isEmpty && version(file) == 2)
        #expect(try await store.save(words("第一句"), at: base) == 1)
    }

    /// 上次没正常退出：刚记下的内容还只在 -wal 里。
    @Test func contentStillInTheLogComesOver() async throws {
        let crashed = scratch("crashed")
        defer { for folder in [directory, crashed] { try? FileManager.default.removeItem(at: folder) } }
        let old = try makeOld(close: false)
        #expect(try (FileManager.default.attributesOfItem(atPath: file.path + "-wal")[.size] as? Int ?? 0) > 0)
        // 照断电那一刻的样子拷一份：主文件和没并进去的那一截。
        try FileManager.default.createDirectory(at: crashed, withIntermediateDirectories: true)
        for suffix in ["", "-wal"] { try FileManager.default.copyItem(atPath: file.path + suffix, toPath: crashed.appendingPathComponent("clips.sqlite").path + suffix) }
        old.close()
        do { try await expectEverythingCameOver(try ClipStore(directory: crashed), in: crashed) }
        #expect(fileNames(in: crashed) == ["clips.sqlite", "sample.key"] && plaintextLeft(in: crashed, marks) == [])
    }

    /// 换到一半被打断：明文库一个字节没动，应用下次打开接着换完。
    @Test func canBeInterruptedAndPickedUpAgain() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try makeOld()
        let before = digest(file), key = HistoryKey.random()
        var sealing = Sealing(directory: directory, key: key)
        sealing.batch = 2
        sealing.afterBatch = { done in if done >= 4 { throw Stop() } }
        #expect(throws: Stop.self) { try sealing.run(plain: Database(path: file.path)) }
        #expect(digest(file) == before)
        #expect(try version(file) == 1 && LegacyLibrary(directory: directory).count() == 8)
        // 抄了一半的在旁边，里面已经是密文。
        #expect(try Database(path: partial.path, isReadOnly: true).query("SELECT id FROM clip ORDER BY id") { $0.int(0) } == [1, 2, 3, 4])
        let half = try Data(contentsOf: partial)
        #expect(marks.allSatisfy { half.range(of: $0) == nil })

        // 接着来，从第 5 条开始，前面的不重抄。
        var batches: [Int] = []
        sealing.afterBatch = { batches.append($0) }
        try sealing.run(plain: Database(path: file.path))
        #expect(batches == [6, 8])
        #expect(try version(file) == 2 && !FileManager.default.fileExists(atPath: partial.path))
        do { try await expectEverythingCameOver(try ClipStore(directory: directory, keys: .fixed(key)), keys: .fixed(key)) }
        #expect(plaintextLeft(in: directory, marks) == [])
    }

    /// 打断以后又用旧版打开过，删了已经抄过去的、又新记了：条数核对不上，从头再抄一遍，以旧库现在的样子为准。
    @Test func startsOverWhenTheOldLibraryChangedInBetween() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try makeOld()
        let key = HistoryKey.random()
        var sealing = Sealing(directory: directory, key: key)
        sealing.batch = 2
        sealing.afterBatch = { done in if done >= 4 { throw Stop() } }
        #expect(throws: Stop.self) { try sealing.run(plain: Database(path: file.path)) }
        do {
            let old = try LegacyLibrary(directory: directory)
            try old.db.execute("DELETE FROM clip WHERE id=2")
            #expect(try old.save(words("打断以后旧版又记的假话"), at: base.addingTimeInterval(200)) == 10)
            old.close()
        }
        let store = try ClipStore(directory: directory, keys: .fixed(key))
        #expect(try await store.items().map(\.id) == [1, 10, 7, 8, 6, 5, 4, 3])
        #expect(try await store.text(of: 10) == "打断以后旧版又记的假话")
        #expect(try await store.save(words("再新记的一句"), at: base.addingTimeInterval(300)) == 11)
    }

    /// 抄到一半时密钥换了（比如中途钥匙串里那一把被删了重建）：那一半不要了，用现在这把从头抄。
    @Test func halfDoneCopyUnderAnotherKeyIsDiscarded() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try makeOld()
        var sealing = Sealing(directory: directory, key: .random())
        sealing.batch = 3
        sealing.afterBatch = { _ in throw Stop() }
        #expect(throws: Stop.self) { try sealing.run(plain: Database(path: file.path)) }
        #expect(FileManager.default.fileExists(atPath: partial.path))
        do { try await expectEverythingCameOver(try ClipStore(directory: directory)) }
        #expect(plaintextLeft(in: directory, marks) == [])
    }

    /// 拿不到密钥就不换：明文库原样留着，下次再试。
    /// 密钥存得进去却读不回来（钥匙串出了毛病）：不能拿它去加密，否则下次就解不开了。旧库原样留着，新库也不建。
    @Test func keyThatCannotBeReadBackIsNeverUsed() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try makeOld()
        let before = digest(file), forgetful = HistoryKeySource(read: { nil }, create: { .random() })
        #expect(throws: StoreError.self) { try ClipStore(directory: directory, keys: forgetful) }
        #expect(digest(file) == before && fileNames(in: directory) == ["clips.sqlite"])
        // 存进去以后读回来的是另一把，也一样。
        let made = KeyUse()
        let swapping = HistoryKeySource(read: { made.creates == 0 ? nil : .random() }, create: { .random() })
        #expect(throws: StoreError.self) { try ClipStore(directory: directory, keys: made.watching(swapping)) }
        #expect(digest(file) == before && fileNames(in: directory) == ["clips.sqlite"])
        #expect(try version(file) == 1)

        let fresh = scratch("forgetful")
        defer { try? FileManager.default.removeItem(at: fresh) }
        #expect(throws: StoreError.self) { try ClipStore(directory: fresh, keys: forgetful) }
        #expect(try version(fresh.appendingPathComponent("clips.sqlite")) == 0)
        // 钥匙串好了以后照常能用。
        try await expectEverythingCameOver(try ClipStore(directory: directory))
    }

    @Test func withoutAKeyTheOldLibraryIsNotTouched() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try makeOld()
        let before = digest(file)
        #expect(throws: StoreError.self) { _ = try ClipStore(directory: directory, keys: HistoryKeySource(read: { throw StoreError(description: "钥匙串没有给") }, create: { .random() })) }
        #expect(digest(file) == before && fileNames(in: directory) == ["clips.sqlite"], "没有密钥，也没有抄了一半的文件")
        do { try await expectEverythingCameOver(try ClipStore(directory: directory)) }
    }

    /// 别的程序正读着旧库：这次不换，旧的照常在；它读完以后再打开就换好了，中间记的也在。
    @Test func waitsWhileSomethingElseIsReading() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let old = try makeOld(close: false)
        let reader = try Database(path: file.path, isReadOnly: true)
        try reader.execute("BEGIN")
        #expect(try reader.query("SELECT COUNT(*) FROM clip") { $0.int(0) } == [8])
        try old.save(words("它读到一半时新记的假话"), at: base.addingTimeInterval(200))

        var caught: StoreError?
        do { _ = try ClipStore(directory: directory) } catch { caught = error as? StoreError }
        #expect(caught?.isBusy == true && caught?.keyIsGone == false)
        #expect(try version(file) == 1 && old.count() == 9, "旧库还在，还能用")

        try reader.execute("COMMIT")
        reader.close()
        old.close()
        let store = try ClipStore(directory: directory)
        #expect(try await store.items().count == 9)
        #expect(try await store.text(of: 10) == "它读到一半时新记的假话")
        #expect(try version(file) == 2 && !FileManager.default.fileExists(atPath: partial.path))
    }

    /// 旧库里万一有没人认领的行，不带过来，也不因此核对不上。
    @Test func strayRowsAreLeftBehind() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let old = try makeOld(close: false)
        try old.db.execute("PRAGMA foreign_keys=OFF")
        try old.db.run("INSERT INTO clip_data(clip_id,item_index,type,data) VALUES(77,0,'public.png',?)", [.blob(Data("没人认领的假数据".utf8))])
        try old.db.execute("INSERT INTO clip_source(clip_id,app) VALUES(77,'com.example.stray')")
        try old.db.execute("INSERT INTO clip_handled(clip_id) VALUES(78)")
        old.close()
        do { try await expectEverythingCameOver(try ClipStore(directory: directory)) }
        #expect(plaintextLeft(in: directory, marks + [Data("没人认领".utf8), Data("com.example.stray".utf8)]) == [])
    }

    /// 已经是加密的库，旁边却留着上次抄了一半的文件：用不上了，清掉。
    @Test func leftoverHalfCopyIsCleanedUp() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try await ClipStore(directory: directory).save(words("一句假话"), at: base)
        try Data("上次留下的".utf8).write(to: partial)
        #expect(try await ClipStore(directory: directory).items().count == 1 && !FileManager.default.fileExists(atPath: partial.path))
    }
}

import CoreGraphics
import CryptoKit
import Foundation
import Testing
@testable import ShaodaiCore

/// 命令行 shaodai。历史、设置和密钥都是编的，放在临时目录里，不碰钥匙串。
@Suite struct ShareCommandTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("shaodai-cli-\(UUID().uuidString)")
    private let base = Date(timeIntervalSince1970: 1_798_000_000)

    private func text(_ value: String, _ app: String? = "com.apple.Notes") -> ClipDraft { ClipDraftBuilder.build(items: [[PasteType.string: Data(value.utf8)]], sourceBundleID: app)! }
    private func image(_ data: Data, _ app: String? = "com.apple.Preview") -> ClipDraft { ClipDraftBuilder.build(items: [[PasteType.png: data]], sourceBundleID: app)! }
    private func files(_ paths: [String]) -> ClipDraft { ClipDraftBuilder.build(items: paths.map { [PasteType.fileURL: URL(fileURLWithPath: $0).dataRepresentation] }, sourceBundleID: "com.apple.finder")! }

    private struct Result {
        let status: Int32, raw: String
        let json: [String: Any]
        var code: String? { (json["error"] as? [String: Any])?["code"] as? String }
        var clips: [[String: Any]] { json["clips"] as? [[String: Any]] ?? [] }
        var ids: [Int64] { clips.compactMap { ($0["id"] as? NSNumber)?.int64Value } }
        var clip: [String: Any] { json["clip"] as? [String: Any] ?? [:] }
    }

    private func run(_ arguments: String..., on: Bool = true, blocked: Set<String> = ["com.example.workchat"], patience: Int32 = 2000, keys: HistoryKeySource? = nil) -> Result { run(arguments, on: on, blocked: blocked, patience: patience, keys: keys) }
    private func run(_ arguments: [String], on: Bool = true, blocked: Set<String> = ["com.example.workchat"], patience: Int32 = 2000, keys: HistoryKeySource? = nil) -> Result {
        let output = ShareCommand.run(arguments, host: .init(settings: .init(isEnabled: on, blockedApps: blocked), directory: directory, keys: keys ?? .sample(in: directory), appVersion: "9.9.9", timeZone: TimeZone(identifier: "Asia/Tokyo")!, patience: patience))
        // 成功只写 stdout，失败只写 stderr，而且都是一个完整的 JSON。
        #expect(output.status == 0 ? output.stderr.isEmpty && !output.stdout.isEmpty : output.stdout.isEmpty && !output.stderr.isEmpty)
        let body = output.status == 0 ? output.stdout : output.stderr
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        #expect(!json.isEmpty)
        if output.status == 0 { #expect(json["version"] as? Int == 1) }
        return Result(status: output.status, raw: String(decoding: body, as: UTF8.self), json: json)
    }

    private func clean() { try? FileManager.default.removeItem(at: directory) }

    // MARK: 关着

    @Test func givesNothingWhileOff() async throws {
        defer { clean() }
        let id = try await ClipStore(directory: directory).save(text("一句普通的话"))
        let status = run("status", "--json", on: false)
        #expect(status.status == 0 && status.json["sharing"] as? Bool == false && status.json["appVersion"] as? String == "9.9.9")
        #expect(["count", "withheld", "oldest", "newest"].allSatisfy { status.json[$0] == nil }, "没打开就只说没打开")
        for arguments in [["clips", "list", "--json"], ["clips", "show", "\(id)"], ["clips", "show", "99"], ["clips", "image", "\(id)", "--out", directory.path + "/a.png"]] {
            let result = run(arguments, on: false)
            #expect(result.code == "off" && result.status == 3 && !result.raw.contains("普通"))
        }
        // 关着时连历史库都不打开：换成一个坏文件，也还是只说没打开。
        try Data("不是数据库".utf8).write(to: directory.appendingPathComponent("clips.sqlite"))
        #expect(run("status", on: false).status == 0 && run("clips", "list", on: false).code == "off")
    }

    // MARK: 密钥

    /// 关着时历史库和密钥都不碰。开着时只读给它的那一份，自己建不出密钥。
    @Test func onlyReadsTheKeyWhileOn() async throws {
        defer { clean() }
        let id = try await ClipStore(directory: directory).save(image(makeImage(40, 30)), at: base)
        let use = KeyUse(), keys = use.watching(.sample(in: directory)), out = directory.appendingPathComponent("a.png").path
        for arguments in [["status"], ["clips", "list"], ["clips", "show", "\(id)"], ["clips", "image", "\(id)", "--out", out]] { #expect(run(arguments, on: false, keys: keys).code != "unavailable") }
        #expect(use.reads == 0 && use.creates == 0, "关着时不去拿密钥")
        #expect(run(["clips", "list"], keys: keys).ids == [id] && use.reads == 1)
        #expect(run(["clips", "image", "\(id)", "--out", out], keys: keys).status == 0 && use.reads == 2 && use.creates == 0)
    }

    /// 开关开着，钥匙串里却没有给命令的那一份（用户关过、删过，或者开关是被别的程序改的）：读不了，也不会自己建一把。
    @Test func withoutTheSharedKeyNothingIsReadable() async throws {
        defer { clean() }
        let id = try await ClipStore(directory: directory).save(text("一句普通的话"), at: base)
        let file = directory.appendingPathComponent("clips.sqlite"), before = digest(file), use = KeyUse()
        let missing = use.watching(HistoryKeySource(read: { nil }, create: { .random() }))
        let refused = HistoryKeySource(read: { throw StoreError(description: "钥匙串没有给") }, create: { .random() })
        for keys in [missing, refused, .fixed(.random())] {
            for arguments in [["status"], ["clips", "list"], ["clips", "show", "\(id)"], ["clips", "image", "\(id)", "--out", directory.path + "/a.png"]] {
                let result = run(arguments, keys: keys)
                #expect(result.code == "unavailable" && result.status == 8 && !result.raw.contains("普通"), "\(arguments)")
            }
        }
        #expect(use.reads == 4 && use.creates == 0 && digest(file) == before)
        #expect(fileNames(in: directory) == ["clips.sqlite", "sample.key"])
        // 还没有历史库时当成空的，密钥也不去取。
        try FileManager.default.removeItem(at: file)
        #expect(run(["clips", "list"], keys: missing).ids.isEmpty && use.reads == 4)
    }

    /// 旧版留下的明文库，命令不读：等应用打开一次，换成加密的。
    @Test func plaintextLibraryFromOldVersionsIsNotRead() throws {
        defer { clean() }
        let old = try LegacyLibrary(directory: directory)
        try old.save(text("旧版记下的一句话"), at: base)
        old.close()
        let file = directory.appendingPathComponent("clips.sqlite"), before = digest(file), use = KeyUse()
        for arguments in [["status"], ["clips", "list"], ["clips", "show", "1"]] {
            let result = run(arguments, keys: use.watching(.fixed(.random())))
            #expect(result.code == "unavailable" && !result.raw.contains("旧版"))
        }
        #expect(use.reads == 0 && digest(file) == before)
    }

    /// 库里被改过、解不开的条目，和不该给的一样不给。
    @Test func unreadableRowsAreWithheld() async throws {
        defer { clean() }
        let store = try ClipStore(directory: directory)
        for index in 1...4 { try await store.save(text("第 \(index) 句可以给的话"), at: base.addingTimeInterval(Double(index))) }
        let db = try Database(path: directory.appendingPathComponent("clips.sqlite").path)
        // 2：正文改了一个字节。3：来源换成了别的条目的。4：种类被改了。
        var broken = try #require(try db.query("SELECT text FROM clip WHERE id=2") { $0.blob(0) }.first)
        broken[broken.count - 1] ^= 1
        try db.run("UPDATE clip SET text=? WHERE id=2", [.blob(broken)])
        try db.execute("UPDATE clip SET apps=(SELECT apps FROM clip WHERE id=1) WHERE id=3")
        try db.execute("UPDATE clip SET kind='link' WHERE id=4")
        let list = run("clips", "list")
        #expect(list.ids == [1] && list.json["withheld"] as? Int == 3)
        #expect(run("status").json["count"] as? Int == 1)
        for id in 2...4 { #expect(run("clips", "show", "\(id)").code == "not-allowed") }
    }

    /// 很长的正文：字数照样数得全，只是不整个读进来。
    @Test func countsVeryLongTextWithoutLoadingItAll() async throws {
        defer { clean() }
        let store = try ClipStore(directory: directory)
        let plain = try await store.save(text(String(repeating: "长", count: 300_000)), at: base)
        let faces = try await store.save(text(String(repeating: "😀", count: 250_000)), at: base.addingTimeInterval(1))
        for (id, count) in [(plain, 300_000), (faces, 250_000)] {
            let clip = run("clips", "show", "\(id)").clip
            #expect(clip["characters"] as? Int == count && clip["truncated"] as? Bool == true && (clip["text"] as? String)?.unicodeScalars.count == 200_000)
        }
        #expect(run("clips", "list").clips.map { $0["characters"] as? Int } == [250_000, 300_000])
    }

    /// 设置读不出来、类型不对，都当没打开。
    @Test func unreadableSettingsMeanOff() {
        func read(_ values: [String: Any]) -> ShareSettings { ShareSettings { values[$0] } }
        #expect(read([:]) == ShareSettings())
        #expect(read(["sharesHistory": true, "shareBlockedApps": ["a"], "excludedApps": ["b"]]) == ShareSettings(isEnabled: true, blockedApps: ["a", "b"]))
        #expect(!read(["sharesHistory": "yes"]).isEnabled && !read(["sharesHistory": true, "shareBlockedApps": "a"]).isEnabled && !read(["sharesHistory": true, "excludedApps": [1]]).isEnabled)
    }

    // MARK: 不给的

    @Test func neverGivesWithheldClips() async throws {
        defer { clean() }
        let store = try ClipStore(directory: directory), key = "sk-ant-" + SensitiveTextTests.fake
        let fine = try await store.save(text("可以给的一句话"), at: base)
        var hidden: [Int64] = []
        for (index, draft) in [
            text(key), text("您的验证码为 482913"), text("卡号 4111 1111 1111 1111"), text("11010519491231002X"),
            text("公司群里的悄悄话", "com.example.workchat"), text("组件里的悄悄话", "com.example.workchat.helper"), text("大小写不同的悄悄话", "COM.Example.WorkChat"),
            text("管家里的悄悄话", "com.apple.Passwords"), text("保险箱里的悄悄话", "com.1password.1password"), text("来历不明的悄悄话", nil),
            image(makeImage(40, 30), "com.example.workchat"), image(makeImage(41, 30), nil), files(["/tmp/密码：sunshine.txt"]),
        ].enumerated() { hidden.append(try await store.save(draft, at: base.addingTimeInterval(Double(index + 1)))) }

        let marks = [key, "482913", "4111", "11010519491231002", "悄悄话", "sunshine", "workchat", "Passwords", "1password"]
        // 不给的条数不跟着筛选变：不然换着词、应用和时间去试，就能猜出是什么。
        for filter in [[], ["--query", "sk-ant"], ["--query", "悄悄话"], ["--app", "com.example.workchat"], ["--kind", "image"], ["--since", "2000-01-01"], ["--until", "2000-01-01"], ["--limit", "1"]] {
            let result = run(["clips", "list"] + filter)
            #expect(result.json["withheld"] as? Int == hidden.count, "\(filter)")
            #expect(result.ids == [fine] || result.ids.isEmpty)
            #expect(!marks.contains(where: result.raw.contains))
        }
        let status = run("status")
        #expect(status.json["count"] as? Int == 1 && status.json["withheld"] as? Int == hidden.count)
        #expect(status.json["newest"] as? String == status.json["oldest"] as? String, "最早最晚只看能给的，不泄露不给的是什么时候")
        // 拿着编号直接要，也只有一句不给，看不出为什么。
        let out = directory.appendingPathComponent("a.png")
        var answers: Set<String> = []
        for id in hidden {
            for result in [run("clips", "show", "\(id)", "--json"), run("clips", "image", "\(id)", "--out", out.path)] {
                #expect(result.code == "not-allowed" && result.status == 5)
                answers.insert(result.raw)
            }
        }
        #expect(answers.count == 1 && !FileManager.default.fileExists(atPath: out.path))
        // 名单清空后，写死的那几样照样不给。
        #expect(run(["clips", "list"], blocked: []).json["withheld"] as? Int == hidden.count - 4)
    }

    /// 系统标了保密的，应用本来就不记，库里没有。
    @Test func concealedClipsAreNotEvenStored() {
        for marker in PasteType.ignored { #expect(ClipDraftBuilder.build(items: [[PasteType.string: Data("hunter2".utf8), marker: Data()]], sourceBundleID: "com.apple.Notes") == nil) }
    }

    /// 同一句话先后从两个应用复制，只要有一个在名单里就不给，哪怕最后一次不是。
    @Test func remembersEveryAppAClipCameFrom() async throws {
        defer { clean() }
        do {
            let store = try ClipStore(directory: directory)
            let first = try await store.save(text("在群里说过的话", "com.example.workchat"), at: base)
            #expect(try await store.save(text("在群里说过的话", "com.apple.Notes"), at: base.addingTimeInterval(5)) == first)
            try await store.save(text("一直在备忘录里的话"), at: base.addingTimeInterval(9))
            #expect(run("clips", "show", "\(first)").code == "not-allowed")
            #expect(try await store.items().map(\.sourceBundleID) == ["com.apple.Notes", "com.apple.Notes"], "应用里看到的来源照旧是最后一次")
        }
        // 很早的版本只记最后一次的来源：换成加密的以后，按那一次判断。之后再复制一次，原来那个来源也还记着。
        clean()
        let old = try LegacyLibrary(directory: directory, sideTables: false)
        try old.save(text("一直在备忘录里的话"), at: base)
        try old.save(text("只在群里说过的话", "com.example.workchat"), at: base.addingTimeInterval(1))
        old.close()
        let store = try ClipStore(directory: directory)
        #expect(run("clips", "list").ids == [1])
        try await store.save(text("只在群里说过的话"), at: base.addingTimeInterval(20))
        #expect(try await store.items().map(\.sourceBundleID) == ["com.apple.Notes", "com.apple.Notes"])
        #expect(run("clips", "show", "2").code == "not-allowed")
        try await store.delete(id: 2)
        #expect(run("clips", "show", "2").code == "not-found" && run("clips", "list").json["withheld"] as? Int == 0, "删掉时一起删")
    }

    /// 要紧的内容在 20 万字附近也不漏，搜也搜不到没判断过的那部分。
    @Test func longTextIsCutAndSaysSo() async throws {
        defer { clean() }
        let store = try ClipStore(directory: directory), filler = String(repeating: "长", count: 199_990)
        let long = try await store.save(text(filler + String(repeating: "尾", count: 20_000) + "最末尾的词"), at: base)
        let edge = try await store.save(text(filler + " sk-ant-" + SensitiveTextTests.fake), at: base)
        let result = run("clips", "show", "\(long)")
        #expect((result.clip["text"] as? String)?.unicodeScalars.count == 200_000 && result.clip["truncated"] as? Bool == true && result.clip["characters"] as? Int == 219_995)
        #expect(run("clips", "show", "\(edge)").code == "not-allowed")
        #expect(run("clips", "list", "--query", "最末尾的词").ids.isEmpty)
        let short = try await store.save(text(String(repeating: "👨‍👩‍👧", count: 100)), at: base)
        let preview = try #require(run("clips", "list").clips.first { $0["id"] as? Int64 == short }?["preview"] as? String)
        #expect(preview == String(repeating: "👨‍👩‍👧", count: 40), "200 个码位，不把表情切成两半")
        #expect(run("clips", "show", "\(short)").clip["truncated"] as? Bool == false)
    }

    // MARK: 列、翻页、筛选

    @Test func pagingLosesAndRepeatsNothing() async throws {
        defer { clean() }
        let store = try ClipStore(directory: directory)
        var expected: [Int64] = []
        for index in 0..<230 {
            let isHidden = index % 7 == 3
            // 每五条同一个时间，看位置分不分得清。
            let id = try await store.save(text("第 \(index) 条" + (isHidden ? "，验证码 4829" : "")), at: base.addingTimeInterval(Double(index / 5)))
            if !isHidden { expected.append(id) }
        }
        try await store.setPinned(true, id: expected[0])
        expected.reverse()
        for limit in [1, 7, 100, 500] where limit > 1 || expected.count < 250 {
            var seen: [Int64] = [], cursor: String?, pages = 0
            repeat {
                let page = run(["clips", "list", "--limit", "\(limit)"] + (cursor.map { ["--cursor", $0] } ?? []))
                #expect(page.ids.count <= limit && page.json["withheld"] as? Int == 230 - expected.count)
                seen += page.ids
                cursor = page.json["nextCursor"] as? String
                pages += 1
                if limit == 1, pages == 12 { break }
            } while cursor != nil
            #expect(limit == 1 ? seen == Array(expected.prefix(12)) : seen == expected, "每页 \(limit) 条")
        }
        #expect(run("clips", "list").ids.count == 100, "默认 100 条")
        let exact = run("clips", "list", "--limit", "\(expected.count)")
        #expect(exact.ids == expected && exact.json["nextCursor"] == nil, "正好给完就没有下一页")
    }

    @Test func filters() async throws {
        defer { clean() }
        let store = try ClipStore(directory: directory)
        // 东京 2026-12-22 的 00:00 是 base 附近的一个整点。
        let midnight = ISO8601DateFormatter().date(from: "2026-12-22T00:00:00+09:00")!
        let late = try await store.save(text("昨晚的 Hello"), at: midnight.addingTimeInterval(-1))
        let link = try await store.save(text("https://owenshen.top", "com.apple.Safari"), at: midnight)
        let file = try await store.save(files(["/Users/sample/客户资料/甲.pdf", "/Users/sample/客户资料/乙.pdf"]), at: midnight.addingTimeInterval(60.5))
        let picture = try await store.save(image(makeImage(12, 8)), at: midnight.addingTimeInterval(120))
        #expect(run("clips", "list", "--since", "2026-12-22").ids == [picture, file, link])
        #expect(run("clips", "list", "--until", "2026-12-22").ids == [late], "--until 不含那一刻")
        #expect(run("clips", "list", "--since", "2026-12-21T15:00:00Z", "--until", "2026-12-22T00:01+0900").ids == [link])
        #expect(run("clips", "list", "--since", "2026-12-22 00:01:00.5").ids == [picture, file])
        for (kind, id) in [("text", late), ("link", link), ("file", file), ("image", picture)] { #expect(run("clips", "list", "--kind", kind).ids == [id]) }
        #expect(run("clips", "list", "--app", "com.apple.safari").ids == [link])
        #expect(run("clips", "list", "--query", "HELLO 昨晚").ids == [late])
        #expect(run("clips", "list", "--query", "甲.pdf").ids == [file] && run("clips", "list", "--query", "客户资料").ids.isEmpty, "只搜文件名，不搜路径")

        let all = run("clips", "list"), entry = all.clips[1], photo = all.clips[0]
        #expect(entry["files"] as? [String] == ["甲.pdf", "乙.pdf"] && entry["fileCount"] as? Int == 2 && entry["bytes"] == nil)
        #expect(!all.raw.contains("客户资料") && !run("clips", "show", "\(file)").raw.contains("sample"), "不给完整路径")
        #expect(entry["usedAt"] as? String == "2026-12-22T00:01:00.500+09:00")
        #expect(photo["width"] as? Int == 12 && photo["height"] as? Int == 8 && photo["original"] as? Bool == true && photo["preview"] == nil)
        #expect((photo["app"] as? [String: Any])?["id"] as? String == "com.apple.Preview")
    }

    /// 再复制一次同样的内容，编号不变，只更新时间。
    @Test func idsStayTheSame() async throws {
        defer { clean() }
        let store = try ClipStore(directory: directory), first = try await store.save(text("反复复制的一句"), at: base)
        try await store.save(text("另一句"), at: base.addingTimeInterval(1))
        let before = run("clips", "show", "\(first)").clip["usedAt"] as? String
        try await store.save(text("反复复制的一句", "com.apple.Safari"), at: base.addingTimeInterval(2))
        #expect(run("clips", "list").ids == [first, first + 1])
        #expect(run("clips", "show", "\(first)").clip["usedAt"] as? String != before)
        try await store.delete(id: first + 1)
        #expect(try await store.save(text("另一句"), at: base) == first + 2, "删掉的编号不会再给别的内容用")
        #expect(run("clips", "show", "\(first + 1)").code == "not-found")
    }

    // MARK: 图片

    @Test func savesImagesAndSaysWhenOnlyTheSmallOneIsLeft() async throws {
        defer { clean() }
        let store = try ClipStore(directory: directory), noisy = noise(2000, 1500)
        let big = try await store.save(image(noisy), at: base.addingTimeInterval(-90 * 86400)), small = try await store.save(image(makeImage(40, 30)), at: base)
        let out = directory.appendingPathComponent("out.png"), jpg = directory.appendingPathComponent("out.JPG")
        let original = run("clips", "image", "\(big)", "--out", out.path)
        #expect(original.json["reduced"] as? Bool == false && original.json["width"] as? Int == 2000)
        #expect(try Data(contentsOf: out) == noisy, "原图原样给，不重新压")
        #expect(try FileManager.default.attributesOfItem(atPath: out.path)[.posixPermissions] as? Int == 0o600)

        #expect(try await store.reduceImages(RetentionPolicy(originalImageDays: 1), now: base) != nil)
        // 已经在的文件不覆盖，指到别处的替身也不跟过去写。
        let again = run("clips", "image", "\(big)", "--out", out.path)
        #expect(again.code == "exists" && again.status == 7)
        #expect(try Data(contentsOf: out) == noisy)
        let alias = directory.appendingPathComponent("alias.png")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: directory.appendingPathComponent("elsewhere.png"))
        #expect(run("clips", "image", "\(small)", "--out", alias.path).code == "exists" && !FileManager.default.fileExists(atPath: directory.path + "/elsewhere.png"))

        let reduced = run("clips", "image", "\(big)", "--out", jpg.path), size = try #require(ImageCodec.pixelSize(of: Data(contentsOf: jpg)))
        #expect(reduced.json["reduced"] as? Bool == true && reduced.json["format"] as? String == "jpg")
        #expect(reduced.json["width"] as? Int == 1280 && reduced.json["height"] as? Int == 960 && size == CGSize(width: 1280, height: 960), "写的是存下来的实际大小")
        let entry = try #require(run("clips", "list").clips.first { $0["id"] as? Int64 == big })
        #expect(entry["original"] as? Bool == false && entry["width"] as? Int == 2000, "列表里是原来的宽高，并说明原图不在了")
        #expect(run("clips", "image", "\(small)", "--out", directory.path + "/没有这个文件夹/a.png").code == "failed")
        #expect(run("clips", "image", "\(small)", "--out", directory.path + "/a.gif").code == "bad-args")
        let words = try await store.save(text("一句话"), at: base)
        #expect(run("clips", "image", "\(words)", "--out", directory.path + "/b.png").code == "bad-args")
    }

    private func noise(_ width: Int, _ height: Int) -> Data {
        var state: UInt32 = 7
        let bytes = Data((0..<width * height * 4).map { index in
            state = state &* 1_664_525 &+ 1_013_904_223
            return index % 4 == 3 ? 255 : UInt8(truncatingIfNeeded: state >> 24) / 4 + UInt8(index / 4 % width * 180 / width)
        })
        let picture = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: CGDataProvider(data: bytes as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        return ImageCodec.png(picture, scale: 1)!
    }

    // MARK: 只读、占用、报错

    /// 应用开着、关着各跑一遍全部命令，库文件一个字节都不变。
    @Test func neverChangesTheLibrary() async throws {
        defer { clean() }
        let file = directory.appendingPathComponent("clips.sqlite"), log = directory.appendingPathComponent("clips.sqlite-wal")
        func hash() -> [String] { [file, log].map { ((try? Data(contentsOf: $0)) ?? Data()).withUnsafeBytes { SHA256.hash(data: $0).description } } }
        func runAll(_ round: Int) {
            _ = run("status")
            _ = run("clips", "list", "--query", "话")
            _ = run("clips", "show", "1")
            _ = run("clips", "show", "3")
            #expect(run("clips", "image", "2", "--out", directory.path + "/\(round).png").status == 0)
        }
        do {
            let store = try ClipStore(directory: directory)
            try await store.save(text("一句话"), at: base)
            try await store.save(image(makeImage(40, 30)), at: base)
            try await store.save(text("验证码 482913"), at: base)
            let before = hash()
            #expect(before[1] != SHA256.hash(data: Data()).description, "刚记下的还在 -wal 里，读得到才算数")
            runAll(1)
            #expect(hash() == before)
            // 读完马上放手，应用照样能写、能清理。
            #expect(try await store.items().count == 3)
            try await store.delete(id: 3)
        }
        let before = hash()
        runAll(2)
        #expect(hash() == before)
    }

    @Test func saysBusyInsteadOfWaitingForever() async throws {
        defer { clean() }
        try await ClipStore(directory: directory).save(text("一句话"), at: base)
        let other = try Database(path: directory.appendingPathComponent("clips.sqlite").path)
        try other.execute("PRAGMA locking_mode=EXCLUSIVE")
        try other.execute("BEGIN EXCLUSIVE")
        try other.execute("UPDATE clip SET pinned=1")
        let result = run("clips", "list", patience: 100)
        #expect(result.code == "busy" && result.status == 6)
        try other.execute("COMMIT")
    }

    @Test func missingAndUnknownLibraries() throws {
        defer { clean() }
        #expect(run("clips", "list").ids.isEmpty && run("status").json["count"] as? Int == 0 && run("clips", "show", "1").code == "not-found")
        #expect(!FileManager.default.fileExists(atPath: directory.path), "没有历史时也不建文件")
        _ = try ClipStore(directory: directory)
        try Database(path: directory.appendingPathComponent("clips.sqlite").path).execute("PRAGMA user_version=3")
        #expect(run("clips", "list").code == "unavailable")
    }

    /// 报错里没有搜的词、没有写错的参数原文，也没有历史里的内容。
    @Test func errorsNeverRepeatWhatWasTyped() async throws {
        defer { clean() }
        try await ClipStore(directory: directory).save(text("历史里的一句话"), at: base)
        let secret = "机密词"
        let wrong = [
            [], [secret], ["clips"], ["clips", secret], ["status", secret], ["clips", "list", secret], ["clips", "list", "--\(secret)"], ["clips", "list", "--query", "甲", secret], ["clips", "list", "--query"],
            ["clips", "list", "--query", secret, "--query", secret], ["clips", "list", "--query", secret, "--kind", secret], ["clips", "list", "--kind", secret], ["clips", "list", "--limit", secret], ["clips", "list", "--limit", "0"], ["clips", "list", "--limit", "501"],
            ["clips", "list", "--since", secret], ["clips", "list", "--since", "2026-02-30"], ["clips", "list", "--until", "26-1-1"], ["clips", "list", "--cursor", secret], ["clips", "list", "--cursor", "7ff0000000000000-1"],
            ["clips", "show"], ["clips", "show", secret], ["clips", "show", "-1"], ["clips", "show", "1", "2"], ["clips", "image", "1"], ["clips", "image", "1", "--out", secret], ["clips", "list", "--force"], ["clips", "list", "--allow-withheld"], ["enable"], ["status", "--on"],
        ]
        for arguments in wrong {
            let result = run(arguments)
            #expect(result.code == "bad-args" && result.status == 2, "\(arguments)")
            #expect(!result.raw.contains(secret) && !result.raw.contains("一句话"))
        }
        #expect((run("--help").json["usage"] as? [String])?.count == 4)
    }
}

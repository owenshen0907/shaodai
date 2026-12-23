import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import ShunshouCore

func makeImage(_ width: Int, _ height: Int, type: String = "public.png", gray: CGFloat = 0.5) -> Data {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(gray: gray, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, type as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    CGImageDestinationFinalize(destination)
    return data as Data
}

private func text(_ value: String, source: String? = nil) -> ClipDraft {
    ClipDraftBuilder.build(items: [[PasteType.string: Data(value.utf8)]], sourceBundleID: source)!
}

@Suite struct ClipDraftTests {
    @Test func skipsSecretsAndBlanks() {
        let secret = Data("hunter2".utf8)
        for marker in ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType"] {
            #expect(ClipDraftBuilder.build(items: [[PasteType.string: secret, marker: Data()]], sourceBundleID: nil) == nil)
        }
        #expect(ClipDraftBuilder.build(items: [[PasteType.string: Data(" \n".utf8)]], sourceBundleID: nil) == nil)
        #expect(ClipDraftBuilder.build(items: [], sourceBundleID: nil) == nil)
    }

    @Test func textKeepsFormattingAndBeatsAccompanyingImage() throws {
        let draft = try #require(ClipDraftBuilder.build(items: [[
            PasteType.string: Data("表格\n内容".utf8), PasteType.html: Data("<b>表格</b>".utf8), PasteType.png: makeImage(4, 4),
        ]], sourceBundleID: "com.microsoft.Excel"))
        #expect(draft.kind == .text)
        #expect(draft.title == "表格 内容")
        #expect(draft.representations.map(\.type) == [PasteType.string, PasteType.html])
    }

    @Test func linkAndFiles() throws {
        #expect(text("https://owenshen.top").kind == .link)
        let files = ["/tmp/甲.txt", "/tmp/乙.txt"].map { [PasteType.fileURL: URL(fileURLWithPath: $0).dataRepresentation, PasteType.string: Data("名字".utf8)] }
        let draft = try #require(ClipDraftBuilder.build(items: files, sourceBundleID: "com.apple.finder"))
        #expect(draft.kind == .file)
        #expect(draft.title == "甲.txt 等 2 个文件")
        #expect(draft.text == "/tmp/甲.txt\n/tmp/乙.txt")
        #expect(draft.representations.map(\.itemIndex) == [0, 1])
    }

    @Test func tiffBecomesPNG() throws {
        let draft = try #require(ClipDraftBuilder.build(items: [[PasteType.tiff: makeImage(30, 20, type: "public.tiff")]], sourceBundleID: nil))
        #expect(draft.kind == .image)
        #expect(draft.pixelSize == CGSize(width: 30, height: 20))
        #expect(draft.representations.map(\.type) == [PasteType.png])
        #expect(ImageCodec.pixelSize(of: ImageCodec.downscaledPNG(makeImage(400, 100), maxPixel: 200)!) == CGSize(width: 200, height: 50))
    }
}

@Suite struct ClipStoreTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("shunshou-\(UUID().uuidString)")

    @Test func savesDeduplicatesAndReopens() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let image = makeImage(12, 8)
        do {
            let store = try ClipStore(directory: directory)
            let first = try await store.save(text("一", source: "a"), at: Date(timeIntervalSince1970: 100))
            try await store.setPinned(true, id: first)
            try await store.save(ClipDraftBuilder.build(items: [[PasteType.png: image]], sourceBundleID: "b")!, at: Date(timeIntervalSince1970: 200))
            #expect(try await store.save(text("一", source: "c"), at: Date(timeIntervalSince1970: 300)) == first)
        }
        let store = try ClipStore(directory: directory)
        let items = try await store.items()
        #expect(items.map(\.kind) == [.text, .image])
        #expect(items[0].pinned && items[0].sourceBundleID == "c" && items[0].usedAt == Date(timeIntervalSince1970: 300))
        #expect(items[1].pixelSize == CGSize(width: 12, height: 8))
        #expect(try await store.representations(of: items[1].id) == [ClipRepresentation(type: PasteType.png, data: image)])
        let mode = try FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent("clips.sqlite").path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test func searchTreatsWildcardsLiterally() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ClipStore(directory: directory)
        for value in ["进度 100%", "进度 1000", "snake_case", "snakeXcase"] { try await store.save(text(value)) }
        #expect(try await store.items(matching: "100%").map(\.title) == ["进度 100%"])
        #expect(try await store.items(matching: "e_c").map(\.title) == ["snake_case"])
        #expect(try await store.items(matching: "1000 进度").map(\.title) == ["进度 1000"])
        #expect(try await store.items(matching: "'; DROP TABLE clip;--").isEmpty)
    }

    @Test func pruneRespectsEveryLimitAndPins() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ClipStore(directory: directory)
        let now = Date(timeIntervalSince1970: 10_000_000)
        let pinned = try await store.save(text("置顶"), at: now.addingTimeInterval(-90 * 86400))
        try await store.setPinned(true, id: pinned)
        try await store.save(text("过期"), at: now.addingTimeInterval(-40 * 86400))
        for index in 0..<5 { try await store.save(text("第\(index)条"), at: now.addingTimeInterval(Double(index))) }
        #expect(try await store.prune(RetentionPolicy(maxItems: 3, maxAgeDays: 30), now: now) == 3)
        #expect(try await store.items().map(\.title) == ["置顶", "第4条", "第3条", "第2条"])
        #expect(try await store.prune(RetentionPolicy(maxItems: 3, maxBytes: 1), now: now) == 2)
        #expect(try await store.items().map(\.title) == ["置顶", "第4条"])
        try await store.clear()
        #expect(try await store.items().map(\.title) == ["置顶"])
    }

    @Test func archiveIsWhatIsOlderThanTheRecentDays() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ClipStore(directory: directory)
        let now = Date(timeIntervalSince1970: 10_000_000), edge = now.addingTimeInterval(-7 * 86400)
        try await store.save(text("今天"), at: now)
        let old = try await store.save(text("上个月"), at: now.addingTimeInterval(-30 * 86400))
        let pinned = try await store.save(text("很久以前但置顶"), at: now.addingTimeInterval(-300 * 86400))
        try await store.setPinned(true, id: pinned)
        #expect(try await store.items(in: .recent(since: edge)).map(\.title) == ["很久以前但置顶", "今天"])
        #expect(try await store.items(in: .archived(before: edge)).map(\.title) == ["上个月"])
        #expect(try await store.items(matching: "上个", in: .all).count == 1, "搜索不分近期和存档")
        #expect(try await store.archivedCount(before: edge) == 1)
        #expect(try await store.expiredCount(RetentionPolicy(maxAgeDays: 7), now: now) == 1)
        #expect(try await store.expiredCount(RetentionPolicy(), now: now) == 0, "默认只是存档，不删")
        // 再用一次就回到近期。
        try await store.touch(id: old, at: now)
        #expect(try await store.archivedCount(before: edge) == 0)
        try await store.delete(text: "上个月")
        #expect(try await store.items().count == 2)
    }

    @Test func thumbnailsAreSmallAndGoAwayWithTheClip() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try ClipStore(directory: dir)
        let id = try await store.save(ClipDraftBuilder.build(items: [[PasteType.png: makeImage(1200, 600)]], sourceBundleID: nil)!)
        let small = try #require(try await store.thumbnail(of: id))
        #expect(ImageCodec.pixelSize(of: small) == CGSize(width: 64, height: 32))
        #expect(try await store.thumbnail(of: id) == small)
        let preview = try #require(try await store.preview(of: id, maxPixel: 300))
        #expect(preview.width == 300 && preview.height == 150)
        #expect(ImageCodec.pixelSize(of: try #require(try await store.previewPNG(of: id, maxPixel: 300))) == CGSize(width: 300, height: 150))
        #expect(try await store.representations(of: id).map(\.type) == [PasteType.png], "缩略图不能混进要粘贴的内容")
        try await store.delete(id: id)
        #expect(try await store.thumbnail(of: id) == nil)
        let note = try await store.save(text("文字"))
        #expect(try await store.thumbnail(of: note) == nil)
    }

    /// 大小两条读取路径都要原样拿回来，删掉之后手里的那份仍然有效。
    @Test func readsBackSmallAndLargeDataUnchanged() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ClipStore(directory: directory)
        for count in [10, 256 * 1024 - 1, 256 * 1024, 3_000_001] {
            let data = Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 9) })
            var draft = try #require(ClipDraftBuilder.build(items: [[PasteType.string: Data("\(count)".utf8)]], sourceBundleID: nil))
            draft.representations.append(ClipRepresentation(type: PasteType.rtf, data: data))
            let id = try await store.save(draft)
            let saved = try await store.representations(of: id)
            try await store.delete(id: id)
            #expect(saved.count == 2)
            #expect(saved.first { $0.type == PasteType.string }?.data == Data("\(count)".utf8))
            #expect(saved.first { $0.type == PasteType.rtf }?.data == data)
        }
    }

    /// 灰度图和带透明的图都要能缩小，透明的地方还是透明。
    @Test func shrinksGreyAndTransparentImages() throws {
        func picture(_ space: CFString, _ info: CGImageAlphaInfo) throws -> Data {
            let colors = try #require(CGColorSpace(name: space))
            let context = try #require(CGContext(data: nil, width: 400, height: 200, bitsPerComponent: 8, bytesPerRow: 0, space: colors, bitmapInfo: info.rawValue))
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 200, height: 200))
            let output = NSMutableData()
            let destination = try #require(CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil))
            let image = try #require(context.makeImage())
            CGImageDestinationAddImage(destination, image, nil)
            #expect(CGImageDestinationFinalize(destination))
            return output as Data
        }
        #expect(ImageCodec.downscaled(try picture(CGColorSpace.linearGray, .none), maxPixel: 100)?.width == 100)
        let transparent = try picture(CGColorSpace.sRGB, .premultipliedLast)
        let clear = try #require(ImageCodec.downscaled(transparent, maxPixel: 100))
        let bytes = try #require(clear.dataProvider?.data as Data?)
        #expect(bytes[25 * clear.bytesPerRow + 10 * 4 + 3] == 255)
        #expect(bytes[25 * clear.bytesPerRow + 90 * 4 + 3] == 0)
        // 不放大。
        #expect(ImageCodec.downscaled(transparent, maxPixel: 900)?.width == 400)
    }

    @Test func filtersByKindTogetherWithSearch() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try ClipStore(directory: dir)
        try await store.save(text("https://example.com/a"))
        try await store.save(text("example 说明"))
        try await store.save(ClipDraftBuilder.build(items: [[PasteType.png: makeImage(20, 10)]], sourceBundleID: nil)!)
        for path in ["/tmp/片子.MP4", "/tmp/example.pdf"] {
            try await store.save(ClipDraftBuilder.build(items: [[PasteType.fileURL: Data(URL(fileURLWithPath: path).absoluteString.utf8)]], sourceBundleID: nil)!)
        }
        #expect(try await store.items(filter: .text).count == 2)
        #expect(try await store.items(filter: .media).map(\.title) == ["片子.MP4", "图片 20×10"])
        #expect(try await store.items(filter: .file).count == 2)
        #expect(try await store.items(matching: "example", filter: .file).map(\.title) == ["example.pdf"])
        #expect(try await store.items(matching: "example").count == 3)
    }

    /// 噪点图压不小，正好像真实截图那样占地方。
    private func noise(_ width: Int, _ height: Int, transparent: Bool = false) throws -> Data {
        // 一次填满，逐个取随机数在调试版里要好几秒。
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
        for index in stride(from: 3, to: pixels.count, by: 4) { pixels[index] = 255 }
        if transparent { for index in 0..<4 { pixels[index] = 0 } }
        let provider = try #require(CGDataProvider(data: Data(pixels) as CFData))
        let image = try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let output = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return output as Data
    }

    @Test func oldImagesKeepOnlyASmallCopy() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try ClipStore(directory: dir), now = Date(), old = now.addingTimeInterval(-3 * 86400)
        let original = try noise(1600, 900)
        func image(_ data: Data) throws -> ClipDraft { try #require(ClipDraftBuilder.build(items: [[PasteType.png: data]], sourceBundleID: nil)) }
        let id = try await store.save(image(original), at: old)
        let pinned = try await store.save(image(noise(1500, 800)), at: old)
        try await store.setPinned(true, id: pinned)
        let fresh = try await store.save(image(noise(1400, 800)), at: now)
        let tiny = try await store.save(image(makeImage(300, 200)), at: old)
        let policy = RetentionPolicy(originalImageDays: 1)

        #expect(try await store.reduceImages(RetentionPolicy(), now: now) == nil)
        let saved = try #require(try await store.reduceImages(policy, now: now))
        #expect(saved > original.count / 2)
        // 看过一遍就不再重试，缩不小的也一样。
        #expect(try await store.reduceImages(policy, now: now) == nil)
        #expect(try await store.bytesSaved() == saved)

        let items = Dictionary(uniqueKeysWithValues: try await store.items().map { ($0.id, $0) })
        #expect(items[id]?.isReduced == true && items[pinned]?.isReduced == false && items[fresh]?.isReduced == false && items[tiny]?.isReduced == false)
        // 尺寸说明仍是原图的，方便认。
        #expect(items[id]?.pixelSize == CGSize(width: 1600, height: 900))
        let kept = try #require(try await store.representations(of: id).first)
        #expect(kept.type == PasteType.jpeg && kept.data.count * 2 <= original.count)
        #expect(ImageCodec.pixelSize(of: kept.data) == CGSize(width: 1280, height: 720))
        #expect(try await store.preview(of: id, maxPixel: 200)?.width == 200)
        // 发给模型的一定是 PNG。
        #expect(try await store.previewPNG(of: id, maxPixel: 1568)?.starts(with: [0x89, 0x50]) == true)

        // 再复制一次同一张图，原图就回来了。
        #expect(try await store.save(image(original), at: now) == id)
        #expect(try await store.representations(of: id).first?.data == original)
        #expect(try await store.items().first { $0.id == id }?.isReduced == false)
    }

    @Test func transparentImagesStayTransparent() throws {
        let small = ImageCodec.reduced(try noise(2600, 1400, transparent: true))
        #expect(small?.type == PasteType.png)
    }

    @Test func deletingFreesDiskSpace() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ClipStore(directory: directory)
        let big = Data((0..<3_000_000).map { _ in UInt8.random(in: 97...122) })
        let id = try await store.save(ClipDraftBuilder.build(items: [[PasteType.string: big]], sourceBundleID: nil)!)
        let file = directory.appendingPathComponent("clips.sqlite").path
        try await store.delete(id: id)
        #expect(try await store.usage().count == 0)
        let size = try FileManager.default.attributesOfItem(atPath: file)[.size] as! Int
        #expect(size < 200_000, "删除后库文件仍有 \(size) 字节")
    }
}

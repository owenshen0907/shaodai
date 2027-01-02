import CoreGraphics
import Foundation
import Testing
@testable import ShaodaiCore

/// 量搜索、列表和旧库换成加密的要多久，平时不跑。数据全是编的，放在临时目录里，密钥也是临时的。
/// `SHAODAI_TIMING=1 swift test -c release -Xswiftc -enable-testing --filter HistoryTimingTests`
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SHAODAI_TIMING"] != nil), .serialized)
struct HistoryTimingTests {
    /// 固定的假随机数，每次跑出来的数据都一样。
    private struct Dice {
        var state: UInt64
        mutating func next(_ bound: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(bound))
        }
    }

    private static let phrases = [
        "会议改到周四下午三点，地点不变。", "The quick brown fox jumps over the lazy dog. ", "把这一段再压短一点，留下结论就行。",
        "swift build && swift test --filter Clip ", "https://example.com/docs/guide?page=", "季度复盘：先说数字，再说原因，最后说下一步。",
        "let value = try await store.items(matching: query) ", "记得带上充电器和转接头。", "Lorem ipsum dolor sit amet, consectetur adipiscing elit. ",
    ]

    /// 九成是几十到几百字的短句，一成是几千字，每两百条里有一条几十万字的长文。
    private static func sample(_ index: Int, _ dice: inout Dice) -> String {
        let count = index % 200 == 199 ? 6000 + dice.next(6000) : index % 10 == 9 ? 120 + dice.next(200) : 2 + dice.next(12)
        var text = "第 \(index) 条 "
        for _ in 0..<count { text += phrases[dice.next(phrases.count)] }
        if index % 997 == 0 { text += " 很少见的词Zanzibar" }
        return text
    }

    private func clock(_ runs: Int = 7, _ body: () async throws -> Int) async rethrows -> (milliseconds: Double, rows: Int) {
        var times: [Double] = [], rows = 0
        for _ in 0..<runs {
            let start = ContinuousClock.now
            rows = try await body()
            let spent = ContinuousClock.now - start
            times.append(Double(spent.components.seconds) * 1000 + Double(spent.components.attoseconds) / 1e15)
        }
        return (times.sorted()[runs / 2], rows)
    }

    @Test(arguments: [5000, 20000]) func searchAndList(count: Int) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("shaodai-timing-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ClipStore(directory: directory)
        var dice = Dice(state: 42), bytes = 0
        let begun = ContinuousClock.now
        for index in 0..<count {
            let text = Self.sample(index, &dice)
            bytes += text.utf8.count
            try await store.save(ClipDraftBuilder.build(items: [[PasteType.string: Data(text.utf8)]], sourceBundleID: "com.apple.Notes")!, at: Date(timeIntervalSince1970: 1_800_000_000 + Double(index)))
        }
        let built = ContinuousClock.now - begun
        let file = (try FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent("clips.sqlite").path)[.size] as? Int) ?? 0
        print("【\(count) 条】文字共 \(bytes / 1_048_576) MB，库文件 \(file / 1_048_576) MB，存入用了 \(built.components.seconds) 秒")
        for (name, query) in [("不搜，列最近 500 条", ""), ("搜常见的词", "周四"), ("搜很少见的词", "zanzibar"), ("搜两个词", "充电器 fox"), ("搜不到", "完全没有这个词qqq")] {
            let result = try await clock { try await store.items(matching: query).count }
            print("  \(name)：\(String(format: "%.1f", result.milliseconds)) 毫秒，\(result.rows) 条")
        }
    }

    /// 0.9.0 留下的明文库第一次打开时换成加密的要多久。第二组接近 500 MB 的上限。
    @Test(arguments: [(5000, 60), (20000, 280)]) func sealingAnOldLibrary(count: Int, images: Int) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("shaodai-timing-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let old = try LegacyLibrary(directory: directory)
        var dice = Dice(state: 42)
        for index in 0..<count {
            try old.save(ClipDraftBuilder.build(items: [[PasteType.string: Data(Self.sample(index, &dice).utf8)]], sourceBundleID: "com.apple.Notes")!, at: Date(timeIntervalSince1970: 1_800_000_000 + Double(index)))
        }
        // 截图：压不小的 1.5 MB 一张。只量搬运和加密，不用是真的图片。
        var state: UInt64 = 7
        for index in 0..<images {
            var blob = Data(count: 1_500_000)
            blob.withUnsafeMutableBytes { bytes in
                for offset in stride(from: 0, to: bytes.count - 7, by: 8) {
                    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                    bytes.storeBytes(of: state, toByteOffset: offset, as: UInt64.self)
                }
            }
            let draft = ClipDraft(kind: .image, title: "图片 2000×1500", text: "", representations: [ClipRepresentation(type: PasteType.png, data: blob)], pixelSize: CGSize(width: 2000, height: 1500), sourceBundleID: "com.apple.Preview", fingerprint: "timing-\(index)")
            try old.save(draft, at: Date(timeIntervalSince1970: 1_800_100_000 + Double(index)))
        }
        old.close()
        let size = { (try? FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent("clips.sqlite").path)[.size] as? Int) ?? 0 }
        let before = size(), begun = ContinuousClock.now
        let store = try ClipStore(directory: directory)
        let spent = ContinuousClock.now - begun
        #expect(try await store.usage().count == count + images)
        print("【换成加密的】\(count) 条文字、\(images) 张图：明文库 \(before / 1_048_576) MB，用了 \(String(format: "%.1f", Double(spent.components.seconds) + Double(spent.components.attoseconds) / 1e18)) 秒，加密后 \(size() / 1_048_576) MB")
    }
}

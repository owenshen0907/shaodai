import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import ShunshouCore

@Suite struct FinderMenuTests {
    private let openers = [FinderOpener("com.apple.Terminal", "终端", .terminal), FinderOpener("claude-code", "Claude Code", .assistant)]
    private func request(_ place: FinderBridge.Request.Place, _ items: [String] = [], picked: String? = nil) -> FinderBridge.Request { .init(place: place, folder: "/tmp", items: items, picked: picked) }

    @Test func menuFitsWhatWasClicked() {
        let menu = FinderMenu(openers: openers)
        #expect(menu.entries(for: request(.container)).map(\.id) == ["new", "open", "path", "hidden", "system"])
        #expect(menu.entries(for: request(.items, ["/tmp/a.PNG", "/tmp/b.heic"])).map(\.id) == ["open", "path", "name", "image"])
        #expect(menu.entries(for: request(.items, ["/tmp/a.png", "/tmp/b.txt"])).map(\.id) == ["open", "path", "name"], "有一个不是图片就不给处理图片")
        #expect(menu.entries(for: request(.items, ["/tmp/a.gif"])).contains { $0.id == "image" } == false, "动图转了只剩一帧")
        #expect(menu.entries(for: request(.sidebar)).map(\.id) == ["open", "path"])
    }

    @Test func switchedOffPartsDisappear() {
        #expect(FinderMenu(features: [], openers: openers).entries(for: request(.container)).isEmpty)
        #expect(FinderMenu(features: [.open], openers: []).entries(for: request(.container)).isEmpty, "一个能打开的应用都没有")
        #expect(FinderMenu(features: [.open], openers: [openers[0]]).entries(for: request(.container)).map(\.title) == ["在 终端 里打开"], "只有一个就不用再展开一层")
    }

    /// 谁都能往端口里发消息，所以没摆出来的一律不做。
    @Test func onlyWhatWasOfferedIsAccepted() {
        let menu = FinderMenu(features: [.newFile, .open], openers: [openers[0]])
        #expect(menu.allows(request(.container, picked: "new:txt")) && menu.allows(request(.container, picked: "open:com.apple.Terminal")))
        for picked in ["new", "new:sh", "system:sleep", "open:claude-code", "open:com.example.other", "", "path"] { #expect(!menu.allows(request(.container, picked: picked)), "\(picked)") }
        #expect(!menu.allows(request(.container)))
        #expect(!FinderMenu(openers: openers).allows(.init(place: .items, folder: nil, items: ["relative/a.png"], picked: "image:jpg")), "只认完整路径")
        #expect(FinderMenu(openers: openers).entries(for: .init(place: .items, folder: "/tmp", items: [])).isEmpty)
    }

    @Test func messagesSurviveTheTrip() throws {
        let entries = FinderMenu(openers: openers).entries(for: request(.container))
        #expect(try JSONDecoder().decode([FinderBridge.Entry].self, from: JSONEncoder().encode(entries)) == entries)
        let picked = request(.items, ["/tmp/带 空格\n和换行.png"], picked: "path")
        #expect(try JSONDecoder().decode(FinderBridge.Request.self, from: JSONEncoder().encode(picked)) == picked)
    }

    @Test func existingFilesAreNeverOverwritten() {
        let folder = URL(fileURLWithPath: "/x")
        var taken: Set<String> = []
        func next() -> String { FreeName.url(in: folder, name: "未命名", type: "md") { taken.contains($0.lastPathComponent) }.lastPathComponent }
        #expect(next() == "未命名.md")
        taken = ["未命名.md", "未命名 2.md"]
        #expect(next() == "未命名 3.md")
    }

    private func image(alpha: Bool, type: UTType, orientation: Int = 1) throws -> URL {
        let context = try #require(CGContext(data: nil, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        if !alpha { context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 40, height: 20)) }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).\(type.preferredFilenameExtension!)")
        let destination = try #require(CGImageDestinationCreateWithURL(file as CFURL, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, context.makeImage()!, [kCGImagePropertyOrientation: orientation] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return file
    }

    private func info(_ data: Data) -> (type: String?, width: Int?, height: Int?, orientation: Int?) {
        let source = CGImageSourceCreateWithData(data as CFData, nil)!, info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as! [CFString: Any]
        return (CGImageSourceGetType(source) as String?, info[kCGImagePropertyPixelWidth] as? Int, info[kCGImagePropertyPixelHeight] as? Int, info[kCGImagePropertyOrientation] as? Int)
    }

    @Test func imagesAreConvertedAndShrunk() throws {
        let photo = try image(alpha: false, type: .jpeg, orientation: 6), clear = try image(alpha: true, type: .png)
        defer { for file in [photo, clear] { try? FileManager.default.removeItem(at: file) } }
        let half = try #require(ImageFile.run(.half, on: photo)), halfInfo = info(half.data)
        #expect(half.type == "jpg" && half.name.hasSuffix(" 缩小") && halfInfo.width == 20 && halfInfo.height == 10)
        #expect(halfInfo.orientation == 6, "方向标记丢了，照片就会横过来")
        let png = try #require(ImageFile.run(.png, on: photo))
        #expect(png.type == "png" && info(png.data).type == UTType.png.identifier && info(png.data).orientation == 6)
        // 透明的地方转成 JPG 应当是白的，不是黑的。
        let jpg = try #require(ImageFile.run(.jpg, on: clear))
        let result = try #require(CGImageSourceCreateWithData(jpg.data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        let pixels = try #require(result.dataProvider?.data) as Data
        #expect(pixels.prefix(3).allSatisfy { $0 > 250 })
        #expect(ImageFile.run(.png, on: URL(fileURLWithPath: "/etc/hosts")) == nil, "不是图片")
    }
}

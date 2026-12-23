import AppKit
import ShunshouCore
import Testing
@testable import Shunshou

/// 用合成的鼠标、键盘事件走一遍截图，不碰真实屏幕和系统剪贴板。
@Suite(.serialized) struct CaptureViewTests {
    let window: NSWindow, view: CaptureView
    final class Box { var outcomes: [CaptureOutcome] = [] }
    let box = Box()
    static let front = CGRect(x: 100, y: 80, width: 300, height: 200)

    init() {
        _ = NSApplication.shared
        let context = CGContext(data: nil, width: 1600, height: 1200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: 1600, height: 1200))
        let frame = CaptureFrame(frame: CGRect(x: 0, y: 0, width: 800, height: 600), image: context.makeImage()!, scale: 2, windows: [Self.front, CGRect(x: 0, y: 0, width: 700, height: 500)])
        view = CaptureView(frame)
        window = NSWindow(contentRect: CGRect(x: -5000, y: -5000, width: 800, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.onFinish = { [box] outcome, _ in box.outcomes.append(outcome) }
    }

    private func event(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, clicks: Int = 1, flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: view.convert(CGPoint(x: x, y: y), to: nil), modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
    }
    private func click(_ x: CGFloat, _ y: CGFloat, clicks: Int = 1) {
        view.mouseDown(with: event(.leftMouseDown, x, y, clicks: clicks))
        view.mouseUp(with: event(.leftMouseUp, x, y, clicks: clicks))
    }
    private func drag(_ from: CGPoint, _ to: CGPoint) {
        view.mouseDown(with: event(.leftMouseDown, from.x, from.y))
        view.mouseDragged(with: event(.leftMouseDragged, (from.x + to.x) / 2, (from.y + to.y) / 2))
        view.mouseDragged(with: event(.leftMouseDragged, to.x, to.y))
        view.mouseUp(with: event(.leftMouseUp, to.x, to.y))
    }
    private func key(_ code: UInt16, _ text: String = "", flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!
    }
    /// 结果图里某一点（以选区左上角为原点，按点算）的颜色。
    private func color(_ image: CGImage, _ x: CGFloat, _ y: CGFloat) -> NSColor? { NSBitmapImageRep(cgImage: image).colorAt(x: Int(x * 2), y: Int(y * 2))?.usingColorSpace(.sRGB) }

    @Test func clickPicksTheWindowAndReturnCopies() throws {
        view.mouseMoved(with: event(.mouseMoved, 200, 150))
        #expect(view.selection.rect == Self.front && !view.selection.isSelected, "移上去就套住，还不算选好")
        click(200, 150)
        #expect(view.selection.isSelected)
        let image = try #require(view.result())
        #expect(image.width == 600 && image.height == 400)
        view.keyDown(with: key(36))
        #expect(box.outcomes == [.copy])
    }

    @Test func dragDrawsAnyArea() throws {
        drag(CGPoint(x: 500, y: 300), CGPoint(x: 620, y: 360))
        #expect(view.selection.rect == CGRect(x: 500, y: 300, width: 120, height: 60))
        #expect(view.performKeyEquivalent(with: key(1, "s", flags: .command)) && box.outcomes == [.save])
    }

    @Test func marksEndUpInTheImageWhereTheyWereDrawn() throws {
        click(200, 150)
        view.send(.tool(.rectangle))
        view.send(.weight(.thick))
        drag(CGPoint(x: 150, y: 120), CGPoint(x: 250, y: 200))
        #expect(view.marks.all.count == 1)
        var image = try #require(view.result())
        let line = try #require(color(image, 100, 40)), middle = try #require(color(image, 100, 80))
        #expect(line.redComponent > 0.9 && line.greenComponent < 0.4, "上边那条线在选区往下 40 点")
        #expect(middle.greenComponent > 0.95, "方框里面是空的")
        #expect(view.performKeyEquivalent(with: key(6, "z", flags: .command)))
        image = try #require(view.result())
        #expect(view.marks.isEmpty && (color(image, 100, 40)?.greenComponent ?? 0) > 0.95, "撤销后图上也没有了")
        #expect(view.performKeyEquivalent(with: key(6, "z", flags: [.command, .shift])) && view.marks.all.count == 1)
    }

    @Test func marksMoveRecolourAndDelete() {
        click(200, 150)
        view.send(.tool(.arrow))
        drag(CGPoint(x: 150, y: 150), CGPoint(x: 260, y: 150))
        drag(CGPoint(x: 200, y: 150), CGPoint(x: 200, y: 180))
        #expect(view.marks.all.map(\.shape) == [.arrow(CGPoint(x: 150, y: 180), CGPoint(x: 260, y: 180))], "拖已有的箭头是挪，不是再画一个")
        view.send(.ink(.blue))
        #expect(view.marks.all.first?.ink == .blue)
        view.keyDown(with: key(51))
        #expect(view.marks.isEmpty)
    }

    @Test func textIsTypedInPlace() throws {
        click(200, 150)
        view.send(.tool(.text))
        view.mouseDown(with: event(.leftMouseDown, 150, 150))
        let editor = try #require(view.subviews.compactMap { $0 as? NSTextView }.first)
        editor.insertText("改这里", replacementRange: NSRange(location: NSNotFound, length: 0))
        view.mouseDown(with: event(.leftMouseDown, 300, 220))
        #expect(view.subviews.allSatisfy { !($0 is NSTextView) }, "点别处就写完")
        guard case .text("改这里", _, let size)? = view.marks.all.first?.shape else { Issue.record("没有写进去"); return }
        #expect(size.width > 60 && size.height > 20)
        view.send(.tool(.text))
        view.mouseDown(with: event(.leftMouseDown, 160, 150, clicks: 2))
        let again = try #require(view.subviews.compactMap { $0 as? NSTextView }.first)
        #expect(again.string == "改这里", "双击能接着改")
        again.string = ""
        view.mouseDown(with: event(.leftMouseDown, 300, 220))
        #expect(view.marks.isEmpty, "删光就没有这一处了")
    }

    @Test func mosaicHidesWhatIsUnderneath() throws {
        click(200, 150)
        view.send(.tool(.mosaic))
        drag(CGPoint(x: 150, y: 120), CGPoint(x: 250, y: 200))
        view.send(.tool(.number))
        click(200, 160)
        click(230, 160)
        #expect(view.marks.all.map(\.shape).contains(.number(2, CGPoint(x: 230, y: 160))), "马赛克里面还能标序号")
        #expect(view.result() != nil)
    }

    @Test func escapeAndRightClickBackOut() {
        click(200, 150)
        view.rightMouseDown(with: event(.rightMouseDown, 500, 400))
        #expect(!view.selection.isSelected && box.outcomes.isEmpty, "先退回重新选")
        view.rightMouseDown(with: event(.rightMouseDown, 500, 400))
        #expect(box.outcomes == [.cancel])
        view.keyDown(with: key(53))
        #expect(box.outcomes == [.cancel, .cancel])
    }

    @Test func doubleClickCopies() {
        click(200, 150)
        view.mouseDown(with: event(.leftMouseDown, 200, 150, clicks: 2))
        #expect(box.outcomes == [.copy])
    }

    @Test func recognisingFinishesRightAfterPicking() {
        let quick = CaptureView(view.frameInfo, finishesAtOnce: true)
        window.contentView = quick
        quick.onFinish = { [box] outcome, _ in box.outcomes.append(outcome) }
        quick.mouseDown(with: event(.leftMouseDown, 200, 150))
        quick.mouseUp(with: event(.leftMouseUp, 200, 150))
        #expect(box.outcomes == [.recognise] && quick.selection.rect == Self.front)
    }

    @Test func screenshotsGoWhereTheUserChose() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("shunshou-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let name = "shunshou-test-\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = AppSettings(defaults: defaults, directory: folder.appendingPathComponent("support"))
        settings.captureFolder = folder.path
        settings.captureInk = .blue
        #expect(settings.captureDirectory.path == folder.path)
        #expect(AppSettings(defaults: defaults, directory: folder.appendingPathComponent("support")).captureInk == .blue)
        settings.captureFolder = folder.appendingPathComponent("gone").path
        #expect(settings.captureDirectory.path != settings.captureFolder, "文件夹没了就退回默认的")
    }
}

import AppKit
import ShunshouCore
import Testing
@testable import Shunshou

/// 全部用独立命名的剪贴板，不碰系统剪贴板。
@Suite struct ClipboardTests {
    let board = NSPasteboard(name: .init("shunshou-test-\(UUID().uuidString)"))
    let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!

    private final class Log { var texts: [String?] = [] }

    private func makeMonitor() -> (ClipboardMonitor, Log) {
        let monitor = ClipboardMonitor(pasteboard: board), log = Log()
        monitor.onCapture = { items, _ in log.texts.append(items.first?[PasteType.string].map { String(decoding: $0, as: UTF8.self) }) }
        return (monitor, log)
    }

    private func set(_ text: String) {
        board.clearContents()
        board.setString(text, forType: .string)
    }

    @Test func borrowingGivesBackImage() async {
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setData(png, forType: .png)
        let (monitor, log) = makeMonitor()
        let text = await ClipboardBorrower(monitor: monitor).text(after: { set("选中的字"); return true }, timeout: .milliseconds(400))
        #expect(text == "选中的字")
        #expect(board.data(forType: .png) == png)
        #expect(board.string(forType: .string) == nil)
        monitor.poll()
        #expect(log.texts.isEmpty, "借用不该进历史")
    }

    @Test func borrowingGivesBackSeveralFilesAndRichText() async {
        defer { board.releaseGlobally() }
        board.clearContents()
        let items = ["/tmp/a", "/tmp/b"].map { path in
            let item = NSPasteboardItem()
            item.setString(URL(fileURLWithPath: path).absoluteString, forType: .fileURL)
            item.setData(Data("<b>\(path)</b>".utf8), forType: .html)
            return item
        }
        board.writeObjects(items)
        _ = await ClipboardBorrower(monitor: makeMonitor().0).text(after: { set("x"); return true }, timeout: .milliseconds(400))
        #expect(board.pasteboardItems?.compactMap { $0.string(forType: .fileURL) } == ["file:///tmp/a", "file:///tmp/b"])
        #expect(board.pasteboardItems?.last?.data(forType: .html) == Data("<b>/tmp/b</b>".utf8))
    }

    @Test func lateCopyAndCancelledTaskStillGiveBack() async {
        defer { board.releaseGlobally() }
        set("原来的")
        let borrower = ClipboardBorrower(monitor: makeMonitor().0)
        let task = Task { await borrower.text(after: {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { set("晚到的") }
            return true
        }, timeout: .milliseconds(400)) }
        try? await Task.sleep(for: .milliseconds(30))
        task.cancel()
        _ = await task.value
        #expect(board.string(forType: .string) == "原来的")
    }

    @Test func emptyCopyThatWipesClipboardIsUndone() async {
        defer { board.releaseGlobally() }
        set("原来的")
        let text = await ClipboardBorrower(monitor: makeMonitor().0).text(after: { board.clearContents(); return true }, timeout: .milliseconds(60))
        #expect(text == nil)
        #expect(board.string(forType: .string) == "原来的")
    }

    @Test func copiedObjectWithoutTextIsUndone() async {
        defer { board.releaseGlobally() }
        set("原来的")
        let (monitor, log) = makeMonitor()
        let text = await ClipboardBorrower(monitor: monitor).text(after: {
            board.clearContents()
            board.setData(png, forType: .png)
            return true
        }, timeout: .milliseconds(60))
        #expect(text == nil)
        #expect(board.string(forType: .string) == "原来的")
        monitor.poll()
        #expect(log.texts.isEmpty)
    }

    @Test func usersOwnCopyDuringBorrowIsKeptAndRecorded() async {
        defer { board.releaseGlobally() }
        set("原来的")
        let (monitor, log) = makeMonitor()
        let borrower = ClipboardBorrower(monitor: monitor)
        _ = await borrower.text(after: {
            borrower.userDidCopy()
            set("用户刚复制的")
            return true
        }, timeout: .milliseconds(60))
        #expect(board.string(forType: .string) == "用户刚复制的")
        monitor.poll()
        #expect(log.texts == ["用户刚复制的"])
    }

    @Test func wholeLineCopyFromEmptySelectionIsNotASelection() async {
        defer { board.releaseGlobally() }
        set("原来的")
        let text = await ClipboardBorrower(monitor: makeMonitor().0).text(after: {
            set("let x = 1\n")
            board.setData("{\"version\":1,\"isFromEmptySelection\":true}".data(using: .utf16LittleEndian)!, forType: .init("org.chromium.web-custom-data"))
            return true
        }, timeout: .milliseconds(60))
        #expect(text == nil)
        #expect(board.string(forType: .string) == "原来的")
    }

    @Test func ourOwnKeystrokesAreRecognised() throws {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 8, keyDown: true))
        #expect(!Keyboard.isOurs(try #require(NSEvent(cgEvent: event))))
        Keyboard.tag(event)
        #expect(Keyboard.isOurs(try #require(NSEvent(cgEvent: event))))
    }

    @Test func monitorRecordsCopiesButNotSecretsOrPausedOnes() {
        defer { board.releaseGlobally() }
        let (monitor, log) = makeMonitor()
        set("一"); monitor.poll(); monitor.poll()
        #expect(log.texts == ["一"])
        set("密码"); board.setString("", forType: .init("org.nspasteboard.ConcealedType")); monitor.poll()
        monitor.isEnabled = false
        set("二"); monitor.poll()
        monitor.isEnabled = true
        monitor.poll()
        #expect(log.texts == ["一"], "暂停期间复制的内容，恢复后也不能补记")
    }

    @Test func nothingIsReadWhileSystemWouldAskEveryTime() async {
        defer { board.releaseGlobally() }
        let (monitor, log) = makeMonitor()
        var warnings = 0
        monitor.isBlocked = { true }
        monitor.onBlocked = { warnings += 1 }
        set("一"); monitor.poll()
        let text = await ClipboardBorrower(monitor: monitor).text(after: { Issue.record("不该去复制"); return true }, timeout: .milliseconds(40))
        #expect(log.texts.isEmpty && warnings == 1 && text == nil)
    }

    @Test func lentSecretIsMarkedNeverRecordedAndTakenBack() async {
        defer { board.releaseGlobally() }
        set("原来的")
        let (monitor, log) = makeMonitor()
        await ClipboardBorrower(monitor: monitor).lend(secret: "示例密钥") {
            #expect(board.string(forType: .string) == "示例密钥")
            #expect(board.types?.contains(.init("org.nspasteboard.ConcealedType")) == true, "别的剪贴板工具要认得出来")
            monitor.poll()
            return true
        }
        monitor.poll()
        #expect(board.string(forType: .string) == "原来的")
        #expect(log.texts.isEmpty, "密钥和归还的内容都不该进历史")
    }

    @Test func lendingLeavesWhatTheUserCopiedMeanwhile() async {
        defer { board.releaseGlobally() }
        set("原来的")
        let (monitor, log) = makeMonitor()
        await ClipboardBorrower(monitor: monitor).lend(secret: "示例密钥", keepingFor: .milliseconds(80)) { set("用户刚复制的"); return false }
        monitor.poll()
        #expect(board.string(forType: .string) == "用户刚复制的")
        #expect(log.texts == ["用户刚复制的"])
    }

    @Test func multiFileAndPlainTextWriteBack() {
        let parts = [ClipRepresentation(type: PasteType.string, data: Data("字".utf8)), ClipRepresentation(type: PasteType.html, data: Data("<b>字</b>".utf8))]
        #expect(ClipboardWriter.items(parts, plainTextOnly: true).map(\.types.count) == [1])
        #expect(ClipboardWriter.items(parts, plainTextOnly: false).map(\.types.count) == [2])
        let files = (0..<2).map { ClipRepresentation(itemIndex: $0, type: PasteType.fileURL, data: Data("file:///\($0)".utf8)) }
        #expect(ClipboardWriter.items(files, plainTextOnly: true).count == 2)
    }

    @Test func everyDefaultIconExists() {
        let names = ActionItem.defaults.map(\.symbol) + Kit.all.flatMap { [$0.symbol] + $0.groups.map(\.symbol) }
        for name in names + ["cursorarrow.and.square.on.square.dashed", "cursorarrow.click"] {
            #expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil, "\(name)")
        }
    }
}

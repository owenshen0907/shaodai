import AppKit
import Foundation
import ShunshouCore
import Testing
@testable import Shunshou

@Suite struct FinderHostTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("shunshou-finder-\(UUID())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// 走真的系统消息端口问一次菜单。端口用临时的名字，不碰正在用的顺手。
    @Test func answersOverTheRealPort() throws {
        let name = "shunshou-test-\(UUID().uuidString)", defaults = UserDefaults(suiteName: name)!, directory = try folder()
        defer { defaults.removePersistentDomain(forName: name); try? FileManager.default.removeItem(at: directory) }
        let settings = AppSettings(defaults: defaults, directory: directory)
        settings.finderOff = ["newFile"]
        let host = FinderMenuHost(settings: settings, toast: Toast())
        var ran: [String] = []
        host.runAction = { ran.append($0) }
        host.start(name: name)
        #expect(host.isRunning)
        let data = try JSONEncoder().encode(FinderBridge.Request(place: .container, folder: "/", items: []))
        let reply = try #require(host.answer(FinderBridge.menu, data))
        let ids = try JSONDecoder().decode([FinderBridge.Entry].self, from: reply).map(\.id)
        #expect(ids.contains("system") && ids.contains("path") && !ids.contains("new"), "关掉的那块不摆")
        // 端口在本进程里，发和收都在主线程：发出去之后要转一下运行循环才答得上来。
        nonisolated(unsafe) var status: Int32 = -99
        Thread.detachNewThread {
            let remote = CFMessagePortCreateRemote(nil, name as CFString)
            var answer: Unmanaged<CFData>?
            status = CFMessagePortSendRequest(remote, FinderBridge.menu, data as CFData, 2, 2, CFRunLoopMode.defaultMode.rawValue, &answer)
            answer?.release()
        }
        for _ in 0..<40 where status == -99 { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        #expect(status == kCFMessagePortSuccess)
        // 没摆出来的、看不懂的，都不答。
        #expect(host.answer(FinderBridge.pick, try JSONEncoder().encode(FinderBridge.Request(place: .container, folder: "/", items: [], picked: "new:txt"))) == nil)
        #expect(host.answer(FinderBridge.pick, Data("乱写".utf8)) == nil && host.answer(9, data) == nil)
        host.stop()
        #expect(!host.isRunning && ran.isEmpty)
    }

    @Test func newFilesAndImagesLandNextToTheOriginal() async throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = try await FinderMenuHost.write(Data("一".utf8), name: "未命名", type: "txt", in: directory)
        let second = try await FinderMenuHost.write(Data(), name: "未命名", type: "txt", in: directory)
        #expect([first, second].map(\.lastPathComponent) == ["未命名.txt", "未命名 2.txt"])
        #expect(try String(contentsOf: first, encoding: .utf8) == "一", "先有的那个一个字没动")
        await #expect(throws: (any Error).self) { try await FinderMenuHost.convert(first, .png) }
        await #expect(throws: (any Error).self) { try await FinderMenuHost.write(Data(), name: "x", type: "txt", in: directory.appendingPathComponent("没有这个文件夹")) }
    }
}

@Suite struct SystemControlTests {
    @Test func coloursAreWrittenAsHex() {
        #expect(SystemControl.hex(NSColor(srgbRed: 1, green: 0.6627, blue: 0.251, alpha: 1)) == "#FFA940")
        #expect(SystemControl.hex(.black) == "#000000")
    }

    @Test func keepingAwakeCanBeTurnedOff() {
        let control = SystemControl()
        #expect(control.keepAwake(for: 3600) && control.isOn(.keepAwake) && control.awakeUntil != nil)
        control.stopAwake()
        #expect(!control.isOn(.keepAwake) && control.awakeUntil == nil)
    }

    @Test func thisMacCanLockDirectly() { #expect(SystemControl.canLockDirectly, "没有就只能靠模拟 ⌃⌘Q") }
}

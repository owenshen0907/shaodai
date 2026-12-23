import AppKit
import ShunshouCore

/// 开发用：`--check-capture`。真的取一次屏幕、盖一次遮罩，走完选窗口、标注、复制前的全部步骤，一秒多就收起。
/// 只报尺寸和耗时，画面不写盘、不进剪贴板。要有录屏授权；从终端运行借的是终端的授权。
enum CaptureCheck {
    private static var failures = 0

    static func run() {
        Task {
            do { try await check() } catch { report(false, "没有取到屏幕：\(error.localizedDescription)") }
            print(failures == 0 ? "全部通过" : "有 \(failures) 项没过")
            fflush(stdout)
            exit(failures == 0 ? 0 : 1)
        }
    }

    private static func report(_ ok: Bool, _ text: String) {
        if !ok { failures += 1 }
        print((ok ? "✓ " : "✗ ") + text)
    }

    private static func check() async throws {
        guard ScreenAccess.isAllowed else { return report(false, "没有录屏授权") }
        let clock = ContinuousClock(), start = clock.now, frames = try await ScreenAccess.frames()
        report(frames.count == NSScreen.screens.count, "取到 \(frames.count) 块屏幕，用时 \((clock.now - start).formatted(.units(allowed: [.milliseconds])))")
        for frame in frames {
            report(frame.image.width == Int(frame.bounds.width * frame.scale) && frame.image.height == Int(frame.bounds.height * frame.scale), "画面 \(frame.image.width)×\(frame.image.height)，能选的窗口 \(frame.windows.count) 个")
        }

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("shunshou-capture-\(ProcessInfo.processInfo.processIdentifier)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let settings = AppSettings(defaults: UserDefaults(suiteName: "shunshou-capture-check")!, directory: folder)
        let front = NSWorkspace.shared.frontmostApplication, controller = CaptureController()
        var outcome: CaptureOutcome?, result: CaptureController.Result?, changes: [Bool] = []
        controller.onActive = { changes.append($0) }
        let before = Memory.footprint, shown = clock.now
        try await controller.start(settings: settings, recognising: false) { outcome = $0; result = $1 }
        report(controller.isActive && changes == [true], "遮罩盖上了，从按下到出现 \((clock.now - shown).formatted(.units(allowed: [.milliseconds])))")
        try await Task.sleep(for: .milliseconds(300))
        let panels = NSApp.windows.filter { $0.contentView is CaptureView && $0.isVisible }
        guard let panel = panels.first(where: \.isKeyWindow), let view = panel.contentView as? CaptureView else { return report(false, "遮罩没有拿到键盘，Esc 会不管用") }
        report(panels.count == frames.count, "每块屏幕都盖住了，键盘在鼠标那块屏幕上")
        report(NSWorkspace.shared.frontmostApplication == front, "原来的应用还在前面，没有被切走")
        let hot = NSCursor.currentSystem?.hotSpot ?? .zero
        report(hot == NSCursor.crosshair.hotSpot, "光标变成了十字（顺手\(NSApp.isActive ? "在前台" : "在后台")，热点 \(Int(hot.x)),\(Int(hot.y))）")

        func mouse(_ type: NSEvent.EventType, _ point: CGPoint, clicks: Int = 1) {
            let event = NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
            switch type { case .leftMouseDown: view.mouseDown(with: event); case .leftMouseDragged: view.mouseDragged(with: event); default: view.mouseUp(with: event) }
        }
        let bounds = view.bounds, target = view.frameInfo.windows.first ?? bounds, inside = CGPoint(x: target.midX, y: target.midY)
        mouse(.leftMouseDown, inside)
        mouse(.leftMouseUp, inside)
        let picked = view.selection.rect
        report(view.selection.isSelected && picked == (view.frameInfo.windows.first { $0.contains(inside) } ?? bounds), "单击选中了整个窗口")
        view.send(.tool(.rectangle))
        if let picked {
            mouse(.leftMouseDown, CGPoint(x: picked.midX - 40, y: picked.midY - 20))
            mouse(.leftMouseDragged, CGPoint(x: picked.midX + 40, y: picked.midY + 20))
            mouse(.leftMouseUp, CGPoint(x: picked.midX + 40, y: picked.midY + 20))
        }
        report(view.marks.all.count == 1, "画上了一个方框")
        try await Task.sleep(for: .milliseconds(500))
        view.send(.finish(.copy))
        report(outcome == .copy && result != nil && !controller.isActive && changes == [true, false], "按「复制」后收起，拿到 \(result?.image.width ?? 0)×\(result?.image.height ?? 0) 的图")
        result = nil
        try await Task.sleep(for: .milliseconds(1200))
        let grown = (Memory.footprint - before) / 1_000_000
        report(grown < 60, "收起后内存多了 \(grown) MB")
        UserDefaults(suiteName: "shunshou-capture-check")?.removePersistentDomain(forName: "shunshou-capture-check")
    }
}

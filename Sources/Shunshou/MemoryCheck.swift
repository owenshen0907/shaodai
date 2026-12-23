import AppKit
import ShunshouCore

/// 开发用：`Shunshou --measure-memory`，用示例数据把各个界面反复开关，打印每一步之后占用的内存。
/// 不读真实历史，不监听键盘鼠标，也不碰系统剪贴板。
enum MemoryCheck {
    static func run() {
        Keychain.isPreview = true
        Task {
            do { try await measure() } catch { print("没有量成：\(error)") }
            NSApp.terminate(nil)
        }
    }

    private static func report(_ step: String) async {
        try? await Task.sleep(for: .milliseconds(1500))
        // 图片解码后的像素放在单独的区里，分开看才知道是界面占的还是图片占的。
        var images = malloc_statistics_t()
        malloc_zone_statistics(malloc_default_purgeable_zone(), &images)
        print("\(step)\t\(String(format: "%.1f MB\t其中图片 %.1f MB", Double(Memory.footprint) / 1_048_576, Double(images.size_in_use) / 1_048_576))")
        fflush(stdout)
    }

    private static func measure() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("shunshou-memory-\(ProcessInfo.processInfo.processIdentifier)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ClipStore(directory: directory)
        await report("启动")

        for index in 0..<460 {
            let text = "第 \(index) 条示例。" + String(repeating: "这是一段用来占位的文字，", count: 20)
            _ = try await store.save(ClipDraftBuilder.build(items: [[PasteType.string: Data(text.utf8)]], sourceBundleID: "com.apple.Safari")!)
        }
        for index in 0..<40 { _ = try await store.save(ClipDraftBuilder.build(items: [[PasteType.png: screenshot(index)]], sourceBundleID: "com.apple.Preview")!) }
        Memory.relieve()
        await report("存入 460 条文字、40 张截图")

        let popup = PopupController(), overlay = GridOverlay(), toast = Toast()
        let items = ActionItem.defaults.prefix(8).map { BarItem(role: .action($0), title: $0.title, symbol: $0.symbol) }
        for _ in 0..<50 {
            popup.show(items, at: CGPoint(x: 400, y: 400)) { _ in }
            overlay.show(.init(origin: CGPoint(x: 500, y: 500), trigger: .key, group: nil, highlight: .q), content: .init())
            try await Task.sleep(for: .milliseconds(20))
            overlay.hide()
            popup.showIcon(at: CGPoint(x: 400, y: 400)) {}
            popup.hide()
        }
        toast.show("示例提示")
        await report("工具条和九宫格各弹 50 次")

        let model = HistoryModel(store: store)
        let history = HistoryPanelController(model: model, actions: .init(available: { ActionShelf.builtIn }))
        for round in 1...3 {
            history.show()
            try await Task.sleep(for: .milliseconds(500))
            for _ in 0..<45 { model.move(1); try await Task.sleep(for: .milliseconds(15)) }
            if round == 1 { await report("历史面板开着，翻过 45 条，载入 \(model.thumbnails.count) 张缩略图") }
            history.hide()
            try await Task.sleep(for: .milliseconds(300))
        }
        await report("历史面板开关 3 次后收起")

        for round in 1...3 {
            history.show(at: .bottom)
            try await Task.sleep(for: .milliseconds(500))
            for _ in 0..<45 { model.move(1); try await Task.sleep(for: .milliseconds(15)) }
            if round == 1 { await report("快速取用条开着，翻过 45 条，载入 \(model.thumbnails.count) 张缩略图") }
            history.hide()
            try await Task.sleep(for: .milliseconds(300))
        }
        await report("快速取用条开关 3 次后收起")

        let prompt = PromptCardController()
        for _ in 0..<3 {
            prompt.schedule("明天下午3点开会", as: .event, at: CGPoint(x: 400, y: 400))
            try await Task.sleep(for: .milliseconds(300))
            prompt.close()
        }
        await report("日历卡片开关 3 次后收起")
        let panel = StatusPanelController()
        for round in 1...3 {
            let status = StatusModel()
            status.digest = DayDigest.build(try await store.digestClips(from: .distantPast, to: .distantFuture))
            panel.show(status, view: StatusPanelView(model: status), below: nil)
            try await Task.sleep(for: .milliseconds(500))
            if round == 1 { await report("菜单栏面板开着") }
            panel.hide()
            try await Task.sleep(for: .milliseconds(300))
        }
        await report("菜单栏面板开关 3 次后收起")

        let name = "shunshou-memory-check", folder = FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(ProcessInfo.processInfo.processIdentifier)")
        defer {
            UserDefaults(suiteName: name)?.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: folder)
        }
        let capture = CaptureController(), captureSettings = AppSettings(defaults: UserDefaults(suiteName: name)!, directory: folder)
        for round in 1...5 {
            // 示例画面，不取真实屏幕。
            let image = NSBitmapImageRep(data: screenshot(round))!.cgImage!
            capture.show([CaptureFrame(frame: CGRect(x: 100, y: 100, width: 640, height: 400), image: image, scale: 4, windows: [])], settings: captureSettings, recognising: false) { _, _ in }
            try await Task.sleep(for: .milliseconds(250))
            if round == 1 { await report("截图遮罩开着") }
            capture.cancel()
            try await Task.sleep(for: .milliseconds(200))
        }
        await report("截图遮罩开关 5 次后收起")
        var saved = 0
        while let bytes = try await store.reduceImages(RetentionPolicy(originalImageDays: 0)) { saved += bytes }
        Memory.relieve()
        await report("40 张截图换成缩影，省下 \(saved.formatted(.byteCount(style: .file)))")
        // 停住，留给 vmmap / heap 看是谁占着。
        if CommandLine.arguments.contains("--hold") { try await Task.sleep(for: .seconds(35)) }
    }

    private static func screenshot(_ seed: Int) -> Data {
        autoreleasepool {
            let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2560, pixelsHigh: 1600, bitsPerSample: 8, samplesPerPixel: 4,
                                          hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
            NSGradient(starting: NSColor(hue: CGFloat(seed) / 40, saturation: 0.6, brightness: 0.9, alpha: 1), ending: .black)?.draw(in: CGRect(x: 0, y: 0, width: 2560, height: 1600), angle: 30)
            NSGraphicsContext.restoreGraphicsState()
            return bitmap.representation(using: .png, properties: [:])!
        }
    }
}

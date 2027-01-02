// 会往参数给的目录写文件，所以不编进正式包：不然别的程序能借它的授权写。
#if DEBUG
import AppKit
import ShaodaiCore
import SwiftUI

/// 开发用：`Shaodai --render-previews <目录>` 用示例数据把各个界面画成图片，不读真实历史，也不需要授权。
enum PreviewRenderer {
    static func run() {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "--render-previews"), index + 1 < arguments.count else { return NSApp.terminate(nil) }
        let output = URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("shaodai-preview-\(ProcessInfo.processInfo.processIdentifier)")
        Task {
            do {
                try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
                try await render(to: output, scratch: scratch)
            } catch { FileHandle.standardError.write(Data("渲染失败：\(error)\n".utf8)) }
            try? FileManager.default.removeItem(at: scratch)
            NSApp.terminate(nil)
        }
    }

    private static func render(to output: URL, scratch: URL) async throws {
        let store = try ClipStore(directory: scratch)
        let now = Date()
        func add(_ item: [String: Data], _ source: String, _ ago: Double) async throws -> Int64 {
            try await store.save(ClipDraftBuilder.build(items: [item], sourceBundleID: source)!, at: now.addingTimeInterval(-ago))
        }
        func text(_ value: String) -> [String: Data] { [PasteType.string: Data(value.utf8)] }
        let pinned = try await add(text("〒150-0002 東京都渋谷区渋谷2丁目"), "com.apple.Notes", 90000)
        try await store.setPinned(true, id: pinned)
        _ = try await add(text("划词工具的难点不在弹窗，而在于从各种应用里稳定地拿到选中的文字。\n\n先问辅助功能，拿不到再按菜单里的「拷贝」，最后才模拟按键；借用过的剪贴板必须原样还回去。"), "com.apple.Safari", 40)
        _ = try await add([PasteType.png: sampleImage()], "com.apple.Preview", 300)
        _ = try await add(text("https://example.com/release-notes"), "com.google.Chrome", 900)
        _ = try await add([PasteType.fileURL: URL(fileURLWithPath: "/tmp/会议纪要-12月.pdf").dataRepresentation], "com.apple.finder", 4000)
        _ = try await add(text("swift test --filter ClipStoreTests"), "com.apple.Terminal", 8000)
        _ = try await add(text("sk-proj-abcdefghijklmnopqrstuvwxyz0123456789ABCD"), "com.apple.Terminal", 9000)
        for (index, line) in ["把提醒时间改到周五下午三点", "選択したテキストを翻訳する", "评审结论：先做本机版，跨设备放到下一期", "https://www.swift.org/documentation/"].enumerated() {
            _ = try await add(text(line), index == 1 ? "com.google.Chrome" : "com.apple.Notes", 12000 + Double(index) * 5000)
        }
        for (index, line) in ["上个月的发布清单", "旧的接口地址"].enumerated() { _ = try await add(text(line), "com.apple.Notes", Double(20 + index) * 86400) }

        func history(_ query: String = "", showing kind: ClipKind? = nil) async throws -> HistoryModel {
            let model = HistoryModel(store: store)
            model.query = query
            model.reload()
            try await Task.sleep(for: .milliseconds(300))
            if let kind { model.selection = model.items.first { $0.kind == kind && !$0.pinned }?.id }
            return model
        }
        Keychain.isPreview = true
        let textModel = try await history(showing: .text), imageModel = try await history(showing: .image), emptyModel = try await history("不存在的内容")
        var shots: [(String, AnyView, Bool)] = []
        let settings = AppSettings(defaults: UserDefaults(suiteName: "shaodai-preview")!, directory: scratch)
        settings.shortcuts = .standard
        settings.ignoresOldKeys = true
        let layout = settings.layout
        func overlay(_ group: String?, _ highlight: Slot?) -> AnyView {
            let cells = group.flatMap(layout.group)?.cells ?? layout.base
            let items = cells.compactMapValues { cell -> GridOverlay.Content.Item? in
                switch cell {
                case .action(let id): settings.action(id).map { .init(title: $0.title, symbol: $0.symbol, isAvailable: id != "workbuddy") }
                case .group(let id): layout.group(id).map { .init(title: $0.title, symbol: $0.symbol, isGroup: true) }
                case .empty: nil
                }
            }
            return AnyView(Wrapped(size: GridView.size) {
                let view = GridView(frame: CGRect(origin: .zero, size: GridView.size))
                view.content = .init(items: items, groupTitle: group.flatMap(layout.group)?.title)
                view.highlight = highlight
                return view
            })
        }
        /// 三种情形：刚装好；有了使用习惯；看得出选中的是网址。
        for (label, use, lead) in [("popup", [:], nil), ("popup-habit", ["polish": 9, "copy": 6], nil), ("popup-link", [:], settings.allActions.first { $0.kind == .openLink }?.id)] as [(String, [String: Int], String?)] {
            settings.recentUse = use
            let items = settings.bar(lead: lead) { ![.paste, .cut].contains($0.kind) }.front.map { BarItem(role: .action($0), title: $0.title, symbol: $0.symbol) }
                + [BarItem(role: .more([]), title: "", symbol: "ellipsis"), BarItem(role: .command {}, title: "", symbol: "arrow.down.right.and.arrow.up.left")]
            let make = { BarView(items: items, press: { _, _ in }) }
            shots.append((label, AnyView(Wrapped(size: make().fittingSize, make: make)), false))
        }
        settings.recentUse = [:]
        shots.append(("popup-dot", AnyView(Wrapped(size: DotView.size) { DotView() }.padding(6)), false))
        for (label, message, buttons) in [("event", "加到日历 · 12月24日 周四 15:00 · 首页评审", ["改一下", "撤销"]), ("quiet", "以后在 docs.example.com 只留一个小图标", ["完全不弹", "撤销"]), ("plain", "已复制", [])] {
            let make = { Toast.view(message, buttons: buttons.map { Toast.Button($0) {} }) }
            let size = make().fittingSize
            shots.append(("toast-\(label)", AnyView(Wrapped(size: size, make: make)), false))
        }
        for (action, part) in [(SystemAction.lock, 0.65), (.sleep, 0.2)] {
            let make = { () -> CornerWarningView in
                let view = CornerWarningView(title: action.title, symbol: action.symbol)
                view.freeze(at: part)
                return view
            }
            let size = make().frame.size
            shots.append(("corner-\(action.rawValue)", AnyView(Wrapped(size: size, make: make)), false))
        }
        shots.append(("menubar-icon", AnyView(Image(nsImage: AppIcon.menuBar).padding(8)), true))
        shots.append(("grid-main", overlay(nil, .e), false))
        shots.append(("grid-assistants", overlay("assistants", .q), false))
        shots.append(("grid-apple", overlay("apple", nil), false))
        shots.append(("demo-grid-apple", overlay("apple", .q), false))
        let content = HistoryActions(available: { ActionShelf.builtIn })
        shots.append(("history-text", AnyView(HistoryView(model: textModel, actions: content)), false))
        shots.append(("history-image", AnyView(HistoryView(model: imageModel, actions: content)), false))
        SecretVault.previewEntries = [.init(name: "GitHub 访问令牌", date: now), .init(name: "测试环境数据库密码", date: now.addingTimeInterval(-86400 * 3))]
        let archive = try await history(), vault = try await history(), strip = try await history(), picking = try await history()
        archive.shelf = .archive
        vault.shelf = .secrets
        for index in [3, 1] { picking.togglePick(picking.items[index]) }
        if let image = strip.items.first(where: { $0.kind == .image }) { await strip.loadThumbnail(image.id, large: true) }
        try await Task.sleep(for: .milliseconds(300))
        shots.append(("history-archive", AnyView(HistoryView(model: archive, actions: content)), false))
        shots.append(("history-secrets", AnyView(HistoryView(model: vault, actions: content)), false))
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 860)
        for (place, label, model) in [(HistoryPlace.bottom, "bottom", strip), (.bottom, "bottom-picking", picking), (.right, "right", picking), (.pointer, "pointer", strip)] {
            shots.append(("strip-\(label)", AnyView(StripView(model: model, actions: content, place: place, size: StripView.frame(at: place, in: screen, pointer: CGPoint(x: 700, y: 400)).size)), false))
        }
        for (kind, label, text) in [(PromptModel.Kind.event, "event", "2027年3月5日 14:00-15:30 项目评审"), (.reminder, "reminder", "买牛奶"), (.confirm(settings.action("codex")!), "confirm", "修一下登录页在窄屏下按钮重叠的问题"), (.secret, "secret", "sk-proj-abcdefghijklmnopqrstuvwxyz0123456789ABCD")] {
            let model = PromptModel()
            model.kind = kind
            model.text = text
            model.draft = EventDraft.parse(text)
            if kind == .secret { model.draft.title = SecretDetector.name(for: text) ?? "" }
            model.hasDate = kind == .event
            model.date = model.draft.start ?? Date(timeIntervalSince1970: 1_800_000_000)
            shots.append(("prompt-\(label)", AnyView(PromptCardView(model: model)), false))
        }
        var day = [
            DigestClip(id: 1, kind: .text, title: "明年1月8日 14:00 和设计评审新版首页", text: "明年1月8日 14:00 和设计评审新版首页", source: "com.apple.mail", usedAt: now.addingTimeInterval(-1200)),
            .init(id: 2, kind: .text, title: "麻烦你确认一下报价单里的税率", text: "麻烦你确认一下报价单里的税率", source: "com.apple.MobileSMS", usedAt: now.addingTimeInterval(-3000)),
            .init(id: 3, kind: .text, title: "上海市徐汇区漕溪北路 88 号 3 楼", text: "上海市徐汇区漕溪北路 88 号 3 楼", source: "com.apple.Notes", usedAt: now.addingTimeInterval(-9000)),
            .init(id: 4, kind: .link, title: "https://www.swift.org/documentation/", text: "https://www.swift.org/documentation/", source: "com.apple.Safari", usedAt: now.addingTimeInterval(-9300)),
            .init(id: 5, kind: .image, title: "图片 640×400", text: "", source: "com.apple.Preview", usedAt: now.addingTimeInterval(-9500)),
            .init(id: 6, kind: .text, title: "swift test --filter ClipStoreTests", text: "swift test --filter ClipStoreTests", source: "com.apple.Terminal", usedAt: now.addingTimeInterval(-17000)),
        ]
        let next = UpdateManifest(version: "0.6.0", build: 12, minimumSystem: "14.0", file: "Shaodai-0.6.0-12.dmg", sha256: "", bytes: 5_400_000, notes: ["飞书里选中文字也能弹出工具条", "剪贴板搜索更快"])
        for (label, state) in [("ready", Updater.State.ready(next)), ("current", .current), ("failed", .failed(.wrongSigner)), ("downloading", .downloading(next))] {
            shots.append(("update-\(label)", AnyView(UpdateBlock(settings: settings, updater: Updater(preview: state, version: "0.5.0")).padding(24).frame(width: 700).background(Look.page)), true))
        }
        for label in ["closed", "day", "typing", "clear", "switches", "ai", "update"] {
            if label == "update" { day = [] }
            let model = StatusModel()
            model.digest = DayDigest.build(label == "clear" ? Array(day.suffix(3)) : day, now: now)
            if label == "typing" { model.text = "明年1月8日 14:00 评审首页"; model.conflicts = 2 }
            model.confirmingAI = label == "ai"
            if ["day", "clear", "ai"].contains(label) { model.drawer = .today }
            if label == "switches" { model.drawer = .switches }
            if label == "update" { model.newVersion = next.version }
            if ["closed", "switches"].contains(label) { model.lit = [.keepAwake, .muteMicrophone] }
            shots.append(("panel-\(label)", AnyView(StatusPanelView(model: model, historyKey: "⌃⌘V", screenshotKey: "⇧⌘A", aiName: " Claude 网页")), false))
        }
        shots.append(("history-empty", AnyView(HistoryView(model: emptyModel)), false))
        for (phase, label) in [(ResultModel.Phase.done, "done"), (.failed("请求太频繁或额度用完了，稍后再试。"), "failed"), (.needsSetup("还没有填 API 密钥。"), "setup")] {
            let result = ResultModel()
            result.title = "翻译"
            result.phase = phase
            result.canReplace = true
            result.text = phase == .done ? "選択ツールの難しさはポップアップではなく、さまざまなアプリから選択中のテキストを安定して取得することにあります。" : ""
            shots.append(("card-\(label)", AnyView(ResultCardView(model: result).frame(height: ResultCardView.size.height)), false))
        }
        for (label, phase, text) in [("done", ResultModel.Phase.done, "会议改到周五下午三点，地点不变。"), ("long", .done, String(repeating: "划词工具的难点不在弹窗，而在于从各种应用里稳定地拿到选中的文字。", count: 5)), ("waiting", .waiting, ""),
                                     ("languages", .needsLanguages("第一次翻译日语，要先下载系统的语言包。\n下载一次，以后不联网也能用。"), ""), ("downloading", .downloading, ""),
                                     ("unsupported", .cannotTranslate("系统自带的翻译还不会蒙古语"), ""), ("failed", .failed("系统翻译一直没有回应"), "")] {
            let result = ResultModel()
            result.title = "翻译"
            result.phase = phase
            result.text = text
            result.canReplace = label == "done"
            result.alternative = "Claude"
            let height = phase == .done ? ResultCardView.height(for: text) : phase == .waiting ? 136 : 176
            shots.append(("translate-\(label)", AnyView(ResultCardView(model: result).frame(height: height)), false))
        }
        settings.shortcuts.cleared = [KnownShortcut.all[0].combo]
        settings.corners = true
        settings.popupRules.set(.icon, for: .site("docs.example.com"))
        settings.popupRules.set(.hidden, for: .app("com.apple.Notes"))
        // 自动缩小过一个应用，另一个经常取不到文字。
        settings.habits = PopupHabits()
        settings.popupRules.set(.icon, for: .app("com.apple.TextEdit"))
        for step in 0..<PopupHabits.patience { _ = settings.habits.shown(in: "com.apple.TextEdit", at: now.addingTimeInterval(Double(step) * 60)) }
        for _ in 0..<9 { settings.habits.used(in: "com.apple.Safari", fromMore: false) }
        settings.habits.used(in: "com.apple.Safari", fromMore: true)
        for step in 0..<24 { if step < 2 { settings.habits.read(in: "com.apple.freeform") } else { settings.habits.missed(in: "com.apple.freeform") } }
        /// 和真实遇到的一样：截图键撞上九宫格，装了几个会抢键的应用。
        let clashing = AppSettings(defaults: UserDefaults(suiteName: "shaodai-preview")!, directory: scratch.appendingPathComponent("clashing"))
        clashing.shortcuts.assign(KeyCombo(0, .option), to: "screenshot")
        let known: (String) -> Bool = { ["com.tencent.xinWeChat", "com.tencent.qq", "com.electron.lark"].contains($0) }
        func permission(ready: Bool, partial: Bool = false) -> PermissionStatus {
            let status = PermissionStatus()
            status.isPreview = true
            status.isTrusted = ready
            status.coversAllApps = ready && !partial
            status.clipboardBlocked = !ready
            status.canSeeScreen = ready && !partial
            return status
        }
        func window(_ page: SettingsPage, _ settings: AppSettings, ready: Bool = true, partial: Bool = false, finder: Bool = true) -> AnyView {
            let status = permission(ready: ready, partial: partial)
            status.finderExtension = finder
            return AnyView(SettingsView(settings: settings, permission: status, usage: { .init(count: 128, archived: 40, bytes: 45_000_000, saved: 312_000_000) }, clearHistory: {}, isIconHidden: partial, updater: Updater(preview: .current, version: "0.7.0"), openers: FinderOpener.known.filter { ["com.apple.Terminal", "com.microsoft.VSCode", "claude-code"].contains($0.id) }, page: page))
        }
        for page in SettingsPage.allCases { shots.append(("settings-\(page)", window(page, settings), true)) }
        shots.append(("popup-page", AnyView(PopupPage(settings: settings).frame(width: SettingsView.size.width - 196, height: 1180).background(Look.page).tint(Look.accent)), true))
        // 剪贴板那一页最下面的两块，窗口里要滚动才看得到。
        for isOn in [true, false] {
            let sharing = AppSettings(defaults: UserDefaults(suiteName: "shaodai-preview")!, directory: scratch.appendingPathComponent("sharing-\(isOn)"))
            sharing.sharesHistory = isOn
            sharing.shareBlockedApps = isOn ? ["com.apple.mail", "com.apple.MobileSMS"] : []
            shots.append(("settings-share-\(isOn ? "on" : "off")", AnyView(VStack(alignment: .leading, spacing: 22) { ShareBlocks(settings: sharing) }.padding(28).frame(width: 640).background(Look.page)), true))
        }
        shots.append(("settings-finder-off", window(.finder, settings, finder: false), true))
        shots.append(("settings-unauthorised", window(.general, settings, ready: false), true))
        let moving = AppSettings(defaults: UserDefaults(suiteName: "shaodai-preview")!, directory: scratch.appendingPathComponent("moving"))
        moving.ignoresOldKeys = false
        shots.append(("settings-moving", window(.general, moving), true))
        shots.append(("settings-partial", window(.general, settings, partial: true), true))
        let room = CGSize(width: SettingsView.size.width - 196, height: SettingsView.size.height)
        shots.append(("shortcut-advice", AnyView(ShortcutsPage(settings: clashing, installed: known).frame(width: room.width, height: room.height).background(Look.page)), true))

        let custom = AppSettings(defaults: UserDefaults(suiteName: "shaodai-preview")!, directory: scratch.appendingPathComponent("scoped"))
        custom.apply(Kit.find("developer")!, keepsEdits: true)
        custom.layout.set(.action("explain"), at: .c, in: LayoutScope(app: "com.apple.dt.Xcode"))
        custom.layout.set(.action("translate"), at: .w, in: LayoutScope())
        func layoutPage(_ view: LayoutPage) -> AnyView { AnyView(view.frame(width: room.width, height: room.height).background(Look.page).tint(Look.accent)) }
        shots.append(("layout-app", layoutPage(LayoutPage(settings: custom, app: "com.apple.dt.Xcode", selected: .c)), true))
        shots.append(("layout-group", layoutPage(LayoutPage(settings: custom, groupID: "assistants", selected: .q)), true))
        custom.layout.set(.action(SystemAction.displaySleep.id), at: .c, in: LayoutScope(trigger: .tap))
        shots.append(("layout-edges", layoutPage(LayoutPage(settings: custom, surface: .edges, selected: .e)), true))
        shots.append(("layout-taps", layoutPage(LayoutPage(settings: custom, surface: .edges, selected: .c, edgeTrigger: .tap)), true))
        shots.append(("kit-first", AnyView(KitPicker(settings: settings)), true))
        shots.append(("kit-japanese", AnyView(KitPicker(settings: custom, chosen: Kit.find("japanese")!)), true))
        shots.append(("shortcut-found", AnyView(ShortcutsPage(settings: settings, finding: (KnownShortcut.all[0].combo, .taken), showsMore: true, installed: known).frame(width: room.width, height: 1000).background(Look.page)), true))
        shots.append(("action-editor", AnyView(ActionEditor(action: settings.action("codex")!, isNew: false, canDelete: false, save: { _ in }, delete: {})), true))
        let sample = try ActionExtension.parse(Data(#"""
        {"format":1,"id":"com.example.lookup","name":"常用查询","version":"1.0.0","author":"示例作者","summary":"查词和润色。","actions":[
        {"id":"bing","title":"必应","symbol":"magnifyingglass","kind":"url","template":"https://cn.bing.com/search?q={text}"},
        {"id":"polish","title":"润色","symbol":"wand.and.stars","kind":"ai","template":"润色这段文字，保持原意。"}]}
        """#.utf8))
        shots.append(("extension-review", AnyView(ExtensionReview(item: sample, isUpdate: false, install: {})), true))

        shots += try await demos(settings, history: try await history(), actions: content, output: output)

        // 后面再跟一个词，就只出名字以它开头的。
        let arguments = CommandLine.arguments, only = arguments.firstIndex(of: "--render-previews").flatMap { arguments.indices.contains($0 + 2) ? arguments[$0 + 2] : nil } ?? ""
        shots.removeAll { !$0.0.hasPrefix(only) }
        if only.isEmpty || only.hasPrefix("capture") { try await captures(output) }

        // 每张图各等各的，一起渲染，几秒就能全部出完。
        let jobs = shots.flatMap { name, view, opaque in
            [(ColorScheme.light, "light"), (.dark, "dark")].map { scheme, suffix in
                Task { try await snapshot(view, "\(name)-\(suffix)", scheme, output, opaque: opaque) }
            }
        }
        for job in jobs { try await job.value }
    }

    /// 截图的几个样子，画面是现画的示例桌面，不读真实屏幕。
    private static func captures(_ output: URL) async throws {
        let size = CGSize(width: 1280, height: 800), scale: CGFloat = 2, front = CGRect(x: 420, y: 120, width: 640, height: 430), back = CGRect(x: 90, y: 70, width: 620, height: 560)
        let context = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.translateBy(x: 0, y: size.height * scale)
        context.scaleBy(x: scale, y: -scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        NSGradient(colors: [NSColor(srgbRed: 0.75, green: 0.84, blue: 0.86, alpha: 1), NSColor(srgbRed: 0.93, green: 0.88, blue: 0.8, alpha: 1)])!.draw(in: CGRect(origin: .zero, size: size), angle: 60)
        for (rect, title) in [(back, "会议记录"), (front, "发布计划")] {
            NSColor.white.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10).fill()
            NSColor(white: 0.93, alpha: 1).setFill()
            NSBezierPath(roundedRect: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: 34), xRadius: 10, yRadius: 10).fill()
            (title as NSString).draw(at: CGPoint(x: rect.midX - 28, y: rect.minY + 9), withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.darkGray])
            for (index, line) in ["一、周三前把安装包发给试用的同事", "二、客服电话 400-000-0000 先用这个占位", "三、价格页的截图换成新的", "四、发布当天留两个人值班", "五、回头整理大家的反馈"].enumerated() {
                (line as NSString).draw(at: CGPoint(x: rect.minX + 36, y: rect.minY + 66 + CGFloat(index) * 44), withAttributes: [.font: NSFont.systemFont(ofSize: 18), .foregroundColor: NSColor.black])
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        let frame = CaptureFrame(frame: CGRect(origin: .zero, size: size), image: context.makeImage()!, scale: scale, windows: [front, back])
        let marks: [CaptureMark] = [
            .init(.rectangle(CGRect(x: 446, y: 176, width: 330, height: 40))), .init(.arrow(CGPoint(x: 900, y: 330), CGPoint(x: 740, y: 296))),
            .init(.text("换这一张", CGPoint(x: 906, y: 322), CaptureRenderer.size(of: "换这一张", weight: .medium, maxWidth: 200))), .init(.mosaic(CGRect(x: 565, y: 226, width: 129, height: 30))),
            .init(.number(1, CGPoint(x: 800, y: 196)), ink: .blue), .init(.ellipse(CGRect(x: 446, y: 352, width: 230, height: 44)), ink: .green, weight: .thin),
            .init(.pen((0..<40).map { CGPoint(x: 460 + Double($0) * 6, y: 440 + sin(Double($0) / 3) * 6) }), ink: .orange, weight: .thick),
        ]
        let states: [(String, (CaptureView) -> Void)] = [
            ("hover", { $0.hover(CGPoint(x: 700, y: 300)) }),
            ("window", { $0.stage(from: CGPoint(x: 700, y: 300), to: CGPoint(x: 700, y: 300)) }),
            ("marked", { $0.stage(from: CGPoint(x: 700, y: 300), to: CGPoint(x: 700, y: 300), marks: marks, tool: .arrow) }),
            ("screen", { $0.stage(from: CGPoint(x: 1200, y: 780), to: CGPoint(x: 1200, y: 780), tool: .text) }),
        ]
        for (name, stage) in states {
            let view = CaptureView(frame)
            let window = NSWindow(contentRect: CGRect(x: -9000, y: -9000, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = view
            window.orderFrontRegardless()
            stage(view)
            try await Task.sleep(for: .milliseconds(700))
            // 压暗、边框都是图层，普通的出图接口画不出来，直接让图层自己画。
            let canvas = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            canvas.translateBy(x: 0, y: size.height * scale)
            canvas.scaleBy(x: scale, y: -scale)
            view.layer?.render(in: canvas)
            try canvas.makeImage().flatMap { ImageCodec.png($0, scale: 2) }?.write(to: output.appendingPathComponent("capture-\(name).png"))
            if name == "marked", let image = view.result() { try ImageCodec.png(image, scale: 2)?.write(to: output.appendingPathComponent("capture-result.png")) }
            window.orderOut(nil)
        }
    }

    private static func snapshot(_ view: some View, _ name: String, _ scheme: ColorScheme, _ output: URL, opaque: Bool = false) async throws {
        let host = NSHostingView(rootView: view.background(opaque ? Color(nsColor: .windowBackgroundColor) : .clear).environment(\.colorScheme, scheme))
        let window = NSWindow(contentRect: CGRect(x: -6000, y: -6000, width: 10, height: 10), styleMask: opaque ? [.titled] : [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setContentSize(host.fittingSize)
        window.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(900))
        // 默认按屏幕的清晰度出图。排大图要放大时，用 SHAODAI_PREVIEW_SCALE=4 指定每个点几个像素。
        let scale = Double(ProcessInfo.processInfo.environment["SHAODAI_PREVIEW_SCALE"] ?? "") ?? 0
        let sharper = scale > 0 ? NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(host.bounds.width * scale), pixelsHigh: Int(host.bounds.height * scale), bitsPerSample: 8,
                                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) : nil
        sharper?.size = host.bounds.size
        if let bitmap = sharper ?? host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent("\(name).png"))
        }
        window.orderOut(nil)
    }

    /// 把 AppKit 画的界面放进同一套出图流程。
    struct Wrapped: NSViewRepresentable {
        let size: CGSize
        let make: () -> NSView
        func makeNSView(context: Context) -> NSView { make() }
        func updateNSView(_ view: NSView, context: Context) {}
        func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? { size }
    }

    private static func sampleImage() -> Data {
        let image = NSImage(size: CGSize(width: 640, height: 400), flipped: false) { rect in
            NSGradient(colors: [.systemTeal, .systemIndigo])?.draw(in: rect, angle: 35)
            ("示例截图" as NSString).draw(at: CGPoint(x: 40, y: 40), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 48), .foregroundColor: NSColor.white])
            return true
        }
        return NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .png, properties: [:])!
    }
}
#endif

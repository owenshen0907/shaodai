import AppKit
import ShaodaiCore
import SwiftUI

final class AppController: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let settings = AppSettings()
    private let permission = PermissionStatus()
    private let clipboard = ClipboardMonitor()
    private lazy var selection = SelectionController(monitor: clipboard)
    private let popup = PopupController()
    private let toast = Toast()
    private let gestures = GestureController()
    private let capture = CaptureController()
    private lazy var runner = ActionRunner(settings: settings, selection: selection, toast: toast)
    private lazy var finder = FinderMenuHost(settings: settings, toast: toast)
    private let hotKeys = HotKeyCenter()
    private let recorder = ShortcutRecorder()
    private lazy var updater = Updater(settings: settings)
    private lazy var borrower = ClipboardBorrower(monitor: clipboard)
    private var store: ClipStore?
    private var history: HistoryPanelController?
    private var statusItem: NSStatusItem?
    private let statusPanel = StatusPanelController()
    private var reducing: Task<Void, Never>?
    private var settingsWindow: NSWindow?
    /// 被别的应用独占注册的，改由拦截层去抢；没有授权就抢不到，要告诉用户。
    private var exclusiveElsewhere: Set<String> = []
    private var failedShortcuts: Set<String> = []
    private var isRecordingShortcut = false
    private var recognition: Task<Void, Never>?
    private var warnedAboutClipboard = false
    private var storeError: String?
    /// 历史正在打开。旧版留下的明文历史要先加密，可能要几秒。
    private var opening: Task<Void, Never>?
    /// 历史还没打开时复制的内容，打开后补记。
    private var waiting: [(items: [[String: Data]], source: String?, date: Date)] = []
    private var trouble: HistoryTrouble?
    private var retries = 0
    private var lastRetention: RetentionPolicy?
    /// 工具条的次序是哪天排的。
    private var usedAsOf: Date?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLine.arguments.contains("--render-previews") {
            #if DEBUG
            return PreviewRenderer.run()
            #else
            print("只有 swift build 编出来的才能出图")
            return NSApp.terminate(nil)
            #endif
        }
        if CommandLine.arguments.contains("--diagnose") { return Self.diagnose() }
        if CommandLine.arguments.contains("--measure-memory") { return MemoryCheck.run() }
        if CommandLine.arguments.contains("--check-shortcuts") { return ShortcutCheck.run() }
        if CommandLine.arguments.contains("--check-capture") { return CaptureCheck.run() }
        if CommandLine.arguments.contains("--check-finder") { return FinderCheck.run() }
        if CommandLine.arguments.contains("--check-front") { return FrontCheck.run() }
        if CommandLine.arguments.contains("--check-translation") { return TranslationCheck.run() }
        if CommandLine.arguments.contains("--occupy-shortcut") { return ShortcutCheck.occupy() }
        if CommandLine.arguments.contains("--update-drill") {
            runner.writing = Task {} // 当作刚加过日历，退出前要先等它
            return UpdateDrill.run()
        }
        if CommandLine.arguments.contains("--update-drill-done") { return UpdateDrill.finish() }
        // 认不出的开关不能当成正常打开：直接跑的程序没有应用标识，下面那道拦不住，会和正式的一起写历史。
        if let unknown = CommandLine.arguments.dropFirst().first(where: { $0.hasPrefix("--") }) {
            FileHandle.standardError.write(Data("不认识 \(unknown)\n".utf8))
            exit(2)
        }
        // 同时开两份会重复弹窗、重复记录。
        if let id = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: { $0 != .current }) { return NSApp.terminate(nil) }

        setUpHistory()
        refreshUse()
        setUpStatusItem()
        NSApp.mainMenu = Self.editMenu()
        runner.card.openSettings = { [weak self] in self?.showSettings(.ai) }
        runner.showHistory = { [weak self] in self?.toggleHistory() }
        runner.showPanel = { [weak self] in self?.togglePanel() }
        runner.handled = { [weak self] text in self?.quietly { try await $0.markHandled(text: text) } }
        runner.log = { [weak self] id in self?.quietly { try await $0.log(action: id) } }
        runner.paste = { [weak self] in self?.pasteIntoFrontApp($0) }
        runner.screenshot = { [weak self] in self?.screenshot(recognising: $0) }
        runner.forget = { [weak self] text in self?.change { try await $0.delete(text: text) } }
        finder.runAction = { [weak self] in self?.runShortcut($0) }
        capture.onActive = { [weak self] _ in self?.applyGestures() }
        hotKeys.onPress = { [weak self] in self?.runShortcut($0) }
        gestures.onShortcut = { [weak self] in self?.runShortcut($0) }
        recorder.attach = { [weak self] body in
            guard let self else { return }
            // 录的时候先让出自己的快捷键，否则按到它就直接执行了。
            isRecordingShortcut = body != nil
            applyShortcuts()
            gestures.record(body)
        }
        setUpGestures()
        selection.onSelection = { [weak self] in self?.present($0) }
        selection.onMissed = { [settings] in settings.habits.missed(in: $0) }
        selection.isHidden = { [settings] app, host in settings.popupRules.rule(app: app, host: host)?.style == .hidden }
        selection.onInterrupt = { [weak self] reason in
            self?.popup.hide()
            // 滚动、打字时结果卡片留着，方便对照原文。
            if reason == .click || reason == .escape { self?.runner.card.interruptedByUser() }
            if reason == .click { self?.runner.prompt.interruptedByUser() }
            if reason == .click || reason == .appSwitch { self?.history?.hide(); self?.statusPanel.hide() }
        }
        clipboard.onBlocked = { [weak self] in
            guard let self, !self.warnedAboutClipboard else { return }
            self.warnedAboutClipboard = true
            self.showSettings(.general)
        }
        applySettings()
        clipboard.start()
        selection.start()
        if !permission.isTrusted {
            showSettings(.general)
            waitForPermission()
        } else { offerKit() }
        offerTopEdge()
        watchForUpdates()
        if OldApp.didMove { toast.show("「顺手」改名叫「捎带」了，历史和设置已经搬过来，旧的可以删掉", seconds: 10) }
    }

    private func watchForUpdates() {
        if let last = settings.lastVersion, last != updater.versionText { toast.show("已经更新到 \(updater.versionText)", seconds: 4) }
        settings.lastVersion = updater.versionText
        updater.onReady = { [weak self] new in
            self?.toast.show("捎带 \(new.version) 下好了", buttons: [.init("更新并重新打开") { self?.installUpdate() }, .init("以后再说") {}], seconds: 10)
        }
        updater.start()
    }

    @objc private func installUpdate() {
        Task {
            await updater.install()
            if case .failed(let problem) = updater.state { toast.show(problem.description, seconds: 5) }
        }
    }

    @objc private func checkForUpdates() {
        showSettings(.general)
        Task { await updater.check() }
    }

    /// 图标没有位置时，用户根本不知道有小面板。说一次，并给另一个入口。
    private func offerTopEdge() {
        guard !settings.hasToldIconHidden, !settings.panelAtTop else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard let self, isIconHidden, permission.isTrusted, NSApp.currentSystemPresentationOptions.isDisjoint(with: [.fullScreen, .autoHideMenuBar]) else { return }
            settings.hasToldIconHidden = true
            toast.show("菜单栏没有给「捎带」的图标留位置", buttons: [.init("改从屏幕上边打开") { [weak self] in
                self?.settings.panelAtTop = true
                self?.toast.show("好了，指针推到屏幕上边中间停一下就出来", seconds: 4)
            }, .init("不用") {}], seconds: 12)
        }
    }

    /// 第一次用时请用户按岗位挑一套，可以跳过；以后在「动作」里随时换。
    private func offerKit() {
        if !settings.hasChosenKit { showSettings(.grid, choosingKit: true) }
    }

    private func waitForPermission() {
        Task {
            while !permission.isTrusted {
                try? await Task.sleep(for: .seconds(2))
                permission.refresh()
            }
            selection.start()
            gestures.restart()
            toast.show("授权好了，选一段文字试试")
            offerKit()
        }
    }

    /// 开发用：`open -n dist/捎带.app --stdout <文件> --args --diagnose`，只报授权状态，不读任何内容。
    private static func diagnose() {
        print("划词授权：\(AXIsProcessTrusted())，所有应用：\(Access.coversAllApps)，录屏：\(ScreenAccess.isAllowed)")
        print("从「顺手」搬家：\(OldApp.report())")
        if #available(macOS 15.4, *) { print("剪贴板授权：\(NSPasteboard.general.accessBehavior.rawValue)（0 未询问，1 每次询问，2 始终允许，3 始终拒绝）") }
        fflush(stdout)
        NSApp.terminate(nil)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showSettings(.general)
        return false
    }

    // MARK: 设置

    /// 设置一变就重新应用，并继续跟踪下一次变化。
    private func applySettings() {
        withObservationTracking {
            selection.isEnabled = settings.popupEnabled
            selection.excludedApps = Set(settings.excludedApps)
            clipboard.excludedApps = Set(settings.excludedApps)
            clipboard.isEnabled = settings.historyEnabled
            applyShortcuts()
            let policy = settings.retention
            if policy != lastRetention {
                lastRetention = policy
                Task { _ = try? await store?.prune(policy); reduceImages() }
            }
            applyGestures()
            finder.apply()
        } onChange: { [weak self] in
            Task { @MainActor in self?.applySettings() }
        }
    }

    private func applyShortcuts() { exclusiveElsewhere = hotKeys.apply(isRecordingShortcut ? [] : settings.shortcuts.bindings) }

    private func runShortcut(_ id: String) {
        guard !capture.isActive, let action = settings.action(id) else { return }
        runner.run(action, at: NSEvent.mouseLocation)
    }

    private func settingsView(_ page: SettingsPage, choosingKit: Bool = false) -> SettingsView {
        SettingsView(settings: settings, permission: permission,
                     usage: { [weak self, settings] in
                         // 历史可能晚一点才打开，用的时候再看。
                         guard let store = self?.store, let all = try? await store.usage(), let archived = try? await store.archivedCount(before: settings.archiveEdge) else { return .init() }
                         return .init(count: all.count, archived: archived, bytes: all.bytes, saved: (try? await store.bytesSaved()) ?? 0)
                     },
                     clearHistory: { [weak self] in
                         do { try await self?.store?.clear() } catch { self?.toast.show("没有清空成功：\(error)") }
                         if self?.history?.isVisible == true { self?.history?.model.reload() }
                     }, expiredCount: { [weak self] in (try? await self?.store?.expiredCount($0)) ?? 0 },
                     trouble: trouble, retryHistory: { [weak self] in self?.setUpHistory() }, startHistoryOver: { [weak self] in self?.startHistoryOver() }, failedShortcuts: failedShortcuts,
                     gesturesRefused: gestures.isRefused, isAvailable: { [weak self] in self?.runner.isAvailable($0) ?? true }, recorder: recorder, isIconHidden: isIconHidden, updater: updater, openers: finder.installed(), choosingKit: choosingKit, page: page)
    }

    private func refreshSettingsWindow() {
        guard let settingsWindow, settingsWindow.isVisible else { return }
        (settingsWindow.contentView as? NSHostingView<SettingsView>)?.rootView = settingsView(.general)
    }

    private func showSettings(_ page: SettingsPage, choosingKit: Bool = false) {
        statusPanel.hide()
        let window = settingsWindow ?? SettingsView.window()
        window.delegate = self
        SettingsView.show(settingsView(page, choosingKit: choosingKit), in: window)
        if settingsWindow == nil { window.center() }
        settingsWindow = window
        Front.show(window)
    }

    func windowWillClose(_ notification: Notification) {
        guard notification.object as? NSWindow === settingsWindow else { return }
        recorder.stop()
        settingsWindow?.contentView = nil
        settingsWindow = nil
        AppInfo.forget()
        Memory.relieve()
    }

    // MARK: 手势

    private func setUpGestures() {
        gestures.onOverlay = { [weak self] in self?.popup.hide() }
        gestures.content = { [weak self] in self?.gridContent(for: $0) ?? .init() }
        gestures.onPerform = { [weak self] slot, group, trigger, point in
            // 锁着的时候什么都不做：指针在锁屏画面上也会碰到角。
            guard let self, !trigger.isEdge || !SystemControl.isLocked else { return }
            if trigger == .corner, slot == .w, settings.panelAtTop { return togglePanel() }
            let cell = group.map { self.settings.layout.group($0)?.cells[slot] ?? .empty } ?? self.settings.layout.cell(slot, in: self.scope(trigger)).cell
            switch cell {
            case .action(let id):
                if let action = settings.action(id) { runner.run(action, at: point) }
            case .group(let id): showGroup(id, at: point)
            case .empty: break
            }
        }
        gestures.edgeLabel = { [weak self] slot in
            guard let self, case .action(let id) = settings.layout.cell(slot, in: scope(.corner)).cell else { return nil }
            return settings.action(id).map { ($0.title, $0.symbol) }
        }
        gestures.onShowGroup = { [weak self] in self?.showGroup($0, at: $1) }
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(cameBack), name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(frontAppChanged), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        center.addObserver(self, selector: #selector(cameBack), name: NSWorkspace.screensDidWakeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(frontAppChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    @objc private func frontAppChanged() { applyGestures() }
    /// 解锁、唤醒之后指针还停在角上，不能马上又锁一次。
    @objc private func cameBack() { gestures.settle() }
    @objc private func screensChanged() { capture.cancel(); gestures.settle() }

    /// 屏幕角和边只有一份，不随应用变。
    private func scope(_ trigger: Trigger?) -> LayoutScope {
        trigger?.isEdge == true ? LayoutScope(trigger: trigger) : LayoutScope(app: NSWorkspace.shared.frontmostApplication?.bundleIdentifier, trigger: trigger)
    }

    /// 布局按当前应用先算好交给拦截线程，按键时不用再回主线程问。
    private func applyGestures() {
        var options = GestureController.Options()
        options.hold = settings.holdKey
        let frontApp = NSWorkspace.shared.frontmostApplication, front = frontApp?.bundleIdentifier ?? ""
        options.frontPID = frontApp?.processIdentifier ?? 0
        options.intercepted = settings.shortcuts.intercepted
        options.grabbed = Dictionary(settings.shortcuts.bindings.filter { exclusiveElsewhere.contains($0.actionID) }.map { ($0.combo, $0.actionID) }, uniquingKeysWith: { first, _ in first })
        options.owned = Set(settings.shortcuts.bindings.map(\.combo)).subtracting(options.grabbed.keys)
        let enabled = !(settings.gestureExcludedApps + settings.excludedApps).contains(front) && !capture.isActive
        if settings.corners, enabled {
            let cells = settings.layout.cells(in: scope(.corner)).filter { $0.value != .empty }
            options.edges = Set(cells.keys)
            options.slowEdges = Set(cells.filter { if case .action(let id) = $0.value { settings.action(id)?.system?.isDisruptive == true } else { false } }.keys)
            options.taps = Set(settings.layout.cells(in: scope(.tap)).filter { $0.value != .empty }.keys)
        }
        if settings.panelAtTop, enabled { options.edges.insert(.w); options.slowEdges.remove(.w) }
        options.config.keys = settings.holdKeys && enabled
        options.config.holdMove = settings.holdMove && enabled
        options.config.rightSwipe = settings.rightSwipe && enabled
        func targets(_ cells: [Slot: Cell]) -> [Slot: GestureEngine.Target] {
            cells.mapValues { cell in
                switch cell {
                case .action(let id): settings.action(id) == nil ? .empty : .action
                case .group(let id): settings.layout.group(id) == nil ? .empty : .group(id)
                case .empty: .empty
                }
            }
        }
        options.config.keyCells = targets(settings.layout.cells(in: scope(.key)))
        options.config.swipeCells = targets(settings.layout.cells(in: scope(.swipe)))
        for group in settings.layout.groups { options.config.groups[group.id] = targets(group.cells) }
        gestures.apply(options)
        let failed = gestures.isRunning ? [] : exclusiveElsewhere
        guard failed != failedShortcuts else { return }
        failedShortcuts = failed
        refreshSettingsWindow()
    }

    private func gridContent(for overlay: GestureEngine.Overlay) -> GridOverlay.Content {
        let group = overlay.group.flatMap(settings.layout.group)
        return .init(items: gridItems(group?.cells ?? settings.layout.cells(in: scope(overlay.trigger))), groupTitle: group?.title)
    }

    private func gridItems(_ cells: [Slot: Cell]) -> [Slot: GridOverlay.Content.Item] {
        cells.compactMapValues { cell in
            switch cell {
            case .action(let id): settings.action(id).map { .init(title: $0.title, symbol: $0.symbol, isAvailable: runner.isAvailable($0)) }
            case .group(let id): settings.layout.group(id).map { .init(title: $0.title, symbol: $0.symbol, isGroup: true) }
            case .empty: nil
            }
        }
    }

    /// 停在分组上松手，或屏幕角对应的是分组：把里面的动作摆成工具条让用户点。
    private func showGroup(_ id: String, at point: CGPoint) {
        guard let group = settings.layout.group(id) else { return }
        popup.show(items(in: group), at: point) { [weak self] action, _ in self?.runner.run(action, at: point) }
    }

    private func items(in group: ActionGroup) -> [BarItem] {
        Slot.allCases.compactMap { slot in
            guard case .action(let id) = group.cells[slot], let action = settings.action(id), runner.isAvailable(action) else { return nil }
            return BarItem(role: .action(action), title: action.title, symbol: action.symbol, hint: hint(slot, group: group))
        }
    }

    /// 这个动作在九宫格里摆在哪，先找直接摆着的，再找分组里的。
    private func hint(for id: String) -> String? {
        let scope = scope(.key), layout = settings.layout
        if let slot = Slot.allCases.first(where: { layout.cell($0, in: scope).cell == .action(id) }) { return hint(slot) }
        for case .group(let name) in Slot.allCases.map({ layout.cell($0, in: scope).cell }) {
            if let group = layout.group(name), let slot = Slot.allCases.first(where: { group.cells[$0] == .action(id) }) { return hint(slot, group: group) }
        }
        return nil
    }

    /// 鼠标停在按钮上时，告诉用户不用鼠标怎么按。
    private func hint(_ slot: Slot, group: ActionGroup? = nil) -> String? {
        guard settings.holdKeys else { return nil }
        let first = group.flatMap { group in Slot.allCases.first { settings.layout.cell($0, in: scope(.key)).cell == .group(group.id) } }
        if group != nil, first == nil { return nil }
        return "按住\(settings.holdKey.label)，再按 " + [first, slot].compactMap { $0?.letter }.joined(separator: " ")
    }

    // MARK: 菜单栏

    private func setUpStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = AppIcon.menuBar
        item.button?.toolTip = "捎带：单击打开面板，右键打开菜单"
        item.button?.target = self
        item.button?.action = #selector(statusItemPressed)
        item.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        statusItem = item
    }

    @objc private func statusItemPressed() {
        guard let event = NSApp.currentEvent, event.type == .rightMouseDown || event.modifierFlags.contains(.control) else { return togglePanel() }
        statusPanel.hide()
        let menu = NSMenu()
        fill(menu)
        // 临时挂上菜单再点一次，位置和高亮都由系统来画。
        statusItem?.menu = menu
        statusItem?.button?.performClick(nil)
        statusItem?.menu = nil
    }

    /// 菜单栏放不下，或系统没给位置时，图标是看不见的。
    private var isIconHidden: Bool {
        guard let window = statusItem?.button?.window else { return true }
        return !window.occlusionState.contains(.visible)
    }

    // MARK: 小面板

    private func togglePanel() {
        if statusPanel.isVisible { return statusPanel.hide() }
        popup.hide()
        history?.hide()
        permission.refresh()
        let model = StatusModel()
        model.isRecording = settings.historyEnabled
        model.conflicts = ShortcutAdvisor.advice(settings.shortcutSituation(failed: failedShortcuts)).count(where: \.isConflict)
        if !permission.isTrusted || permission.clipboardBlocked { model.problem = "还差一步授权" }
        model.newVersion = updater.ready?.version
        model.reload = { [weak self, weak model] in if let model { self?.loadDigest(model) } }
        let frame = isIconHidden ? nil : statusItem?.button?.window?.frame
        var actions = StatusActions()
        /// 先收起面板再办事，免得挡住截图、焦点也回不去。
        func closing(_ body: @escaping (AppController) -> Void) -> () -> Void { { [weak self] in self?.statusPanel.hide(); if let self { body(self) } } }
        actions.close = closing { _ in }
        actions.openHistory = closing { $0.toggleHistory() }
        actions.screenshot = closing { $0.screenshot(recognising: false) }
        actions.readText = closing { $0.screenshot(recognising: true) }
        actions.openSettings = closing { $0.showSettings(.general) }
        actions.fixProblem = closing { $0.showSettings(.general) }
        actions.fixShortcuts = closing { $0.showSettings(.shortcuts) }
        actions.update = closing { $0.installUpdate() }
        model.lit = Set(SystemAction.allCases.filter(runner.system.isOn))
        model.awakeUntil = runner.system.awakeUntil
        actions.system = { [weak self, weak model] action in
            guard let self else { return }
            // 开关类的留在面板上看得到变化；锁屏、取色要先把面板收走。
            guard [.keepAwake, .mute, .muteMicrophone, .appearance].contains(action) else { statusPanel.hide(); return runShortcut(action.id) }
            Task {
                if case .failed(let message) = await self.runner.system.perform(action) { self.toast.show(message) }
                model?.lit = Set(SystemAction.allCases.filter(self.runner.system.isOn))
                model?.awakeUntil = nil
            }
        }
        actions.togglePause = { [weak self, weak model] in self?.settings.historyEnabled.toggle(); model?.isRecording = self?.settings.historyEnabled ?? true }
        actions.create = { [weak self] target, text in
            guard let self, let action = settings.action(target.rawValue) ?? ActionItem.defaults.first(where: { $0.id == target.rawValue }) else { return }
            statusPanel.hide()
            runner.run(action, on: .init(text: text, point: Self.cardPoint(frame)))
        }
        actions.keep = { [weak self] in self?.keep($0, as: $1, at: Self.cardPoint(frame)) }
        actions.dismiss = { [weak self, weak model] finding in
            self?.quietly { try await $0.markHandled(id: finding.clipID) }
            model?.digest?.pending.removeAll { $0.clipID == finding.clipID }
            model?.digest?.worth.removeAll { $0.clipID == finding.clipID }
        }
        actions.reveal = { [weak self] finding in
            self?.statusPanel.hide()
            self?.history?.reveal(finding.clipID)
        }
        actions.saveDigest = { [weak self, weak model] in
            guard let self, let model, let digest = model.digest, let note = settings.action("note") else { return }
            let day = Date(timeIntervalSinceNow: -Double(model.daysAgo) * 86400).formatted(.dateTime.month().day().weekday())
            let text = digest.plainText(day: day, appName: AppInfo.name)
            statusPanel.hide()
            runner.run(note, on: .init(text: text, point: Self.cardPoint(frame)))
        }
        actions.summarise = { [weak self, weak model] in
            guard let self, let model else { return }
            let text = DayDigest.prompt(for: model.clips, appName: AppInfo.name), day = model.dayName
            statusPanel.hide()
            guard !text.isEmpty else { return toast.show("\(day)没有可以总结的文字") }
            let action = ActionItem(title: "\(day)总结", symbol: "sparkles", kind: .ai, template: Self.summaryPrompt)
            runner.run(action, on: .init(text: text, point: Self.cardPoint(frame)))
        }
        let ai = switch settings.aiRoute {
        case .claude: " Claude 网页"
        case .chatgpt: " ChatGPT 网页"
        case .card: settings.ai.isLocal ? "本机的模型" : settings.ai.provider == .anthropic ? " Claude 接口" : "你填的 AI 接口"
        }
        statusPanel.show(model, view: StatusPanelView(model: model, actions: actions, historyKey: settings.shortcuts.combo(for: "history")?.label,
                                                      screenshotKey: settings.shortcuts.combo(for: "screenshot")?.label, aiName: ai), below: frame)
        loadDigest(model)
    }

    private static let summaryPrompt = "下面是我一天里复制过的文字，按时间排列，方括号里是来源应用。请用中文分三段总结：一、做了哪些事；二、可能漏掉、还没跟进的；三、值得单独记下来的信息。只写记录里有依据的，看不出来的不要猜；每段最多五条。"

    /// 卡片从面板原来的位置附近出来。
    private static func cardPoint(_ frame: NSRect?) -> CGPoint {
        let area = (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?.visibleFrame ?? .zero
        return CGPoint(x: frame?.midX ?? area.midX, y: area.maxY - 20)
    }

    private func loadDigest(_ model: StatusModel) {
        guard let store else { return model.digest = DayDigest() }
        let calendar = Calendar.current, daysAgo = model.daysAgo
        let start = calendar.startOfDay(for: calendar.date(byAdding: .day, value: -daysAgo, to: Date()) ?? Date())
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? Date()
        Task {
            do {
                let clips = try await store.digestClips(from: start, to: end), handled = try await store.handled()
                let digest = await Task.detached { DayDigest.build(clips, handled: handled) }.value
                guard model.daysAgo == daysAgo else { return }
                model.clips = clips
                model.digest = digest
            } catch { toast.show("小结没有读出来：\(error)") }
        }
    }

    private func keep(_ finding: DayDigest.Finding, as id: String, at point: CGPoint) {
        guard let store, let action = settings.action(id) ?? ActionItem.defaults.first(where: { $0.id == id }) else { return }
        statusPanel.hide()
        Task {
            do {
                if let text = try await store.text(of: finding.clipID) { runner.run(action, on: .init(text: text, point: point)) }
            } catch { toast.show("\(error)") }
        }
    }

    /// 不影响用户手上的事，失败了也不打扰。
    private func quietly(_ body: @escaping (ClipStore) async throws -> Void) {
        if let store { Task { try? await body(store) } }
    }

    /// 过期的原图换成缩影，一小批一小批做，不和用户抢。
    private func reduceImages() {
        guard reducing == nil, let store else { return }
        let policy = settings.retention
        reducing = Task(priority: .utility) { [weak self] in
            while !Task.isCancelled, let saved = try? await store.reduceImages(policy) {
                try? await Task.sleep(for: .milliseconds(saved > 0 ? 300 : 20))
            }
            self?.reducing = nil
        }
    }

    /// 正等着写进日历、提醒事项的，写完再退。
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        toast.finish()
        // 退出前可能要等更新收拾好，主线程停着，拦下来的按键和点击没人处理。
        gestures.stop()
        guard let writing = runner.writing else { return .terminateNow }
        Task {
            await writing.value
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private func fill(_ menu: NSMenu) {
        permission.refresh()
        if !permission.isTrusted || permission.clipboardBlocked { menu.addItem(entry("⚠️ 还没有授权，点这里处理…", #selector(openSettings))); menu.addItem(.separator()) }
        menu.addItem(entry("打开小面板" + shortcutLabel("panel"), #selector(openPanel)))
        menu.addItem(entry("剪贴板历史" + shortcutLabel("history"), #selector(toggleHistory)))
        menu.addItem(entry("截图" + shortcutLabel("screenshot"), #selector(takeScreenshot)))
        let system = NSMenuItem(title: "系统", action: nil, keyEquivalent: ""), actions = NSMenu()
        for action in SystemAction.allCases {
            let item = entry(action.title + shortcutLabel(action.id), #selector(runSystemAction))
            item.representedObject = action.id
            item.image = NSImage(systemSymbolName: action.symbol, accessibilityDescription: nil)
            item.state = runner.system.isOn(action) ? .on : .off
            if action == .appearance || action == .keepAwake { actions.addItem(.separator()) }
            actions.addItem(item)
        }
        system.submenu = actions
        menu.addItem(system)
        menu.addItem(.separator())
        let toggle = entry("选中文字后弹出工具条", #selector(togglePopup))
        toggle.state = settings.popupEnabled ? .on : .off
        menu.addItem(toggle)
        let record = entry("记录剪贴板历史", #selector(toggleRecording))
        record.state = settings.historyEnabled ? .on : .off
        menu.addItem(record)
        if gestures.isRefused { menu.addItem(NSMenuItem(title: "手势没有启动：系统没有允许拦截按键", action: nil, keyEquivalent: "")) }
        menu.addItem(.separator())
        if let new = updater.ready { menu.addItem(entry("更新到 \(new.version) 并重新打开", #selector(installUpdate))) }
        else if updater.canUpdate { menu.addItem(entry("检查更新…", #selector(checkForUpdates))) }
        menu.addItem(entry("设置…", #selector(openSettings), key: ","))
        menu.addItem(entry("退出捎带", #selector(quit), key: "q"))
    }

    private func shortcutLabel(_ id: String) -> String { settings.shortcuts.combo(for: id).map { "（\($0.label)）" } ?? "" }

    private func entry(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    @objc private func openSettings() { showSettings(.general) }
    @objc private func openPanel() { togglePanel() }
    @objc private func takeScreenshot() { screenshot(recognising: false) }
    @objc private func runSystemAction(_ sender: NSMenuItem) { if let id = sender.representedObject as? String { runShortcut(id) } }
    @objc private func togglePopup() { settings.popupEnabled.toggle() }
    @objc private func toggleRecording() { settings.historyEnabled.toggle() }
    @objc private func quit() { NSApp.terminate(nil) }

    /// 菜单栏应用没有可见菜单，但输入框的 ⌘C/⌘V/⌘A 要靠它才能用。
    private static func editMenu() -> NSMenu {
        let edit = NSMenu(title: "编辑")
        edit.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let main = NSMenu(), holder = NSMenuItem()
        holder.submenu = edit
        main.addItem(NSMenuItem())
        main.addItem(holder)
        return main
    }

    // MARK: 划词

    private func present(_ selected: Selection) {
        let app = selected.app.bundleIdentifier ?? ""
        settings.habits.read(in: app)
        switch settings.popupRules.rule(app: app, host: selected.host)?.style {
        case .hidden: break
        case .icon: showIcon(selected)
        case nil: if settings.habits.shown(in: app, canShrink: settings.shrinksWhenIgnored) { shrink(selected, in: app) } else { presentBar(selected) }
        }
    }

    /// 点开小图标也算弹出一次，不然会显得点的比弹的还多。
    private func showIcon(_ selected: Selection) {
        popup.showIcon(at: selected.point) { [weak self] in
            _ = self?.settings.habits.shown(in: selected.app.bundleIdentifier ?? "", canShrink: false)
            self?.presentBar(selected)
        }
    }

    /// 在这个应用里弹了很多次都没人点：只留小图标，说一声，可以反悔。
    private func shrink(_ selected: Selection, in app: String) {
        settings.popupRules.set(.icon, for: .app(app))
        showIcon(selected)
        toast.show("\(AppInfo.name(app)) 里连着 \(PopupHabits.patience) 次没点过工具条，以后先只留小图标",
                   buttons: [.init("还是弹整条") { [settings] in settings.setPopup(nil, for: .app(app)) }], seconds: 8)
    }

    /// 工具条最右边的小按钮：网站自己也弹按钮时，点一下以后这里就只留小图标。
    private func quietButton(_ selected: Selection) -> BarItem {
        let app = selected.app.bundleIdentifier ?? "", rule = settings.popupRules.rule(app: app, host: selected.host)
        let place = rule?.place ?? PopupRules.place(app: app, host: selected.host), before = settings.popupRules, name = AppInfo.name(place)
        let undo = Toast.Button("撤销") { [settings] in settings.popupRules = before }
        if rule != nil {
            return BarItem(role: .command { [weak self] in
                self?.settings.setPopup(nil, for: place)
                self?.presentBar(selected)
                self?.toast.show("\(name) 里恢复弹出整条工具条", buttons: [undo], seconds: 5)
            }, title: "", symbol: "arrow.up.left.and.arrow.down.right", hint: "以后在 \(name) 照常弹出整条")
        }
        return BarItem(role: .command { [weak self] in
            self?.settings.setPopup(.icon, for: place)
            self?.showIcon(selected)
            self?.toast.show("以后在 \(name) 只留一个小图标", buttons: [.init("完全不弹") { self?.settings.setPopup(.hidden, for: place); self?.popup.hide() }, undo], seconds: 6)
        }, title: "", symbol: "arrow.down.right.and.arrow.up.left", hint: "以后在 \(name) 只留一个小图标，不挡它自己的按钮")
    }

    /// 工具条只摆常用的三四个，其余收在「更多」里。九宫格不受影响。
    private func presentBar(_ selected: Selection) {
        refreshUse()
        let context = SelectionContext(text: selected.text, isEditable: selected.isEditable, clipboardHasContent: !(NSPasteboard.general.types ?? []).isEmpty)
        func usable(_ action: ActionItem) -> Bool { !ActionFilter.visible([action], in: context).isEmpty && runner.isAvailable(action) }
        // 看得出是什么内容时，把多半想做的那件事提到最前面。
        let lead = if SecretDetector.name(for: selected.text) != nil { settings.action("secret") }
            else if LinkDetector.singleLink(in: selected.text) != nil { settings.allActions.first { $0.kind == .openLink } }
            else { TextTransform.suggestion(for: selected.text).flatMap { settings.action("text-\($0.rawValue)") } }
        let (front, more) = settings.bar(in: scope(.key), lead: lead.flatMap { usable($0) ? $0.id : nil }, usable: usable)
        var bar = front.map { BarItem(role: .action($0), title: $0.title, symbol: $0.symbol, hint: hint(for: $0.id)) }
        if !more.isEmpty { bar.append(BarItem(role: .more(more), title: "", symbol: "ellipsis", hint: "更多动作")) }
        bar.append(quietButton(selected))
        popup.show(bar, at: selected.point) { [weak self] action, fromMore in
            self?.settings.habits.used(in: selected.app.bundleIdentifier ?? "", fromMore: fromMore)
            self?.runner.run(action, on: .init(text: selected.text, point: selected.point, selection: selected))
        }
    }

    /// 一天只重排一次，免得每次弹出来位置都不一样。
    private func refreshUse() {
        guard let store, usedAsOf.map(Calendar.current.isDateInToday) != true else { return }
        let now = Date()
        usedAsOf = now
        Task { if let counts = try? await store.activity(from: now.addingTimeInterval(-30 * 86400), to: now) { settings.recentUse = counts } }
    }

    // MARK: 历史

    /// 历史库加密存着，密钥在钥匙串里。打开放在后台：旧版留下的明文历史要在这时换成加密的，历史多的话要几秒。
    /// 打不开时应用照常用，只是没有历史；库文件不动，下次打开或者用户来要历史时再试。
    private func setUpHistory() {
        guard store == nil, opening == nil else { return }
        clipboard.onCapture = { [weak self] items, source in self?.capture(items, source: source) }
        HistoryAccess.reconcile(sharing: settings.sharesHistory)
        let directory = AppSettings.supportDirectory, keys = HistoryAccess.keys(in: directory, sharing: settings.sharesHistory)
        opening = Task {
            let result = await Task.detached { Result { try ClipStore(directory: directory, keys: keys) } }.value
            opening = nil
            switch result {
            case .success(let store): historyReady(store)
            case .failure(let error): historyFailed(error)
            }
        }
    }

    private func historyReady(_ store: ClipStore) {
        self.store = store
        (storeError, trouble, retries) = (nil, nil, 0)
        let model = HistoryModel(store: store)
        model.archiveEdge = { [settings] in settings.archiveEdge }
        history = HistoryPanelController(model: model, actions: .init(
            available: { [weak self] in
                guard let self else { return [] }
                return settings.shelves.map { ActionShelf(title: $0.title, actions: $0.actions.filter(self.runner.isAvailable)) }
            },
            paste: { [weak self] item, plain in self?.use(item, plain: plain, paste: true) },
            pasteMany: { [weak self] in self?.pasteTogether($0) },
            copy: { [weak self] item in self?.use(item, plain: false, paste: false) },
            togglePin: { [weak self] item in self?.change { try await $0.setPinned(!item.pinned, id: item.id) } },
            delete: { [weak self] item in self?.change { try await $0.delete(id: item.id) } },
            recognise: { [weak self] item in self?.recognise(item) },
            run: { [weak self] action, item in self?.run(action, on: item) },
            keep: { [weak self] in self?.keep($0) },
            pasteSecret: { [weak self] in self?.pasteSecret($0) },
            deleteSecret: { [weak self] in self?.deleteSecret($0) }))
        history?.preferredPlace = { [settings] in settings.historyPlace }
        // 打开之前复制的补记进去，时间按复制的那一刻算。
        let pending = waiting
        waiting = []
        for entry in pending { capture(entry.items, source: entry.source, at: entry.date) }
        refreshUse()
        let policy = settings.retention
        Task { _ = try? await store.prune(policy); reduceImages() }
        refreshSettingsWindow()
    }

    private func historyFailed(_ error: Error) {
        let problem = error as? StoreError, message = problem?.description ?? error.localizedDescription
        storeError = message
        trouble = HistoryTrouble(message: message, keyIsGone: problem?.keyIsGone == true)
        // 只是被别的程序占着的，过一会儿自己再试几次，这期间复制的先留着。
        if problem?.isBusy == true, retries < 3 {
            retries += 1
            opening = Task {
                try? await Task.sleep(for: .seconds(20))
                opening = nil
                setUpHistory()
            }
            return
        }
        waiting = []
        toast.show("剪贴板历史现在用不了，以前的历史没有动。\(message)", seconds: 10)
        refreshSettingsWindow()
    }

    /// 密钥不在了、解不开的历史放到一边，重新开始记。旧的只改名，不删。
    private func startHistoryOver() {
        guard store == nil, opening == nil, trouble?.keyIsGone == true else { return }
        do {
            try ClipStore.setAside(in: AppSettings.supportDirectory)
            retries = 0
            setUpHistory()
        } catch { toast.show("没有把旧的历史挪开：\(error)") }
    }

    @objc private func toggleHistory() {
        guard let history else {
            if opening != nil { return toast.show("历史正在打开，以前的历史多的话要等几秒") }
            // 上次没打开的，用户来要时再试一次。密钥不在了的等多久都一样，要去设置里决定。
            if trouble?.keyIsGone != true {
                retries = 0
                setUpHistory()
            }
            return toast.show(storeError ?? "历史暂时不可用")
        }
        popup.hide()
        statusPanel.hide()
        history.toggle()
    }

    private func capture(_ items: [[String: Data]], source: String?, at date: Date = Date()) {
        guard let store else {
            // 只留最近的几十次，免得一直打不开时越攒越多。
            if opening != nil {
                waiting.append((items, source, date))
                if waiting.count > 40 { waiting.removeFirst() }
            }
            return
        }
        let policy = settings.retention
        Task {
            do {
                // 图片转码和写盘都不占主线程。
                guard let draft = await Task.detached(operation: { ClipDraftBuilder.build(items: items, sourceBundleID: source) }).value else { return }
                try await store.save(draft, at: date)
                try await store.prune(policy)
                if draft.kind == .image { reduceImages() }
            } catch { toast.show("这次复制没有记进历史：\(error)") }
            if history?.isVisible == true { history?.model.reload() }
        }
    }

    private func change(_ body: @escaping (ClipStore) async throws -> Void) {
        guard let store else { return }
        Task {
            do { try await body(store) } catch { toast.show("\(error)") }
            if history?.isVisible == true { history?.model.reload() }
        }
    }

    private func use(_ item: ClipItem, plain: Bool, paste: Bool) {
        guard let store else { return }
        let target = NSWorkspace.shared.frontmostApplication
        Task {
            do {
                let parts = try await store.representations(of: item.id)
                let missing = item.kind == .file && !parts.contains { URL(dataRepresentation: $0.data, relativeTo: nil).map { FileManager.default.fileExists(atPath: $0.path) } ?? false }
                if missing { return toast.show("原文件已经移动或删除") }
                ClipboardWriter.write(parts, plainTextOnly: plain)
                clipboard.skipCurrent()
                try await store.touch(id: item.id)
            } catch { return toast.show("\(error)") }
            history?.hide()
            if paste, let target { pasteIntoFrontApp(target) } else { toast.show("已复制") }
        }
    }

    private func pasteIntoFrontApp(_ app: NSRunningApplication) {
        guard Access.allows(app) else { return toast.show("已复制，按 ⌘V 粘贴（授权后可以自动粘贴）") }
        Task { if await !paste(into: app) { toast.show("已复制，按 ⌘V 粘贴") } }
    }

    /// 等键盘焦点从我们的面板或系统的验证窗口回到原来的应用，再替用户按 ⌘V。
    private func paste(into app: NSRunningApplication) async -> Bool {
        guard Access.allows(app) else { return false }
        for _ in 0..<8 {
            try? await Task.sleep(for: .milliseconds(90))
            guard NSWorkspace.shared.frontmostApplication == app else { continue }
            Keyboard.send(command: "v")
            return true
        }
        return false
    }

    /// 按挑选的先后合成一段，每条一行。
    private func pasteTogether(_ ids: [Int64]) {
        guard let store else { return }
        let target = NSWorkspace.shared.frontmostApplication
        Task {
            do {
                var texts: [String] = []
                for id in ids { if let text = try await store.text(of: id) { texts.append(text) } }
                ClipboardWriter.write(text: texts.joined(separator: "\n"))
                clipboard.skipCurrent()
            } catch { return toast.show("\(error)") }
            history?.hide()
            if let target { pasteIntoFrontApp(target) }
        }
    }

    // MARK: 钥匙串

    private func keep(_ item: ClipItem) {
        guard let store else { return }
        let point = NSEvent.mouseLocation
        Task {
            do {
                guard let text = try await store.text(of: item.id) else { return }
                history?.hide()
                runner.prompt.keep(text, at: point)
            } catch { toast.show("\(error)") }
        }
    }

    private func pasteSecret(_ name: String) {
        let target = NSWorkspace.shared.frontmostApplication
        history?.hide()
        Task {
            // 用户取消验证不用提示。
            guard let value = try? await SecretVault.read(name) else { return }
            await borrower.lend(secret: value) {
                if let target, await paste(into: target) { return true }
                toast.show("已放到剪贴板，30 秒内按 ⌘V 粘贴")
                return false
            }
        }
    }

    private func deleteSecret(_ name: String) {
        history?.hide()
        let alert = NSAlert()
        alert.messageText = "从钥匙串删除「\(name)」？"
        alert.informativeText = "删除后无法恢复。"
        alert.addButton(withTitle: "删除").hasDestructiveAction = true
        alert.addButton(withTitle: "取消")
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn { SecretVault.delete(name) }
    }

    // MARK: 截图

    /// 有「录屏」授权就用自己的：自动选窗口、标注、保存。没有就借系统自带的框选，照样能截。
    private func screenshot(recognising: Bool) {
        guard !capture.isActive else { return }
        popup.hide()
        history?.hide()
        toast.dismiss()
        guard ScreenAccess.isAllowed else {
            if settings.prefersSystemCapture { return systemScreenshot(recognising: recognising) }
            return toast.show("自动选窗口和标注，要先允许「捎带」录屏", buttons: [
                .init("去允许") { ScreenAccess.request() },
                .init("先用系统的") { [weak self] in
                    self?.settings.prefersSystemCapture = true
                    self?.systemScreenshot(recognising: recognising)
                },
            ], seconds: 12)
        }
        Task { [weak self] in
            // 等刚收起的面板真正从屏幕上消失。
            try? await Task.sleep(for: .milliseconds(60))
            guard let self else { return }
            do {
                try await capture.start(settings: settings, recognising: recognising) { [weak self] in self?.finishCapture($0, $1) }
            } catch {
                toast.show("系统还没让「捎带」看到屏幕，这次先用系统的截图。重新打开「捎带」通常就好", seconds: 5)
                systemScreenshot(recognising: recognising)
            }
        }
    }

    private func finishCapture(_ outcome: CaptureOutcome, _ result: CaptureController.Result?) {
        guard let result else { return }
        switch outcome {
        case .cancel: break
        case .copy: copyCapture(result)
        case .save: saveCapture(result)
        case .saveAs: saveCapture(result, asking: true)
        case .recognise: Task { if let png = await Self.png(result) { await recognise(png) } }
        case .pin:
            PinnedImage.show(result, copy: { [weak self] in self?.copyCapture($0) }, save: { [weak self] in self?.saveCapture($0) })
            toast.show("钉住了。拖着挪，滚轮缩放，双击关掉", seconds: 3.5)
        }
    }

    /// 大图压缩要一会儿，不占着主线程。
    private static func png(_ result: CaptureController.Result) async -> Data? {
        let image = result.image, scale = Double(result.scale)
        return await Task.detached(priority: .userInitiated) { ImageCodec.png(image, scale: scale) }.value
    }

    private func copyCapture(_ result: CaptureController.Result) {
        Task {
            guard let png = await Self.png(result) else { return toast.show("没有复制成功，再截一次试试") }
            ClipboardWriter.write(png: png)
            toast.show("已复制，⌘V 就能贴")
        }
    }

    private func saveCapture(_ result: CaptureController.Result, asking: Bool = false) {
        Task { [weak self] in
            guard let png = await Self.png(result), let self else { self?.toast.show("没有存成功，再截一次试试"); return }
            var url = CaptureFile.url(in: settings.captureDirectory)
            if asking {
                let panel = NSSavePanel()
                panel.allowedContentTypes = [.png]
                panel.nameFieldStringValue = url.lastPathComponent
                panel.directoryURL = url.deletingLastPathComponent()
                NSApp.activate()
                guard panel.runModal() == .OK, let chosen = panel.url else {
                    // 标注了半天的图，不能因为点了取消就没了。
                    return toast.show("没有保存", buttons: [
                        .init("复制这张图") { [weak self] in self?.copyCapture(result) },
                        .init("重新选位置") { [weak self] in self?.saveCapture(result, asking: true) },
                    ], seconds: 8)
                }
                url = chosen
            }
            do {
                try png.write(to: url, options: .atomic)
                let folder = FileManager.default.displayName(atPath: url.deletingLastPathComponent().path)
                toast.show("已存到「\(folder)」", buttons: [.init("在访达里看") { NSWorkspace.shared.activateFileViewerSelecting([url]) }], seconds: 5)
            } catch where !asking {
                // 文件夹没给权限，或者满了：让用户自己挑一个地方，图不能丢。
                toast.show("那个文件夹存不进去，换个地方", seconds: 4)
                saveCapture(result, asking: true)
            } catch { toast.show("没有存成功：\(error.localizedDescription)", seconds: 5) }
        }
    }

    /// 借系统自带的框选截图，结果直接进剪贴板，所以不需要「录屏」授权。
    private func systemScreenshot(recognising: Bool) {
        guard AXIsProcessTrusted() else { return showSettings(.general) }
        guard let combo = SystemShortcuts.screenshotToClipboard else {
            toast.show("系统的「将所选区域的图片拷贝到剪贴板」被关掉了，请在键盘快捷键里打开")
            return SystemShortcuts.openSettings()
        }
        recognition?.cancel()
        recognition = Task {
            // 等触发用的修饰键松开，免得和系统的组合键混在一起。
            for _ in 0..<20 where !NSEvent.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]) { try? await Task.sleep(for: .milliseconds(50)) }
            let pasteboard = NSPasteboard.general, before = pasteboard.changeCount
            Keyboard.send(combo)
            guard recognising else { return }
            // 用户可能慢慢框，也可能按 Esc 放弃；一分钟没动静就算了。
            for _ in 0..<300 {
                try? await Task.sleep(for: .milliseconds(200))
                if Task.isCancelled { return }
                guard pasteboard.changeCount != before else { continue }
                guard let image = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff) else { return }
                return await recognise(image)
            }
        }
    }

    private func recognise(_ image: Data) async {
        do {
            let text = try await TextRecogniser.text(in: image)
            if text.isEmpty { return toast.show("图片里没有识别到文字") }
            ClipboardWriter.write(text: text)
            toast.show("已识别并复制 \(text.count) 个字")
        } catch { toast.show("识别失败：\(error.localizedDescription)") }
    }

    private func recognise(_ item: ClipItem) {
        guard let store else { return }
        Task {
            do {
                if let png = try await store.representations(of: item.id).first?.data { await recognise(png) }
            } catch { toast.show("\(error)") }
        }
    }

    private func run(_ action: ActionItem, on item: ClipItem) {
        guard let store else { return }
        let point = NSEvent.mouseLocation, config = settings.ai
        Task {
            do {
                if item.kind == .image, let route = settings.aiRoute.template {
                    ClipboardWriter.write(try await store.representations(of: item.id), plainTextOnly: false)
                    clipboard.skipCurrent()
                    history?.hide()
                    return runner.openForImage(action, route: route)
                }
                let text = try await store.text(of: item.id) ?? ""
                // 模型看图用不到原始分辨率，缩小后上传更快。
                let image = item.kind == .image ? try await store.previewPNG(of: item.id, maxPixel: 1568) : nil
                history?.hide()
                if let image {
                    var request = AIRequest(instruction: action.template, text: "（见图片）")
                    request.imagePNG = image
                    runner.card.start(title: action.title, request: request, config: config, at: point, replace: nil)
                } else { runner.run(action, on: .init(text: text, point: point)) }
            } catch { toast.show("\(error)") }
        }
    }
}

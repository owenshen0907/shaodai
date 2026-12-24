import AppKit
import ShaodaiCore

/// 所有动作的唯一出口。工具条、九宫格、历史面板都从这里走。
final class ActionRunner {
    /// 动作作用的内容。
    struct Subject {
        var text: String
        var point: CGPoint
        /// 来自当前选区时才有；剪贴板和历史里的内容没有。
        var selection: Selection?
    }

    private let settings: AppSettings
    private let selection: SelectionController
    private let toast: Toast
    let card = ResultCardController()
    let prompt = PromptCardController()
    let system = SystemControl()
    var showHistory: () -> Void = {}
    var showPanel: () -> Void = {}
    /// 框选截图；参数表示截完要不要认字。
    var screenshot: (Bool) -> Void = { _ in }
    /// 存进钥匙串之后，把历史里同样的内容删掉。
    var forget: (String) -> Void = { _ in }
    /// 建成日程、待办、备忘录之后，小结里不再提这条。
    var handled: (String) -> Void = { _ in }
    /// 记一笔用过哪个动作，只有编号。
    var log: (String) -> Void = { _ in }
    /// 把文字粘贴到指定应用。
    var paste: (NSRunningApplication) -> Void = { _ in }

    init(settings: AppSettings, selection: SelectionController, toast: Toast) {
        self.settings = settings
        self.selection = selection
        self.toast = toast
        prompt.toast = { toast.show($0) }
        prompt.onSecretSaved = { [weak self] in self?.forget($0) }
        prompt.onScheduled = { [weak self] in self?.handled($0) }
    }

    /// 手势触发：先弄清楚对象是什么。选中的文字优先，没有就问要不要用剪贴板最新一条。
    func run(_ action: ActionItem, at point: CGPoint) {
        switch action.kind {
        case .history: showHistory()
        case .panel: showPanel()
        case .screenshot: log(action.id); screenshot(false)
        case .screenshotText: log(action.id); screenshot(true)
        case .system: log(action.id); run(action.system)
        case .undo: Keyboard.send(command: "z")
        case .cut: Keyboard.send(command: "x")
        case .paste: Keyboard.send(command: "v")
        case .copy:
            Task { if await !selection.copyFrontmost() { toast.show("没有可以复制的内容") } }
        default:
            Task { [weak self] in
                guard let self else { return }
                if let found = await selection.current(at: point) {
                    run(action, on: Subject(text: found.text, point: point, selection: found))
                } else if let text = Self.clipboardText() {
                    let subject = Subject(text: text, point: point)
                    // 本来就有一张卡片可以看、可以改的，不用问两遍；只在本机处理的也不用问。
                    if [.calendar, .reminder, .document, .sticky, .secret, .transform].contains(action.kind) || settings.staysLocal(action) { run(action, on: subject) }
                    else { prompt.confirm(action, text: text, at: point) { self.run(action, on: subject) } }
                } else { toast.show("没有选中文字，剪贴板里也没有文字") }
            }
        }
    }

    func run(_ action: ActionItem, on subject: Subject) {
        log(action.id)
        switch action.kind {
        case .copy:
            if let selected = subject.selection { Task { await selection.copyKeepingFormat(selected) } } else { ClipboardWriter.write(text: subject.text) }
        case .cut, .paste, .undo, .history, .panel, .screenshot, .screenshotText, .system: run(action, at: subject.point)
        case .openLink:
            if let url = LinkDetector.singleLink(in: subject.text) { NSWorkspace.shared.open(url) } else { toast.show("这段文字不是一个网址") }
        case .url:
            guard isAvailable(action) else { return toast.show("「\(action.title)」打不开：没有装对应的应用，或网址不对") }
            open(action.title, template: action.template, text: subject.text, folder: action.folder)
        case .ai: if settings.staysLocal(action) { translate(action, on: subject) } else { askAI(action, on: subject) }
        case .transform:
            guard let transform = TextTransform(rawValue: action.template), let result = transform.apply(to: subject.text) else { return toast.show("这段内容不能「\(action.title)」") }
            if !transform.isReadOnly, let replace = replacement(subject) {
                replace(result)
                toast.show("已\(action.title)，⌘Z 可以撤销")
            } else { card.show(title: action.title, text: result, at: subject.point) }
        case .secret: prompt.keep(subject.text, at: subject.point)
        case .calendar: schedule(subject.text, as: .event, at: subject.point)
        case .reminder: schedule(subject.text, as: .reminder, at: subject.point)
        case .note: attempt("已记到备忘录") { [weak self] in try await AppleApps.addNote(subject.text); self?.handled(subject.text) }
        case .document:
            if AppleApps.newDocument(subject.text) { handled(subject.text) } else { pasteYourself(subject.text, into: "com.apple.TextEdit") }
        case .sticky:
            if AppleApps.newSticky(subject.text) { handled(subject.text) } else { pasteYourself(subject.text, into: "com.apple.Stickies") }
        case .shortcut: attempt("已交给「\(action.template)」") { try await AppleApps.runShortcut(action.template, input: subject.text) }
        case .app: openApp(action, text: subject.text)
        }
    }

    private func askAI(_ action: ActionItem, on subject: Subject) {
        if let route = settings.aiRoute.template { return open(action.title, template: route, text: action.template + "\n\n" + subject.text) }
        card.start(title: action.title, request: AIRequest(instruction: action.template, text: subject.text), config: settings.ai, at: subject.point, replace: replacement(subject))
    }

    /// 系统翻译不了时不自动改发给 AI：用户以为没出这台电脑，得由他点一下。
    private func translate(_ action: ActionItem, on subject: Subject) {
        let name = settings.aiRoute.name, useAI = { [weak self] in self?.askAI(action, on: subject) ?? () }
        switch TranslationPlan.answer(for: action, text: subject.text) {
        case .alreadyThere: toast.show("这段本来就是英文")
        case .unknown: toast.show("没认出这是什么语言", buttons: [.init("用 \(name) 翻译", useAI)], seconds: 5)
        case .translate(let plan): card.translate(title: action.title, text: subject.text, plan: plan, alternative: name, at: subject.point, replace: replacement(subject), useAI: useAI)
        }
    }

    private func run(_ action: SystemAction?) {
        guard let action else { return toast.show("这个版本里没有这个系统动作") }
        Task { [weak self] in
            guard let self else { return }
            switch await system.perform(action) {
            case .done(let message):
                guard let message else { return }
                // 忘了关会一直耗电，当场就给一个到点自己停的选择。
                let hour = action == .keepAwake && system.isAwake ? [Toast.Button("只要一小时") { [weak self] in self?.system.keepAwake(for: 3600); self?.toast.show("一小时后自动停") }] : []
                toast.show(message, buttons: hour, seconds: hour.isEmpty ? 2.6 : 5)
            case .failed(let message): toast.show(message, seconds: 4)
            }
        }
    }

    /// 时间和标题都清楚就不再弹卡片，只留几秒可以反悔。
    /// 撤销只能放在写入之前：日历只授权了「仅添加」，写进去就删不掉了。
    private func schedule(_ text: String, as kind: PromptModel.Kind, at point: CGPoint) {
        let draft = EventDraft.parse(text), isEvent = kind == .event
        guard isEvent ? draft.isClear() : draft.isClearReminder(), AppleApps.isAuthorised(for: isEvent ? .event : .reminder) else { return prompt.schedule(text, as: kind, at: point) }
        let allDay = draft.start != nil && !draft.hasTime
        let message = [isEvent ? "加到日历" : "加到提醒事项", draft.start.map { PromptCardController.when($0, allDay: allDay) }, draft.title].compactMap { $0 }.joined(separator: " · ")
        toast.show(message, buttons: [.init("改一下") { [weak self] in self?.prompt.schedule(text, as: kind, at: point) }, .init("撤销") {}], seconds: 5) { [weak self] in
            guard let self else { return }
            writing = Task {
                do {
                    if isEvent { try await AppleApps.addEvent(draft, allDay: allDay) } else { try await AppleApps.addReminder(draft, allDay: allDay) }
                    self.handled(text)
                } catch { self.toast.show("没有加成功：\(error.localizedDescription)") }
            }
        }
    }

    /// 正在写进日历或提醒事项。退出前要等它写完。
    private(set) var writing: Task<Void, Never>?

    /// 系统服务没有响应时的退路。
    private func pasteYourself(_ text: String, into id: String) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return toast.show("没有找到\(AppInfo.name(id))") }
        ClipboardWriter.write(text: text)
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
        toast.show("已复制，在\(AppInfo.name(id))里新建一份，再按 ⌘V")
    }

    /// 图片没法放进网址：先复制好，打开对方，由用户粘贴。
    func openForImage(_ action: ActionItem, route: String) {
        open(action.title, template: route, text: action.template)
        toast.show("图片已复制，在打开的页面里按 ⌘V")
    }

    /// 对方没装时，九宫格里变灰，不移走。
    func isAvailable(_ action: ActionItem) -> Bool {
        switch action.kind {
        case .app: return NSWorkspace.shared.urlForApplication(withBundleIdentifier: action.template) != nil
        case .url:
            guard case .ready(let url) = URLTemplate.expand(action.template, text: "x") else { return false }
            return ["http", "https"].contains(url.scheme) || NSWorkspace.shared.urlForApplication(toOpen: url) != nil
        default: return true
        }
    }

    /// 给人看的去向：能查到是哪个应用，就写应用名。
    static func destination(_ action: ActionItem, staysLocal: Bool = false) -> String {
        if staysLocal { return "用系统自带的翻译，不联网" }
        switch action.kind {
        case .app:
            let installed = NSWorkspace.shared.urlForApplication(withBundleIdentifier: action.template) != nil
            return "复制内容，再打开「\(installed ? AppInfo.name(action.template) : action.title)」"
        case .url:
            guard case .ready(let url) = URLTemplate.expand(action.template, text: "x"), !["http", "https"].contains(url.scheme),
                  let app = NSWorkspace.shared.urlForApplication(toOpen: url) else { return action.destination }
            return "交给「\(FileManager.default.displayName(atPath: app.path))」应用"
        default: return action.destination
        }
    }

    private func attempt(_ success: String, _ body: @escaping () async throws -> Void) {
        Task {
            do {
                try await body()
                toast.show(success)
            } catch {
                toast.show(error.localizedDescription)
                if case AppleApps.Failure.denied(_, let pane) = error { AppleApps.openSettings(pane) }
            }
        }
    }

    /// 原文在输入框里时，才能直接替换。
    private func replacement(_ subject: Subject) -> ((String) -> Void)? {
        guard let selected = subject.selection, selected.isEditable else { return nil }
        return { [weak self] text in
            ClipboardWriter.write(text: text)
            self?.paste(selected.app)
        }
    }

    private func open(_ title: String, template: String, text: String, folder: String? = nil) {
        switch URLTemplate.expand(template, text: text, folder: folder) {
        case .ready(let url): NSWorkspace.shared.open(url)
        case .tooLong(let url):
            ClipboardWriter.write(text: text)
            NSWorkspace.shared.open(url)
            toast.show("内容太长，已复制，请在打开的页面里按 ⌘V")
        case .invalid: toast.show("「\(title)」的网址不对，请在设置里检查")
        }
    }

    private func openApp(_ action: ActionItem, text: String) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: action.template) else { return toast.show("这台 Mac 没有装「\(action.title)」") }
        ClipboardWriter.write(text: text)
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
        toast.show("已复制，在「\(action.title)」里按 ⌘V")
    }

    /// 密码管理器标为保密的内容，当作没有。
    private static func clipboardText() -> String? {
        let pasteboard = NSPasteboard.general
        guard !ClipboardAccess.isBlocked, let types = pasteboard.types, !ClipDraftBuilder.isIgnored(types: types.map(\.rawValue)),
              let text = pasteboard.string(forType: .string), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }
}

import AppKit
import Carbon.HIToolbox
import ShaodaiCore

struct Selection {
    var text: String
    var isEditable: Bool
    var app: NSRunningApplication
    var point: CGPoint
    /// 在浏览器里选中时，是哪个网站。
    var host: String?
}

/// 监听全局鼠标 → 判断是不是在选字 → 取词 → 通知弹出工具条。
final class SelectionController {
    private let reader = AXReader()
    private let borrower: ClipboardBorrower
    private var monitors: [Any] = []
    private var gesture = SelectionGesture()
    /// 按下鼠标时指针下的窗口，松开时要看的是同一个窗口有没有动。
    private var pressedWindow = 0
    private var task: Task<Void, Never>?
    private var webBased: [String: Bool] = [:]

    var isEnabled = true
    var excludedApps: Set<String> = []
    var onSelection: (Selection) -> Void = { _ in }
    /// 像是在选字，却没取到。只说是哪个应用。
    var onMissed: (String) -> Void = { _ in }
    /// 用户说过这里不要弹。早点知道，就不用再去试复制。
    var isHidden: (_ app: String, _ host: String?) -> Bool = { _, _ in false }
    enum Interruption { case click, key, escape, scroll, appSwitch }
    /// 用户去做别的事了，由各个浮窗自己决定要不要收起来。
    var onInterrupt: (Interruption) -> Void = { _ in }

    /// 这些应用里拖动和复制另有含义：访达会复制文件，虚拟机和远程桌面会把按键传进去，截图工具会直接完成截图。
    private static let noCopyFallback: Set<String> = [
        "com.apple.finder", "com.apple.dock", "com.apple.systempreferences", "com.apple.ScreenSharing", "com.apple.screencaptureui",
        "com.microsoft.rdc.macos", "com.parallels.desktop.console", "com.vmware.fusion", "com.utmapp.UTM",
        "com.teamviewer.TeamViewer", "com.carriez.rustdesk", "com.Snipaste", "cc.ffitch.shottr", "pl.maketheweb.cleanshotx",
    ]
    private static let browsers = [
        "com.google.Chrome", "com.microsoft.edgemac", "com.brave.Browser", "company.thebrowser", "com.vivaldi.Vivaldi", "org.chromium.Chromium",
    ]

    init(monitor: ClipboardMonitor) { borrower = ClipboardBorrower(monitor: monitor) }

    /// 授权状态变化后要重新调用：授权前挂上的键盘监听不会自动生效。
    func start() {
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors = []
        add([.leftMouseDown, .leftMouseUp]) { [weak self] event in self?.mouse(event) }
        add([.rightMouseDown, .otherMouseDown]) { [weak self] _ in self?.interrupt(.click) }
        add(.scrollWheel) { [weak self] event in
            // 手指搭在触控板上也会有零星的微小滚动，不算。
            if abs(event.scrollingDeltaX) + abs(event.scrollingDeltaY) > 2 { self?.interrupt(.scroll) }
        }
        add(.keyDown) { [weak self] event in
            guard let self, !Keyboard.isOurs(event) else { return }
            if event.modifierFlags.contains(.command), ["c", "x"].contains(event.charactersIgnoringModifiers?.lowercased()) { borrower.userDidCopy() }
            interrupt(event.keyCode == UInt16(kVK_Escape) ? .escape : .key)
        }
        let center = NSWorkspace.shared.notificationCenter
        center.removeObserver(self)
        center.addObserver(self, selector: #selector(activated), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        center.addObserver(self, selector: #selector(terminated), name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        Task {
            await reader.reset()
            if let front = NSWorkspace.shared.frontmostApplication { prepare(front) }
        }
    }

    private func add(_ mask: NSEvent.EventTypeMask, _ handler: @escaping (NSEvent) -> Void) {
        // 菜单栏应用很少收到自己的事件，主循环的自动释放池迟迟不清，临时对象会一直攒着。
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { event in autoreleasepool { handler(event) } }) { monitors.append(monitor) }
    }

    @objc private func activated(_ note: Notification) {
        interrupt(.appSwitch)
        if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication { prepare(app) }
    }

    @objc private func terminated(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        // 进程号会被复用；Chrome 重启后也必须重新打开辅助功能树。
        let pid = app.processIdentifier
        Task { await reader.forget(pid: pid) }
    }

    private func prepare(_ app: NSRunningApplication) {
        guard isWebBased(app), !excludedApps.contains(app.bundleIdentifier ?? "") else { return }
        let pid = app.processIdentifier
        Task { await reader.awaken(pid: pid) }
    }

    private func interrupt(_ reason: Interruption) {
        task?.cancel()
        onInterrupt(reason)
    }

    private func mouse(_ event: NSEvent) {
        let point = NSEvent.mouseLocation
        if event.type == .leftMouseDown {
            interrupt(.click)
            pressedWindow = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
            gesture.mouseDown(at: point, shift: event.modifierFlags.contains(.shift), windowFrame: Self.window(pressedWindow)?.frame)
            return
        }
        let window = Self.window(pressedWindow)
        guard let trigger = gesture.mouseUp(at: point, clickCount: event.clickCount, windowFrame: window?.frame),
              isEnabled, let app = NSWorkspace.shared.frontmostApplication, app != .current,
              // 截图工具框选时，指针下是它的遮罩，不是当前应用的窗口。
              window.map({ $0.owner == app.processIdentifier }) ?? true,
              !excludedApps.contains(app.bundleIdentifier ?? ""), Access.allows(app) else { return }
        let previous = task
        previous?.cancel()
        task = Task { [weak self] in
            // 上一次取词可能还借着剪贴板没还。等它收尾，否则会把临时内容当成用户原来的内容。
            await previous?.value
            // 双击后可能紧跟第三击，多等一会儿；拖选只需等应用更新选区。
            try? await Task.sleep(for: .milliseconds(trigger == .doubleClick ? 180 : 60))
            guard !Task.isCancelled, let self else { return }
            let reading = await self.read(app, at: point, unlessHidden: true)
            guard !Task.isCancelled else { return }
            switch reading {
            case .text(let selection): self.onSelection(selection)
            case .missed: self.onMissed(app.bundleIdentifier ?? "")
            case .nothing: break
            }
        }
    }

    /// 手势触发时现取一次选中的文字。和划词共用一条队列，不会两边同时借剪贴板。
    func current(at point: CGPoint) async -> Selection? {
        guard let app = NSWorkspace.shared.frontmostApplication, app != .current,
              !excludedApps.contains(app.bundleIdentifier ?? ""), Access.allows(app) else { return nil }
        let previous = task
        previous?.cancel()
        let reading = Task { [weak self] () -> Selection? in
            await previous?.value
            guard case .text(let selection) = await self?.read(app, at: point) else { return nil }
            return selection
        }
        task = Task { _ = await reading.value }
        return await reading.value
    }

    /// 让前台应用自己复制，保留格式。返回 false 表示它说现在没有可复制的内容。
    func copyFrontmost() async -> Bool {
        guard let app = NSWorkspace.shared.frontmostApplication else { return false }
        switch await reader.pressCopyMenu(pid: app.processIdentifier) {
        case .pressed: return true
        case .disabled: return false
        case .missing: Keyboard.send(command: "c"); return true
        }
    }

    private enum Reading {
        case text(Selection)
        /// 确实没选中文字，或者这里本来就不该取。
        case nothing
        /// 试过了，没取到，也说不清是不是没选中。
        case missed
    }

    private func read(_ app: NSRunningApplication, at point: CGPoint, unlessHidden: Bool = false) async -> Reading {
        let pid = app.processIdentifier, web = isWebBased(app)
        let snapshot = await reader.snapshot(pid: pid, isWebBased: web)
        guard !Task.isCancelled, !snapshot.isSecure, !(unlessHidden && isHidden(app.bundleIdentifier ?? "", snapshot.host)) else { return .nothing }

        var text = snapshot.text, isStuck = false
        let before = NSPasteboard.general.changeCount
        if text == nil, !snapshot.isDefinitelyEmpty, !IsSecureEventInputEnabled(), !Self.noCopyFallback.contains(app.bundleIdentifier ?? "") {
            text = await borrower.text(after: {
                let answer = await self.copy(pid: pid, allowKeystroke: web)
                // 菜单是灰的，说明应用自己认为没选中东西，不算取不到。
                isStuck = answer != .disabled
                return answer == .pressed
            }, timeout: .milliseconds(400))
        }
        // 对方确实复制了，只是给的不是选中的文字：在拖图形，或者没选中时复制了整行。
        guard let text else { return isStuck && NSPasteboard.general.changeCount == before ? .missed : .nothing }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .nothing }
        return .text(Selection(text: text, isEditable: snapshot.isEditable, app: app, point: point, host: snapshot.host))
    }

    /// 先按菜单里的「拷贝」。只有确认是网页类应用、又找不到菜单时，才模拟 ⌘C。
    private func copy(pid: pid_t, allowKeystroke: Bool) async -> AXReader.CopyResult {
        let answer = await reader.pressCopyMenu(pid: pid)
        guard answer == .missing, allowKeystroke, !Task.isCancelled else { return answer }
        Keyboard.send(command: "c")
        return .pressed
    }

    /// 用户点了「复制」：优先让应用自己复制以保留格式，不行再写纯文字。
    func copyKeepingFormat(_ selection: Selection) async {
        let before = NSPasteboard.general.changeCount
        if !Self.noCopyFallback.contains(selection.app.bundleIdentifier ?? ""),
           await reader.pressCopyMenu(pid: selection.app.processIdentifier) == .pressed {
            for _ in 0..<30 {
                if NSPasteboard.general.changeCount != before { return }
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
        ClipboardWriter.write(text: selection.text)
    }

    private func isWebBased(_ app: NSRunningApplication) -> Bool {
        guard let id = app.bundleIdentifier else { return false }
        if let known = webBased[id] { return known }
        let result = Self.browsers.contains { id.hasPrefix($0) } || (app.bundleURL.map {
            FileManager.default.fileExists(atPath: $0.appendingPathComponent("Contents/Frameworks/Electron Framework.framework").path)
        } ?? false)
        webBased[id] = result
        return result
    }

    private static func window(_ number: Int) -> (frame: CGRect, owner: pid_t)? {
        guard number > 0,
              let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(number)) as? [[CFString: Any]])?.first,
              let bounds = info[kCGWindowBounds] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds),
              let owner = info[kCGWindowOwnerPID] as? pid_t else { return nil }
        return (frame, owner)
    }
}

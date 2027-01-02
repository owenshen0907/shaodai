import AppKit
import ServiceManagement
import ShaodaiCore
import SwiftUI

/// macOS 27.3 起，用户可以只允许捎带操作一部分应用。这时 `AXIsProcessTrusted()` 照样返回真，要另外问。
/// 结果随时会变，用的时候现问，不要存。
enum Access {
    // 就是系统的 `kAXTrustedCheckOptionTargetBundleIdentifier` 和 `kAXTrustedCheckTargetAllApplications`。
    // 直接写值，因为 Xcode 27.0 的 SDK 里还没有这两个名字。
    static let targetKey = "AXTrustedCheckOptionTargetBundleIdentifier"
    static let allApps = "*"

    /// 能不能操作这个应用。
    static func allows(_ app: NSRunningApplication) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        guard #available(macOS 27.3, *), let id = app.bundleIdentifier else { return true }
        return AXIsProcessTrustedWithOptions([targetKey: id] as CFDictionary)
    }

    static var coversAllApps: Bool {
        guard #available(macOS 27.3, *) else { return AXIsProcessTrusted() }
        return AXIsProcessTrustedWithOptions([targetKey: allApps] as CFDictionary)
    }

    /// 请系统来问用户。27.3 起直接请求全部应用，否则要一个一个允许。
    static func request() {
        var options: [String: Any] = ["AXTrustedCheckOptionPrompt": true]
        if #available(macOS 27.3, *) { options[targetKey] = allApps }
        _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
    }
}

/// 系统授权状态。没有通知可用，设置窗口开着时每秒看一次。
@Observable
final class PermissionStatus {
    var isTrusted = AXIsProcessTrusted()
    /// 只允许了部分应用时为 false。
    var coversAllApps = Access.coversAllApps
    var clipboardBlocked = false
    /// 访达右键菜单的扩展有没有在系统里打开。
    var finderExtension = false
    /// 截图时自动选窗口、标注要用。
    var canSeeScreen = ScreenAccess.isAllowed
    /// 预览图用固定状态，不读系统。
    var isPreview = false

    func refresh() {
        if isPreview { return }
        let trusted = AXIsProcessTrusted()
        if trusted != isTrusted { isTrusted = trusted }
        let all = Access.coversAllApps
        if all != coversAllApps { coversAllApps = all }
        let blocked = ClipboardAccess.isBlocked
        if blocked != clipboardBlocked { clipboardBlocked = blocked }
        let finder = FinderMenuHost.isExtensionEnabled
        if finder != finderExtension { finderExtension = finder }
        let screen = ScreenAccess.isAllowed
        if screen != canSeeScreen { canSeeScreen = screen }
    }

    /// 同一项权限在各版本系统里的名字不同，说错了用户就找不到。
    static var paneName: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        guard version.majorVersion >= 27 else { return "辅助功能" }
        return version.majorVersion > 27 || version.minorVersion >= 3 ? "系统与 App 保护（System & App Protection Override）" : "设备控制和数据访问"
    }

    static func request() {
        // 触发系统把「捎带」加进列表，再打开对应的设置页。
        Access.request()
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
}

struct HistoryUsage: Equatable {
    var count = 0
    var archived = 0
    var bytes = 0
    /// 图片只留缩影省下的。
    var saved = 0
}

/// 历史打不开时，设置里要说的话。
struct HistoryTrouble: Equatable {
    var message: String
    /// 密钥不在了，或者和这份历史对不上：等多久都不会好，只能由用户决定重新开始。
    var keyIsGone = false
}

/// 设置里的一页。
enum SettingsPage: String, CaseIterable {
    case general, popup, clipboard, capture, finder, shortcuts, grid, edges, library, ai
    var title: String {
        switch self {
        case .general: "通用"
        case .popup: "划词"
        case .clipboard: "剪贴板历史"
        case .capture: "截图"
        case .finder: "右键菜单"
        case .shortcuts: "快捷键"
        case .grid: "九宫格"
        case .edges: "屏幕的角和边"
        case .library: "动作库"
        case .ai: "AI"
        }
    }
    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .popup: "text.cursor"
        case .clipboard: "clipboard"
        case .capture: "camera.viewfinder"
        case .finder: "contextualmenu.and.cursorarrow"
        case .shortcuts: "command"
        case .grid: "square.grid.3x3"
        case .edges: "rectangle.inset.topleft.filled"
        case .library: "tray.full"
        case .ai: "sparkles"
        }
    }
    static let groups: [(title: String?, pages: [SettingsPage])] = [(nil, [.general]), ("功能", [.popup, .clipboard, .capture, .finder]), ("怎么叫出来", [.shortcuts, .grid, .edges]), ("动作", [.library, .ai])]
}

struct SettingsView: View {
    @Bindable var settings: AppSettings
    var permission: PermissionStatus
    var usage: () async -> HistoryUsage
    var clearHistory: () async -> Void
    /// 换成这套规则会删掉几条。
    var expiredCount: (RetentionPolicy) async -> Int = { _ in 0 }
    /// 历史打不开时说明原因，给出能做的事。
    var trouble: HistoryTrouble?
    var retryHistory: () -> Void = {}
    var startHistoryOver: () -> Void = {}
    var failedShortcuts: Set<String> = []
    var gesturesRefused = false
    var isAvailable: (ActionItem) -> Bool = { _ in true }
    var recorder = ShortcutRecorder()
    var isIconHidden = false
    var updater = Updater(settings: nil)
    var openers: [FinderOpener] = []
    var choosingKit = false
    @State var page = SettingsPage.general

    static let size = CGSize(width: 960, height: 690)

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).background(Look.page)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .ignoresSafeArea()
        .tint(Look.accent)
        .task {
            while !Task.isCancelled {
                permission.refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch page {
        case .general: GeneralPage(settings: settings, permission: permission, updater: updater, isIconHidden: isIconHidden)
        case .popup: PopupPage(settings: settings)
        case .clipboard: ClipboardPage(settings: settings, permission: permission, usage: usage, clear: clearHistory, expiredCount: expiredCount, trouble: trouble, retry: retryHistory, startOver: startHistoryOver) { page = .shortcuts }
        case .capture: CapturePage(settings: settings, permission: permission) { page = .shortcuts }
        case .finder: FinderPage(settings: settings, isEnabled: permission.finderExtension, openers: openers)
        case .shortcuts: ShortcutsPage(settings: settings, isTrusted: permission.isTrusted, failed: failedShortcuts, recorder: recorder)
        case .grid: LayoutPage(settings: settings, isRefused: gesturesRefused, isAvailable: isAvailable, choosingKit: choosingKit)
        case .edges: LayoutPage(settings: settings, isRefused: gesturesRefused, isAvailable: isAvailable, surface: .edges, selected: .e)
        case .library: LibraryPage(settings: settings, isAvailable: isAvailable)
        case .ai: AIPage(settings: settings)
        }
    }

    // MARK: 侧栏

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 9) {
                BrandMark(size: 26)
                VStack(alignment: .leading, spacing: 0) {
                    Text("捎带").font(.system(size: 15, weight: .bold))
                    Text(updater.versionText).font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
                }
            }.padding(.horizontal, 10).padding(.bottom, 14)
            ForEach(Array(SettingsPage.groups.enumerated()), id: \.offset) { _, group in
                if let title = group.title { Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.top, 14).padding(.bottom, 3) }
                ForEach(group.pages, id: \.self) { item($0) }
            }
            Spacer(minLength: 0)
        }
        // 左上角是窗口的三个按钮。
        .padding(.top, 50).padding(.horizontal, 10).padding(.bottom, 14).frame(width: 196).frame(maxHeight: .infinity)
        .background(LinearGradient(colors: [Desk.boardTop, Desk.boardBottom], startPoint: .top, endPoint: .bottom))
        .overlay(alignment: .trailing) { LinearGradient(colors: [.clear, .black.opacity(0.3)], startPoint: .leading, endPoint: .trailing).frame(width: 5).allowsHitTesting(false) }
        .foregroundStyle(Desk.chalk).environment(\.colorScheme, .dark)
    }

    private func item(_ target: SettingsPage) -> some View {
        let isOn = page == target
        return Button { page = target } label: {
            HStack(spacing: 9) {
                Image(systemName: target.symbol).font(.system(size: 13, weight: .medium)).frame(width: 20).opacity(isOn ? 1 : 0.7)
                Text(target.title).font(.system(size: 13, weight: isOn ? .semibold : .regular))
                Spacer(minLength: 4)
                badge(target)
            }.padding(.horizontal, 9).frame(height: 32).modifier(Lifted(isOn: isOn)).contentShape(.rect)
        }.buttonStyle(.plain).accessibilityAddTraits(isOn ? .isSelected : [])
    }

    /// 只在需要用户知道的时候才出现：要处理的事，或者整项关着。
    @ViewBuilder private func badge(_ target: SettingsPage) -> some View {
        switch target {
        case .general:
            if !permission.isTrusted || !permission.coversAllApps || permission.clipboardBlocked { dot("要处理") } else if updater.ready != nil { dot("有新版") }
        case .popup: if !settings.popupEnabled { off }
        case .clipboard: if !settings.historyEnabled { off }
        case .edges: if !settings.corners { off }
        case .finder: if !settings.finderMenu || !permission.finderExtension { off }
        default: EmptyView()
        }
    }

    private var off: some View { Text("关").font(.system(size: 11)).foregroundStyle(.secondary) }
    private func dot(_ label: String) -> some View { Circle().fill(.orange).frame(width: 7, height: 7).accessibilityLabel(label) }
}

private struct GeneralPage: View {
    @Bindable var settings: AppSettings
    var permission: PermissionStatus
    var updater: Updater
    var isIconHidden = false
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var launchError: String?
    @State private var oldKeys = OldKeys.count()
    @State private var isCopyingKeys = false

    var body: some View {
        Page(title: "通用", detail: permission.isTrusted ? "授权、启动和更新" : "还差一步授权，完成后划词、自动粘贴和手势才能用") {
            Block("系统授权", note: permission.isTrusted || permission.clipboardBlocked ? nil : "没有授权时，剪贴板历史仍然可用，只是要自己按 ⌘V。") {
                Row("操作其他应用", detail: controlDetail, symbol: "cursorarrow.rays") {
                    if permission.isTrusted, permission.coversAllApps { StatusMark(text: "已允许") }
                    else { Button(permission.isTrusted ? "允许所有应用" : "去允许") { PermissionStatus.request() }.buttonStyle(PanelButton(isPrimary: true)) }
                }
                Line(inset: 48)
                Row("读取剪贴板", detail: permission.clipboardBlocked ? "历史已暂停。请在「系统设置 → 隐私与安全性 → 从其他App粘贴」里，把「捎带」设为始终允许。" : "用来记录剪贴板历史", symbol: "clipboard") {
                    if permission.clipboardBlocked { Button("去允许") { ClipboardAccess.openSettings() }.buttonStyle(PanelButton(isPrimary: true)) } else { StatusMark(text: "已允许") }
                }
                Line(inset: 48)
                ScreenAccessRow(settings: settings, isAllowed: permission.canSeeScreen)
            }
            if oldKeys > 0, !settings.ignoresOldKeys {
                Block("从「顺手」搬家") {
                    Row("还有 \(oldKeys) 条密钥没搬", detail: "密钥在钥匙串里，每搬一条，系统会问你要一次登录密码。", symbol: "key") {
                        Button("不用搬") { settings.ignoresOldKeys = true }.buttonStyle(PanelButton())
                        Button(isCopyingKeys ? "正在搬…" : "搬过来") { copyKeys() }.buttonStyle(PanelButton(isPrimary: true)).disabled(isCopyingKeys)
                    }
                }
            }
            Block("启动和入口") {
                SwitchRow("登录时自动启动", detail: launchError, isOn: $launchAtLogin).onChange(of: launchAtLogin) { _, on in setLaunch(on) }
                Line()
                SwitchRow("指针推到屏幕上边中间，打开小面板", detail: isIconHidden ? "菜单栏现在没给「捎带」的图标留位置，打开这项就有另一个入口。" : "和点菜单栏图标一样：快速记事、截图、看今天的小结。", isOn: $settings.panelAtTop)
            }
            UpdateBlock(settings: settings, updater: updater)
        }
    }

    private var controlDetail: String {
        if !permission.isTrusted { return "读取选中的文字、自动粘贴、手势都靠它。请在「系统设置 → 隐私与安全性 → \(PermissionStatus.paneName)」里打开「捎带」。" }
        return permission.coversAllApps ? "划词、自动粘贴和手势都靠它" : "现在只允许了一部分应用，在其余应用里划词和自动粘贴不会生效。"
    }

    private func copyKeys() {
        isCopyingKeys = true
        Task {
            oldKeys = await OldKeys.copy()
            isCopyingKeys = false
        }
    }

    private func setLaunch(_ on: Bool) {
        guard on != (SMAppService.mainApp.status == .enabled) else { return }
        do {
            on ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister()
            launchError = nil
        } catch {
            launchError = "没有设置成功：\(error.localizedDescription)"
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}

/// 「录屏」授权那一行。「通用」和「截图」两页都有。
struct ScreenAccessRow: View {
    @Bindable var settings: AppSettings
    let isAllowed: Bool
    var body: some View {
        Row("看到屏幕", detail: isAllowed ? "截图时自动选窗口、标注" : "允许「录屏」以后，截图才能自动选窗口和标注。不允许也能截，用的是系统自带的框选。", symbol: "macwindow.on.rectangle") {
            if isAllowed { StatusMark(text: "已允许") } else {
                Button("去允许") { settings.prefersSystemCapture = false; ScreenAccess.request() }.buttonStyle(PanelButton())
            }
        }
    }
}

/// 「通用」页里：现在是哪一版，有没有新的。
struct UpdateBlock: View {
    @Bindable var settings: AppSettings
    var updater: Updater

    var body: some View {
        Block("更新") {
            Row("捎带 \(updater.versionText)", detail: status) {
                if updater.isBusy { ProgressView().controlSize(.small) } else if isProblem { Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange) }
                if updater.ready != nil {
                    Button("更新并重新打开") { Task { await updater.install() } }.buttonStyle(PanelButton(isPrimary: true))
                } else if updater.canUpdate {
                    Button("检查更新") { Task { await updater.check() } }.buttonStyle(PanelButton()).disabled(updater.isBusy)
                }
            }
            if let notes = updater.ready?.notes, !notes.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(notes, id: \.self) { note in
                        HStack(alignment: .firstTextBaseline, spacing: 7) { Circle().fill(Look.accent).frame(width: 5, height: 5); Text(note).fixedSize(horizontal: false, vertical: true) }
                    }
                }.font(.system(size: 12)).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.bottom, 11)
            }
            if updater.canUpdate {
                Line()
                SwitchRow("自动检查更新", detail: "每天看一次，下好后等你点头才换。只下载，不上传任何内容。", isOn: $settings.autoUpdate)
            }
        }
    }

    private var isProblem: Bool { switch updater.state { case .failed, .needsSystem: true; default: false } }

    private var status: String? {
        switch updater.state {
        case .idle: updater.canUpdate ? nil : UpdateProblem.noFeed.description
        case .checking: "正在检查…"
        case .current: "已经是最新的"
        case .downloading(let new): "正在下载 \(new.version)（\(new.bytes.formatted(.byteCount(style: .file)))）"
        case .ready(let new): "\(new.version) 已经下好，签名也验过了"
        case .installing: "正在更新…"
        case .needsSystem(let system): "新版需要 macOS \(system) 或更高"
        case .failed(let problem): problem.description
        }
    }
}

extension SettingsView {
    static func window() -> NSWindow {
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: true)
        window.title = "捎带"
        // 左侧栏一直顶到窗口上沿。
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        return window
    }

    static func show(_ view: SettingsView, in window: NSWindow) {
        let host = NSHostingView(rootView: view)
        // 内容已经铺到标题栏下面，再算一次标题栏的高度，底下就会多出一条空白。
        host.safeAreaRegions = []
        window.contentView = host
        window.setContentSize(size)
    }
}

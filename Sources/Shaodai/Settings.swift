import AppKit
import LocalAuthentication
import Observation
import Security
import ShaodaiCore

/// 历史从哪里出来。
enum HistoryPlace: String, CaseIterable, Identifiable {
    case bottom, right, left, top, pointer, center
    var id: String { rawValue }
    var label: String {
        switch self {
        case .bottom: "屏幕下边"
        case .right: "屏幕右边"
        case .left: "屏幕左边"
        case .top: "屏幕上边"
        case .pointer: "鼠标旁边"
        case .center: "中间大窗口"
        }
    }
    var isHorizontal: Bool { self == .bottom || self == .top }
}

/// AI 动作的结果在哪里看。
enum AIRoute: String, CaseIterable, Identifiable {
    case card, claude, chatgpt
    var id: String { rawValue }
    var label: String {
        switch self {
        case .card: "直接显示在「捎带」里（要填密钥）"
        case .claude: "打开 Claude，用你自己的账号"
        case .chatgpt: "打开 ChatGPT，用你自己的账号"
        }
    }
    /// 按钮上叫什么。
    var name: String {
        switch self {
        case .card: "AI"
        case .claude: "Claude"
        case .chatgpt: "ChatGPT"
        }
    }
    /// 只预填，由用户自己发送。
    var template: String? {
        switch self {
        case .card: nil
        case .claude: "https://claude.ai/new?q={text}"
        case .chatgpt: "https://chatgpt.com/?q={text}"
        }
    }
}

@Observable
final class AppSettings {
    private let defaults: UserDefaults
    private let actionStore: ActionStore
    private let layoutStore: LayoutStore
    private let extensionStore: ExtensionStore
    private let shortcutStore: ShortcutStore
    /// 换模板之前的布局，供撤回。
    private let previousLayoutStore: LayoutStore
    static let supportDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Shaodai", isDirectory: true)

    var popupEnabled: Bool { didSet { defaults.set(popupEnabled, forKey: "popupEnabled") } }
    var historyEnabled: Bool { didSet { defaults.set(historyEnabled, forKey: "historyEnabled") } }
    var shortcuts: ShortcutBook { didSet { save { try shortcutStore.save(shortcuts) } } }
    var historyPlace: HistoryPlace { didSet { defaults.set(historyPlace.rawValue, forKey: "historyPlace") } }
    /// 这么多天以内的直接摆出来，更早的进存档。
    var recentDays: Int { didSet { defaults.set(recentDays, forKey: "recentDays") } }
    /// 关掉后，超过天数的直接删除。
    var keepsArchive: Bool { didSet { defaults.set(keepsArchive, forKey: "keepsArchive") } }
    var aiRoute: AIRoute { didSet { defaults.set(aiRoute.rawValue, forKey: "aiRoute") } }
    /// 第一次打开时请用户挑一套模板，只问一次。
    var hasChosenKit: Bool { didSet { defaults.set(hasChosenKit, forKey: "hasChosenKit") } }
    private(set) var previousLayout: GridLayout?
    /// 「菜单栏上看不到图标」只主动说一次。
    var hasToldIconHidden: Bool { didSet { defaults.set(hasToldIconHidden, forKey: "hasToldIconHidden") } }
    /// 每天看一次有没有新版。
    var autoUpdate: Bool { didSet { defaults.set(autoUpdate, forKey: "autoUpdate") } }
    var lastUpdateCheck: Date? { didSet { defaults.set(lastUpdateCheck, forKey: "lastUpdateCheck") } }
    /// 上次打开时是哪一版，用来在更新后说一声。
    var lastVersion: String? { didSet { defaults.set(lastVersion, forKey: "lastVersion") } }
    var maxItems: Int { didSet { defaults.set(maxItems, forKey: "maxItems") } }
    var maxAgeDays: Int { didSet { defaults.set(maxAgeDays, forKey: "maxAgeDays") } }
    /// 这些应用里不弹工具条，复制的内容也不进历史。
    var excludedApps: [String] { didSet { defaults.set(excludedApps, forKey: ShareSettings.excludedKey) } }
    /// 让这台电脑上别的软件用命令 shaodai 读历史。默认关着，只能由用户在设置里打开；命令行读的是同一处设置。
    var sharesHistory: Bool { didSet { defaults.set(sharesHistory, forKey: ShareSettings.enabledKey) } }
    /// 这些应用的内容照样记，但不给别的软件看。
    var shareBlockedApps: [String] { didSet { defaults.set(shareBlockedApps, forKey: ShareSettings.blockedKey) } }
    /// 哪些网站、应用里只留小图标，或者干脆不弹。
    var popupRules: PopupRules { didSet { defaults.set(try? JSONEncoder().encode(popupRules), forKey: "popupRules") } }
    /// 工具条在各个应用里弹了几次、点了几次。
    var habits: PopupHabits { didSet { defaults.set(try? JSONEncoder().encode(habits), forKey: "popupHabits") } }
    /// 弹了很多次都没人点，就自动缩成小图标。
    var shrinksWhenIgnored: Bool { didSet { defaults.set(shrinksWhenIgnored, forKey: "shrinksWhenIgnored") } }
    /// 最近 30 天每个动作用了几次。从历史库里读来的，不另存。
    var recentUse: [String: Int] = [:]
    /// 「翻译」用系统自带的，不发给 AI。
    var translatesLocally: Bool { didSet { defaults.set(translatesLocally, forKey: "translatesLocally") } }
    /// 图片原图留几天，之后只剩缩影。0 是一进来就缩，-1 是一直留原图。
    var originalImageDays: Int { didSet { defaults.set(originalImageDays, forKey: "originalImageDays") } }
    /// 上次标注用的颜色和粗细。
    var captureInk: CaptureMark.Ink { didSet { defaults.set(captureInk.rawValue, forKey: "captureInk") } }
    var captureWeight: CaptureMark.Weight { didSet { defaults.set(captureWeight.rawValue, forKey: "captureWeight") } }
    /// 截图存到哪。没选过就跟着系统截图的位置走。
    var captureFolder: String? { didSet { defaults.set(captureFolder, forKey: "captureFolder") } }
    /// 用户说过「先用系统的」，就不再每次都问要不要开录屏授权。
    var prefersSystemCapture: Bool { didSet { defaults.set(prefersSystemCapture, forKey: "prefersSystemCapture") } }
    /// 「顺手」存的密钥不用搬了，别再问。
    var ignoresOldKeys: Bool { didSet { defaults.set(ignoresOldKeys, forKey: "ignoresOldKeys") } }
    var ai: AIConfig { didSet { defaults.set(try? JSONEncoder().encode(ai), forKey: "ai") } }
    /// 内置的和自己建的动作。扩展带来的在 `extensions` 里。
    var actions: [ActionItem] { didSet { save { try actionStore.save(actions) } } }
    var layout: GridLayout { didSet { save { try layoutStore.save(layout) } } }
    private(set) var extensions: [ActionExtension]
    private(set) var saveError: String?

    var holdKeys: Bool { didSet { defaults.set(holdKeys, forKey: "holdKeys") } }
    var holdMove: Bool { didSet { defaults.set(holdMove, forKey: "holdMove") } }
    var holdKey: HoldKey { didSet { defaults.set(holdKey.rawValue, forKey: "holdKey") } }
    var rightSwipe: Bool { didSet { defaults.set(rightSwipe, forKey: "rightSwipe") } }
    var corners: Bool { didSet { defaults.set(corners, forKey: "corners") } }
    /// 指针推到屏幕上边中间时打开小面板。菜单栏图标被系统藏起来时，这是另一个入口。
    var panelAtTop: Bool { didSet { defaults.set(panelAtTop, forKey: "panelAtTop") } }
    /// 访达的右键菜单里要不要有捎带。系统那边另有一个开关，两个都开才看得到。
    var finderMenu: Bool { didSet { defaults.set(finderMenu, forKey: "finderMenu") } }
    /// 关掉的几块，和不想看到的应用。
    var finderOff: Set<String> { didSet { defaults.set(finderOff.sorted(), forKey: "finderOff") } }
    /// 这些应用里手势整个让开，按键和右键原样交给它们。
    var gestureExcludedApps: [String] { didSet { defaults.set(gestureExcludedApps, forKey: "gestureExcludedApps") } }

    /// 虚拟机和远程桌面要把按键原样传进去。
    static let defaultGestureExcluded = [
        "com.apple.ScreenSharing", "com.microsoft.rdc.macos", "com.parallels.desktop.console", "com.vmware.fusion",
        "com.utmapp.UTM", "com.teamviewer.TeamViewer", "com.carriez.rustdesk",
    ]

    static let defaultExcluded = [
        "com.apple.Passwords", "com.apple.keychainaccess", "com.1password.1password", "com.agilebits.onepassword7",
        "com.bitwarden.desktop", "org.keepassxc.keepassxc",
    ]

    init(defaults: UserDefaults = .standard, directory: URL = AppSettings.supportDirectory) {
        self.defaults = defaults
        actionStore = ActionStore(fileURL: directory.appendingPathComponent("library.json"), legacyURL: directory.appendingPathComponent("actions.json"))
        layoutStore = LayoutStore(fileURL: directory.appendingPathComponent("layout.json"))
        extensionStore = ExtensionStore(directory: directory.appendingPathComponent("Extensions", isDirectory: true))
        holdKeys = defaults.object(forKey: "holdKeys") as? Bool ?? true
        holdMove = defaults.object(forKey: "holdMove") as? Bool ?? true
        holdKey = defaults.string(forKey: "holdKey").flatMap(HoldKey.init) ?? .leftOption
        rightSwipe = defaults.object(forKey: "rightSwipe") as? Bool ?? true
        corners = defaults.object(forKey: "corners") as? Bool ?? false
        panelAtTop = defaults.bool(forKey: "panelAtTop")
        finderMenu = defaults.object(forKey: "finderMenu") as? Bool ?? true
        finderOff = Set(defaults.stringArray(forKey: "finderOff") ?? [])
        gestureExcludedApps = defaults.stringArray(forKey: "gestureExcludedApps") ?? Self.defaultGestureExcluded
        popupEnabled = defaults.object(forKey: "popupEnabled") as? Bool ?? true
        historyEnabled = defaults.object(forKey: "historyEnabled") as? Bool ?? true
        shortcutStore = ShortcutStore(fileURL: directory.appendingPathComponent("shortcuts.json"))
        previousLayoutStore = LayoutStore(fileURL: directory.appendingPathComponent("layout.previous.json"))
        shortcuts = shortcutStore.load() ?? Self.migratedShortcuts(defaults)
        historyPlace = defaults.string(forKey: "historyPlace").flatMap(HistoryPlace.init) ?? .bottom
        recentDays = defaults.object(forKey: "recentDays") as? Int ?? 7
        keepsArchive = defaults.object(forKey: "keepsArchive") as? Bool ?? true
        aiRoute = defaults.string(forKey: "aiRoute").flatMap(AIRoute.init) ?? .card
        hasChosenKit = defaults.bool(forKey: "hasChosenKit")
        hasToldIconHidden = defaults.bool(forKey: "hasToldIconHidden")
        autoUpdate = defaults.object(forKey: "autoUpdate") as? Bool ?? true
        lastUpdateCheck = defaults.object(forKey: "lastUpdateCheck") as? Date
        lastVersion = defaults.string(forKey: "lastVersion")
        // 0.1.0 里用户自己选过的上限照旧。
        maxItems = defaults.object(forKey: "maxItems") as? Int ?? 5000
        maxAgeDays = defaults.object(forKey: "maxAgeDays") as? Int ?? 365
        excludedApps = defaults.stringArray(forKey: ShareSettings.excludedKey) ?? Self.defaultExcluded
        sharesHistory = defaults.bool(forKey: ShareSettings.enabledKey)
        shareBlockedApps = defaults.stringArray(forKey: ShareSettings.blockedKey) ?? []
        popupRules = defaults.data(forKey: "popupRules").flatMap { try? JSONDecoder().decode(PopupRules.self, from: $0) } ?? PopupRules()
        habits = defaults.data(forKey: "popupHabits").flatMap { try? JSONDecoder().decode(PopupHabits.self, from: $0) } ?? PopupHabits()
        shrinksWhenIgnored = defaults.object(forKey: "shrinksWhenIgnored") as? Bool ?? true
        translatesLocally = defaults.object(forKey: "translatesLocally") as? Bool ?? true
        originalImageDays = defaults.object(forKey: "originalImageDays") as? Int ?? 1
        captureInk = defaults.string(forKey: "captureInk").flatMap(CaptureMark.Ink.init) ?? .red
        captureWeight = (defaults.object(forKey: "captureWeight") as? Int).flatMap(CaptureMark.Weight.init) ?? .medium
        captureFolder = defaults.string(forKey: "captureFolder")
        prefersSystemCapture = defaults.bool(forKey: "prefersSystemCapture")
        ignoresOldKeys = defaults.bool(forKey: "ignoresOldKeys")
        ai = defaults.data(forKey: "ai").flatMap { try? JSONDecoder().decode(AIConfig.self, from: $0) } ?? AIConfig()
        actions = actionStore.load()
        layout = layoutStore.load()
        extensions = extensionStore.load()
        previousLayout = FileManager.default.fileExists(atPath: previousLayoutStore.fileURL.path) ? previousLayoutStore.load() : nil
    }

    /// 0.1.0 只有历史一个快捷键，从五个里选。
    private static func migratedShortcuts(_ defaults: UserDefaults) -> ShortcutBook {
        var book = ShortcutBook.standard
        switch defaults.string(forKey: "hotKey") {
        case "shiftCommandV": book.assign(KeyCombo(9, [.shift, .command]), to: "history")
        case "optionCommandV": book.assign(KeyCombo(9, [.option, .command]), to: "history")
        case "optionSpace": book.assign(KeyCombo(49, [.option]), to: "history")
        case "none": book.assign(nil, to: "history")
        default: break
        }
        return book
    }

    // MARK: 岗位模板

    func apply(_ kit: Kit, keepsEdits: Bool) {
        let next = layout.applying(kit, keepsEdits: keepsEdits)
        hasChosenKit = true
        guard next != layout else { return }
        save { try previousLayoutStore.save(layout) }
        previousLayout = layout
        layout = next
    }

    /// 撤回也能再撤回：两份对调。
    func restorePreviousLayout() {
        guard let previous = previousLayout else { return }
        save { try previousLayoutStore.save(layout) }
        previousLayout = layout
        layout = previous
    }

    var captureDirectory: URL {
        let system = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location").map { ($0 as NSString).expandingTildeInPath }
        for path in [captureFolder, system].compactMap({ $0 }) {
            var isFolder: ObjCBool = false
            if FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue { return URL(fileURLWithPath: path, isDirectory: true) }
        }
        return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
    }

    var allActions: [ActionItem] { actions + extensions.flatMap(\.items) }

    /// 动作库按用途分好的样子，设置、菜单和历史面板共用。
    var shelves: [ActionShelf] {
        let builtIn = Set(ActionItem.defaults.map(\.id)), own = Dictionary(actions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return (ActionShelf.builtIn.map { ActionShelf(title: $0.title, actions: $0.actions.compactMap { own[$0.id] }) }
            + [ActionShelf(title: "我自己建的", actions: actions.filter { !builtIn.contains($0.id) })]
            + extensions.map { ActionShelf(title: "扩展 · \($0.name)", actions: $0.items) }).filter { !$0.actions.isEmpty }
    }

    func action(_ id: String) -> ActionItem? { actions.first { $0.id == id } ?? extensions.lazy.flatMap(\.items).first { $0.id == id } }

    /// 这个动作在本机就能翻译，不用发给 AI。
    func staysLocal(_ action: ActionItem) -> Bool { translatesLocally && SystemTranslation.isAvailable && TranslationPlan.covers(action) }

    /// 工具条上摆的，和收进「更多」里的。每个动作只出现一次：先按用户自己在九宫格里摆的，剩下的按用途。
    func bar(in scope: LayoutScope = LayoutScope(), lead: String? = nil, usable: (ActionItem) -> Bool) -> (front: [ActionItem], more: [ActionShelf]) {
        // 有的动作要先试着处理一遍文字才知道能不能用，一次弹出只试一次。
        var known: [String: Bool] = [:]
        func use(_ item: ActionItem) -> Bool {
            if let answer = known[item.id] { return answer }
            let answer = usable(item)
            known[item.id] = answer
            return answer
        }
        func item(_ cell: Cell?) -> ActionItem? { if case .action(let id) = cell, let item = action(id), use(item) { item } else { nil } }
        let cells = Slot.allCases.map { layout.cell($0, in: scope).cell }
        let placed = [ActionShelf(title: "", actions: cells.compactMap { item($0) })] + cells.compactMap { cell in
            guard case .group(let id) = cell, let group = layout.group(id) else { return nil }
            return ActionShelf(title: group.title, actions: Slot.allCases.compactMap { item(group.cells[$0]) })
        }
        let all = placed + shelves.map { ActionShelf(title: $0.title, actions: $0.actions.filter(use)) }
        var listed: Set<String> = []
        let front = BarPlan.pick(from: all.flatMap(\.actions).map(\.id).filter { listed.insert($0).inserted }, counts: recentUse, lead: lead).compactMap(action)
        var seen = Set(front.map(\.id))
        let more = all.map { shelf in ActionShelf(title: shelf.title, actions: shelf.actions.filter { seen.insert($0.id).inserted }) }
        return (front, more.filter { !$0.actions.isEmpty })
    }

    /// 用户自己决定某个地方怎么弹。选了照常弹出，以后就不再自动缩小。
    func setPopup(_ style: PopupRules.Style?, for place: PopupRules.Place) {
        popupRules.set(style, for: place)
        guard case .app(let id) = place else { return }
        if style == nil { habits.stay(in: id) } else { habits.settled(in: id) }
    }

    func install(_ item: ActionExtension) { save { try extensionStore.install(item) }; extensions = extensionStore.load() }

    /// 格子里仍记着它的动作，重新装回来就恢复原位。
    func removeExtension(_ id: String) { save { try extensionStore.remove(id) }; extensions = extensionStore.load() }

    var retention: RetentionPolicy { RetentionPolicy(maxItems: maxItems, maxAgeDays: keepsArchive ? maxAgeDays : recentDays, originalImageDays: originalImageDays < 0 ? nil : originalImageDays) }

    /// 判断快捷键有没有冲突要用到的事实。
    func shortcutSituation(failed: Set<String> = [], system: Set<KeyCombo> = SystemShortcuts.enabled(),
                           installed: (String) -> Bool = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }) -> ShortcutSituation {
        let grid: [(KeyCombo, String)] = holdKeys ? layout.cells(in: LayoutScope(trigger: .key)).compactMap { slot, cell in
            let title: String? = switch cell {
            case .action(let id): action(id)?.title
            case .group(let id): layout.group(id)?.title
            case .empty: nil
            }
            return title.map { (KeyCombo(slot.keyCode, holdKey.modifiers), $0) }
        } : []
        return ShortcutSituation(book: shortcuts, names: Dictionary(allActions.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first }),
                                 installed: Set(KnownShortcut.all.flatMap(\.bundleIDs).filter(installed)),
                                 system: Dictionary(system.map { ($0, SystemShortcuts.name($0)) }, uniquingKeysWith: { first, _ in first }),
                                 grid: Dictionary(grid, uniquingKeysWith: { first, _ in first }), failed: failed)
    }

    /// 近期和存档的分界。
    var archiveEdge: Date { Date(timeIntervalSinceNow: -Double(recentDays) * 86400) }

    private func save(_ body: () throws -> Void) {
        do {
            try body()
            saveError = nil
        } catch { saveError = "没有保存成功：\(error.localizedDescription)" }
    }
}

/// 钥匙串里的一类条目。只认自己存的，不碰别的应用的。
private nonisolated struct KeychainItems: Sendable {
    let service: String

    private func query(_ account: String?) -> [CFString: Any] {
        var query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service]
        if let account { query[kSecAttrAccount] = account }
        return query
    }

    func read(_ account: String) -> String? {
        var search = query(account)
        search[kSecReturnData] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(search as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// 已有同名的就更新，写失败时旧值还在。
    func write(_ value: String, _ account: String) -> Bool {
        let values = [kSecValueData: Data(value.utf8)] as CFDictionary
        let status = SecItemUpdate(query(account) as CFDictionary, values)
        guard status == errSecItemNotFound else { return status == errSecSuccess }
        var item = query(account)
        item[kSecValueData] = Data(value.utf8)
        item[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    func delete(_ account: String) { SecItemDelete(query(account) as CFDictionary) }

    /// 只列名字和时间，不取内容。
    func list() -> [(name: String, date: Date)] {
        var search = query(nil)
        search[kSecMatchLimit] = kSecMatchLimitAll
        search[kSecReturnAttributes] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(search as CFDictionary, &result) == errSecSuccess, let items = result as? [[CFString: Any]] else { return [] }
        return items.compactMap { item in
            (item[kSecAttrAccount] as? String).map { ($0, item[kSecAttrModificationDate] as? Date ?? .distantPast) }
        }.sorted { $0.date > $1.date }
    }
}

/// API 密钥只放钥匙串，按服务商分开存。
enum Keychain {
    /// 渲染预览图时打开，避免碰真实密钥。
    static var isPreview = false
    private static let items = KeychainItems(service: "com.owen.shaodai.ai")

    static func key(for provider: AIConfig.Provider) -> String? { isPreview ? nil : items.read(provider.rawValue) }

    @discardableResult
    static func set(_ key: String, for provider: AIConfig.Provider) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty else { return items.write(trimmed, provider.rawValue) }
        items.delete(provider.rawValue)
        return true
    }
}

/// 用户用「存进钥匙串」存下来的内容。
enum SecretVault {
    struct Entry: Identifiable, Equatable {
        var name: String
        var date: Date
        var id: String { name }
    }

    private static let items = KeychainItems(service: "com.owen.shaodai.secrets")
    static var previewEntries: [Entry] = []

    static func entries() -> [Entry] { Keychain.isPreview ? previewEntries : items.list().map { Entry(name: $0.name, date: $0.date) } }
    static func contains(_ name: String) -> Bool { entries().contains { $0.name == name } }
    static func save(_ value: String, as name: String) -> Bool { !Keychain.isPreview && items.write(value, name) }
    static func delete(_ name: String) { if !Keychain.isPreview { items.delete(name) } }

    /// 取出来之前先验证是本人。
    static func read(_ name: String) async throws -> String? {
        let context = LAContext()
        guard try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "取出「\(name)」") else { return nil }
        return items.read(name)
    }
}

/// 还叫「顺手」时存的密钥。系统只让存它的应用直接读：名字列得出来，内容要用户在系统的框里输密码才给，也删不掉。
/// 所以不自动搬，在「通用」里给一个按钮，由用户自己点。
enum OldKeys {
    private nonisolated static let services = [
        (old: KeychainItems(service: "\(Relocation.oldBundleID).ai"), new: KeychainItems(service: "com.owen.shaodai.ai")),
        (old: KeychainItems(service: "\(Relocation.oldBundleID).secrets"), new: KeychainItems(service: "com.owen.shaodai.secrets")),
    ]

    /// 还没搬的有几条。只看名字。
    static func count() -> Int { Keychain.isPreview ? 2 : left().count }

    /// 一条条取，每条系统都会问一次。等用户输密码时不能占着主线程。返回还剩几条。
    @concurrent static func copy() async -> Int {
        for (old, new, name) in left() {
            guard let value = old.read(name) else { continue }
            _ = new.write(value, name)
        }
        return left().count
    }

    /// 新的里已经有同名的，以新的为准。
    private nonisolated static func left() -> [(old: KeychainItems, new: KeychainItems, name: String)] {
        services.flatMap { old, new in
            let kept = Set(new.list().map(\.name))
            return old.list().filter { !kept.contains($0.name) }.map { (old, new, $0.name) }
        }
    }
}

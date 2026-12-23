import AppKit
import FinderSync
import ShunshouCore

/// 访达右键时由系统叫起来。自己什么都不做，问顺手要菜单，再把点了哪一项告诉它。
@objc(FinderMenuExtension)
final class FinderMenuExtension: FIFinderSync {
    /// 访达会把菜单复制一份，只有 `tag` 还在，靠它认出点的是哪一项。
    private var ids: [String] = []
    private var place = FinderBridge.Request.Place.container

    nonisolated override init() {
        super.init()
        FIFinderSyncController.default().directoryURLs = [URL(fileURLWithPath: "/")]
    }

    /// 系统没有说明在哪个线程来问，两种都接得住。
    nonisolated override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        nonisolated(unsafe) var result: NSMenu?
        if Thread.isMainThread { MainActor.assumeIsolated { result = self.makeMenu(menuKind) } }
        else { DispatchQueue.main.sync { MainActor.assumeIsolated { result = self.makeMenu(menuKind) } } }
        return result
    }

    private func makeMenu(_ kind: FIMenuKind) -> NSMenu? {
        switch kind {
        case .contextualMenuForItems: place = .items
        case .contextualMenuForContainer: place = .container
        case .contextualMenuForSidebar: place = .sidebar
        default: return nil
        }
        // 顺手没开着，或没答上来：访达的菜单照原样出，不拖住它。
        guard let entries = MenuClient.menu(request()), !entries.isEmpty else { return nil }
        ids = []
        return build(entries)
    }

    private func request(picked: String? = nil) -> FinderBridge.Request {
        let finder = FIFinderSyncController.default()
        return .init(place: place, folder: finder.targetedURL()?.path, items: place == .items ? (finder.selectedItemURLs() ?? []).map(\.path) : [], picked: picked)
    }

    private func build(_ entries: [FinderBridge.Entry]) -> NSMenu {
        let menu = NSMenu()
        for entry in entries {
            let item = NSMenuItem(title: entry.title, action: entry.children.isEmpty ? #selector(pick) : nil, keyEquivalent: "")
            item.image = NSImage(systemSymbolName: entry.symbol, accessibilityDescription: nil)
            if entry.children.isEmpty {
                item.target = self
                item.tag = ids.count
                ids.append(entry.id)
            } else { item.submenu = build(entry.children) }
            menu.addItem(item)
        }
        return menu
    }

    @objc private func pick(_ sender: NSMenuItem) {
        guard ids.indices.contains(sender.tag) else { return }
        MenuClient.pick(request(picked: ids[sender.tag]))
    }
}

/// 和顺手说话。对方没开着时端口不存在，马上就知道。
enum MenuClient {
    static func menu(_ request: FinderBridge.Request) -> [FinderBridge.Entry]? {
        send(request, FinderBridge.menu, wait: 0.4).flatMap { try? JSONDecoder().decode([FinderBridge.Entry].self, from: $0) }
    }

    static func pick(_ request: FinderBridge.Request) { _ = send(request, FinderBridge.pick, wait: 0.4) }

    private static func send(_ request: FinderBridge.Request, _ id: Int32, wait: Double) -> Data? {
        guard let port = CFMessagePortCreateRemote(nil, FinderBridge.portName as CFString), let data = try? JSONEncoder().encode(request), data.count <= FinderBridge.maxBytes else { return nil }
        defer { CFMessagePortInvalidate(port) }
        var reply: Unmanaged<CFData>?
        guard CFMessagePortSendRequest(port, id, data as CFData, 0.4, wait, CFRunLoopMode.defaultMode.rawValue, &reply) == kCFMessagePortSuccess else { return nil }
        return reply?.takeRetainedValue() as Data?
    }
}

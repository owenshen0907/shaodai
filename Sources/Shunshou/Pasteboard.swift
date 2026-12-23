import AppKit
import ShunshouCore

/// macOS 15.4 起，系统可以在应用读剪贴板时弹窗询问。
enum ClipboardAccess {
    /// 「每次询问」也算不能用：否则用户每复制一次就弹一次窗。从没问过时照常读，由系统问第一次。
    static var isBlocked: Bool {
        guard #available(macOS 15.4, *) else { return false }
        return [.ask, .alwaysDeny].contains(NSPasteboard.general.accessBehavior)
    }

    static func openSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Pasteboard")!)
    }
}

/// 监听系统剪贴板。系统没有变更通知，只能比对计数，和 Maccy 等工具做法一致。
final class ClipboardMonitor {
    let pasteboard: NSPasteboard
    private var lastChange: Int
    private var timer: Timer?
    private var suspended = 0

    var isEnabled = true
    var excludedApps: Set<String> = []
    var isBlocked: () -> Bool = { ClipboardAccess.isBlocked }
    var onBlocked: () -> Void = {}
    var onCapture: ([[String: Data]], String?) -> Void = { _, _ in }

    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
        lastChange = pasteboard.changeCount
    }

    func start() {
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            // 这个定时器一直在跑，临时对象当场释放，不等主循环。
            MainActor.assumeIsolated { autoreleasepool { self?.poll() } }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// 取词会短暂借用剪贴板，这段时间的变化不是用户复制的，不能进历史。
    func suspend() { poll(); suspended += 1 }
    /// `skippingCurrent` 为 false 时，下一轮会照常记录——用户恰好在取词期间复制了东西，不能漏掉。
    func resume(skippingCurrent: Bool) {
        suspended -= 1
        if skippingCurrent { lastChange = pasteboard.changeCount }
    }

    /// 我们自己写回剪贴板后调用，避免又记一遍。
    func skipCurrent() { lastChange = pasteboard.changeCount }

    func poll() {
        guard suspended == 0, pasteboard.changeCount != lastChange else { return }
        lastChange = pasteboard.changeCount
        guard isEnabled else { return }
        let source = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        if let source, excludedApps.contains(source) { return }
        if isBlocked() { return onBlocked() }
        // 先只看类型名：带保密标记的内容连读都不读。
        guard let types = pasteboard.types, !ClipDraftBuilder.isIgnored(types: types.map(\.rawValue)) else { return }
        let items = (pasteboard.pasteboardItems ?? []).map { item -> [String: Data] in
            var result: [String: Data] = [:]
            for type in PasteType.readable where item.types.contains(.init(type)) {
                // 有 PNG 就不再读通常大得多的 TIFF。
                if type == PasteType.tiff, result[PasteType.png] != nil { continue }
                result[type] = item.data(forType: .init(type))
            }
            return result
        }
        if !items.isEmpty { onCapture(items, source) }
    }
}

enum ClipboardWriter {
    static func write(text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    /// 从钥匙串取出来的内容：打上保密标记，其他剪贴板工具看到标记就不会记录。
    static func write(secret: String, to pasteboard: NSPasteboard = .general) {
        let item = NSPasteboardItem()
        item.setString(secret, forType: .string)
        item.setString("", forType: .init("org.nspasteboard.ConcealedType"))
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
    }

    static func write(png: Data) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
    }

    static func write(_ representations: [ClipRepresentation], plainTextOnly: Bool) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects(items(representations, plainTextOnly: plainTextOnly))
    }

    static func items(_ representations: [ClipRepresentation], plainTextOnly: Bool) -> [NSPasteboardItem] {
        let kept = plainTextOnly && representations.contains { $0.type == PasteType.string }
            ? representations.filter { $0.type == PasteType.string } : representations
        return Dictionary(grouping: kept, by: \.itemIndex).sorted { $0.key < $1.key }.map { _, group in
            let item = NSPasteboardItem()
            for part in group {
                // 缩影存的是 JPEG，很多应用粘贴图片时只认 PNG。
                if part.type == PasteType.jpeg, let png = ImageCodec.png(from: part.data) { item.setData(png, forType: .png) }
                else { item.setData(part.data, forType: .init(part.type)) }
            }
            return item
        }
    }
}

/// 借用剪贴板取词，完事原样还回去——包括图片、文件和富文本。
/// 「什么时候该还、什么时候不能还」的判断改写自 SelectedTextKit（MIT，© 2024 tisfeng）。
final class ClipboardBorrower {
    private let monitor: ClipboardMonitor
    private var userCopied = false

    init(monitor: ClipboardMonitor) { self.monitor = monitor }

    /// 借用期间用户自己按了 ⌘C / ⌘X：剪贴板归用户，不能再拿旧内容盖回去。
    func userDidCopy() { userCopied = true }

    func text(after action: () async -> Bool, timeout: Duration) async -> String? {
        let pasteboard = monitor.pasteboard
        // 文件承诺类数据没法备份，宁可放弃这次取词也不能弄丢。
        if pasteboard.types?.contains(where: { $0.rawValue.contains("promised-file") }) == true { return nil }
        if monitor.isBlocked() { return nil }

        monitor.suspend()
        userCopied = false
        var restoredByUs = false
        defer { monitor.resume(skippingCurrent: restoredByUs) }
        let backup = Self.backup(pasteboard)
        let before = pasteboard.changeCount
        guard await action() else { return nil }

        var copied: String?
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if pasteboard.changeCount != before, let text = pasteboard.string(forType: .string), !text.isEmpty {
                copied = Self.isWholeLineCopy(pasteboard) ? nil : text
                break
            }
            await Self.pause(milliseconds: 8)
        }

        // 拿到的不是文字也要还：在 Keynote、Figma 里拖动图形，「拷贝」会把图形写进剪贴板。
        guard pasteboard.changeCount != before, !userCopied else { return copied }
        Self.restore(backup, to: pasteboard)
        restoredByUs = true
        return copied
    }

    /// 把密钥放上剪贴板、粘贴，再把原来的内容还回去。`paste` 返回 false 表示没能替用户粘贴，这时多留一会儿让用户自己按 ⌘V。
    func lend(secret: String, keepingFor manual: Duration = .seconds(30), paste: () async -> Bool) async {
        let pasteboard = monitor.pasteboard
        monitor.suspend()
        let backup = Self.backup(pasteboard)
        ClipboardWriter.write(secret: secret, to: pasteboard)
        let ours = pasteboard.changeCount
        monitor.resume(skippingCurrent: true)
        // 对方收到按键之后才来读剪贴板，得留够时间。
        let wait: Duration = await paste() ? .milliseconds(800) : manual
        try? await Task.sleep(for: wait)
        // 这期间用户复制了别的，就不动。
        guard pasteboard.changeCount == ours else { return }
        Self.restore(backup, to: pasteboard)
        monitor.skipCurrent()
    }

    private static func backup(_ pasteboard: NSPasteboard) -> [[(NSPasteboard.PasteboardType, Data)]] {
        (pasteboard.pasteboardItems ?? []).map { item in item.types.compactMap { type in item.data(forType: type).map { (type, $0) } } }
    }

    private static func restore(_ backup: [[(NSPasteboard.PasteboardType, Data)]], to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        let items = backup.filter { !$0.isEmpty }.map { parts in
            let item = NSPasteboardItem()
            for (type, data) in parts { item.setData(data, forType: type) }
            return item
        }
        if !items.isEmpty { pasteboard.writeObjects(items) }
    }

    /// VS Code 系编辑器没选中内容时，「拷贝」会复制整行，并在附加数据里注明。这不是用户选中的字。
    private static func isWholeLineCopy(_ pasteboard: NSPasteboard) -> Bool {
        guard let data = pasteboard.data(forType: .init("org.chromium.web-custom-data")),
              let mark = "\"isFromEmptySelection\":true".data(using: .utf16LittleEndian) else { return false }
        return data.range(of: mark) != nil
    }

    /// 不随任务取消而提前返回：复制已经发出去了，必须等到它落地才能把原内容还回去。
    private static func pause(milliseconds: Int) async {
        await withCheckedContinuation { done in
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(milliseconds)) { done.resume() }
        }
    }
}

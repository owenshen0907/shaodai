import AppKit
import FinderSync
import ShaodaiCore

/// 替访达里的扩展拿主意：摆哪些菜单、点了以后做什么。扩展在沙盒里，什么都做不了，只负责传话。
///
/// 系统消息端口分不清来的是谁，本机上别的程序也能发。所以只接受菜单里真摆出来的那几个固定编号，
/// 不接受任何命令或网址；能做的都是另存、打开、拷贝这类不会毁掉东西的事。
final class FinderMenuHost {
    private let settings: AppSettings
    private let toast: Toast
    private var port: CFMessagePort?
    private var source: CFRunLoopSource?
    /// 系统动作和认字的结果交给应用里现成的出口。
    var runAction: (String) -> Void = { _ in }
    /// 查一遍装了哪些应用要十几毫秒，右键菜单等不起，隔一会儿才重查。
    private var openers: (at: Date, list: [FinderOpener])?

    init(settings: AppSettings, toast: Toast) {
        self.settings = settings
        self.toast = toast
    }

    // MARK: 开关

    /// 扩展有没有在系统里打开。这个开关只能由用户自己拨。
    static var isExtensionEnabled: Bool { FIFinderSyncController.isExtensionEnabled }
    static func openExtensionSettings() { FIFinderSyncController.showExtensionManagementInterface() }

    var isRunning: Bool { port != nil }

    /// 关着时不留端口，扩展问不到，访达菜单里就什么都没有。
    func apply() { settings.finderMenu ? start() : stop() }

    func start(name: String = FinderBridge.portName) {
        guard port == nil else { return }
        var context = CFMessagePortContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        port = CFMessagePortCreateLocal(nil, name as CFString, { _, id, data, info in
            guard let info, let data = data as Data?, data.count <= FinderBridge.maxBytes else { return nil }
            // 端口挂在主线程的运行循环上，回调一定在主线程。
            let reply = MainActor.assumeIsolated { Unmanaged<FinderMenuHost>.fromOpaque(info).takeUnretainedValue().answer(id, data) }
            return reply.map { Unmanaged.passRetained($0 as CFData) }
        }, &context, nil)
        guard let port else { return }
        source = CFMessagePortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        _ = installed()
    }

    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let port { CFMessagePortInvalidate(port) }
        port = nil
        source = nil
    }

    func answer(_ id: Int32, _ data: Data) -> Data? {
        guard let request = try? JSONDecoder().decode(FinderBridge.Request.self, from: data) else { return nil }
        let menu = menu
        switch id {
        case FinderBridge.menu: return try? JSONEncoder().encode(menu.entries(for: request))
        case FinderBridge.pick:
            guard menu.allows(request), let picked = request.picked else { return nil }
            // 先答话，访达才好把菜单收走。
            Task { await perform(picked, request) }
            return Data()
        default: return nil
        }
    }

    // MARK: 菜单

    private var menu: FinderMenu {
        FinderMenu(features: Set(FinderMenu.Feature.allCases.filter { !settings.finderOff.contains($0.rawValue) }), openers: installed().filter { !settings.finderOff.contains($0.id) })
    }

    func installed() -> [FinderOpener] {
        if let openers, openers.at.timeIntervalSinceNow > -60 { return openers.list }
        let list = FinderOpener.known.filter { opener in
            if opener.kind == .assistant { return link(opener, folder: "/") != nil }
            return NSWorkspace.shared.urlForApplication(withBundleIdentifier: opener.id) != nil
        }
        openers = (Date(), list)
        return list
    }

    /// 编程助手靠动作库里的链接打开，把文件夹带过去。没装就没有应用认这个链接。
    private func link(_ opener: FinderOpener, folder: String) -> URL? {
        guard let action = settings.action(opener.id) ?? ActionItem.defaults.first(where: { $0.id == opener.id }), action.kind == .url,
              case .ready(let url) = URLTemplate.expand(action.template, text: "", folder: folder), NSWorkspace.shared.urlForApplication(toOpen: url) != nil else { return nil }
        return url
    }

    // MARK: 执行

    private func perform(_ picked: String, _ request: FinderBridge.Request) async {
        let parts = picked.split(separator: ":", maxSplits: 1).map(String.init), value = parts.count > 1 ? parts[1] : ""
        switch parts[0] {
        case "new": if let kind = NewFileKind(rawValue: value), let folder = request.folder { await create(kind, in: folder) }
        case "open": if let opener = FinderOpener.known.first(where: { $0.id == value }) { await open(request.targets, with: opener) }
        case "path":
            ClipboardWriter.write(text: request.targets.joined(separator: "\n"))
            toast.show(request.targets.count > 1 ? "已拷贝 \(request.targets.count) 个路径" : "已拷贝路径")
        case "name":
            ClipboardWriter.write(text: request.items.map { ($0 as NSString).lastPathComponent }.joined(separator: "\n"))
            toast.show("已拷贝文件名")
        case "image": value == "text" ? await recognise(request.items) : await convert(request.items, value)
        case "hidden":
            // 菜单收起来以后访达才收得到按键。
            try? await Task.sleep(for: .milliseconds(200))
            guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder" else { return toast.show("请先点一下访达，再按 ⇧⌘.") }
            Keyboard.send(KeyCombo(47, [.shift, .command]))
        case "system": if let action = SystemAction(rawValue: value) { runAction(action.id) }
        default: break
        }
    }

    private func create(_ kind: NewFileKind, in folder: String) async {
        let template = kind.needsTemplate ? Self.template(kind) : nil
        guard !kind.needsTemplate || template != nil else { return toast.show("没有找到空白的\(kind.title)，请重新安装「捎带」") }
        do { reveal([try await Self.write(template.map { try Data(contentsOf: $0) } ?? Data(), name: "未命名", type: kind.rawValue, in: URL(fileURLWithPath: folder))]) } catch { toast.show("没有建成：\(error.localizedDescription)", seconds: 4) }
    }

    static func template(_ kind: NewFileKind) -> URL? { Bundle.main.url(forResource: "blank", withExtension: kind.rawValue, subdirectory: "Templates") }

    /// 不覆盖：同名的在后面加数字，真撞上了就再换一个。
    @concurrent static func write(_ data: Data, name: String, type: String, in folder: URL) async throws -> URL {
        for _ in 0..<5 {
            let file = FreeName.url(in: folder, name: name, type: type)
            do {
                try data.write(to: file, options: .withoutOverwriting)
                return file
            } catch CocoaError.fileWriteFileExists { continue }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    /// 在访达里选中，接着按回车就能改名。桌面上的不用：那样会多开一个窗口。
    private func reveal(_ files: [URL]) {
        guard let first = files.first else { return }
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        if first.deletingLastPathComponent().standardizedFileURL == desktop?.standardizedFileURL { toast.show("已放到桌面：\(first.lastPathComponent)") } else { NSWorkspace.shared.activateFileViewerSelecting(files) }
    }

    private func open(_ paths: [String], with opener: FinderOpener) async {
        let urls = paths.map { URL(fileURLWithPath: $0) }
        /// 终端和助手只认文件夹：选中的是文件，就用它所在的那个。
        let folders = urls.map { (try? $0.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])).map { $0.isDirectory == true && $0.isPackage != true } == true ? $0 : $0.deletingLastPathComponent() }
            .reduce(into: [URL]()) { if !$0.contains($1) { $0.append($1) } }
        if opener.kind == .assistant {
            guard let folder = folders.first, let link = link(opener, folder: folder.path) else { return toast.show("没有打开「\(opener.title)」") }
            NSWorkspace.shared.open(link)
            return
        }
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: opener.id) else { return toast.show("这台 Mac 没有装「\(opener.title)」") }
        do { _ = try await NSWorkspace.shared.open(opener.kind == .terminal ? folders : urls, withApplicationAt: app, configuration: .init()) } catch { toast.show("没有打开「\(opener.title)」：\(error.localizedDescription)", seconds: 4) }
    }

    private func recognise(_ paths: [String]) async {
        toast.show("正在认字…", seconds: 10)
        var texts: [String] = []
        for path in paths.prefix(20) {
            if let data = try? Data(contentsOf: URL(fileURLWithPath: path)), let text = try? await TextRecogniser.text(in: data), !text.isEmpty { texts.append(text) }
        }
        guard !texts.isEmpty else { return toast.show("图片里没有认出文字") }
        ClipboardWriter.write(text: texts.joined(separator: "\n\n"))
        toast.show("已拷贝认出的文字")
    }

    private func convert(_ paths: [String], _ value: String) async {
        guard let job = ImageFile.Job(rawValue: value) else { return }
        if paths.count > 3 { toast.show("正在处理 \(paths.count) 张图片…", seconds: 30) }
        var done: [URL] = [], problem: String?
        for path in paths {
            do { done.append(try await Self.convert(URL(fileURLWithPath: path), job)) } catch { problem = error.localizedDescription }
        }
        if done.count < paths.count { toast.show("有 \(paths.count - done.count) 张没有处理成：\(problem ?? "")", seconds: 4) } else if paths.count > 3 { toast.show("处理好了") }
        reveal(done)
    }

    @concurrent static func convert(_ file: URL, _ job: ImageFile.Job) async throws -> URL {
        guard let result = ImageFile.run(job, on: file) else { throw CocoaError(.fileReadCorruptFile) }
        return try await write(result.data, name: result.name, type: result.type, in: file.deletingLastPathComponent())
    }
}

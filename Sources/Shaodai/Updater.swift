import AppKit
import ShaodaiCore

/// 在线升级：看更新说明 → 下载安装包 → 验签名 → 用户点头后替换自己并重新打开。
///
/// 信任只来自开发者签名。安装包（DMG）先验签名再打开，里面的应用还要满足“和正在运行的这一份是同一个身份”，
/// 所以更新地址被人改掉，也只会更新失败，装不进别人的东西。
@Observable
final class Updater {
    enum State: Equatable {
        case idle, checking, current, installing
        case downloading(UpdateManifest)
        case ready(UpdateManifest)
        case needsSystem(String)
        case failed(UpdateProblem)
    }

    private(set) var state = State.idle
    let version: AppVersion
    let versionText: String
    private let feed: URL?
    private let settings: AppSettings?
    private let bundle: URL
    @ObservationIgnored private var timer: Task<Void, Never>?
    /// 下载和取出新版用的临时文件夹，和应用在同一个磁盘上。没删成就还记着。
    @ObservationIgnored private(set) var folder: URL?
    @ObservationIgnored private var fetching: Task<URL, any Error>?
    /// 验过的新版本，在 `folder` 里。
    @ObservationIgnored private var staged: URL?
    /// 自动检查时发现新版，且已经下好。
    @ObservationIgnored var onReady: (UpdateManifest) -> Void = { _ in }

    init(settings: AppSettings?, bundle: Bundle = .main) {
        self.settings = settings
        self.bundle = bundle.bundleURL
        versionText = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        version = AppVersion(versionText, build: (bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String).flatMap(Int.init) ?? 0) ?? AppVersion("0")!
        let url = (bundle.object(forInfoDictionaryKey: "ShaodaiUpdateFeed") as? String).flatMap(URL.init(string:))
        // 临时签名的开发版认不出“同一个身份”，干脆不更新。
        feed = url.flatMap { UpdateFeed.isAllowed($0) && UpdatePackage.team != nil ? $0 : nil }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
    }

    /// 预览图用固定状态。
    init(preview state: State, version: String) {
        self.state = state
        settings = nil
        bundle = Bundle.main.bundleURL
        versionText = version
        self.version = AppVersion(version) ?? AppVersion("0")!
        feed = URL(string: "https://example.com/latest.json")
    }

    var canUpdate: Bool { feed != nil }
    var isBusy: Bool { switch state { case .checking, .downloading, .installing: true; default: false } }
    var ready: UpdateManifest? { if case .ready(let manifest) = state { manifest } else { nil } }

    /// 开着就每小时醒一次，满一天才真的去看。
    func start() {
        guard canUpdate, timer == nil else { return }
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            while !Task.isCancelled {
                guard let self else { return }
                if let settings, settings.autoUpdate, ready == nil, !isBusy, UpdateFeed.isDue(last: settings.lastUpdateCheck) {
                    await check()
                    if let ready { onReady(ready) }
                    // 自动检查没成功不打扰，下次再试。
                    if case .failed = state { state = .idle }
                }
                try? await Task.sleep(for: .seconds(3600), tolerance: .seconds(600))
            }
        }
    }

    func check() async {
        guard !isBusy, ready == nil else { return }
        guard let feed else { state = .failed(.noFeed); return }
        state = .checking
        do {
            let manifest = try await Self.manifest(at: feed)
            switch UpdateFeed.decide(manifest, current: version, system: ProcessInfo.processInfo.operatingSystemVersion) {
            // 有新版时不记：没装就退出的话，下次打开要能马上再看到。
            case .current: state = .current; settings?.lastUpdateCheck = Date()
            case .needsSystem(let system): state = .needsSystem(system); settings?.lastUpdateCheck = Date()
            case .available:
                try UpdatePackage.checkPlace(bundle)
                state = .downloading(manifest)
                let folder = try UpdatePackage.makeFolder(for: bundle)
                self.folder = folder
                let fetching = Task { try await UpdatePackage.fetch(manifest, from: UpdateFeed.packageURL(manifest, feed: feed), into: folder) }
                self.fetching = fetching
                staged = try await fetching.value
                state = .ready(manifest)
            }
        } catch {
            state = .failed(UpdateProblem(error))
            discard()
        }
    }

    /// 换成新版并重新打开。`arguments` 只给演练用。
    func install(arguments: [String] = []) async {
        guard let manifest = ready, let staged else { return }
        state = .installing
        do {
            try await UpdatePackage.install(staged, manifest, over: bundle)
            try UpdatePackage.reopen(bundle, arguments: arguments)
            Self.quit()
        } catch {
            // 临时目录可能被系统清掉了，重新检查一次就会重新下载。
            state = .failed(error as? UpdateProblem ?? .cannotReplace)
            discard()
        }
    }

    /// 在 `Task` 里要这样退出。直接调 `terminate` 会占住主队列，退出前要等日历写完的话，等的那段永远轮不到，应用就卡住了。
    static func quit() {
        RunLoop.main.perform(inModes: [.common]) {
            MainActor.assumeIsolated {
                // 开着小窗时系统会拒绝退出。
                for window in NSApp.windows { window.sheets.forEach(window.endSheet) }
                NSApp.terminate(nil)
            }
        }
    }

    /// 丢掉下载的东西。正在替换时不能动：删到一半的应用可能被换上去。
    private func discard() {
        guard state != .installing, let folder else { return }
        staged = nil
        do { try FileManager.default.removeItem(at: folder); self.folder = nil } catch {}
    }

    /// 要退出了。没装的下次打开会重新下，这次的不留。正在取的先叫停，等它推出安装盘。
    private func stop() {
        fetching?.cancel()
        UpdatePackage.waitForFetch()
        discard()
    }

    private static func manifest(at feed: URL) async throws -> UpdateManifest {
        var request = URLRequest(url: feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("Shaodai", forHTTPHeaderField: "User-Agent")
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return try UpdateFeed.parse(data)
        case 403, 404: throw UpdateProblem.emptyFeed
        default: throw UpdateProblem.offline
        }
    }
}

/// 碰文件和签名的部分，都不在主线程跑。
nonisolated enum UpdatePackage {
    /// 正在运行的这一份是哪个开发者团队签的；临时签名没有。
    static let team: String? = {
        guard let code = ownCode() else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }()

    /// 从安装盘或下载目录里直接打开时，系统会把应用放在只读的临时位置，换不了。
    static func checkPlace(_ bundle: URL) throws(UpdateProblem) {
        guard bundle.pathExtension == "app", !bundle.path.contains("/AppTranslocation/"), !bundle.path.hasPrefix("/Volumes/") else { throw .notInstalled }
        guard FileManager.default.isWritableFile(atPath: bundle.deletingLastPathComponent().path), FileManager.default.isWritableFile(atPath: bundle.path) else { throw .cannotReplace }
    }

    static func makeFolder(for bundle: URL) throws -> URL {
        try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: bundle, create: true)
    }

    /// 正在取的。hdiutil 和 ditto 是另外的进程，应用先退出的话，安装盘会一直挂着。
    private static let fetches = DispatchGroup()
    static func waitForFetch() { _ = fetches.wait(timeout: .now() + 10) }

    /// 下载、验签名、取出应用，返回验过的新应用。文件都放在 `folder` 里，没做成时由调用的一方删。
    @concurrent static func fetch(_ manifest: UpdateManifest, from url: URL, into folder: URL) async throws -> URL {
        fetches.enter()
        defer { fetches.leave() }
        let files = FileManager.default
        let image = folder.appendingPathComponent("update.dmg")
        guard try await download(url, to: image, limit: manifest.bytes) == 200, try UpdateFeed.matches(image, manifest) else { throw UpdateProblem.badDownload }

        // 先验安装包的签名，再打开它。
        guard let team else { throw UpdateProblem.noFeed }
        try check(image, "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = \"\(team)\"")
        try Task.checkCancellation()
        // 不能挂在系统的临时目录里：那里的安装盘要「完全磁盘访问」才读得到，正常打开的应用会被拒绝。
        let app = folder.appendingPathComponent("new.app")
        let mount = try files.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "Shaodai").appendingPathComponent("update-\(UUID().uuidString)")
        try files.createDirectory(at: mount, withIntermediateDirectories: true)
        // rmdir 只删空目录：万一没推出成功，也不会碰到安装盘里的东西。
        defer { rmdir(mount.path) }
        guard run("/usr/bin/hdiutil", ["attach", image.path, "-nobrowse", "-noautoopen", "-readonly", "-mountpoint", mount.path]) else { throw UpdateProblem.badPackage }
        defer { if !run("/usr/bin/hdiutil", ["detach", mount.path]) { _ = run("/usr/bin/hdiutil", ["detach", mount.path, "-force"]) } }
        try Task.checkCancellation()
        let apps = try files.contentsOfDirectory(at: mount, includingPropertiesForKeys: [.isSymbolicLinkKey]).filter {
            $0.pathExtension == "app" && (try? $0.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false
        }
        guard apps.count == 1, run("/usr/bin/ditto", [apps[0].path, app.path]) else { throw UpdateProblem.badPackage }
        try verify(app, manifest)
        try? files.removeItem(at: image)
        return app
    }

    /// 边收边写进 `file`，返回状态码。比 `limit` 多就停，不管服务器说有多大。
    /// 不用 `URLSession.download`：它中途断开或应用退出时，会把下了一半的文件留在系统临时目录里。
    private static func download(_ url: URL, to file: URL, limit: Int) async throws -> Int? {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.setValue("Shaodai", forHTTPHeaderField: "User-Agent")
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode, status == 200 else { return (response as? HTTPURLResponse)?.statusCode }
        try Data().write(to: file)
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        var chunk = Data(), total = 0
        for try await byte in bytes {
            chunk.append(byte)
            total += 1
            if total > limit { break }
            if chunk.count == 1 << 16 { try handle.write(contentsOf: chunk); chunk.removeAll(keepingCapacity: true) }
        }
        try handle.write(contentsOf: chunk)
        return status
    }

    /// 装之前再验一遍：从下好到用户点头，中间可能隔了几天。
    @concurrent static func install(_ app: URL, _ manifest: UpdateManifest, over bundle: URL) async throws {
        try checkPlace(bundle)
        guard FileManager.default.fileExists(atPath: app.path) else { throw UpdateProblem.badDownload }
        try verify(app, manifest)
        do { _ = try FileManager.default.replaceItemAt(bundle, withItemAt: app) } catch { throw UpdateProblem.cannotReplace }
        try? FileManager.default.removeItem(at: app.deletingLastPathComponent())
    }

    /// 等这一份退干净了再打开新的，否则新的会发现“已经开着一份”就退出。
    static func reopen(_ bundle: URL, arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", #"while /bin/kill -0 "$1" 2>/dev/null; do /bin/sleep 0.2; done; app="$2"; shift 2; exec /usr/bin/open -n "$app" --args "$@""#,
                             "sh", String(ProcessInfo.processInfo.processIdentifier), bundle.path] + arguments
        try process.run()
    }

    /// 和正在运行的这一份是同一个身份、没被改过，而且就是说明里写的那一版。
    private static func verify(_ app: URL, _ manifest: UpdateManifest) throws(UpdateProblem) {
        var requirement: SecRequirement?
        guard let own = ownCode(), SecCodeCopyDesignatedRequirement(own, [], &requirement) == errSecSuccess, let requirement else { throw .noFeed }
        try check(app, requirement)
        let plist = try? PropertyListSerialization.propertyList(from: Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")), format: nil) as? [String: Any]
        guard let plist, plist["CFBundleShortVersionString"] as? String == manifest.version, plist["CFBundleVersion"] as? String == String(manifest.build) else { throw .wrongVersion }
    }

    private static func check(_ file: URL, _ text: String) throws(UpdateProblem) {
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement else { throw .wrongSigner }
        try check(file, requirement)
    }

    private static func check(_ file: URL, _ requirement: SecRequirement) throws(UpdateProblem) {
        var code: SecStaticCode?
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        guard SecStaticCodeCreateWithPath(file as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess else { throw .wrongSigner }
    }

    /// 正在运行的这一份是不是演练副本：签名里封着的更新地址在本机。
    /// 要让系统核对运行中的程序。`Bundle.main` 跟着启动路径走，磁盘上的包运行中也能被换掉，看它们都会被骗。
    static var isDrillCopy: Bool {
        var running: SecCode?, requirement: SecRequirement?
        guard SecCodeCopySelf([], &running) == errSecSuccess, let running,
              SecRequirementCreateWithString(#"info[ShaodaiUpdateFeed] = "http://127.0.0.1:"*"# as CFString, [], &requirement) == errSecSuccess, let requirement else { return false }
        return SecCodeCheckValidity(running, [], requirement) == errSecSuccess
    }

    private static func ownCode() -> SecStaticCode? {
        var running: SecCode?, code: SecStaticCode?
        guard SecCodeCopySelf([], &running) == errSecSuccess, let running, SecCodeCopyStaticCode(running, [], &code) == errSecSuccess else { return nil }
        return code
    }

    private static func run(_ tool: String, _ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}

/// 开发用：`捎带.app/Contents/MacOS/Shaodai --update-drill <文件>`，把检查、下载、验签、替换、重新打开真的走一遍。
/// 只动它自己那一份应用，不开界面，不读历史和设置。新的那一份打开后把版本写进文件就退出。
///
/// 只有更新地址在本机的演练副本才认这两个开关，正式包什么都不做就退出：要是也认，别的程序就能借它的授权写文件。
enum UpdateDrill {
    static func run() {
        guard let done = file(after: "--update-drill") else { return Updater.quit() }
        Task {
            let updater = Updater(settings: nil)
            print("现在是 \(updater.versionText)（\(updater.version.build)）")
            await updater.check()
            guard let ready = updater.ready else {
                if case .failed(let problem) = updater.state { print("停下：\(problem)") } else { print("停下：\(updater.state)") }
                if let folder = updater.folder { print("没有删掉：\(folder.path)") }
                return Updater.quit()
            }
            print("下好并验过：\(ready.version)（\(ready.build)）")
            // 当作设置窗口上正开着小窗。两个窗口都是透明的。
            let sheet = NSWindow()
            for window in [window, sheet] { window.alphaValue = 0 }
            window.beginSheet(sheet) { _ in }
            await updater.install(arguments: ["--update-drill-done", done])
            if case .failed(let problem) = updater.state { print("停下：\(problem)"); Updater.quit() }
        }
    }

    private static let window = NSWindow()

    static func finish() {
        if let done = file(after: "--update-drill-done") {
            let updater = Updater(settings: nil)
            // 已有的文件不覆盖。
            try? Data("\(updater.versionText) (\(updater.version.build))\n".utf8).write(to: URL(fileURLWithPath: done), options: .withoutOverwriting)
        }
        NSApp.terminate(nil)
    }

    private static func file(after flag: String) -> String? {
        guard UpdatePackage.isDrillCopy else { print("只有更新地址在本机的演练副本才能演练"); return nil }
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }
}

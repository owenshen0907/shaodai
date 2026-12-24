import AppKit
import ShaodaiCore

/// 应用原来叫「顺手」。第一次以「捎带」打开时，把旧的历史和设置接过来。
/// 系统授权、登录时启动和访达扩展认的是应用标识，搬不了，要用户重新打开。
enum OldApp {
    /// 这次打开刚搬过，用来说一声。
    private(set) static var didMove = false

    private static let old = AppSettings.supportDirectory.deletingLastPathComponent().appendingPathComponent(Relocation.oldFolder, isDirectory: true)

    /// 自检用：旧的读不读得到，只报条数。
    static func report() -> String {
        guard Relocation.isNeeded(from: old, to: AppSettings.supportDirectory) else { return "不用搬" }
        let settings = UserDefaults.standard.persistentDomain(forName: Relocation.oldBundleID)?.count ?? 0
        do { return "历史 \(try ClipStore.count(in: old)) 条，设置 \(settings) 项，密钥 \(OldKeys.count()) 条" } catch { return "历史读不到，设置 \(settings) 项" }
    }

    /// 必须在读设置之前调用。
    static func takeOver() {
        // 两份同时开着会重复弹窗、重复记录，也会抢同一个快捷键。
        quit()
        let new = AppSettings.supportDirectory
        while Relocation.isNeeded(from: old, to: new) {
            do {
                // 目录改名到位才算搬完，所以放最后；前面失败了可以重来。
                copySettings()
                try Relocation.copy(from: old, to: new)
                didMove = true
            } catch {
                switch ask(error) {
                case .alertFirstButtonReturn: continue
                case .alertSecondButtonReturn: return
                default: exit(0)
                }
            }
        }
    }

    private static func quit() {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: Relocation.oldBundleID)
        guard !running.isEmpty else { return }
        running.forEach { $0.terminate() }
        let deadline = Date(timeIntervalSinceNow: 5)
        while running.contains(where: { !$0.isTerminated }), Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1)) }
    }

    private static func copySettings() {
        let defaults = UserDefaults.standard
        guard let old = defaults.persistentDomain(forName: Relocation.oldBundleID) else { return }
        let new = Bundle.main.bundleIdentifier.flatMap(defaults.persistentDomain) ?? [:]
        for (key, value) in Relocation.settings(from: old, keeping: new) { defaults.set(value, forKey: key) }
    }

    private static func ask(_ error: Error) -> NSApplication.ModalResponse {
        let alert = NSAlert()
        alert.messageText = "没有把「顺手」的历史和设置搬过来"
        alert.informativeText = "\((error as? StoreError)?.description ?? error.localizedDescription)\n\n旧的都还在，没有动。从头开始的话，以后不会再自动搬。"
        for title in ["再试一次", "从头开始", "退出"] { alert.addButton(withTitle: title) }
        NSApp.activate()
        return alert.runModal()
    }
}

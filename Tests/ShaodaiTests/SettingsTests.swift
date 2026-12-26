import AppKit
import Foundation
import ShaodaiCore
import Testing
@testable import Shaodai

/// 用独立的设置域和临时目录，不碰真实设置。
@Suite struct SettingsTests {
    private func make(_ values: [String: Any] = [:], _ body: (UserDefaults, URL) throws -> Void) rethrows {
        let name = "shaodai-test-\(UUID().uuidString)", defaults = UserDefaults(suiteName: name)!
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        defer { defaults.removePersistentDomain(forName: name); try? FileManager.default.removeItem(at: directory) }
        for (key, value) in values { defaults.set(value, forKey: key) }
        try body(defaults, directory)
    }

    /// 写死的值要和系统里的一样。以前的系统没有这两个，不用比。
    @Test func accessValuesMatchTheSystem() throws {
        guard #available(macOS 27.3, *) else { return }
        func system(_ name: String) throws -> String {
            let found = try #require(dlsym(UnsafeMutableRawPointer(bitPattern: -2), name), "系统里没有 \(name)")
            return found.assumingMemoryBound(to: Unmanaged<CFString>.self).pointee.takeUnretainedValue() as String
        }
        #expect(try system("kAXTrustedCheckOptionTargetBundleIdentifier") == Access.targetKey)
        #expect(try system("kAXTrustedCheckTargetAllApplications") == Access.allApps)
    }

    @Test func windowIsExactlyAsTallAsItsContent() {
        _ = NSApplication.shared
        make { defaults, directory in
            let status = PermissionStatus()
            status.isPreview = true
            let view = SettingsView(settings: AppSettings(defaults: defaults, directory: directory), permission: status, usage: { .init() }, clearHistory: {}, updater: Updater(preview: .current, version: "0"), page: .general)
            let window = SettingsView.window()
            SettingsView.show(view, in: window)
            window.setFrameOrigin(CGPoint(x: -5000, y: -5000))
            window.orderBack(nil)
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            #expect(window.contentView?.frame.size == SettingsView.size && window.frame.size == SettingsView.size, "多出来的就是窗口底下那条灰边")
            window.orderOut(nil)
            window.contentView = nil
        }
    }

    @Test func oldHotKeyChoiceIsKept() {
        make(["hotKey": "optionSpace", "maxItems": 500, "maxAgeDays": 30]) { defaults, directory in
            let settings = AppSettings(defaults: defaults, directory: directory)
            #expect(settings.shortcuts.combo(for: "history") == KeyCombo(49, [.option]))
            #expect(settings.retention == RetentionPolicy(maxItems: 500, maxAgeDays: 30, originalImageDays: 1), "用户以前选的上限照旧")
        }
        make(["hotKey": "none"]) { #expect(AppSettings(defaults: $0, directory: $1).shortcuts.combo(for: "history") == nil) }
        make { #expect(AppSettings(defaults: $0, directory: $1).shortcuts == .standard) }
    }

    /// 应用写的开关和名单，命令行要读得出来；没动过就是关着。
    @Test func commandLineReadsTheSameSwitchAndLists() {
        make { defaults, directory in
            func read() -> ShareSettings { ShareSettings { defaults.object(forKey: $0) } }
            let settings = AppSettings(defaults: defaults, directory: directory)
            #expect(!settings.sharesHistory && settings.shareBlockedApps.isEmpty && !read().isEnabled)
            settings.sharesHistory = true
            settings.shareBlockedApps = ["com.example.workchat"]
            settings.excludedApps = ["com.example.old"]
            #expect(read() == ShareSettings(isEnabled: true, blockedApps: ["com.example.workchat", "com.example.old"]))
            let again = AppSettings(defaults: defaults, directory: directory)
            #expect(again.sharesHistory && again.shareBlockedApps == ["com.example.workchat"])
            settings.sharesHistory = false
            #expect(!read().isEnabled)
        }
        #expect(Bundle.main.bundleIdentifier != ShareSettings.domain, "测试不会写到真实设置里")
    }

    @Test func linkCommandPointsAtTheHelper() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("shaodai-link-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let helper = home.appendingPathComponent("It's 捎带.app/Contents/Helpers/shaodai"), folder = home.appendingPathComponent(".local/bin")
        for item in [helper.deletingLastPathComponent(), folder] { try FileManager.default.createDirectory(at: item, withIntermediateDirectories: true) }
        try Data().write(to: helper)
        #expect(CommandLink.existing(home: home, helper: helper) == nil)
        // 真的用 shell 跑一遍拷贝出来的那句，只是换了用户目录。
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/zsh")
        shell.arguments = ["-fc", CommandLink.script(for: helper)]
        shell.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
        try shell.run()
        shell.waitUntilExit()
        #expect(shell.terminationStatus == 0 && CommandLink.existing(home: home, helper: helper)?.hasSuffix(".local/bin/shaodai") == true)
    }

    @Test func withoutArchiveOldClipsExpireAfterTheRecentDays() {
        make { defaults, directory in
            let settings = AppSettings(defaults: defaults, directory: directory)
            #expect(settings.recentDays == 7 && settings.retention.maxAgeDays == 365)
            settings.keepsArchive = false
            #expect(settings.retention.maxAgeDays == 7)
        }
    }

    @Test func switchingKitsCanBeUndoneEvenAfterRestart() {
        make { defaults, directory in
            let settings = AppSettings(defaults: defaults, directory: directory)
            settings.layout.set(.action("translate"), at: .w, in: LayoutScope())
            let mine = settings.layout
            settings.apply(Kit.find("developer")!, keepsEdits: true)
            #expect(settings.layout.kit == "developer" && settings.hasChosenKit)
            #expect(settings.layout.base[.w] == .action("translate"), "改过的格子要留着")
            let reopened = AppSettings(defaults: defaults, directory: directory)
            reopened.restorePreviousLayout()
            #expect(reopened.layout == mine)
            reopened.restorePreviousLayout()
            #expect(reopened.layout.kit == "developer")
        }
    }

    @Test func everyActionIsOnExactlyOneShelf() {
        make { defaults, directory in
            let ids = AppSettings(defaults: defaults, directory: directory).shelves.flatMap(\.actions).map(\.id)
            #expect(Set(ids).count == ids.count && Set(ids) == Set(ActionItem.defaults.map(\.id)))
        }
    }

    @Test func barKeepsTheUsualThreeAndPutsTheRestInMore() {
        make { defaults, directory in
            let settings = AppSettings(defaults: defaults, directory: directory)
            let fresh = settings.bar { _ in true }
            #expect(fresh.front.map(\.id) == ["copy", "translate", "search"], "刚装好就这三个")
            let ids = (fresh.front + fresh.more.flatMap(\.actions)).map(\.id)
            #expect(Set(ids).count == ids.count, "一个动作只出现一次")
            #expect(Set(ids) == Set(settings.shelves.flatMap(\.actions).map(\.id)).union(ids), "没有哪个动作找不到")
            #expect(fresh.more.filter { $0.title.isEmpty }.count <= 1 && !fresh.more.contains { $0.actions.isEmpty })

            settings.recentUse = ["polish": 9, "copy": 4]
            let used = settings.bar { _ in true }
            #expect(used.front.first?.id == "polish" && used.front.count <= BarPlan.limit)
            #expect(!used.more.flatMap(\.actions).contains { $0.id == "polish" })
            #expect(!settings.bar { $0.id != "polish" }.front.contains { $0.id == "polish" }, "现在用不了的不摆")
        }
    }

    @Test func barTriesEachActionOnlyOnce() {
        make { defaults, directory in
            let settings = AppSettings(defaults: defaults, directory: directory)
            var tried: [String: Int] = [:]
            _ = settings.bar { tried[$0.id, default: 0] += 1; return true }
            #expect(tried.values.allSatisfy { $0 == 1 })
        }
    }

    @Test func translationStaysOnThisMacUnlessTurnedOff() throws {
        try make { defaults, directory in
            let settings = AppSettings(defaults: defaults, directory: directory)
            let translate = try #require(settings.action("translate")), polish = try #require(settings.action("polish"))
            #expect(settings.staysLocal(translate) == SystemTranslation.isAvailable && !settings.staysLocal(polish))
            var edited = translate
            edited.template += "，译得口语一点"
            #expect(!settings.staysLocal(edited), "改过提示词的要按用户写的来")
            settings.translatesLocally = false
            #expect(!settings.staysLocal(translate))
            #expect(!AppSettings(defaults: defaults, directory: directory).translatesLocally)
        }
    }

    @Test func habitsSurviveRestartAndRespectTheUsersChoice() {
        make { defaults, directory in
            let settings = AppSettings(defaults: defaults, directory: directory), app = "com.example.editor", start = Date()
            @MainActor func show(_ times: Int, from first: Int) -> Bool {
                var shrinks = false
                for step in first..<first + times where settings.habits.shown(in: app, at: start.addingTimeInterval(Double(step) * 60)) { shrinks = true }
                return shrinks
            }
            #expect(show(PopupHabits.patience, from: 0))
            #expect(AppSettings(defaults: defaults, directory: directory).habits == settings.habits)
            settings.setPopup(.icon, for: .app(app))
            #expect(settings.habits.apps[app]?.isShrunk == false, "用户自己选的，不算自动缩小")
            settings.setPopup(nil, for: .app(app))
            #expect(settings.popupRules.rule(app: app, host: nil) == nil && !show(PopupHabits.patience * 2, from: 100), "说过照常弹出，就不再自动缩小")
        }
        make(["popupHabits": Data("坏的".utf8)]) { #expect(AppSettings(defaults: $0, directory: $1).habits.apps.isEmpty) }
    }
}

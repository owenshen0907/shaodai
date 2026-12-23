import AppKit
import Foundation
import ShunshouCore
import Testing
@testable import Shunshou

/// 用独立的设置域和临时目录，不碰真实设置。
@Suite struct SettingsTests {
    private func make(_ values: [String: Any] = [:], _ body: (UserDefaults, URL) throws -> Void) rethrows {
        let name = "shunshou-test-\(UUID().uuidString)", defaults = UserDefaults(suiteName: name)!
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        defer { defaults.removePersistentDomain(forName: name); try? FileManager.default.removeItem(at: directory) }
        for (key, value) in values { defaults.set(value, forKey: key) }
        try body(defaults, directory)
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
}

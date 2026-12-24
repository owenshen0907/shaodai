import Foundation
import Testing
@testable import ShaodaiCore

/// 全在临时目录里，用假数据，不碰真实的历史。
@Suite struct RelocationTests {
    private func folders(_ body: (_ old: URL, _ new: URL) async throws -> Void) async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("shaodai-move-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try await body(home.appendingPathComponent("Shunshou"), home.appendingPathComponent("Shaodai"))
    }

    private func draft(_ text: String) -> ClipDraft { ClipDraftBuilder.build(items: [[PasteType.string: Data(text.utf8)]], sourceBundleID: nil)! }

    @Test func bringsHistoryStillInTheLogAndLeavesTheOldOneAlone() async throws {
        try await folders { old, new in
            // 旧的那一份还开着，刚记下的内容只在 -wal 里。
            let running = try ClipStore(directory: old)
            let pinned = try await running.save(draft("假的第一条"))
            try await running.setPinned(true, id: pinned)
            _ = try await running.save(draft("假的第二条"))
            try Data("布局".utf8).write(to: old.appendingPathComponent("layout.json"))
            try FileManager.default.createDirectory(at: old.appendingPathComponent("Extensions"), withIntermediateDirectories: true)
            try Data("扩展".utf8).write(to: old.appendingPathComponent("Extensions/a.json"))
            try Data("别的".utf8).write(to: old.appendingPathComponent("unknown.bin"))
            let before = try Data(contentsOf: old.appendingPathComponent("clips.sqlite"))
            #expect(try ClipStore.count(in: old) == 2)

            #expect(Relocation.isNeeded(from: old, to: new))
            try Relocation.copy(from: old, to: new)
            #expect(!Relocation.isNeeded(from: old, to: new), "搬过一次就不再搬")

            let moved = try await ClipStore(directory: new).items()
            #expect(Set(moved.map(\.title)) == ["假的第一条", "假的第二条"] && moved.first { $0.pinned }?.title == "假的第一条")
            #expect(try Data(contentsOf: new.appendingPathComponent("layout.json")) == Data("布局".utf8))
            #expect(try Data(contentsOf: new.appendingPathComponent("Extensions/a.json")) == Data("扩展".utf8))
            #expect(!FileManager.default.fileExists(atPath: new.appendingPathComponent("unknown.bin").path))
            let mode = { try FileManager.default.attributesOfItem(atPath: $0)[.posixPermissions] as? Int }
            #expect(try mode(new.path) == 0o700 && mode(new.appendingPathComponent("clips.sqlite").path) == 0o600)

            #expect(try Data(contentsOf: old.appendingPathComponent("clips.sqlite")) == before)
            #expect(try await running.items().count == 2)
        }
    }

    @Test func failureLeavesNothingBehindSoItCanTryAgain() async throws {
        try await folders { old, new in
            try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
            let file = old.appendingPathComponent("clips.sqlite")
            try Data(repeating: 7, count: 8192).write(to: file)
            #expect(throws: StoreError.self) { try Relocation.copy(from: old, to: new) }
            #expect(Relocation.isNeeded(from: old, to: new))
            #expect(try FileManager.default.contentsOfDirectory(atPath: old.deletingLastPathComponent().path) == ["Shunshou"])

            try FileManager.default.removeItem(at: file)
            try Relocation.copy(from: old, to: new)
            #expect(!Relocation.isNeeded(from: old, to: new), "没有历史库也能搬设置")
        }
    }

    @Test func newInstallHasNothingToMove() async throws {
        try await folders { old, new in #expect(!Relocation.isNeeded(from: old, to: new)) }
    }

    @Test func settingsFillGapsOnly() {
        let moved = Relocation.settings(from: ["corners": true, "recentDays": 3, "lastVersion": "0.7.0", "NSWindow Frame a": "1 2"], keeping: ["recentDays": 9])
        #expect(moved.keys.sorted() == ["corners"] && moved["corners"] as? Bool == true)
    }
}

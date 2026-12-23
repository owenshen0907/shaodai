import CryptoKit
import Foundation
@testable import ShunshouCore
import Testing

struct UpdateTests {
    private let good = UpdateManifest(version: "0.6.0", build: 12, minimumSystem: "14.0", file: "Shunshou-0.6.0-12.dmg", sha256: String(repeating: "a", count: 64), bytes: 5_000_000, notes: ["修好截图"])
    private let mac = OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 1)

    private func parse(_ change: (inout UpdateManifest) -> Void) throws -> UpdateManifest {
        var manifest = good
        change(&manifest)
        return try UpdateFeed.parse(JSONEncoder().encode(manifest))
    }

    @Test func versionsCompareByNumber() throws {
        #expect(try #require(AppVersion("0.10.0")) > #require(AppVersion("0.9.9")))
        #expect(try #require(AppVersion("1.0", build: 3)) > #require(AppVersion("1.0.0", build: 2)))
        for text in ["", "1..2", "1.2.3.4", "v1.0", "1.0-beta", "-1.0", "１.0"] { #expect(AppVersion(text) == nil, "\(text)") }
    }

    @Test func onlyOffersNewerVersions() throws {
        func decide(_ version: String, _ build: Int) throws -> UpdateDecision { UpdateFeed.decide(good, current: try #require(AppVersion(version, build: build)), system: mac) }
        #expect(try decide("0.5.0", 99) == .available(good))
        #expect(try decide("0.6.0", 11) == .available(good))
        #expect(try decide("0.6.0", 12) == .current)
        #expect(try decide("0.7.0", 1) == .current)
        var picky = good
        picky.minimumSystem = "28.0"
        #expect(UpdateFeed.decide(picky, current: try #require(AppVersion("0.5.0")), system: mac) == .needsSystem("28.0"))
    }

    @Test func refusesOddManifests() throws {
        #expect(try parse { _ in } == good)
        for file in ["../a.dmg", "https://evil.example/a.dmg", "a/b.dmg", "a.zip", ".dmg", "a.dmg?x=1", ""] {
            #expect(throws: UpdateProblem.badFeed, "\(file)") { try parse { $0.file = file } }
        }
        #expect(throws: UpdateProblem.badFeed) { try parse { $0.sha256 = "abc" } }
        #expect(throws: UpdateProblem.badFeed) { try parse { $0.bytes = 0 } }
        #expect(throws: UpdateProblem.badFeed) { try parse { $0.bytes = UpdateFeed.maxPackageBytes + 1 } }
        #expect(throws: UpdateProblem.badFeed) { try parse { $0.version = "latest" } }
        #expect(throws: UpdateProblem.badFeed) { try UpdateFeed.parse(Data("<html>".utf8)) }
        #expect(throws: UpdateProblem.badFeed) { try UpdateFeed.parse(Data(count: UpdateFeed.maxManifestBytes + 1)) }
        #expect(try parse { $0.notes = Array(repeating: " 好 ", count: 20) }.notes == Array(repeating: "好", count: 8))
    }

    @Test func feedMustBeSecure() throws {
        for (text, ok) in [("https://example.com/s/latest.json", true), ("http://127.0.0.1:8123/latest.json", true), ("http://example.com/latest.json", false), ("file:///tmp/latest.json", false), ("https:///x", false)] {
            #expect(UpdateFeed.isAllowed(try #require(URL(string: text))) == ok, "\(text)")
        }
        let feed = try #require(URL(string: "https://example.com/s/latest.json"))
        #expect(UpdateFeed.packageURL(good, feed: feed).absoluteString == "https://example.com/s/Shunshou-0.6.0-12.dmg")
    }

    @Test func checksOncePerDay() {
        let now = Date()
        #expect(UpdateFeed.isDue(last: nil, now: now))
        #expect(!UpdateFeed.isDue(last: now.addingTimeInterval(-3600), now: now))
        #expect(UpdateFeed.isDue(last: now.addingTimeInterval(-90000), now: now))
        #expect(UpdateFeed.isDue(last: now.addingTimeInterval(90000), now: now))
    }

    @Test func noticesDamagedDownloads() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let data = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0) })
        try data.write(to: file)
        var manifest = good
        manifest.bytes = data.count
        manifest.sha256 = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #expect(try UpdateFeed.matches(file, manifest))
        manifest.bytes -= 1
        #expect(try !UpdateFeed.matches(file, manifest))
        manifest.bytes += 1
        try data.dropLast().write(to: file)
        #expect(try !UpdateFeed.matches(file, manifest))
    }

    /// 读安装包被系统拒绝，曾经被说成「没有连上」。
    @Test func onlyNetworkErrorsAreCalledOffline() {
        #expect(UpdateProblem(URLError(.timedOut)) == .offline)
        #expect(UpdateProblem(CocoaError(.fileReadNoPermission)) == .badPackage)
        #expect(UpdateProblem(UpdateProblem.wrongSigner) == .wrongSigner)
    }
}

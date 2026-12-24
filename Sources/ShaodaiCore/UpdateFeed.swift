import CryptoKit
import Foundation

/// 更新源上的 `latest.json`。它只说明“有哪一版、去哪里拿”，不是信任的依据：
/// 装不装得上，看安装包和里面应用的开发者签名。
public struct UpdateManifest: Codable, Equatable, Sendable {
    public var version: String
    public var build: Int
    public var minimumSystem: String
    /// 和 `latest.json` 放在同一个目录里的文件名。
    public var file: String
    public var sha256: String
    public var bytes: Int
    /// 给用户看的更新说明，一条一句。
    public var notes: [String]

    public init(version: String, build: Int, minimumSystem: String, file: String, sha256: String, bytes: Int, notes: [String]) {
        self.version = version
        self.build = build
        self.minimumSystem = minimumSystem
        self.file = file
        self.sha256 = sha256
        self.bytes = bytes
        self.notes = notes
    }
}

public struct AppVersion: Comparable, Sendable {
    public var parts: [Int]
    public var build: Int

    /// 只认 `1.2.3` 这种写法，别的一律当成无效，免得比较出错。
    public init?(_ text: String, build: Int = 0) {
        let pieces = text.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = pieces.compactMap { piece in piece.allSatisfy { ("0"..."9").contains($0) } ? Int(piece) : nil }
        guard (1...3).contains(pieces.count), numbers.count == pieces.count else { return nil }
        parts = numbers + Array(repeating: 0, count: 3 - numbers.count)
        self.build = build
    }

    public static func < (a: AppVersion, b: AppVersion) -> Bool {
        a.parts == b.parts ? a.build < b.build : a.parts.lexicographicallyPrecedes(b.parts)
    }
}

public enum UpdateProblem: Error, Equatable, CustomStringConvertible {
    case noFeed, offline, emptyFeed, badFeed, badDownload, badPackage, wrongSigner, wrongVersion, notInstalled, cannotReplace

    public var description: String {
        switch self {
        case .noFeed: "这一份「捎带」没有固定签名或更新地址，不能在线更新"
        case .offline: "没有连上更新地址，稍后再试"
        case .emptyFeed: "更新地址上还没有发布过版本"
        case .badFeed: "更新说明的格式不对，这次不更新"
        case .badDownload: "安装包没有下载完整，稍后再试"
        case .badPackage: "安装包打不开，这次不更新"
        case .wrongSigner: "安装包不是同一个开发者签的名，已经丢掉"
        case .wrongVersion: "安装包里的版本和说明对不上，已经丢掉"
        case .notInstalled: "请先把「捎带」拖进「应用程序」，再更新"
        case .cannotReplace: "没有权限替换应用，请手动下载新版安装"
        }
    }
}

extension UpdateProblem {
    /// 只有网络错误才说没连上。其他意外都出在取安装包这一段，说成没连上会让人白查网络。
    public init(_ error: any Error) {
        self = error as? UpdateProblem ?? (error is URLError ? .offline : .badPackage)
    }
}

public enum UpdateDecision: Equatable, Sendable {
    case current
    case available(UpdateManifest)
    case needsSystem(String)
}

public enum UpdateFeed {
    public static let maxManifestBytes = 64 << 10
    public static let maxPackageBytes = 200 << 20

    /// 更新地址必须是 https；本机演练可以用回环地址。
    public static func isAllowed(_ url: URL) -> Bool {
        switch url.scheme?.lowercased() {
        case "https": url.host()?.isEmpty == false
        case "http": ["127.0.0.1", "localhost"].contains(url.host() ?? "")
        default: false
        }
    }

    public static func parse(_ data: Data) throws(UpdateProblem) -> UpdateManifest {
        guard data.count <= maxManifestBytes, var manifest = try? JSONDecoder().decode(UpdateManifest.self, from: data) else { throw .badFeed }
        guard AppVersion(manifest.version) != nil, AppVersion(manifest.minimumSystem) != nil, manifest.build >= 0,
              (1...maxPackageBytes).contains(manifest.bytes),
              manifest.sha256.wholeMatch(of: /[0-9a-f]{64}/) != nil,
              // 只能是同目录的一个文件名，带不出别的网址或上级目录。
              manifest.file.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._-]*\.dmg/) != nil else { throw .badFeed }
        manifest.notes = manifest.notes.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120)) }.filter { !$0.isEmpty }.prefix(8).map(\.self)
        return manifest
    }

    public static func decide(_ manifest: UpdateManifest, current: AppVersion, system: OperatingSystemVersion) -> UpdateDecision {
        guard let offered = AppVersion(manifest.version, build: manifest.build), offered > current else { return .current }
        let running = AppVersion("\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)")
        guard let needed = AppVersion(manifest.minimumSystem), let running, needed <= running else { return .needsSystem(manifest.minimumSystem) }
        return .available(manifest)
    }

    public static func packageURL(_ manifest: UpdateManifest, feed: URL) -> URL {
        feed.deletingLastPathComponent().appendingPathComponent(manifest.file, isDirectory: false)
    }

    /// 每天看一次。时钟被往回拨过也照样看。
    public static func isDue(last: Date?, now: Date = Date()) -> Bool {
        guard let last else { return true }
        return now.timeIntervalSince(last) >= 86400 || last > now
    }

    /// 分块读，不把整个安装包放进内存。
    public static func matches(_ file: URL, _ manifest: UpdateManifest) throws -> Bool {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256(), total = 0
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hash.update(data: chunk)
            total += chunk.count
        }
        return total == manifest.bytes && hash.finalize().map { String(format: "%02x", $0) }.joined() == manifest.sha256
    }
}

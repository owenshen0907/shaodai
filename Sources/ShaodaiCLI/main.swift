// 命令行 shaodai：让这台电脑上别的软件只读地问剪贴板历史。行为都在 ShaodaiCore/ShareCommand.swift。
// 单独一个程序，不带应用的代码：不建窗口，不接管旧版，不联网，不常驻。
import AppKit
import ShaodaiCore

// 这个变量能把「用户目录」指到别处，换一份打开了开关的设置进来。
unsetenv("CFFIXED_USER_HOME")

private let executable = Bundle.main.executableURL?.resolvingSymlinksInPath()

/// 装在「捎带.app/Contents/Helpers」里，版本从外面那层应用读。
private func appInfo(_ key: String) -> String? {
    guard let contents = executable?.deletingLastPathComponent().deletingLastPathComponent(), contents.lastPathComponent == "Contents" else { return nil }
    return NSDictionary(contentsOf: contents.appendingPathComponent("Info.plist"))?[key] as? String
}

/// 只问系统这个应用装在哪、叫什么，不打开它。
private func appName(_ id: String) -> String? {
    NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") }
}

private var names: [String: String?] = [:]
private var settings = ShareSettings { CFPreferencesCopyValue($0 as CFString, ShareSettings.domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) }
private var directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Shaodai", isDirectory: true)

#if DEBUG
// 只有调试版认：换成编的历史和设置。正式包要是也认，别的程序就能绕过开关和名单。
if let sample = ProcessInfo.processInfo.environment["SHAODAI_SAMPLE"] {
    directory = URL(fileURLWithPath: sample, isDirectory: true)
    let values = NSDictionary(contentsOf: directory.appendingPathComponent("settings.plist"))
    settings = ShareSettings { values?[$0] }
    if CommandLine.arguments.dropFirst().first == "--make-sample" {
        try await Sample.make(in: directory)
        exit(0)
    }
}
#endif

private let output = ShareCommand.run(Array(CommandLine.arguments.dropFirst()), host: .init(
    settings: settings, directory: directory, appVersion: appInfo("CFBundleShortVersionString") ?? "dev", appBuild: appInfo("CFBundleVersion")
) { id in
    if let known = names[id] { return known }
    let name = appName(id)
    names[id] = name
    return name
})
FileHandle.standardOutput.write(output.stdout)
FileHandle.standardError.write(output.stderr)
exit(output.status)

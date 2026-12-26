import Foundation

/// 「让别的软件读剪贴板历史」的开关和名单。应用写，命令行只读。
public struct ShareSettings: Equatable, Sendable {
    public static let domain = "com.owen.shaodai"
    public static let enabledKey = "sharesHistory", blockedKey = "shareBlockedApps", excludedKey = "excludedApps"

    public var isEnabled: Bool
    /// 不给哪些应用的。本来就不进历史的那份名单也算在内：加进去之前记下的旧内容还在库里。
    public var blockedApps: Set<String>

    public init(isEnabled: Bool = false, blockedApps: Set<String> = []) {
        self.isEnabled = isEnabled
        self.blockedApps = blockedApps
    }

    /// 读到的类型不对，就当没打开：宁可不给，也不能漏掉名单。
    public init(read: (String) -> Any?) {
        func list(_ key: String) -> [String]? { read(key).map { $0 as? [String] } ?? [] }
        guard let blocked = list(Self.blockedKey), let excluded = list(Self.excludedKey) else { self.init(); return }
        self.init(isEnabled: read(Self.enabledKey) as? Bool == true, blockedApps: Set(blocked + excluded))
    }
}

/// 一条历史能不能给别的软件。每次读的时候现判断，所以名单和规则一改，旧记录也跟着变。
public struct ShareGuard: Sendable {
    /// 密码管理器和钥匙串，写死，不受设置影响。标识核对自 Homebrew、App Store 和系统自带的应用。
    static let vaults = [
        "com.apple.Passwords", "com.apple.keychainaccess", "com.apple.SecurityAgent",
        "com.1password", "com.agilebits", "com.bitwarden", "com.dashlane", "com.lastpass", "com.keepersecurity", "com.nordsec.nordpass", "me.proton.pass",
        "com.siberSystems", "in.sinew", "com.outercorner.Secrets", "com.mseven.msecuremac", "com.keepsolid.passwarden", "com.safeincloud",
        "org.keepassxc", "org.keepassx", "com.keepassium", "com.markmcguill.strongbox", "com.hicknhacksoftware.MacPass", "net.antelle.keeweb", "pw.buttercup",
    ]

    private let blocked: [String]
    public init(blockedApps: Set<String>) { blocked = (Self.vaults + blockedApps).map { $0.lowercased() }.filter { !$0.isEmpty } }

    /// `apps` 是这条内容曾经从哪些应用复制过，空字符串表示有一次没认出来。只要有一个不能给，整条都不给。
    public func withholds(apps: Set<String>, text: String, kind: ClipKind) -> Bool {
        apps.isEmpty || apps.contains(where: isBlocked) || kind != .image && SensitiveText.isSensitive(text, isFileName: kind == .file)
    }

    /// 应用自带的小组件、菜单栏程序，标识都是在后面加一截，一起算。
    private func isBlocked(_ app: String) -> Bool {
        let app = app.lowercased()
        return app.isEmpty || blocked.contains { app == $0 || app.hasPrefix($0 + ".") }
    }
}

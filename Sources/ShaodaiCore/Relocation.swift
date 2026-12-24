import Foundation

/// 应用从「顺手」改名为「捎带」，应用标识和数据目录都换了。这里把旧的历史和设置复制到新名字下。
/// 旧的只读，不改也不删：万一没搬好，旧的那一份还能照常用。
public enum Relocation {
    public static let oldBundleID = "com.owen.shunshou"
    public static let oldFolder = "Shunshou"

    /// 只认自己写过的文件，别的不带过来。历史库另外复制。
    private static let files = ["library.json", "actions.json", "layout.json", "layout.previous.json", "shortcuts.json", "Extensions"]

    /// 旧的在、新的还没有，才搬。
    public static func isNeeded(from old: URL, to new: URL) -> Bool {
        var isFolder: ObjCBool = false
        let hasOld = FileManager.default.fileExists(atPath: old.path, isDirectory: &isFolder) && isFolder.boolValue
        return hasOld && !FileManager.default.fileExists(atPath: new.path)
    }

    /// 先在旁边拼齐，最后改名一次到位。中途失败时新目录不会出现，下次打开会从头再来。
    public static func copy(from old: URL, to new: URL) throws {
        let manager = FileManager.default
        let partial = new.deletingLastPathComponent().appendingPathComponent(".\(new.lastPathComponent).partial", isDirectory: true)
        try? manager.removeItem(at: partial)
        try manager.createDirectory(at: partial, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        do {
            for name in files where manager.fileExists(atPath: old.appendingPathComponent(name).path) {
                try manager.copyItem(at: old.appendingPathComponent(name), to: partial.appendingPathComponent(name))
            }
            try ClipStore.copy(from: old, to: partial)
            try manager.moveItem(at: partial, to: new)
        } catch {
            try? manager.removeItem(at: partial)
            throw error
        }
    }

    /// 要写进新名字下的设置。新的里已经有的不覆盖；系统自己存的窗口位置、上次更新到哪一版不带。
    public static func settings(from old: [String: Any], keeping new: [String: Any]) -> [String: Any] {
        old.filter { key, _ in new[key] == nil && !key.hasPrefix("NS") && !["lastVersion", "lastUpdateCheck"].contains(key) }
    }
}

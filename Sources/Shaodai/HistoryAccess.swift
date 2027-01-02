import Foundation
import ShaodaiCore

/// 历史的密钥在应用这边怎么管：自己用的那一把，和给命令行的那一份。
/// 渲染预览图、量内存时（`Keychain.isPreview`）一概不碰钥匙串。
enum HistoryAccess {
    /// 打开历史用的密钥。
    static func keys(in directory: URL, sharing: Bool) -> HistoryKeySource {
        if Keychain.isPreview { return .sample(in: directory) }
        let app = HistoryKeychain.app
        return HistoryKeySource(read: app.read) {
            let key = try app.create()
            // 密钥是这一刻才有的，历史也是这一刻才开始加密。在这之前用户就打开了「给别的软件看」的话，顺便给命令行一份，不用再去开一次。
            // 只有这一次看设置里的开关：以后开关被别的程序改了，也不会因此多出一份密钥。
            if sharing { try? HistoryKeychain.share(key) }
            return key
        }
    }

    /// 开关关着时，钥匙串里不该留着给命令行的那一份。每次打开都收一遍。
    static func reconcile(sharing: Bool) {
        if !sharing, !Keychain.isPreview { HistoryKeychain.unshare() }
    }

    /// 开关开着，命令行却拿不到密钥：那一份不在钥匙串里。
    static func isCommandLocked(sharing: Bool) -> Bool { sharing && !Keychain.isPreview && !HistoryKeychain.isShared }

    /// 用户在设置里拨了开关。打开要先把密钥给命令行一份，给不成就不开；关掉就收回。返回要告诉用户的话。
    static func setSharing(_ isOn: Bool, in settings: AppSettings) -> String? {
        if Keychain.isPreview {
            settings.sharesHistory = isOn
            return nil
        }
        guard isOn else {
            settings.sharesHistory = false
            return HistoryKeychain.unshare() ? nil : "开关已经关了，但钥匙串里给命令的那一份密钥没有删掉。可以在「钥匙串访问」里找到「捎带：给别的软件看剪贴板历史」，自己删除。"
        }
        do {
            guard let key = try HistoryKeychain.app.read() else { return "历史的密钥还不在钥匙串里，先让历史能正常打开，再来开这个开关。" }
            try HistoryKeychain.share(key)
            settings.sharesHistory = true
            return nil
        } catch { return "没有打开：\((error as? StoreError)?.description ?? error.localizedDescription)" }
    }
}

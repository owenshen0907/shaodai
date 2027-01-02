import AppKit
import ShaodaiCore
import SwiftUI

/// 命令行 shaodai 装在应用包里。要不要链接到自己的命令目录由用户决定，应用不去改 PATH 和 shell 配置。
enum CommandLink {
    static let name = "shaodai"
    static var helper: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/\(name)") }

    /// 直接从安装包里打开，或者系统把它放在临时位置运行时，路径待会儿就没了。这两种都是只读的磁盘。
    static var isTemporary: Bool { (try? Bundle.main.bundleURL.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true }

    static func script(for helper: URL) -> String { "mkdir -p ~/.local/bin && ln -s '\(helper.path.replacingOccurrences(of: "'", with: "'\\''"))' ~/.local/bin/\(name)" }

    /// 已经链接到这一份的话，在哪。只看常用的几个地方。
    static func existing(home: URL = FileManager.default.homeDirectoryForCurrentUser, helper: URL = helper) -> String? {
        [home.appendingPathComponent(".local/bin"), home.appendingPathComponent("bin"), URL(fileURLWithPath: "/opt/homebrew/bin"), URL(fileURLWithPath: "/usr/local/bin")]
            .map { $0.appendingPathComponent(name) }
            .first { (try? FileManager.default.destinationOfSymbolicLink(atPath: $0.path)) != nil && $0.resolvingSymlinksInPath().path == helper.resolvingSymlinksInPath().path }
            .map { ($0.path as NSString).abbreviatingWithTildeInPath }
    }
}

/// 剪贴板那一页的最后两块：让不让别的软件读，哪些应用的不给。
struct ShareBlocks: View {
    @Bindable var settings: AppSettings
    @State private var linked = CommandLink.existing()
    @State private var copied = false
    /// 开关没拨成，或者命令现在拿不到密钥时要说的话。
    @State private var problem: String?
    @State private var isLocked = false

    var body: some View {
        Block("给别的软件看", note: "给出去以后就不归「捎带」管了：对方要是交给 AI，内容也会跟着发过去。这个开关只管用命令来问的软件，拦不住恶意软件。") {
            SwitchRow("让这台电脑上别的软件读剪贴板历史", detail: "它们用命令 shaodai 来问，能看到：文字和链接的全文、图片、文件的名字，以及什么时候、从哪个应用复制的。只能看，不能改，也不能删。", isOn: Binding(get: { settings.sharesHistory }, set: { value in
                // 历史是加密的：打开时给命令一份密钥，关掉时收回。
                problem = HistoryAccess.setSharing(value, in: settings)
                isLocked = HistoryAccess.isCommandLocked(sharing: settings.sharesHistory)
            }))
            if let problem {
                Line()
                Row("没有做成", detail: problem, symbol: "exclamationmark.triangle") { EmptyView() }
            } else if isLocked {
                Line()
                Row("命令现在读不了", detail: "钥匙串里给命令的那一份密钥不在了。把上面的开关关掉，再打开一次。", symbol: "exclamationmark.triangle") { EmptyView() }
            }
            Line()
            Row("永远不给", detail: "从密码管理器、钥匙串复制的；看着像密钥、密码、验证码、银行卡号、身份证号的；不知道从哪个应用复制的。对方只知道有几条没给。图片里写了什么看不出来，会照样给。") { EmptyView() }
            if settings.sharesHistory {
                Line()
                Row("命令 shaodai", detail: commandNote) {
                    if linked == nil, !CommandLink.isTemporary {
                        Button(copied ? "已拷贝" : "拷贝链接命令") {
                            ClipboardWriter.write(text: CommandLink.script(for: CommandLink.helper))
                            copied = true
                        }.buttonStyle(PanelButton(isSmall: true)).help(CommandLink.script(for: CommandLink.helper))
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in linked = CommandLink.existing() }
            }
        }
        .task { isLocked = HistoryAccess.isCommandLocked(sharing: settings.sharesHistory) }
        Block(title: "不给哪些应用的", note: "从这些应用复制的，「捎带」照样记，只是不给别的软件看。同一段内容只要从名单里的应用复制过一次，就整条不给；这一版以前的旧记录，只知道最后一次是从哪里复制的。") {
            Button("添加应用…") { if let id = AppPicker.choose(), !settings.shareBlockedApps.contains(id) { settings.shareBlockedApps.append(id) } }.buttonStyle(PanelButton(isSmall: true))
        } content: {
            if settings.shareBlockedApps.isEmpty { Row("还没有加", detail: "公司用的聊天、邮件适合放进来。") { EmptyView() } }
            ForEach(Array(settings.shareBlockedApps.enumerated()), id: \.element) { index, id in
                if index > 0 { Line(inset: 48) }
                HStack(spacing: 12) {
                    if let icon = AppInfo.icon(id) { Image(nsImage: icon).resizable().frame(width: 22, height: 22) } else { Image(systemName: "app.dashed").font(.system(size: 15)).frame(width: 22).foregroundStyle(.secondary) }
                    Text(AppInfo.name(id)).font(.system(size: 13)).lineLimit(1)
                    Spacer()
                    RemoveButton(help: "移出名单") { settings.shareBlockedApps.removeAll { $0 == id } }
                }.padding(.horizontal, 14).frame(height: 42)
            }
        }
    }

    private var commandNote: String {
        // 历史的密钥在钥匙串里，给命令的是另存的一份。系统认的是哪个程序来取，所以第一次会问。
        let asks = "第一次用时，系统可能会问要不要让 shaodai 用钥匙串里的密钥：输入登录密码，选「始终允许」。"
        if let linked { return "已经链接到 \(linked)。" + asks }
        if CommandLink.isTemporary { return "先把「捎带」拖进「应用程序」，再从那里打开，才能链接。" }
        return "把拷贝的这一句粘到终端里运行，别的软件才找得到它。会链接到 ~/.local/bin。" + asks
    }
}

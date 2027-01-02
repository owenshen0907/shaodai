import AppKit
import ShaodaiCore
import SwiftUI

/// 划词工具条：开不开，哪些地方收敛一点。
struct PopupPage: View {
    @Bindable var settings: AppSettings

    /// 在某个地方收敛到什么程度。
    enum Quiet: String, CaseIterable, Identifiable {
        case icon = "只留小图标", hidden = "不弹工具条", gestures = "只关手势", everything = "全部关掉"
        var id: String { rawValue }
    }

    var body: some View {
        Page(title: "划词", detail: "选中一段文字，旁边就摆出常用的动作") {
            Switch("选中文字后弹出工具条", isOn: $settings.popupEnabled).controlSize(.regular)
        } content: {
            VStack(alignment: .leading, spacing: 10) {
                PopupDemo(items: items).opacity(settings.popupEnabled ? 1 : 0.45)
                Text("摆的是你最近最常用的，一天重排一次。其余的在「更多」里，用过 \(BarPlan.habit) 次就会自己排上来。").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            let places = places
            Block(title: "在这些地方安静一点", note: "网站在工具条最右边的按钮里加。") {
                Button("添加应用…") { if let id = AppPicker.choose(), !places.contains(.app(id)) { set(.icon, for: .app(id)) } }.buttonStyle(PanelButton(isSmall: true))
            } content: {
                SwitchRow("一直没点，就自动缩成小图标", detail: "在一个应用里连着 \(PopupHabits.patience) 次弹出来都没点，就先只留小图标。", isOn: $settings.shrinksWhenIgnored)
                ForEach(places, id: \.self) { place in
                    Line()
                    row(place)
                }
            }
            let unreadable = settings.habits.unreadable.filter { !places.contains(.app($0)) }
            if !unreadable.isEmpty {
                Block("经常取不到文字的应用", note: "调滑块、拖动别的东西有时也会算进去，只供参考。") {
                    ForEach(Array(unreadable.enumerated()), id: \.element) { index, id in
                        if index > 0 { Line(inset: 48) }
                        unreadableRow(id)
                    }
                }
            }
            let total = settings.habits.total
            if total.shown > 0 {
                Block("最近用得怎么样", note: "只记每个应用里的次数，不记选了什么、是哪个网站；只存在这台 Mac 上。") {
                    Row("弹出 \(total.shown) 次，点了 \(total.used) 次", detail: total.fromMore > 0 ? "其中 \(total.fromMore) 次是在「更多」里找的。" : nil) {
                        Button("清零") { settings.habits.reset() }.buttonStyle(PanelButton(isSmall: true))
                    }
                }
            }
        }
    }

    /// 和真正的工具条用同一套排法，假设选中的是一段普通文字。
    private var items: [(title: String, symbol: String)] {
        let context = SelectionContext(text: "这一段文字", isEditable: false, clipboardHasContent: false)
        return settings.bar { !ActionFilter.visible([$0], in: context).isEmpty }.front.map { ($0.title, $0.symbol) }
    }

    private func unreadableRow(_ id: String) -> some View {
        let tally = settings.habits.apps[id] ?? .init()
        return HStack(spacing: 12) {
            if let icon = AppInfo.icon(id) { Image(nsImage: icon).resizable().frame(width: 22, height: 22) } else { Image(systemName: "app.dashed").font(.system(size: 15)).frame(width: 22).foregroundStyle(.secondary) }
            Text(AppInfo.name(id)).font(.system(size: 13)).lineLimit(1)
            Text("试了 \(tally.read + tally.missed) 次，取到 \(tally.read) 次").font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
            Spacer()
            Button("不再尝试") { set(.hidden, for: .app(id)) }.buttonStyle(PanelButton(isSmall: true)).help("以后在这里选中文字，不去取，也不弹")
        }.padding(.horizontal, 14).frame(height: 42)
    }

    /// 网站排前面。名单里预置了密码管理器和远程桌面，没装的不摆出来。
    private var places: [PopupRules.Place] {
        let ruled = settings.popupRules.rules.map(\.place)
        let sites = ruled.filter { if case .site = $0 { true } else { false } }
        let apps = ruled.filter { !sites.contains($0) } + (settings.excludedApps + settings.gestureExcludedApps).filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }.map(PopupRules.Place.app)
        return sites + apps.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    private func row(_ place: PopupRules.Place) -> some View {
        let isSite = if case .site = place { true } else { false }
        return HStack(spacing: 12) {
            if case .app(let id) = place, let icon = AppInfo.icon(id) { Image(nsImage: icon).resizable().frame(width: 22, height: 22) } else { Image(systemName: "globe").font(.system(size: 15)).frame(width: 22).foregroundStyle(.secondary) }
            Text(AppInfo.name(place)).font(.system(size: 13)).lineLimit(1)
            if isShrunk(place) { Text("一直没点，自动缩小的").font(.system(size: 12)).foregroundStyle(.secondary) }
            Spacer()
            Picker("范围", selection: Binding(get: { quiet(place) }, set: { set($0, for: place) })) {
                ForEach(isSite ? [.icon, .hidden] : Quiet.allCases) { Text($0.rawValue).tag($0) }
            }.labelsHidden().fixedSize()
            RemoveButton(help: "移除，恢复照常") { set(nil, for: place) }
        }.padding(.horizontal, 14).frame(height: 42)
            .help(quiet(place) == .everything ? "不弹工具条、不用手势，复制的内容也不进历史" : quiet(place) == .gestures ? "按键和右键原样交给它，适合三维软件、游戏和远程桌面" : "")
    }

    private func isShrunk(_ place: PopupRules.Place) -> Bool { if case .app(let id) = place { settings.habits.apps[id]?.isShrunk == true && quiet(place) == .icon } else { false } }

    private func quiet(_ place: PopupRules.Place) -> Quiet {
        if case .app(let id) = place {
            if settings.excludedApps.contains(id) { return .everything }
            if settings.gestureExcludedApps.contains(id) { return .gestures }
        }
        return settings.popupRules.rules.first { $0.place == place }?.style == .hidden ? .hidden : .icon
    }

    private func set(_ quiet: Quiet?, for place: PopupRules.Place) {
        if case .app(let id) = place {
            settings.excludedApps.removeAll { $0 == id }
            settings.gestureExcludedApps.removeAll { $0 == id }
            if quiet == .everything { settings.excludedApps.append(id) }
            if quiet == .gestures { settings.gestureExcludedApps.append(id) }
        }
        settings.setPopup(quiet == .icon ? .icon : quiet == .hidden ? .hidden : nil, for: place)
    }
}

struct RemoveButton: View {
    let help: String
    let action: () -> Void
    var body: some View {
        Button(action: action) { Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).frame(width: 22, height: 22).contentShape(.rect) }.buttonStyle(.plain).help(help).accessibilityLabel(help)
    }
}

struct ClipboardPage: View {
    @Bindable var settings: AppSettings
    var permission: PermissionStatus
    let usage: () async -> HistoryUsage
    let clear: () async -> Void
    let expiredCount: (RetentionPolicy) async -> Int
    var trouble: HistoryTrouble?
    var retry: () -> Void = {}
    var startOver: () -> Void = {}
    let editShortcut: () -> Void
    @State var current = HistoryUsage()
    @State private var confirming = false
    @State private var startingOver = false
    /// 会删东西的改动先问一句。
    @State private var pending: (count: Int, apply: () -> Void)?

    var body: some View {
        Page(title: "剪贴板历史", detail: "复制过的文字、图片和文件都留着，随时再贴一次") {
            Switch("记录剪贴板历史", isOn: $settings.historyEnabled).controlSize(.regular)
        } content: {
            if permission.clipboardBlocked {
                Block {
                    Row("历史已暂停", detail: "系统现在不允许「捎带」直接读剪贴板。请在「系统设置 → 隐私与安全性 → 从其他App粘贴」里，把「捎带」设为始终允许。", symbol: "pause.circle") {
                        Button("去允许") { ClipboardAccess.openSettings() }.buttonStyle(PanelButton(isPrimary: true))
                    }
                }
            }
            if let trouble {
                Block {
                    Row("历史现在读不了", detail: trouble.message, symbol: "lock.trianglebadge.exclamationmark") {
                        Button("再试一次") { retry() }.buttonStyle(PanelButton(isPrimary: !trouble.keyIsGone))
                        if trouble.keyIsGone { Button("重新开始…") { startingOver = true }.buttonStyle(PanelButton()) }
                    }
                }
            }
            Block("从哪里出来") {
                HStack(spacing: 0) { ForEach(HistoryPlace.allCases) { place($0).frame(maxWidth: .infinity) } }.padding(.horizontal, 8).padding(.vertical, 14)
                Line()
                Row("唤出的快捷键") { ShortcutLink(combo: settings.shortcuts.combo(for: "history"), edit: editShortcut) }
            }
            Block("留多久", note: settings.keepsArchive ? "存档平时不摆出来，搜索时会一起找，再用一次就回到近期。置顶的不受天数限制；总大小不超过 500 MB。" : "置顶的不受天数限制；总大小不超过 500 MB。") {
                Row("图片原图", detail: settings.originalImageDays < 0 ? "原图很占地方，历史会涨得很快。" : "之后只留缩影：长边 \(ImageCodec.reducedPixel) 像素，看得清、占得少。置顶的一直是原图。") {
                    Picker("图片原图留多久", selection: $settings.originalImageDays) {
                        Text("不留，只存缩影").tag(0)
                        ForEach([1, 7, 30], id: \.self) { Text("\($0) 天").tag($0) }
                        Text("一直留着").tag(-1)
                    }.labelsHidden().fixedSize()
                }
                Line()
                Row("直接摆出来的") { Picker("直接摆出来的", selection: change(\.recentDays)) { ForEach([1, 3, 4, 7, 14, 30], id: \.self) { Text("最近 \($0) 天").tag($0) } }.labelsHidden().fixedSize() }
                Line()
                Row("更早的") {
                    Picker("更早的", selection: change(\.keepsArchive)) {
                        Text("自动存档").tag(true)
                        Text("直接删除").tag(false)
                    }.labelsHidden().fixedSize()
                    if settings.keepsArchive {
                        Picker("存档留多久", selection: change(\.maxAgeDays)) {
                            ForEach([30, 90, 365], id: \.self) { Text($0 == 365 ? "留 1 年" : "留 \($0) 天").tag($0) }
                            Text("一直留着").tag(0)
                        }.labelsHidden().fixedSize()
                        Picker("最多留", selection: change(\.maxItems)) { ForEach(itemLimits, id: \.self) { Text("最多 \($0) 条").tag($0) } }.labelsHidden().fixedSize()
                    }
                }
            }
            Block("占用") {
                Row("现在 \(current.count) 条，占 \(Self.size(current.bytes))" + (current.saved > 1_000_000 ? "，缩影省下 \(Self.size(current.saved))" : ""), detail: "历史加密存在本机，密钥在钥匙串里。密码管理器标为保密的内容不会记录。") {
                    Button("清空…", role: .destructive) { confirming = true }.buttonStyle(PanelButton())
                }
                if let old = Self.oldHistory {
                    Line()
                    Row("「顺手」留下的旧历史没有加密", detail: "改名前的那一份还在 \((old.path as NSString).abbreviatingWithTildeInPath)，搬家时特意原样留着。新的用着没问题，就可以自己把这个文件夹删掉。") {
                        Button("在访达里显示") { NSWorkspace.shared.activateFileViewerSelecting([old]) }.buttonStyle(PanelButton(isSmall: true))
                    }
                }
            }
            ShareBlocks(settings: settings)
        }
        .task { current = await usage() }
        .confirmationDialog("清空剪贴板历史？", isPresented: $confirming) {
            Button("清空", role: .destructive) { Task { await clear(); current = await usage() } }
        } message: { Text("近期和存档都会删除，置顶的保留。删除后无法恢复。") }
        .confirmationDialog("重新开始记历史？", isPresented: $startingOver) {
            Button("重新开始") { startOver() }
        } message: { Text("现在这份历史没有密钥，解不开。它会改个名字原样留在磁盘上，不会删除；之后复制的内容记进一份新的历史。") }
        .confirmationDialog("会删掉 \(pending?.count ?? 0) 条旧记录", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })) {
            Button("删掉并更改", role: .destructive) { pending?.apply(); refresh() }
        } message: { Text("它们超出了新的范围，删除后无法恢复。置顶的会保留。") }
    }

    private static func size(_ bytes: Int) -> String { bytes.formatted(.byteCount(style: .file, spellsOutZero: false)) }

    /// 还叫「顺手」时的数据目录。搬家只复制、不删旧的，那一份历史是明文。出预览图时不看这台电脑上有没有。
    private static var oldHistory: URL? {
        let old = AppSettings.supportDirectory.deletingLastPathComponent().appendingPathComponent(Relocation.oldFolder, isDirectory: true)
        return !Keychain.isPreview && FileManager.default.fileExists(atPath: old.appendingPathComponent(ClipStore.fileName).path) ? old : nil
    }

    private var itemLimits: [Int] { Array(Set([500, 2000, 5000, 20000, settings.maxItems])).sorted() }

    private func refresh() {
        Task {
            try? await Task.sleep(for: .milliseconds(400))
            current = await usage()
        }
    }

    private func change<Value: Equatable>(_ path: ReferenceWritableKeyPath<AppSettings, Value>) -> Binding<Value> {
        Binding(get: { settings[keyPath: path] }, set: { value in
            guard value != settings[keyPath: path] else { return }
            var policy = settings.retention
            let days = path == \AppSettings.recentDays ? value as? Int ?? 7 : settings.recentDays
            let keeps = path == \AppSettings.keepsArchive ? value as? Bool ?? true : settings.keepsArchive
            let age = path == \AppSettings.maxAgeDays ? value as? Int ?? 365 : settings.maxAgeDays
            policy.maxAgeDays = keeps ? age : days
            if path == \AppSettings.maxItems, let items = value as? Int { policy.maxItems = items }
            Task {
                let count = await expiredCount(policy)
                if count > 0 { pending = (count, { settings[keyPath: path] = value }) } else { settings[keyPath: path] = value; refresh() }
            }
        })
    }

    private func place(_ place: HistoryPlace) -> some View {
        let isOn = settings.historyPlace == place
        return Button { settings.historyPlace = place } label: {
            VStack(spacing: 7) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8).fill(isOn ? Look.board : .primary.opacity(0.07))
                    PlaceSketch(place: place).fill(isOn ? Look.accent : .primary.opacity(0.3))
                    if place == .pointer { Image(systemName: "cursorarrow").font(.system(size: 11)).foregroundStyle(isOn ? .white : .primary).offset(x: -14, y: -11) }
                }.frame(width: 96, height: 60)
                Text(place.label).font(.system(size: 12, weight: isOn ? .semibold : .regular)).foregroundStyle(isOn ? .primary : .secondary)
            }.contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// 小屏幕上画出取用条的位置。
nonisolated private struct PlaceSketch: Shape {
    let place: HistoryPlace
    func path(in rect: CGRect) -> Path {
        let area = rect.insetBy(dx: 4, dy: 4)
        let bar: CGRect = switch place {
        case .bottom: CGRect(x: area.minX, y: area.maxY - 14, width: area.width, height: 14)
        case .top: CGRect(x: area.minX, y: area.minY, width: area.width, height: 14)
        case .left: CGRect(x: area.minX, y: area.minY, width: 20, height: area.height)
        case .right: CGRect(x: area.maxX - 20, y: area.minY, width: 20, height: area.height)
        case .pointer: CGRect(x: area.midX - 8, y: area.midY - 10, width: 20, height: 26)
        case .center: CGRect(x: area.midX - 26, y: area.midY - 15, width: 52, height: 30)
        }
        return Path(roundedRect: bar, cornerRadius: 3)
    }
}

/// 截图：长什么样，用什么键，存到哪。
struct CapturePage: View {
    @Bindable var settings: AppSettings
    var permission: PermissionStatus
    let editShortcut: () -> Void

    private static let keys = [("单击", "选中指针下的窗口"), ("拖动", "自己框一块，⇧ 框正方形"), ("↩", "复制，双击选区也行"), ("⌘S", "存成文件"), ("⌘Z", "撤销一处标注"), ("方向键", "挪一个点，⌥ 改大小"), ("右键", "重新选"), ("Esc", "取消")]

    var body: some View {
        Page(title: "截图", detail: "指针移到窗口上就自动套住，也能自己拖一块；标注好再复制或保存") {
            CaptureDemo()
            if !permission.canSeeScreen { Block { ScreenAccessRow(settings: settings, isAllowed: false) } }
            Block {
                Row("截图", symbol: "camera.viewfinder") { ShortcutLink(combo: settings.shortcuts.combo(for: "screenshot"), edit: editShortcut) }
                Line(inset: 48)
                Row("截图识字", detail: "选好就在本机认出文字并复制，不联网", symbol: "text.viewfinder") { ShortcutLink(combo: settings.shortcuts.combo(for: "screenshot-text"), edit: editShortcut) }
                Line(inset: 48)
                Row("保存到", detail: (settings.captureDirectory.path as NSString).abbreviatingWithTildeInPath, symbol: "folder") {
                    if settings.captureFolder != nil { Button("跟随系统截图") { settings.captureFolder = nil }.buttonStyle(PanelButton(isSmall: true)) }
                    Button("换文件夹…", action: chooseFolder).buttonStyle(PanelButton(isSmall: true))
                }
            }
            Block("截的时候") {
                LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], alignment: .leading, spacing: 11) {
                    ForEach(Self.keys, id: \.0) { key, text in
                        HStack(spacing: 10) {
                            Text(key).font(.system(size: 12, weight: .medium)).padding(.horizontal, 7).frame(minWidth: 26, minHeight: 21).background(.primary.opacity(0.08), in: .rect(cornerRadius: 5)).frame(width: 62, alignment: .trailing)
                            Text(text).font(.system(size: 13)).foregroundStyle(.secondary)
                        }
                    }
                }.padding(.horizontal, 14).padding(.vertical, 13)
            }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = settings.captureDirectory
        if panel.runModal() == .OK, let url = panel.url { settings.captureFolder = url.path }
    }
}

struct AIPage: View {
    @Bindable var settings: AppSettings
    @State private var key = ""
    @State private var status = ""
    @State private var testing = false

    var body: some View {
        Page(title: "AI", detail: "翻译、润色、解释这些动作由谁来做") {
            if SystemTranslation.isAvailable {
                Block("翻译", note: "第一次遇到一种语言时，要点一下下载语言包。改过提示词的翻译动作仍然交给 AI。") {
                    SwitchRow("用 macOS 自带的翻译", detail: "译文就在选中的文字旁边，免费，不联网。外文译成中文，中文译成日语。", isOn: $settings.translatesLocally)
                }
            }
            Block(settings.translatesLocally && SystemTranslation.isAvailable ? "其他 AI 动作在哪里看结果" : "结果在哪里看", note: "只有点了 AI 动作，对应的内容才会发出去。「处理文字」一类的动作都在本机完成，不联网。") {
                ForEach(AIRoute.allCases) { route in
                    if route != .card { Line(inset: 48) }
                    ChoiceRow(title: route.label, detail: route == .card ? "在选中的文字旁边直接出结果，原文在输入框里时还能一键替换。" : "提示词和内容会填好，由你自己按发送。不需要密钥。", isOn: settings.aiRoute == route) { settings.aiRoute = route }
                }
            }
            if settings.aiRoute == .card {
                Block("接口") {
                    Row("服务") {
                        Picker("服务", selection: Binding(get: { settings.ai.provider }, set: { settings.ai = .preset($0); loadKey() })) {
                            Text("Claude").tag(AIConfig.Provider.anthropic)
                            Text("OpenAI 兼容接口").tag(AIConfig.Provider.openAICompatible)
                        }.labelsHidden().fixedSize()
                    }
                    Line()
                    field("接口地址") { TextField("接口地址", text: $settings.ai.baseURL) }
                    Line()
                    field("模型") { TextField("模型", text: $settings.ai.model, prompt: Text("模型名称")) }
                    Line()
                    field("API 密钥") { SecureField("API 密钥", text: $key, prompt: Text(settings.ai.isLocal ? "本机服务可以不填" : "只存在钥匙串里")) }
                    Line()
                    Row("", detail: status.isEmpty ? "测试会用这套设置发一句很短的话。" : status) {
                        if testing { ProgressView().controlSize(.small) }
                        Button("保存并测试", action: test).buttonStyle(PanelButton(isPrimary: true)).disabled(testing)
                    }
                }
            }
        }
        .onAppear(perform: loadKey)
    }

    private func field(_ title: String, @ViewBuilder input: () -> some View) -> some View {
        Row(title) { input().labelsHidden().textFieldStyle(.plain).multilineTextAlignment(.leading).padding(.horizontal, 10).frame(width: 380, height: 28).background(.primary.opacity(0.06), in: .rect(cornerRadius: 7)) }
    }

    private func loadKey() {
        key = Keychain.key(for: settings.ai.provider) ?? ""
        status = ""
    }

    private func test() {
        guard Keychain.set(key, for: settings.ai.provider) else { status = "密钥没有保存成功"; return }
        testing = true
        status = ""
        let config = settings.ai, key = key
        Task {
            defer { testing = false }
            do {
                for try await _ in AIClient().stream(config: config, apiKey: key, request: AIRequest(instruction: "只回复一个字：好", text: "")) {}
                status = "可以用了"
            } catch { status = error.localizedDescription }
        }
    }
}


/// 访达里的右键菜单。系统把这类扩展默认关着，只能由用户去打开。
struct FinderPage: View {
    @Bindable var settings: AppSettings
    var isEnabled: Bool
    let openers: [FinderOpener]
    var openSettings: () -> Void = { FinderMenuHost.openExtensionSettings() }

    var body: some View {
        Page(title: "右键菜单", detail: "在访达里和桌面上右键，新建文件、打开终端、转图片、锁屏") {
            Switch("在访达的右键菜单里显示", isOn: $settings.finderMenu).controlSize(.regular)
        } content: {
            if settings.finderMenu {
                Block {
                    if isEnabled { Row("系统里已经打开", detail: "右键没有出现时，按住 ⌥ 右键点程序坞里的访达，选「重新开启」。", symbol: "puzzlepiece.extension") { StatusMark(text: "已打开") } } else {
                        Row("还差一步：在系统里打开", detail: "点右边的按钮，在弹出的列表里找到「捎带」，把它打开。系统规定这一步只能由你来做。", symbol: "puzzlepiece.extension") { Button("去打开", action: openSettings).buttonStyle(PanelButton(isPrimary: true)) }
                    }
                }
            }
            FinderDemo(menu: menu).opacity(settings.finderMenu ? 1 : 0.45)
            Block("摆哪些") {
                ForEach(Array(FinderMenu.Feature.allCases.enumerated()), id: \.element) { index, feature in
                    if index > 0 { Line(inset: 48) }
                    SwitchRow(feature.title, detail: feature.detail, symbol: feature.symbol, isOn: shown(feature.rawValue))
                }
            }.disabled(!settings.finderMenu)
            if !openers.isEmpty, shown(FinderMenu.Feature.open.rawValue).wrappedValue {
                Block("「在这里打开」里放哪些", note: "只列这台 Mac 上装了的。") {
                    ForEach(Array(openers.enumerated()), id: \.element.id) { index, opener in
                        if index > 0 { Line(inset: 48) }
                        SwitchRow(opener.title, symbol: opener.symbol, isOn: shown(opener.id))
                    }
                }.disabled(!settings.finderMenu)
            }
        }
    }

    private var menu: FinderMenu { FinderMenu(features: Set(FinderMenu.Feature.allCases.filter { !settings.finderOff.contains($0.rawValue) }), openers: openers.filter { !settings.finderOff.contains($0.id) }) }

    private func shown(_ id: String) -> Binding<Bool> {
        Binding { !settings.finderOff.contains(id) } set: { if $0 { settings.finderOff.remove(id) } else { settings.finderOff.insert(id) } }
    }
}

/// 在空白处右键和在图片上右键，各长什么样。内容就是现在的设置算出来的。
struct FinderDemo: View {
    let menu: FinderMenu
    var body: some View {
        HStack(alignment: .top, spacing: 22) {
            column("空白处", menu.entries(for: .init(place: .container, folder: "/", items: [])))
            column("图片上", menu.entries(for: .init(place: .items, folder: "/", items: ["/a.png"])))
        }
        .padding(.vertical, 18).frame(maxWidth: .infinity).frame(minHeight: 150, alignment: .top)
        .modifier(BoardSurface(radius: 14)).accessibilityHidden(true)
    }

    private func column(_ title: String, _ entries: [FinderBridge.Entry]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.system(size: 12)).foregroundStyle(Color(nsColor: Palette.label).opacity(0.6)).padding(.leading, 10)
            VStack(alignment: .leading, spacing: 0) {
                if entries.isEmpty { Text("什么都不加").font(.system(size: 13)).opacity(0.5).padding(.horizontal, 10).frame(height: 26) }
                ForEach(entries, id: \.id) { entry in
                    HStack(spacing: 8) {
                        Image(systemName: entry.symbol).font(.system(size: 12)).frame(width: 18)
                        Text(entry.title).font(.system(size: 13))
                        Spacer(minLength: 16)
                        if !entry.children.isEmpty { Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).opacity(0.5) }
                    }.padding(.horizontal, 10).frame(height: 26)
                }
            }
            .foregroundStyle(Color(nsColor: Palette.label)).padding(5).frame(width: 236)
            .background(Color(nsColor: Palette.cell), in: .rect(cornerRadius: 9)).overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(.white.opacity(0.14)) }
        }
    }
}

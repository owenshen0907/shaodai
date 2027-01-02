import AppKit
import Observation
import ShaodaiCore
import SwiftUI
import UniformTypeIdentifiers
import Vision

@Observable
final class HistoryModel {
    enum Shelf: Hashable { case recent, archive, secrets }
    var query = "" { didSet { if query != oldValue { selection = nil; reload() } } }
    var shelf = Shelf.recent { didSet { if shelf != oldValue { selection = nil; reload() } } }
    var filter = ClipFilter.all { didSet { if filter != oldValue { selection = nil; reload() } } }
    private(set) var items: [ClipItem] = []
    private(set) var archivedCount = 0
    private(set) var secrets: [SecretVault.Entry] = []
    var secretSelection: String?
    /// 近期和存档的分界，每次读取时现算。
    var archiveEdge: () -> Date = { Date(timeIntervalSinceNow: -7 * 86400) }
    /// 挑出来准备一起粘贴的，按挑的先后排。
    private(set) var picked: [Int64] = []
    /// 快速取用条里数字和空格平时是快捷操作；按 ⌘F 或点搜索图标后，它们才当普通字输入。
    var isTyping = false
    var selection: Int64? { didSet { if selection != oldValue { loadPreview() } } }
    private(set) var previewText = ""
    private(set) var previewImage: NSImage?
    private(set) var error: String?
    private(set) var thumbnails: [Int64: NSImage] = [:]
    let store: ClipStore
    private var reloadTask: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?

    init(store: ClipStore) { self.store = store }

    var selected: ClipItem? { items.first { $0.id == selection } }

    func reload() {
        reloadTask?.cancel()
        reloadTask = Task {
            do {
                let edge = archiveEdge()
                // 搜索时不分近期和存档，免得用户以为没有了。
                let result = try await store.items(matching: query, filter: filter, in: !query.isEmpty ? .all : shelf == .archive ? .archived(before: edge) : .recent(since: edge))
                let archived = try await store.archivedCount(before: edge)
                if Task.isCancelled { return }
                items = result
                archivedCount = archived
                if shelf == .secrets { reloadSecrets() }
                error = nil
                let alive = Set(result.map(\.id))
                if query.isEmpty, filter == .all { thumbnails = thumbnails.filter { alive.contains($0.key) } }
                // 默认停在最新复制的那条，不是置顶的第一条：打开就按回车，贴的应该是刚复制的。
                if selection.map(alive.contains) != true { selection = (result.first { !$0.pinned } ?? result.first)?.id }
            } catch { self.error = "\(error)" }
        }
    }

    func reloadSecrets() {
        secrets = SecretVault.entries().filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
        if !secrets.contains(where: { $0.name == secretSelection }) { secretSelection = secrets.first?.name }
    }

    func isArchived(_ item: ClipItem) -> Bool { !item.pinned && item.usedAt < archiveEdge() }

    /// 只有文字和链接能合在一起粘贴。
    func togglePick(_ item: ClipItem) {
        if let index = picked.firstIndex(of: item.id) { picked.remove(at: index) }
        else if item.kind == .text || item.kind == .link { picked.append(item.id) }
    }

    func move(_ offset: Int) {
        if shelf == .secrets {
            guard !secrets.isEmpty else { return }
            let index = secrets.firstIndex { $0.name == secretSelection } ?? 0
            secretSelection = secrets[min(max(index + offset, 0), secrets.count - 1)].name
            return
        }
        guard !items.isEmpty else { return }
        let index = items.firstIndex { $0.id == selection } ?? 0
        selection = items[min(max(index + offset, 0), items.count - 1)].id
    }

    /// `large` 是卡片用的，比列表的大，现缩现用，不存库。
    func loadThumbnail(_ id: Int64, large: Bool = false) async {
        guard thumbnails[id] == nil else { return }
        if large {
            guard let image = try? await store.preview(of: id, maxPixel: 380) else { return }
            thumbnails[id] = NSImage(cgImage: image, size: .zero)
        } else {
            guard let data = try? await store.thumbnail(of: id) else { return }
            thumbnails[id] = NSImage(data: data)
        }
    }

    /// 面板收起后什么都不留，下次打开再从库里读。
    func unload() {
        reloadTask?.cancel()
        previewTask?.cancel()
        query = ""
        isTyping = false
        filter = .all
        shelf = .recent
        reloadTask?.cancel()
        items = []
        picked = []
        secrets = []
        secretSelection = nil
        selection = nil
        previewText = ""
        previewImage = nil
        thumbnails = [:]
    }

    private func loadPreview() {
        previewTask?.cancel()
        previewText = ""
        previewImage = nil
        guard let item = selected else { return }
        previewTask = Task {
            if item.kind == .image {
                // 按着方向键快速翻过去的图不解码，停下来的那张才解。
                try? await Task.sleep(for: .milliseconds(60))
                if Task.isCancelled { return }
                let image = try? await store.preview(of: item.id, maxPixel: 1000)
                if !Task.isCancelled { previewImage = image.map { NSImage(cgImage: $0, size: .zero) } }
            } else {
                let text = (try? await store.text(of: item.id)) ?? nil
                // 预览只排版前两万字，粘贴用的仍是全文。
                if !Task.isCancelled { previewText = String((text ?? "").prefix(20_000)) }
            }
        }
    }
}

struct HistoryView: View {
    @Bindable var model: HistoryModel
    var actions = HistoryActions()
    @FocusState private var searching: Bool

    static let size = CGSize(width: 800, height: 520)

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                SegmentBar(options: [(.recent, "近期"), (.archive, "存档"), (.secrets, "钥匙串")], selection: $model.shelf)
                SearchField(text: $model.query, prompt: model.shelf == .secrets ? "搜索名称" : "搜索", focus: $searching)
                // 位置一直留着，换到钥匙串时搜索框不会忽然变宽。
                FilterBar(filter: $model.filter).opacity(model.shelf == .secrets ? 0 : 1).disabled(model.shelf == .secrets).accessibilityHidden(model.shelf == .secrets)
                CloseButton(action: actions.close)
            }.padding(.horizontal, 14).padding(.top, 13).padding(.bottom, 11)
            if let error = model.error {
                ContentUnavailableView("历史读取失败", systemImage: "exclamationmark.triangle", description: Text(error))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.shelf == .secrets {
                secrets
            } else if model.items.isEmpty {
                empty
            } else {
                HStack(spacing: 0) {
                    list.frame(width: 300)
                    preview.padding(.trailing, 14)
                }
            }
            HStack(spacing: 14) {
                if model.shelf == .secrets { if !model.secrets.isEmpty { KeyHint("↩", "验证后粘贴") } } else if !model.items.isEmpty { KeyHint("↩", "粘贴"); KeyHint("⇧↩", "只贴文字"); KeyHint("⌘1–9", "直接贴第几条") }
                Spacer()
            }.padding(.horizontal, 16).frame(height: 30).padding(.vertical, 5)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .modifier(DeskSurface(radius: 18))
        .onAppear { searching = true }
    }

    private var empty: some View {
        if !model.query.isEmpty { EmptyNote(art: .clipboard, title: "没有找到「\(model.query)」", detail: "近期和存档里都没有，换个词试试。") }
        else if model.filter != .all { EmptyNote(art: .clipboard, title: "没有\(model.filter.title)") }
        else if model.shelf == .archive { EmptyNote(art: .archive, title: "存档还是空的", detail: "超过天数的记录会自动移到这里。天数在设置的「剪贴板」里改。") }
        else { EmptyNote(art: .clipboard, title: "还没有记录", detail: "复制文字、图片或文件后会出现在这里。") }
    }

    @ViewBuilder private var secrets: some View {
        if model.secrets.isEmpty {
            EmptyNote(art: .secret, title: model.query.isEmpty ? "还没有存东西" : "没有叫「\(model.query)」的", detail: "选中密钥或密码，用「存进钥匙串」存到这里。只显示名字，取出时要验证是你本人。")
        } else {
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(model.secrets) { entry in
                        HStack(spacing: 10) {
                            Image(systemName: "key.fill").foregroundStyle(Look.accent).frame(width: 20)
                            Text(entry.name).font(.system(size: 13))
                            Spacer()
                            Text(entry.date.formatted(date: .abbreviated, time: .omitted)).font(.system(size: 11)).foregroundStyle(.secondary)
                            Button("粘贴") { actions.pasteSecret(entry.name) }.buttonStyle(PanelButton(isSmall: true))
                            Button { actions.deleteSecret(entry.name) } label: { Image(systemName: "trash") }.buttonStyle(PanelButton(isSmall: true)).help("从钥匙串删除")
                        }
                        .padding(.horizontal, 12).frame(height: 42)
                        .modifier(Lifted(isOn: entry.name == model.secretSelection)).contentShape(.rect)
                        .onTapGesture { model.secretSelection = entry.name }
                    }
                }.padding(8)
            }
        }
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                        if let label = dayLabel(index) {
                            Text(label).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).padding(.leading, 10).padding(.top, index == 0 ? 2 : 10).padding(.bottom, 3)
                        }
                        HistoryRow(item: item, index: index, selected: item.id == model.selection, thumbnail: model.thumbnails[item.id],
                                   isArchived: model.shelf == .recent && model.isArchived(item))
                            .id(item.id)
                            .task { if item.kind == .image { await model.loadThumbnail(item.id) } }
                            .onTapGesture(count: 2) { actions.paste(item, false) }
                            .simultaneousGesture(TapGesture().onEnded { model.selection = item.id })
                    }
                }.padding(8)
            }
            .onChange(of: model.selection) { _, id in if let id { proxy.scrollTo(id) } }
        }
    }

    /// 按天分段，换了一天才写一次。
    private func dayLabel(_ index: Int) -> String? {
        func label(_ item: ClipItem) -> String {
            if item.pinned { return "置顶" }
            if Calendar.current.isDateInToday(item.usedAt) { return "今天" }
            if Calendar.current.isDateInYesterday(item.usedAt) { return "昨天" }
            return item.usedAt.formatted(.dateTime.month().day().weekday())
        }
        let current = label(model.items[index])
        return index > 0 && label(model.items[index - 1]) == current ? nil : current
    }

    @ViewBuilder private var preview: some View {
        if let item = model.selected {
            VStack(spacing: 0) {
                VStack(spacing: 0) {
                Group {
                    if item.kind == .image {
                        if let image = model.previewImage {
                            Image(nsImage: image).resizable().scaledToFit().clipShape(.rect(cornerRadius: 8)).shadow(color: .black.opacity(0.18), radius: 8, y: 3)
                                .frame(maxWidth: image.size.width, maxHeight: image.size.height).padding(20)
                        } else { ProgressView().controlSize(.small) }
                    } else if item.kind == .file {
                        VStack(spacing: 14) {
                            Image(nsImage: AppInfo.fileIcon(item.title)).resizable().scaledToFit().frame(width: 84, height: 84)
                            Text(item.title).font(.system(size: 15, weight: .semibold)).multilineTextAlignment(.center)
                            Text(model.previewText).font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center).lineLimit(6).textSelection(.enabled)
                        }.padding(24)
                    } else if let color = ClipFace.color(item.title) {
                        VStack(spacing: 14) {
                            RoundedRectangle(cornerRadius: 14).fill(color).frame(width: 180, height: 120).overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(Look.hairline) }
                            Text(item.title).font(.system(size: 17, weight: .medium, design: .monospaced)).textSelection(.enabled)
                        }
                    } else {
                        ScrollView {
                            Text(model.previewText).font(.system(size: 13.5)).lineSpacing(4).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(18)
                        }
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(.top, 12)
                Text(details(item)).font(.system(size: 11)).foregroundStyle(Desk.fadedInk).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 18).padding(.vertical, 10)
                }.modifier(PaperSurface()).overlay(alignment: .top) { PaperClip().offset(y: -6) }.padding(.top, 10)
                HStack(spacing: 8) {
                    Button("粘贴") { actions.paste(item, false) }.buttonStyle(PanelButton(isPrimary: true))
                    Button("复制") { actions.copy(item) }.buttonStyle(PanelButton())
                    if item.kind == .image { Button("识别文字") { actions.recognise(item) }.buttonStyle(PanelButton()) }
                    if SecretDetector.name(for: model.previewText) != nil { Button("存进钥匙串…") { actions.keep(item) }.buttonStyle(PanelButton()) }
                    Spacer()
                    HistoryMoreMenu(item: item, actions: actions)
                }.padding(.top, 12)
            }.frame(maxWidth: .infinity)
        } else { Color.clear }
    }

    private func details(_ item: ClipItem) -> String {
        var parts = [item.usedAt.formatted(date: .abbreviated, time: .shortened)]
        if let id = item.sourceBundleID { parts.append(AppInfo.name(id)) }
        if let size = item.pixelSize { parts.append("\(Int(size.width))×\(Int(size.height))") }
        parts.append(ByteCountFormatter.string(fromByteCount: Int64(item.byteSize), countStyle: .file))
        if item.isReduced { parts.append("原图已清理，这是缩影") }
        return parts.joined(separator: " · ")
    }
}

/// 不常用的都收在这里：「建成…」是写进系统自带的应用，「发到…」是其余动作，最后是置顶和删除。
struct HistoryMoreMenu: View {
    let item: ClipItem
    let actions: HistoryActions
    var body: some View {
        let shelves = actions.available().map { ($0.title, $0.actions.filter { $0.accepts(item.kind) }) }.filter { !$0.1.isEmpty }
        let native = shelves.flatMap(\.1).filter(\.kind.createsNatively), rest = shelves.map { ($0.0, $0.1.filter { !$0.kind.createsNatively }) }.filter { !$0.1.isEmpty }
        Menu("更多…") {
            if !native.isEmpty { Menu("建成…") { buttons(native) } }
            if !rest.isEmpty { Menu("发到…") { ForEach(rest, id: \.0) { title, usable in Menu(title) { buttons(usable) } } } }
            Divider()
            Button(item.pinned ? "取消置顶（⌘P）" : "置顶（⌘P）", systemImage: "pin") { actions.togglePin(item) }
            Button("删除（⌘⌫）", systemImage: "trash", role: .destructive) { actions.delete(item) }
        }.menuStyle(.button).buttonStyle(PanelButton()).menuIndicator(.hidden).fixedSize()
    }

    private func buttons(_ list: [ActionItem]) -> some View {
        ForEach(list) { action in Button(action.title, systemImage: action.symbol) { actions.run(action, item) } }
    }
}

struct HistoryRow: View {
    let item: ClipItem
    let index: Int
    let selected: Bool
    let thumbnail: NSImage?
    var isArchived = false
    /// 挑选的次序，从 1 开始。
    var pickOrder: Int?
    var height: CGFloat = 38
    var showsCommand = true

    var body: some View {
        HStack(spacing: 9) {
            Group {
                if let thumbnail { Image(nsImage: thumbnail).resizable().scaledToFill() }
                else if let id = item.sourceBundleID, let icon = AppInfo.icon(id) { Image(nsImage: icon).resizable().scaledToFit() }
                else { Image(systemName: symbol).foregroundStyle(.secondary) }
            }
            .frame(width: 26, height: 26).clipShape(.rect(cornerRadius: 5))
            Text(item.title).font(.system(size: 13)).lineLimit(1).truncationMode(item.kind == .file ? .middle : .tail)
            Spacer(minLength: 4)
            if isArchived { Text(item.usedAt.formatted(.dateTime.month().day())).font(.system(size: 11)).opacity(0.55) }
            if item.pinned { Image(systemName: "pin.fill").font(.system(size: 9)).opacity(0.7) }
            if let pickOrder { PickBadge(order: pickOrder) }
            else if index < 9 { Text((showsCommand ? "⌘" : "") + "\(index + 1)").font(.system(size: 11)).opacity(0.55) }
        }
        .padding(.horizontal, 9).frame(height: height)
        .modifier(Lifted(isOn: selected))
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var symbol: String {
        switch item.kind { case .text: "text.alignleft"; case .link: "link"; case .image: "photo"; case .file: "doc" }
    }
}

/// 选中的那条像一张纸被抽出来，别的留在板上。
struct Lifted: ViewModifier {
    let isOn: Bool
    func body(content: Content) -> some View {
        content.foregroundStyle(isOn ? Desk.ink : Desk.chalk).environment(\.colorScheme, isOn ? .light : .dark)
            .background { if isOn { RoundedRectangle(cornerRadius: 6).fill(Desk.paper).shadow(color: .black.opacity(0.45), radius: 3, y: 2) } }
    }
}

extension ActionItem {
    /// 从历史里能对这类内容用的动作。图片只能给 AI 看；复制、粘贴面板上另有按钮。
    func accepts(_ clip: ClipKind) -> Bool {
        switch clip {
        case .text: kind.needsContent && kind != .openLink
        case .link: kind.needsContent
        case .image: kind == .ai
        case .file: false
        }
    }
}

enum AppInfo {
    private static var icons: [String: NSImage] = [:]
    /// 系统给的图标带着直到 1024 像素的各种尺寸，列表里只画 26 点，缩小后再留着。
    static func icon(_ id: String) -> NSImage? {
        if let cached = icons[id] { return cached }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
        let full = NSWorkspace.shared.icon(forFile: url.path), side = 52
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
                                            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return full }
        autoreleasepool {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
            full.draw(in: CGRect(x: 0, y: 0, width: side, height: side))
            NSGraphicsContext.restoreGraphicsState()
        }
        let small = NSImage(size: CGSize(width: side / 2, height: side / 2))
        small.addRepresentation(bitmap)
        icons[id] = small
        return small
    }
    static func forget() { icons = [:]; Artwork.forget() }

    /// 网站写域名，应用写名字。
    static func name(_ place: PopupRules.Place) -> String {
        switch place { case .site(let host): host; case .app(let id): name(id) }
    }

    /// 按扩展名给图标，不去读那个文件，免得系统问用户能不能访问桌面、下载这些文件夹。
    static func fileIcon(_ name: String) -> NSImage {
        let type = UTType(filenameExtension: (name as NSString).pathExtension) ?? (name.contains(".") ? .data : .folder)
        return NSWorkspace.shared.icon(for: name.contains(" 等 ") ? .data : type)
    }
    /// 默认排除名单里的应用没装时，也要显示人看得懂的名字。
    private static let knownNames = [
        "com.1password.1password": "1Password", "com.agilebits.onepassword7": "1Password 7",
        "com.bitwarden.desktop": "Bitwarden", "org.keepassxc.keepassxc": "KeePassXC",
    ]
    static func name(_ id: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return knownNames[id] ?? id }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }
}

/// 本机识别图片文字，不联网，不需要 AI 密钥。
enum TextRecogniser {
    static func text(in png: Data) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["zh-Hans", "ja-JP", "en-US"]
            request.automaticallyDetectsLanguage = true
            try VNImageRequestHandler(data: png).perform([request])
            return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        }.value
    }
}

struct PickBadge: View {
    let order: Int
    var body: some View {
        Text("\(order)").font(.system(size: 11, weight: .bold)).foregroundStyle(Color(nsColor: Palette.onAccent))
            .frame(width: 18, height: 18).background(Color(nsColor: Palette.accent), in: .circle)
    }
}

/// 历史界面能做的事。完整窗口和快速取用条共用。
struct HistoryActions {
    var close: () -> Void = {}
    var available: () -> [ActionShelf] = { [] }
    var paste: (ClipItem, Bool) -> Void = { _, _ in }
    var pasteMany: ([Int64]) -> Void = { _ in }
    var copy: (ClipItem) -> Void = { _ in }
    var togglePin: (ClipItem) -> Void = { _ in }
    var delete: (ClipItem) -> Void = { _ in }
    var recognise: (ClipItem) -> Void = { _ in }
    var run: (ActionItem, ClipItem) -> Void = { _, _ in }
    var keep: (ClipItem) -> Void = { _ in }
    var pasteSecret: (String) -> Void = { _ in }
    var deleteSecret: (String) -> Void = { _ in }
}

final class HistoryPanelController {
    let model: HistoryModel
    private var panel: FloatingPanel?
    private var keyMonitor: Any?
    private var actions: HistoryActions
    private var place = HistoryPlace.center
    /// 用户设的位置；按 Tab 会临时换成中间的大窗口。
    var preferredPlace: () -> HistoryPlace = { .center }

    init(model: HistoryModel, actions: HistoryActions) {
        self.model = model
        self.actions = actions
        self.actions.close = { [weak self] in self?.hide() }
    }

    var isVisible: Bool { panel != nil }
    func toggle() { isVisible ? hide() : show() }

    func show(at chosen: HistoryPlace? = nil) {
        let isSwitching = panel != nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        place = chosen ?? preferredPlace()
        let panel = FloatingPanel(level: .floating)
        self.panel = panel
        panel.allowsKey = true
        panel.isMovableByWindowBackground = place == .center
        panel.onCancel = { [weak self] in self?.hide() }
        model.reload()
        let area = (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?.visibleFrame ?? .zero
        let frame: CGRect
        if place == .center {
            panel.contentView = FirstClickHostingView(rootView: HistoryView(model: model, actions: actions))
            let size = HistoryView.size
            frame = CGRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2 + area.height * 0.06, width: size.width, height: size.height)
        } else {
            frame = StripView.frame(at: place, in: area, pointer: NSEvent.mouseLocation)
            panel.contentView = FirstClickHostingView(rootView: StripView(model: model, actions: actions, place: place, size: frame.size, expand: { [weak self] in self?.show(at: .center) }))
        }
        panel.setFrame(frame, display: true)
        panel.makeKeyAndOrderFront(nil)
        if !isSwitching { slideIn(panel, to: frame) }
        if keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, event.window === self.panel else { return event }
                return self.handle(event) ? nil : event
            }
        }
    }

    /// 从靠着的那条边滑出来，看得出它是从哪儿来的。系统开了「减弱动态效果」就直接出现。
    private func slideIn(_ panel: NSPanel, to frame: CGRect) {
        let offset: CGPoint
        switch place {
        case .bottom: offset = CGPoint(x: 0, y: -28)
        case .top: offset = CGPoint(x: 0, y: 28)
        case .left: offset = CGPoint(x: -28, y: 0)
        case .right: offset = CGPoint(x: 28, y: 0)
        case .pointer, .center: return
        }
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        panel.setFrameOrigin(CGPoint(x: frame.minX + offset.x, y: frame.minY + offset.y))
        panel.alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrameOrigin(frame.origin)
            panel.animator().alphaValue = 1
        }
    }

    /// 收起就整个拆掉。面板打开时要用的几十兆，不该在后台一直占着。
    /// 在大窗口里停在某一条上。
    func reveal(_ id: Int64) {
        show(at: .center)
        model.selection = id
    }

    func hide() {
        guard let panel else { return }
        panel.orderOut(nil)
        panel.contentView = nil
        self.panel = nil
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        model.unload()
        AppInfo.forget()
        Memory.relieve()
    }

    private func handle(_ event: NSEvent) -> Bool {
        // 正在用输入法选字时，方向键和回车归输入法。
        if let editor = panel?.firstResponder as? NSTextView, editor.hasMarkedText() { return false }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift]), command = modifiers.contains(.command)
        let isStrip = place != .center, isPlain = modifiers.isEmpty && model.query.isEmpty && !model.isTyping
        switch event.keyCode {
        case 125 where !place.isHorizontal: model.move(1); return true
        case 126 where !place.isHorizontal: model.move(-1); return true
        // 横条里左右键选卡片；正在搜索时让给光标，用上下键选。
        case 124 where place.isHorizontal && model.query.isEmpty, 125 where place.isHorizontal: model.move(1); return true
        case 123 where place.isHorizontal && model.query.isEmpty, 126 where place.isHorizontal: model.move(-1); return true
        case 36, 76:
            if model.shelf == .secrets {
                if let name = model.secretSelection { actions.pasteSecret(name) }
            } else if !model.picked.isEmpty { actions.pasteMany(model.picked) }
            else if let item = model.selected { actions.paste(item, event.modifierFlags.contains(.shift)) }
            return true
        case 48 where isStrip: show(at: .center); return true
        // 没在打字时，空格用来挑选，凑齐了一起粘贴。
        case 49 where isStrip && isPlain && model.shelf == .recent:
            if let item = model.selected { model.togglePick(item) }
            return true
        // 搜索框里有字时，⌘⌫ 是删搜索词，不能误删记录。
        case 51 where command && model.query.isEmpty && model.shelf != .secrets:
            if let item = model.selected { actions.delete(item) }
            return true
        default: break
        }
        guard let key = event.charactersIgnoringModifiers else { return false }
        if command, key == "w" { hide(); return true }
        guard model.shelf != .secrets else { return false }
        if command, key == "f" { model.isTyping = true; return true }
        if command, key == "p", let item = model.selected { actions.togglePin(item); return true }
        // 快速取用条里直接按数字就行；大窗口的搜索框一直有焦点，要加 ⌘。
        if let number = Int(key), (1...9).contains(number), command || (isStrip && isPlain) {
            if number <= model.items.count { actions.paste(model.items[number - 1], false) }
            return true
        }
        return false
    }
}

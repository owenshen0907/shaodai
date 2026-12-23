import AppKit
import ShunshouCore
import SwiftUI

/// 快速取用条：从屏幕一边滑出来，或者开在鼠标旁边。只管「快点拿到刚才那条」，翻旧账去大窗口。
struct StripView: View {
    @Bindable var model: HistoryModel
    var actions = HistoryActions()
    let place: HistoryPlace
    let size: CGSize
    var expand: () -> Void = {}
    @FocusState private var searching: Bool

    static func frame(at place: HistoryPlace, in area: CGRect, pointer: CGPoint) -> CGRect {
        let gap: CGFloat = 10
        switch place {
        case .bottom, .top:
            let size = CGSize(width: min(area.width - gap * 2, 1480), height: 270)
            return CGRect(x: area.midX - size.width / 2, y: place == .bottom ? area.minY + gap : area.maxY - size.height - gap, width: size.width, height: size.height)
        case .left, .right:
            let size = CGSize(width: 340, height: min(area.height - gap * 2, 820))
            return CGRect(x: place == .left ? area.minX + gap : area.maxX - size.width - gap, y: area.midY - size.height / 2, width: size.width, height: size.height)
        case .pointer, .center:
            let size = CGSize(width: 340, height: min(area.height - gap * 2, 460))
            // 选中的第一条正好在指针旁边；放不下就往里收。
            let x = min(max(pointer.x - 40, area.minX + gap), area.maxX - size.width - gap)
            let y = min(max(pointer.y - size.height + 60, area.minY + gap), area.maxY - size.height - gap)
            return CGRect(x: x, y: y, width: size.width, height: size.height)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if let error = model.error {
                Text(error).foregroundStyle(.secondary).padding().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.items.isEmpty {
                EmptyNote(art: .clipboard, title: !model.query.isEmpty ? "没有找到「\(model.query)」" : model.filter == .all ? "还没有记录" : "近期没有\(model.filter.title)",
                          detail: !model.query.isEmpty ? "近期和存档里都没有。" : model.filter == .all ? "复制文字、图片或文件后会出现在这里。" : nil, height: 72)
            } else if place.isHorizontal { cards } else { rows }
        }
        .frame(width: size.width, height: size.height)
        .modifier(PanelSurface(radius: 16))
        .onAppear { searching = true }
    }

    @ViewBuilder private var header: some View {
        if place.isHorizontal {
            HStack(spacing: 10) {
                search.frame(width: 250)
                FilterBar(filter: $model.filter)
                Spacer(minLength: 8)
                hints
                pasteTogether
                more
                CloseButton(action: actions.close)
            }.padding(.horizontal, 14).frame(height: 52)
        } else {
            VStack(spacing: 8) {
                HStack(spacing: 8) { search; more; CloseButton(action: actions.close) }
                HStack { FilterBar(filter: $model.filter); Spacer(minLength: 0); pasteTogether }
            }.padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 8)
        }
    }

    private var search: some View { SearchField(text: $model.query, prompt: "直接打字就搜", focus: $searching) }
    private var more: some View { RoundButton(symbol: "arrow.up.left.and.arrow.down.right", help: "打开大窗口：预览、存档、钥匙串（Tab）", action: expand) }

    @ViewBuilder private var pasteTogether: some View {
        if !model.picked.isEmpty { Button("粘贴 \(model.picked.count) 条") { actions.pasteMany(model.picked) }.buttonStyle(PanelButton(isPrimary: true, isSmall: true)).help("按挑选的先后合成一段，每条一行（↩）") }
    }

    /// 只写现在用得上的几个，放不下就不写。
    private var hints: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                KeyHint(model.isTyping ? "↩" : "1–9", "粘贴")
                if !model.isTyping { KeyHint("空格", "挑几条一起贴") }
                KeyHint("tab", "大窗口")
            }
            Color.clear.frame(width: 0, height: 0)
        }
    }

    private func pickOrder(_ item: ClipItem) -> Int? { model.picked.firstIndex(of: item.id).map { $0 + 1 } }

    private var cards: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 10) {
                    ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                        StripCard(item: item, index: index, selected: item.id == model.selection, thumbnail: model.thumbnails[item.id], isArchived: model.isArchived(item), pickOrder: pickOrder(item))
                            .id(item.id)
                            .task { if item.kind == .image { await model.loadThumbnail(item.id, large: true) } }
                            .modifier(PickOrPaste(item: item, model: model, actions: actions))
                    }
                }.padding(.horizontal, 14).padding(.top, 2).padding(.bottom, 14)
            }
            .onChange(of: model.selection) { _, id in if let id { proxy.scrollTo(id) } }
        }
    }

    private var rows: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 1) {
                    ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                        HistoryRow(item: item, index: index, selected: item.id == model.selection, thumbnail: model.thumbnails[item.id], isArchived: model.isArchived(item), pickOrder: pickOrder(item), height: 42, showsCommand: false)
                            .id(item.id)
                            .task { if item.kind == .image { await model.loadThumbnail(item.id) } }
                            .modifier(PickOrPaste(item: item, model: model, actions: actions))
                    }
                }.padding(.horizontal, 8).padding(.bottom, 8)
            }
            .onChange(of: model.selection) { _, id in if let id { proxy.scrollTo(id) } }
            Divider()
            hints.frame(maxWidth: .infinity).frame(height: 32)
        }
    }
}

/// 点一下就粘贴；按着 ⌘ 点是挑选。右键有其余操作。
private struct PickOrPaste: ViewModifier {
    let item: ClipItem
    let model: HistoryModel
    let actions: HistoryActions
    func body(content: Content) -> some View {
        content
            .onTapGesture { NSEvent.modifierFlags.contains(.command) ? model.togglePick(item) : actions.paste(item, false) }
            .contextMenu {
                Button("粘贴") { actions.paste(item, false) }
                Button("纯文字粘贴") { actions.paste(item, true) }
                Button("复制") { actions.copy(item) }
                if item.kind == .image { Button("识别文字") { actions.recognise(item) } }
                let native = actions.available().flatMap(\.actions).filter { $0.kind.createsNatively && $0.accepts(item.kind) }
                if !native.isEmpty { Menu("建成…") { ForEach(native) { action in Button(action.title, systemImage: action.symbol) { actions.run(action, item) } } } }
                Divider()
                Button(item.pinned ? "取消置顶" : "置顶") { actions.togglePin(item) }
                Button("删除", role: .destructive) { actions.delete(item) }
            }
            .accessibilityAddTraits(.isButton)
    }
}

private struct StripCard: View {
    let item: ClipItem
    let index: Int
    let selected: Bool
    let thumbnail: NSImage?
    let isArchived: Bool
    let pickOrder: Int?

    static let size = CGSize(width: 212, height: 202)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                if let id = item.sourceBundleID, let icon = AppInfo.icon(id) { Image(nsImage: icon).resizable().frame(width: 18, height: 18) }
                Text(item.sourceBundleID.map(AppInfo.name) ?? "").font(.system(size: 11.5, weight: .medium)).lineLimit(1)
                Spacer(minLength: 4)
                if item.pinned { Image(systemName: "pin.fill").font(.system(size: 9)).foregroundStyle(Look.accent) }
                Text(when).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).layoutPriority(1)
            }.padding(.horizontal, 11).frame(height: 34)
            ClipFace(item: item, thumbnail: thumbnail).padding(.horizontal, 11)
            HStack(spacing: 6) {
                Text(meta).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 2)
                if let pickOrder { PickBadge(order: pickOrder) }
                else if index < 9 { Text("\(index + 1)").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).frame(width: 18, height: 18).background(.primary.opacity(0.07), in: .rect(cornerRadius: 5)) }
            }.padding(.horizontal, 11).frame(height: 32)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background(Look.card, in: .rect(cornerRadius: 13))
        .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(selected ? Look.accent : Look.hairline, lineWidth: selected ? 2.5 : 0.5) }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private var meta: String {
        switch item.kind {
        case .image: (item.pixelSize.map { "\(Int($0.width))×\(Int($0.height))" } ?? "图片") + (item.isReduced ? " · 缩影" : "")
        case .file: "文件"
        case .link: "链接"
        case .text: "文字"
        }
    }

    private var when: String {
        isArchived ? "存档 · " + item.usedAt.formatted(.dateTime.month().day()) : item.usedAt.formatted(.relative(presentation: .named, unitsStyle: .abbreviated))
    }
}

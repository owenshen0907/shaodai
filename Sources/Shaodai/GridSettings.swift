import AppKit
import ShaodaiCore
import SwiftUI

/// 「九宫格」和「屏幕的角和边」两页：左边是那张九宫格（或屏幕），点中一格，右边挑一个动作放进去。
struct LayoutPage: View {
    enum Surface: Hashable { case grid, edges }

    @Bindable var settings: AppSettings
    var isRefused = false
    var isAvailable: (ActionItem) -> Bool = { _ in true }
    var surface = Surface.grid
    @State var app: String?
    @State var groupID: String?
    @State var selected = Slot.d
    /// 屏幕角上两种用法各放各的：停一下，或连点两下。
    @State var edgeTrigger = Trigger.corner
    @State private var query = ""
    @FocusState private var isSearching: Bool
    @State private var extraApps: [String] = []
    @State var choosingKit = false

    private var scope: LayoutScope { surface == .edges ? LayoutScope(trigger: edgeTrigger) : LayoutScope(app: app) }
    private var kit: Kit { Kit.find(settings.layout.kit) ?? Kit.all[0] }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if surface == .grid { header } else {
                PageHeader(title: "屏幕的角和边", detail: "指针推到角上停一下，或者连点两下，就锁屏、睡眠、打开历史") { Switch("屏幕的角和边", isOn: $settings.corners).controlSize(.regular) }
            }
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 12) {
                    if surface == .grid { gridSide } else { edgeSide }
                    Spacer(minLength: 0)
                }.frame(width: 396)
                library
            }
            if let error = settings.saveError { Text(error).font(.system(size: 12)).foregroundStyle(Look.danger) }
        }
        .padding(.horizontal, 28).padding(.top, 30).padding(.bottom, 22)
        .sheet(isPresented: $choosingKit) { KitPicker(settings: settings).tint(Look.accent) }
    }

    private var header: some View {
        let edited = settings.layout.editedSlots.count
        return PageHeader(title: "九宫格", detail: "现在是「\(kit.title)」这一套" + (edited == 0 ? "：" + kit.examples.joined(separator: "、") : "，你改过 \(edited) 格，换一套时会留着")) {
            if settings.previousLayout != nil { Button("换回上一套") { groupID = nil; settings.restorePreviousLayout() }.buttonStyle(PanelButton()) }
            Button("按岗位换一套…") { choosingKit = true }.buttonStyle(PanelButton())
        }
    }

    // MARK: 九宫格

    @ViewBuilder private var gridSide: some View {
        if let group = groupID.flatMap(settings.layout.group) { groupHeader(group) } else { appRow }
        Grid(horizontalSpacing: 7, verticalSpacing: 7) {
            ForEach(0..<3) { row in
                GridRow { ForEach(Slot.allCases.filter { $0.row == row }, id: \.self) { tile($0).frame(height: 82) } }
            }
        }
        .padding(9)
        .modifier(BoardSurface(radius: 16))
        if let app, groupID == nil { Text("颜色淡的格子和「所有应用」一样；改过的只在「\(AppInfo.name(app))」里生效。").font(.callout).foregroundStyle(.secondary) }
        howTo
    }

    private var apps: [String] {
        Array(Set(settings.layout.overrides.compactMap(\.scope.app) + extraApps)).sorted { AppInfo.name($0).localizedStandardCompare(AppInfo.name($1)) == .orderedAscending }
    }

    private var appRow: some View {
        HStack(spacing: 6) {
            chip(isOn: app == nil) { app = nil } label: { Text("所有应用") }
            ForEach(apps, id: \.self) { id in
                chip(isOn: app == id) { app = id } label: {
                    HStack(spacing: 5) {
                        if let icon = AppInfo.icon(id) { Image(nsImage: icon).resizable().frame(width: 15, height: 15) }
                        Text(AppInfo.name(id)).lineLimit(1)
                    }
                }
            }
            chip(isOn: false) { if let id = AppPicker.choose() { extraApps.append(id); app = id } } label: { Text(apps.isEmpty ? "＋ 某个应用里不一样" : "＋") }
                .help("选一个应用，只改它里面不同的格子，其余跟着「所有应用」走")
            Spacer(minLength: 0)
        }.font(.callout)
    }

    private func chip(isOn: Bool, _ action: @escaping () -> Void, @ViewBuilder label: () -> some View) -> some View {
        Button(action: action) { label().padding(.horizontal, 9).frame(height: 24) }
            .buttonStyle(.plain)
            .background(isOn ? Look.selected : Color.primary.opacity(0.06), in: .rect(cornerRadius: 7))
            .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func groupHeader(_ group: ActionGroup) -> some View {
        HStack(spacing: 8) {
            Button { groupID = nil } label: { Label("返回第一层", systemImage: "chevron.left") }.buttonStyle(PanelButton(isSmall: true))
            TextField("分组名称", text: Binding(get: { group.title }, set: { title in
                if let index = settings.layout.groups.firstIndex(where: { $0.id == group.id }) { settings.layout.groups[index].title = title }
            })).labelsHidden().textFieldStyle(.roundedBorder).frame(maxWidth: 150)
            Spacer()
            Button("删除分组", role: .destructive) { groupID = nil; settings.layout.removeGroup(group.id) }.buttonStyle(PanelButton(isSmall: true))
        }.frame(height: 24)
    }

    private func current(_ slot: Slot) -> Cell {
        groupID.map { settings.layout.group($0)?.cells[slot] ?? .empty } ?? settings.layout.cell(slot, in: scope).cell
    }

    private func isInherited(_ slot: Slot) -> Bool { groupID == nil && scope.app != nil && settings.layout.cell(slot, in: scope).from != scope }

    private func tile(_ slot: Slot) -> some View {
        let isBack = groupID != nil && slot == .s, cell = current(slot), inherited = isInherited(slot)
        let (title, symbol) = isBack ? ("返回", "arrow.uturn.left") : describe(cell)
        return CellTile(letter: slot.letter, arrow: slot == .s ? nil : slot.arrow, title: title, symbol: symbol, isSelected: selected == slot && !isBack,
                        opensGroup: { if case .group = cell { true } else { false } }()) {
            // 再点一次已经选中的分组，就进到里面。
            if case .group(let id) = cell, selected == slot { groupID = id; selected = .q } else if !isBack { selected = slot }
        } drop: { put(.action($0), at: slot); selected = slot }
            .opacity(isBack ? 0.5 : inherited ? 0.55 : 1)
            .disabled(isBack)
    }

    /// 拿正选着的这一格举例，比抽象地讲四种手法好懂。
    private var howTo: some View {
        let title = describe(current(selected)).0, hold = settings.holdKey.label
        let outer = groupID.flatMap { id in Slot.allCases.first { settings.layout.cell($0, in: LayoutScope(app: app)).cell == .group(id) } }
        let keys = [outer, selected].compactMap { $0?.letter }.joined(separator: "，再按 ")
        let moves = [outer, selected].compactMap { $0?.directionName }.joined(separator: "，再往")
        let canSlide = selected != .s && outer != .s
        return VStack(alignment: .leading, spacing: 9) {
            Text(current(selected) == .empty ? "这一格还是空的，从右边挑一个" : "「\(title)」可以这样用").font(.callout.weight(.semibold))
            usage("keyboard", "按住\(hold)，按 \(keys)", $settings.holdKeys)
            usage("arrow.up.right", canSlide ? "按住\(hold)，指针往\(moves)移，松手" : "中间这格只能按键", $settings.holdMove, enabled: canSlide)
            usage("computermouse", canSlide ? "按住鼠标右键往\(moves)滑，松手" : "中间这格只能按键", $settings.rightSwipe, enabled: canSlide)
            HStack {
                Text("按住的键").foregroundStyle(.secondary)
                Picker("按住的键", selection: $settings.holdKey) { ForEach(HoldKey.allCases) { Text($0.label).tag($0) } }.labelsHidden().fixedSize()
                Spacer()
                Text("开关对整张九宫格生效").foregroundStyle(.secondary)
            }.font(.callout)
            if isRefused { Text("系统没有允许拦截按键，手势没有启动。请先在「通用」里完成授权。").font(.callout).foregroundStyle(Look.danger) }
        }
        .padding(14)
        .background(Look.surface, in: .rect(cornerRadius: 12)).overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.07)) }
    }

    private func usage(_ symbol: String, _ text: String, _ isOn: Binding<Bool>, enabled: Bool = true) -> some View {
        HStack(spacing: 9) {
            Image(systemName: symbol).frame(width: 18).foregroundStyle(.secondary)
            Text(text).foregroundStyle(isOn.wrappedValue && enabled ? .primary : .secondary)
            Spacer()
            Toggle(text, isOn: isOn).labelsHidden().toggleStyle(.switch).controlSize(.mini).tint(Look.accent)
        }
    }

    // MARK: 屏幕的角和边

    @ViewBuilder private var edgeSide: some View {
        SegmentBar(options: [(Trigger.corner, "停一下"), (.tap, "连点两下")], selection: $edgeTrigger)
        ZStack {
            RoundedRectangle(cornerRadius: 14).fill(Color(nsColor: Palette.board))
            RoundedRectangle(cornerRadius: 14).strokeBorder(.primary.opacity(0.15))
            Text("你的屏幕").font(.callout).foregroundStyle(Color(nsColor: Palette.label).opacity(0.45))
            VStack(spacing: 0) {
                ForEach(0..<3) { row in
                    HStack(spacing: 0) {
                        ForEach(Slot.allCases.filter { $0.row == row }, id: \.self) { slot in
                            if slot == .s { Color.clear } else {
                                edgeTile(slot).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: Alignment(horizontal: [.leading, .center, .trailing][slot.column], vertical: [.top, .center, .bottom][slot.row]))
                            }
                        }
                    }
                }
            }.padding(7)
        }
        .frame(height: 262)
        .opacity(settings.corners ? 1 : 0.6)
        VStack(alignment: .leading, spacing: 6) {
            Text(edgeTrigger == .corner ? "锁屏、睡眠这类会打断你的，要停满一秒，旁边有提示，移开就取消。其余的一停就执行。" : "放了动作的位置会等第二下。只点一下照样能点到那里的菜单，慢三分之一秒。")
            Text("空着的位置完全不响应。边只认中间一半，去够菜单栏和滚动条不会误触；拖着东西经过也不算。")
            if edgeTrigger == .corner, settings.panelAtTop, selected == .w { Text("上边现在用来打开小面板。在「通用」里关掉，才轮到这里放的动作。").foregroundStyle(.orange) }
            if settings.corners, edgeTrigger == .corner, !SystemCorners.occupied.isEmpty {
                Text("系统自己的「触发角」也用了\(SystemCorners.occupied.joined(separator: "、"))，两边会同时响应。").foregroundStyle(.orange)
            }
        }.font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func edgeTile(_ slot: Slot) -> some View {
        let cell = settings.layout.cell(slot, in: scope).cell, isPanel = edgeTrigger == .corner && slot == .w && settings.panelAtTop
        let (title, symbol) = isPanel ? ("小面板", "menubar.rectangle") : describe(cell)
        let other = settings.layout.cell(slot, in: LayoutScope(trigger: edgeTrigger == .corner ? .tap : .corner)).cell
        return CellTile(letter: nil, arrow: nil, title: cell == .empty && !isPanel ? slot.edgeName : title, symbol: symbol, isSelected: selected == slot, opensGroup: false, isCompact: true,
                        note: other == .empty ? nil : (edgeTrigger == .corner ? "点两下 " : "停一下 ") + describe(other).0) {
            selected = slot
        } drop: { put(.action($0), at: slot); selected = slot }
            .frame(width: 104, height: 50)
    }

    // MARK: 动作库

    private var target: String {
        if surface == .edges { return selected.edgeName }
        if let group = groupID.flatMap(settings.layout.group) { return "「\(group.title)」里的 \(selected.letter)" }
        return " \(selected.letter) 格"
    }

    private var library: some View {
        let cell = current(selected)
        let shelves = settings.shelves.map { shelf in ActionShelf(title: shelf.title, actions: shelf.actions.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }) }.filter { !$0.actions.isEmpty }
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("放进\(target)").font(.system(size: 13, weight: .semibold))
                Spacer()
                if scope.app != nil, groupID == nil, !isInherited(selected) { Button("恢复沿用") { settings.layout.set(nil, at: selected, in: scope) }.buttonStyle(PanelButton(isSmall: true)) }
                if cell != .empty { Button("留空") { put(.empty, at: selected) }.buttonStyle(PanelButton(isSmall: true)) }
            }.frame(height: 24)
            SearchField(text: $query, prompt: "搜索动作", focus: $isSearching)
            ScrollViewReader { proxy in
                List {
                    if groupID == nil, query.isEmpty {
                        Section("分组：一格里再放八个动作") {
                            ForEach(settings.layout.groups) { group in
                                choice(group.title, group.symbol, isOn: cell == .group(group.id)) { put(.group(group.id), at: selected) }
                                    .contextMenu { Button("编辑里面的动作") { groupID = group.id; selected = .q } }
                            }
                            Button {
                                let group = ActionGroup(title: "新分组")
                                settings.layout.groups.append(group)
                                put(.group(group.id), at: selected)
                                if surface == .grid { groupID = group.id; selected = .q }
                            } label: {
                                HStack(spacing: 9) { Image(systemName: "plus").frame(width: 18).foregroundStyle(.secondary); Text("新建分组"); Spacer() }.contentShape(.rect)
                            }.buttonStyle(.plain)
                        }
                    }
                    ForEach(shelves, id: \.title) { shelf in
                        Section(shelf.title) {
                            ForEach(shelf.actions) { action in
                                choice(action.title, action.symbol, isOn: cell == .action(action.id), isAvailable: isAvailable(action)) { put(.action(action.id), at: selected) }
                                    .draggable(action.id)
                                    .id(action.id)
                                    .help(isAvailable(action) ? ActionRunner.destination(action, staysLocal: settings.staysLocal(action)) : "没有装对应的应用")
                            }
                        }
                    }
                }
                .listStyle(.inset).scrollContentBackground(.hidden).background(Look.surface)
                .clipShape(.rect(cornerRadius: 12))
                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.07)) }
                .onChange(of: selected) { if case .action(let id) = current(selected) { withAnimation { proxy.scrollTo(id, anchor: .center) } } }
            }
            if case .group(let id) = cell, groupID == nil, surface == .grid {
                Button("编辑「\(describe(cell).0)」里面的动作") { groupID = id; selected = .q }.buttonStyle(PanelButton())
            } else { Text("点一下放进去，或者直接拖到格子上。").font(.callout).foregroundStyle(.secondary) }
        }
    }

    private func choice(_ title: String, _ symbol: String, isOn: Bool, isAvailable: Bool = true, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: symbol).frame(width: 18).foregroundStyle(.secondary)
                Text(title)
                if !isAvailable { Text("没装").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                if isOn { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Look.onAccent).frame(width: 18, height: 18).background(Look.accent, in: .circle) }
            }.contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func describe(_ cell: Cell) -> (String, String?) {
        switch cell {
        case .action(let id): settings.action(id).map { ($0.title, $0.symbol) } ?? ("动作已移除", "questionmark")
        case .group(let id): settings.layout.group(id).map { ($0.title, $0.symbol) } ?? ("分组已移除", "questionmark")
        case .empty: ("空", nil)
        }
    }

    private func put(_ cell: Cell, at slot: Slot) {
        if let groupID { settings.layout.setGroupCell(cell, at: slot, group: groupID) } else { settings.layout.set(cell, at: slot, in: scope) }
    }
}

/// 一格。九宫格、屏幕示意图和模板预览共用。
struct CellTile: View {
    var letter: String?
    var arrow: String?
    let title: String
    let symbol: String?
    var isSelected = false
    var opensGroup = false
    var isCompact = false
    /// 同一个位置的另一种用法放了什么。
    var note: String?
    var press: () -> Void = {}
    var drop: (String) -> Void = { _ in }
    @State private var isTargeted = false

    var body: some View {
        Button(action: press) {
            Group {
                if isCompact {
                    VStack(spacing: 2) {
                        HStack(spacing: 6) {
                            Image(systemName: symbol ?? "plus").font(.system(size: 12, weight: .medium)).opacity(symbol == nil ? 0.4 : 1)
                            Text(title).font(.system(size: 11.5, weight: .medium)).lineLimit(1).opacity(symbol == nil ? 0.5 : 1)
                        }
                        if let note { Text(note).font(.system(size: 10)).lineLimit(1).opacity(0.6) }
                    }.padding(.horizontal, 6)
                } else {
                    VStack(spacing: 5) {
                        Image(systemName: symbol ?? "plus").font(.system(size: 17, weight: .medium)).opacity(symbol == nil ? 0.35 : 1)
                        Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1).opacity(symbol == nil ? 0.5 : 1)
                    }.padding(.top, letter == nil ? 0 : 8)
                }
            }
            .foregroundStyle(Color(nsColor: Palette.label))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .topLeading) {
                if let letter { Text(letter).font(.system(size: 11, weight: .bold)).foregroundStyle(Color(nsColor: Palette.accent)).padding(7) }
            }
            .overlay(alignment: .topTrailing) {
                if opensGroup { Text("›").font(.system(size: 15, weight: .bold)).foregroundStyle(Color(nsColor: Palette.accent)).padding(.horizontal, 8).padding(.top, 2) }
                else if let arrow { Image(systemName: arrow).font(.system(size: 9, weight: .bold)).foregroundStyle(Color(nsColor: Palette.label).opacity(0.4)).padding(8) }
            }
            .background(Color(nsColor: Palette.cell), in: .rect(cornerRadius: 10))
            .overlay { if isSelected || isTargeted { RoundedRectangle(cornerRadius: 10).strokeBorder(Color(nsColor: Palette.accent), lineWidth: 2) } }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .dropDestination(for: String.self) { items, _ in
            guard let id = items.first else { return false }
            drop(id)
            return true
        } isTargeted: { isTargeted = $0 }
        .accessibilityLabel([letter, title].compactMap { $0 }.joined(separator: "："))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private extension Slot {
    var arrow: String {
        switch self {
        case .q: "arrow.up.left"
        case .w: "arrow.up"
        case .e: "arrow.up.right"
        case .a: "arrow.left"
        case .s: "circle"
        case .d: "arrow.right"
        case .z: "arrow.down.left"
        case .x: "arrow.down"
        case .c: "arrow.down.right"
        }
    }

    var directionName: String { ["左上", "上", "右上", "左", "中间", "右", "左下", "下", "右下"][Slot.allCases.firstIndex(of: self)!] }
    var edgeName: String { ["左上角", "上边", "右上角", "左边", "", "右边", "左下角", "下边", "右下角"][Slot.allCases.firstIndex(of: self)!] }
}

/// 「你平时主要做什么？」选一套，先看清楚再换。
struct KitPicker: View {
    @Bindable var settings: AppSettings
    @State var chosen: Kit = Kit.all[0]
    @State private var keepsEdits = true
    @State private var engine = ""
    @Environment(\.dismiss) private var dismiss

    private static let engines = [("Google", "https://www.google.com/search?q={text}"), ("必应", "https://cn.bing.com/search?q={text}"), ("百度", "https://www.baidu.com/s?wd={text}")]

    init(settings: AppSettings, chosen: Kit? = nil) {
        self.settings = settings
        _chosen = State(initialValue: chosen ?? Kit.find(settings.layout.kit) ?? Kit.all[0])
        _engine = State(initialValue: settings.action("search")?.template ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("你平时主要做什么？").font(.title2.weight(.semibold))
                Text("选一套先用着，每一格之后都能单独改，也能随时换回来。").foregroundStyle(.secondary)
            }
            HStack(alignment: .top, spacing: 16) {
                VStack(spacing: 3) { ForEach(Kit.all) { row($0) } }.frame(width: 256)
                preview
            }
            Divider()
            options
            HStack {
                Spacer()
                Button(settings.hasChosenKit ? "取消" : "先不选") { settings.hasChosenKit = true; dismiss() }.buttonStyle(PanelButton()).keyboardShortcut(.cancelAction)
                Button("用「\(chosen.title)」这一套", action: apply).buttonStyle(PanelButton(isPrimary: true)).keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 700)
    }

    private func row(_ kit: Kit) -> some View {
        Button { chosen = kit } label: {
            HStack(spacing: 11) {
                Image(systemName: kit.symbol).font(.system(size: 15)).frame(width: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(kit.title).font(.system(size: 13, weight: .semibold))
                    Text(kit.examples[0]).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).frame(height: 44)
            .background(kit == chosen ? Look.selected : .clear, in: .rect(cornerRadius: 9))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(kit == chosen ? .isSelected : [])
    }

    /// 预览的就是换完之后的样子，留着的格子也算在内。
    private var result: ShaodaiCore.GridLayout { settings.layout.applying(chosen, keepsEdits: keepsEdits) }

    private var preview: some View {
        let result = result
        return VStack(alignment: .leading, spacing: 10) {
            Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                ForEach(0..<3) { index in
                    GridRow {
                        ForEach(Slot.allCases.filter { $0.row == index }, id: \.self) { slot in
                            let (title, symbol, isGroup) = describe(result.base[slot] ?? .empty, in: result)
                            CellTile(letter: slot.letter, title: title, symbol: symbol, opensGroup: isGroup).frame(height: 62).allowsHitTesting(false)
                        }
                    }
                }
            }
            .padding(8)
            .background(Color(nsColor: Palette.board), in: .rect(cornerRadius: 14))
            VStack(alignment: .leading, spacing: 5) {
                ForEach(result.groups.filter { group in result.base.values.contains(.group(group.id)) }) { group in
                    Text("\(Text(group.title + " ›").fontWeight(.semibold))  \(Text(members(group)).foregroundStyle(.secondary))")
                        .font(.callout).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
            }
        }.frame(maxWidth: .infinity, minHeight: 372, alignment: .topLeading)
    }

    private func members(_ group: ActionGroup) -> String {
        Slot.allCases.compactMap { slot in if case .action(let id) = group.cells[slot] { settings.action(id)?.title } else { nil } }.joined(separator: "、")
    }

    private func describe(_ cell: Cell, in layout: ShaodaiCore.GridLayout) -> (String, String?, Bool) {
        switch cell {
        case .action(let id): (settings.action(id)?.title ?? id, settings.action(id)?.symbol, false)
        case .group(let id): (layout.group(id)?.title ?? id, layout.group(id)?.symbol, true)
        case .empty: ("空", nil, false)
        }
    }

    private var aiCount: Int {
        Set((Array(chosen.base.values) + chosen.groups.flatMap { Array($0.cells.values) }).compactMap { cell in
            if case .action(let id) = cell, let action = settings.action(id), action.kind == .ai, !settings.staysLocal(action) { id } else { nil }
        }).count
    }

    @ViewBuilder private var options: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 9) {
            GridRow {
                Text("搜索用").foregroundStyle(.secondary)
                Picker("搜索用", selection: $engine) {
                    ForEach(Self.engines, id: \.1) { Text($0.0).tag($0.1) }
                    if !Self.engines.contains(where: { $0.1 == engine }) { Text("自己填的网址").tag(engine) }
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
            }
            if aiCount > 0 {
                GridRow {
                    Text("\(aiCount) 个 AI 动作").foregroundStyle(.secondary)
                    Picker("AI 动作", selection: $settings.aiRoute) { ForEach(AIRoute.allCases) { Text($0.label).tag($0) } }.labelsHidden().fixedSize()
                }
            }
            let edited = settings.layout.editedSlots
            if !edited.isEmpty {
                GridRow {
                    Text("你改过的").foregroundStyle(.secondary)
                    Toggle("\(edited.map(\.letter).joined(separator: "、")) 这 \(edited.count) 格留着不动", isOn: $keepsEdits)
                }
            }
        }
    }

    private func apply() {
        if let index = settings.actions.firstIndex(where: { $0.id == "search" }), settings.actions[index].template != engine { settings.actions[index].template = engine }
        settings.apply(chosen, keepsEdits: keepsEdits)
        dismiss()
    }
}

enum AppPicker {
    static func choose() -> String? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return Bundle(url: url)?.bundleIdentifier
    }
}

/// 系统自带的触发角设置。0 和 1 表示没用。
enum SystemCorners {
    static var occupied: [String] {
        let dock = UserDefaults(suiteName: "com.apple.dock")
        return [("tl", "左上角"), ("tr", "右上角"), ("bl", "左下角"), ("br", "右下角")].filter { (dock?.integer(forKey: "wvous-\($0.0)-corner") ?? 0) > 1 }.map(\.1)
    }
}

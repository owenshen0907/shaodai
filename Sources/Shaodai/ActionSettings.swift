import AppKit
import ShaodaiCore
import SwiftUI
import UniformTypeIdentifiers

/// 全部动作：内置的、自己建的、扩展带来的。
struct LibraryPage: View {
    @Bindable var settings: AppSettings
    var isAvailable: (ActionItem) -> Bool = { _ in true }
    @State private var editing: ActionItem?
    @State var installing: ActionExtension?
    @State private var problem: String?
    @State private var query = ""
    @FocusState private var isSearching: Bool

    var body: some View {
        Page(title: "动作库", detail: "放进九宫格的会出现在工具条上，其余的收在工具条的「更多」里") {
            Button("安装扩展…", action: chooseExtension).buttonStyle(PanelButton())
            Menu("新建动作") {
                Button("打开网址…") { editing = ActionItem(title: "", symbol: "link", kind: .url, template: "https://") }
                Button("交给 AI…") { editing = ActionItem(title: "", symbol: "sparkles", kind: .ai) }
                Button("运行快捷指令…") { editing = ActionItem(title: "", symbol: "square.stack.3d.up", kind: .shortcut) }
                Button("复制并打开应用…") {
                    guard let id = AppPicker.choose() else { return }
                    editing = ActionItem(title: AppInfo.name(id), symbol: "app", kind: .app, template: id)
                }
            }.fixedSize()
        } content: {
            SearchField(text: $query, prompt: "搜索动作", focus: $isSearching)
            if let problem = problem ?? settings.saveError { Text(problem).font(.system(size: 12)).foregroundStyle(Look.danger).fixedSize(horizontal: false, vertical: true) }
            let shelves = settings.shelves.map { shelf in ActionShelf(title: shelf.title, actions: shelf.actions.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }) }.filter { !$0.actions.isEmpty }
            if shelves.isEmpty { EmptyNote(art: .archive, title: "没有叫这个的动作", detail: "换个词，或者新建一个。").frame(height: 260) }
            ForEach(shelves, id: \.title) { shelf in
                Block(shelf.title) {
                    ForEach(Array(shelf.actions.enumerated()), id: \.element.id) { index, action in
                        if index > 0 { Line(inset: 48) }
                        row(action)
                    }
                }
            }
            if query.isEmpty, !settings.extensions.isEmpty {
                Block("已安装的扩展") {
                    ForEach(Array(settings.extensions.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { Line() }
                        Row(item.name, detail: "\(item.author) · \(item.version)") { Button("移除") { settings.removeExtension(item.id) }.buttonStyle(PanelButton(isSmall: true)) }
                    }
                }
            }
        }
        .sheet(item: $editing) { action in
            ActionEditor(action: action, isNew: !settings.actions.contains { $0.id == action.id }, canDelete: !ActionItem.defaults.contains { $0.id == action.id }) { result in
                if let index = settings.actions.firstIndex(where: { $0.id == result.id }) { settings.actions[index] = result }
                else { settings.actions.append(result) }
            } delete: { settings.actions.removeAll { $0.id == action.id } }
        }
        .sheet(item: $installing) { item in
            ExtensionReview(item: item, isUpdate: settings.extensions.contains { $0.id == item.id }) { settings.install(item) }
        }
    }

    private func row(_ action: ActionItem) -> some View {
        Row(action.title, symbol: action.symbol) {
            Text(isAvailable(action) ? ActionRunner.destination(action, staysLocal: settings.staysLocal(action)) : "没有装对应的应用").font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            if action.usesFolder, let folder = action.folder { Text((folder as NSString).lastPathComponent).font(.system(size: 12)).foregroundStyle(.secondary) }
            if action.kind.isEditable, !action.id.hasPrefix("ext:") { Button("编辑") { editing = action }.buttonStyle(PanelButton(isSmall: true)) }
        }
    }

    private func chooseExtension() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            installing = try ActionExtension.parse(Data(contentsOf: url))
            problem = nil
        } catch { problem = "没有安装：\(error.localizedDescription)" }
    }
}

/// 安装前把每个动作会把内容送到哪里列清楚。
struct ExtensionReview: View {
    let item: ActionExtension
    let isUpdate: Bool
    let install: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(isUpdate ? "更新" : "安装")「\(item.name)」？").font(.headline)
            Text("\(item.author) · \(item.version) · \(item.id)").font(.callout).foregroundStyle(.secondary)
            if let summary = item.summary { Text(summary).fixedSize(horizontal: false, vertical: true) }
            List(item.items) { action in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: action.symbol).frame(width: 18)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(action.title)
                        Text(ActionRunner.destination(action)).font(.callout).foregroundStyle(.secondary)
                        Text(action.template).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                    }
                }.padding(.vertical, 3)
            }.frame(height: 220)
            Text("扩展不带代码，也不会自己运行。只有你点了其中的动作，选中的内容才会发到上面写的地方。").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("取消") { dismiss() }.buttonStyle(PanelButton()).keyboardShortcut(.cancelAction)
                Button(isUpdate ? "更新" : "安装") { install(); dismiss() }.buttonStyle(PanelButton(isPrimary: true)).keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 480)
    }
}

struct ActionEditor: View {
    @State var action: ActionItem
    let isNew: Bool
    var canDelete = true
    let save: (ActionItem) -> Void
    let delete: () -> Void
    @Environment(\.dismiss) private var dismiss

    private var problem: String? {
        if action.title.trimmingCharacters(in: .whitespaces).isEmpty { return "需要一个名称" }
        if NSImage(systemSymbolName: action.symbol, accessibilityDescription: nil) == nil { return "没有叫「\(action.symbol)」的系统图标" }
        if action.kind == .url, !URLTemplate.isValid(action.template) { return "网址不完整" }
        if action.template.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return action.kind == .ai ? "需要写提示词" : "需要填内容" }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                TextField("名称", text: $action.title)
                TextField("图标", text: $action.symbol, prompt: Text("SF Symbols 名称"))
                switch action.kind {
                case .url:
                    TextField("网址", text: $action.template, axis: .vertical)
                    Text("用 {text} 表示内容，用 {folder} 表示下面选的文件夹。也可以填应用自己的链接，例如 codex://new?prompt={text}").font(.callout).foregroundStyle(.secondary)
                    if action.usesFolder {
                        LabeledContent("文件夹") {
                            HStack {
                                Text(action.folder.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "不指定").lineLimit(1).truncationMode(.middle)
                                Button("选择…", action: chooseFolder).buttonStyle(PanelButton(isSmall: true))
                                if action.folder != nil { Button("清除") { action.folder = nil }.buttonStyle(PanelButton(isSmall: true)) }
                            }
                        }
                    }
                case .shortcut:
                    TextField("快捷指令", text: $action.template, prompt: Text("和「快捷指令」应用里的名字一致"))
                    Text("内容会作为输入交给它。").font(.callout).foregroundStyle(.secondary)
                case .app:
                    LabeledContent("应用", value: AppInfo.name(action.template))
                    Text("先复制内容，再打开这个应用，由你自己按 ⌘V。").font(.callout).foregroundStyle(.secondary)
                default:
                    TextField("提示词", text: $action.template, axis: .vertical).lineLimit(4...8)
                    Text("内容会自动附在提示词后面。").font(.callout).foregroundStyle(.secondary)
                }
            }.formStyle(.grouped)
            HStack {
                if !isNew, canDelete { Button("删除", role: .destructive) { delete(); dismiss() }.buttonStyle(PanelButton()) }
                if let original = ActionItem.defaults.first(where: { $0.id == action.id }), original != action { Button("恢复默认") { action = original }.buttonStyle(PanelButton()) }
                if let problem { Text(problem).font(.callout).foregroundStyle(.secondary) }
                Spacer()
                Button("取消") { dismiss() }.buttonStyle(PanelButton()).keyboardShortcut(.cancelAction)
                Button("保存") { save(action); dismiss() }.buttonStyle(PanelButton(isPrimary: true)).keyboardShortcut(.defaultAction).disabled(problem != nil)
            }.padding(16)
        }.frame(width: 480, height: 350)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        if panel.runModal() == .OK, let url = panel.url { action.folder = url.path }
    }
}

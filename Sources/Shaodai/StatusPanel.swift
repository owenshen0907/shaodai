import AppKit
import ShaodaiCore
import SwiftUI

/// 菜单栏小面板的数据。打开时现算，收起就放掉。
@Observable
final class StatusModel {
    enum Target: String, CaseIterable { case calendar, reminder, note, document
        var title: String {
            switch self {
            case .calendar: "日历"
            case .reminder: "待办"
            case .note: "备忘录"
            case .document: "文稿"
            }
        }
        var symbol: String {
            switch self {
            case .calendar: "calendar.badge.plus"
            case .reminder: "checklist"
            case .note: "note.text"
            case .document: "doc.badge.plus"
            }
        }
    }

    var text = "" { didSet { if text.isEmpty { picked = nil } } }
    /// 用户自己点过的去向；没点就按内容猜。
    var picked: Target?
    var daysAgo = 0 { didSet { if daysAgo != oldValue { digest = nil; confirmingAI = false; reload() } } }
    var digest: DayDigest?
    var clips: [DigestClip] = []
    var conflicts = 0
    var problem: String?
    /// 已经下好、等用户点头的新版本号。
    var newVersion: String?
    var isRecording = true
    /// 现在开着的系统开关。
    var lit: Set<SystemAction> = []
    var awakeUntil: Date?
    var confirmingAI = false
    var showsAll = false
    /// 两个抽屉，同时只拉开一个。每次打开面板都是关着的。
    enum Drawer { case today, switches }
    var drawer: Drawer?
    /// 可能漏了的有几件，写在抽屉面上。
    var waiting: Int { daysAgo == 0 ? digest?.pending.count ?? 0 : 0 }
    var reload: () -> Void = {}

    /// 有日子有几点的是日程，多行的是笔记，其余当成待办。
    var target: Target {
        if let picked { return picked }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if EventDraft.parse(trimmed).isClear() { return .calendar }
        return trimmed.contains(where: \.isNewline) || trimmed.count > 60 ? .note : .reminder
    }

    var dayName: String { daysAgo == 0 ? "今天" : "昨天" }
}

struct StatusActions {
    var create: (StatusModel.Target, String) -> Void = { _, _ in }
    var openHistory: () -> Void = {}
    var screenshot: () -> Void = {}
    var readText: () -> Void = {}
    var openSettings: () -> Void = {}
    var fixShortcuts: () -> Void = {}
    var togglePause: () -> Void = {}
    var system: (SystemAction) -> Void = { _ in }
    /// 把一条线索建成日程、待办、备忘录，或存进钥匙串。
    var keep: (DayDigest.Finding, String) -> Void = { _, _ in }
    var dismiss: (DayDigest.Finding) -> Void = { _ in }
    var reveal: (DayDigest.Finding) -> Void = { _ in }
    var saveDigest: () -> Void = {}
    var summarise: () -> Void = {}
    var fixProblem: () -> Void = {}
    var update: () -> Void = {}
    var close: () -> Void = {}
}

/// 一个桌面小文具盒：一张便签纸、两个按键、两个抽屉。
/// 打开时只有一件事可写、两个键可按；其余都在抽屉里，要用才拉开。
struct StatusPanelView: View {
    @Bindable var model: StatusModel
    var actions = StatusActions()
    var historyKey: String?
    var screenshotKey: String?
    /// AI 结果会发给谁。
    var aiName = "AI"
    @FocusState private var typing: Bool

    static let width: CGFloat = 336

    var body: some View {
        VStack(spacing: 0) {
            header.padding(.horizontal, 14).padding(.top, 12)
            pad.padding(.horizontal, 16).padding(.top, 22)
            HStack(spacing: 12) {
                key("剪贴板", "clipboard", historyKey, actions.openHistory)
                key("截图", "camera.viewfinder", screenshotKey, actions.screenshot)
            }.padding(.horizontal, 16).padding(.top, 16)
            HStack(spacing: 8) {
                drawer(.today, "回看", mark: model.drawer == .today ? 0 : model.waiting)
                drawer(.switches, "开关", isLit: !model.lit.isDisjoint(with: Self.lasting) || !model.isRecording)
            }.padding(.horizontal, 16).padding(.top, 16).padding(.bottom, model.drawer == nil ? 16 : 0)
            // 抽屉往下拉开，上面的东西都不动。
            switch model.drawer {
            case .today: tray { today }
            case .switches: tray { switches }
            case nil: EmptyView()
            }
        }
        .frame(width: Self.width)
        .modifier(DeskSurface(radius: 20))
        .onAppear { typing = true }
    }

    // MARK: 顶上一条

    private var header: some View {
        HStack(spacing: 8) {
            EngravedButton(symbol: "gearshape.fill", help: "设置", action: actions.openSettings)
            Spacer(minLength: 0)
            notice
            Spacer(minLength: 0)
            EngravedButton(symbol: "xmark", help: "关闭（Esc）", action: actions.close)
        }.frame(height: 26)
    }

    /// 一次只提醒最要紧的一件，放在原来就空着的地方。
    @ViewBuilder private var notice: some View {
        if let problem = model.problem { label(problem, "处理", actions.fixProblem) }
        else if let version = model.newVersion { label("\(version) 下好了", "更新", actions.update) }
        else if model.conflicts > 0 { label("\(model.conflicts) 个快捷键撞了", "看看", actions.fixShortcuts) }
    }

    private func label(_ text: String, _ button: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(text).font(.system(size: 12))
                Text(button).font(.system(size: 12, weight: .bold)).underline()
            }.lineLimit(1).foregroundStyle(Look.onAccent).padding(.horizontal, 12).frame(height: 24).background(Look.accent, in: .rect(cornerRadius: 3)).contentShape(.rect)
        }.buttonStyle(.plain)
    }

    // MARK: 便签

    private var isBlank: Bool { model.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var pad: some View {
        VStack(alignment: .leading, spacing: 0) {
            TextField("", text: $model.text, prompt: Text("记一件事，比如 明天下午三点评审").foregroundStyle(Desk.fadedInk), axis: .vertical)
                .lineLimit(1...4).textFieldStyle(.plain).font(.system(size: 15)).focused($typing).onSubmit(submit)
                .frame(minHeight: 46, alignment: .topLeading).accessibilityLabel("记一件事")
            HStack(spacing: 8) {
                destination.opacity(isBlank ? 0 : 1).disabled(isBlank).accessibilityHidden(isBlank)
                Spacer(minLength: 0)
                Button(action: submit) { Text("记下").font(.system(size: 13, weight: .semibold)).frame(width: 56, height: 25) }
                    .buttonStyle(KeyStyle(tone: .orange, radius: 8, depth: 3)).disabled(isBlank)
            }.frame(height: 30)
        }
        .padding(.horizontal, 14).padding(.top, 20).padding(.bottom, 11)
        .modifier(PaperSurface())
        .overlay(alignment: .top) { PaperClip().offset(y: -8) }
    }

    /// 写了字才出现：会放到哪，猜错了点一下换。
    private var destination: some View {
        Menu {
            ForEach(StatusModel.Target.allCases, id: \.self) { target in
                Button { model.picked = target } label: { Label(target.title, systemImage: target.symbol) }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: model.target.symbol)
                Text("放进\(model.target.title)").fontWeight(.semibold)
                if let time { Text(time).foregroundStyle(Desk.fadedInk) }
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(Desk.fadedInk)
            }.font(.system(size: 12)).lineLimit(1).foregroundStyle(Desk.ink).contentShape(.rect)
        }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().help("换个地方放")
    }

    private var time: String? {
        guard model.target == .calendar else { return nil }
        let draft = EventDraft.parse(model.text)
        return draft.start.map { PromptCardController.when($0, allDay: !draft.hasTime) }
    }

    private func submit() {
        guard !isBlank else { return }
        actions.create(model.target, model.text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // MARK: 两个大键

    private func key(_ title: String, _ symbol: String, _ shortcut: String?, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 21, weight: .medium)).frame(height: 25)
                HStack(spacing: 5) {
                    Text(title).font(.system(size: 13, weight: .semibold))
                    if let shortcut { Text(shortcut).font(.system(size: 11)).foregroundStyle(Desk.fadedInk) }
                }
            }.frame(maxWidth: .infinity).frame(height: 68)
        }.buttonStyle(KeyStyle()).accessibilityLabel(title)
    }

    // MARK: 抽屉

    /// 开着会一直有影响的几样，抽屉关着也要看得出来。
    private static let lasting: Set<SystemAction> = [.keepAwake, .mute, .muteMicrophone]

    private func drawer(_ kind: StatusModel.Drawer, _ title: String, mark: Int = 0, isLit: Bool = false) -> some View {
        let isOpen = model.drawer == kind
        return Button { model.drawer = isOpen ? nil : kind } label: {
            ZStack {
                VStack(spacing: 5) {
                    Text(title).font(.system(size: 12, weight: .medium))
                    Capsule().fill(Desk.well).frame(width: 40, height: 5).overlay { Capsule().strokeBorder(LinearGradient(colors: [.black.opacity(0.6), .white.opacity(0.22)], startPoint: .top, endPoint: .bottom), lineWidth: 1) }
                }
                HStack {
                    Spacer()
                    if mark > 0 { Text("\(mark)").font(.system(size: 11, weight: .bold)).foregroundStyle(Look.onAccent).frame(minWidth: 17, minHeight: 17).background(Look.accent, in: .circle) }
                    if isLit { Lamp(isOn: true) }
                }.padding(.trailing, 12)
            }.frame(maxWidth: .infinity).frame(height: 42)
        }
        .buttonStyle(KeyStyle(tone: .dark, radius: 8, depth: isOpen ? 1 : 3)).frame(height: 45, alignment: .bottom)
        .accessibilityLabel(mark > 0 ? "\(title)，\(mark) 件可能漏了" : title).accessibilityValue(isOpen ? "已拉开" : "关着")
    }

    private func tray(@ViewBuilder _ content: () -> some View) -> some View {
        content().frame(maxWidth: .infinity).background(Desk.well, in: .rect(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(LinearGradient(colors: [.black.opacity(0.7), .white.opacity(0.14)], startPoint: .top, endPoint: .bottom), lineWidth: 1) }
            .padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 10)
    }

    // MARK: 开关

    private var switches: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 7), count: 4)
        return LazyVGrid(columns: columns, spacing: 7) {
            ForEach([SystemAction.lock, .displaySleep, .appearance, .pickColor, .keepAwake, .mute, .muteMicrophone], id: \.self) { action in
                let isOn = model.lit.contains(action)
                toggle(Self.short(action), action.symbol, lamp: Self.lasting.contains(action) ? isOn : nil, help: help(action, isOn)) { actions.system(action) }
            }
            toggle("停止记录", "pause", lamp: !model.isRecording, help: model.isRecording ? "先不记剪贴板，再点一次继续" : "现在不记剪贴板，点一下继续", actions.togglePause)
        }.padding(10)
    }

    private func toggle(_ title: String, _ symbol: String, lamp: Bool?, help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 15, weight: .medium)).frame(height: 18)
                Text(title).font(.system(size: 11)).lineLimit(1)
            }.frame(maxWidth: .infinity).frame(height: 52).overlay(alignment: .topTrailing) { if let lamp { Lamp(isOn: lamp).padding(6) } }
        }.buttonStyle(KeyStyle(tone: .dark, radius: 9, depth: 3)).help(help).accessibilityLabel(title).accessibilityAddTraits(lamp == true ? .isSelected : [])
    }

    private static func short(_ action: SystemAction) -> String {
        switch action {
        case .keepAwake: "不熄屏"
        case .appearance: "深浅色"
        case .muteMicrophone: "关麦克风"
        default: action.title
        }
    }

    private func help(_ action: SystemAction, _ isOn: Bool) -> String {
        if isOn, action == .keepAwake, let until = model.awakeUntil { return "保持唤醒到 \(until.formatted(date: .omitted, time: .shortened))，点一下关掉" }
        return isOn ? "\(action.title)开着，点一下关掉" : "\(action.title)：\(action.detail)"
    }

    // MARK: 今天

    @ViewBuilder private var today: some View {
        if let digest = model.digest {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    SegmentBar(options: [(0, "今天"), (1, "昨天")], selection: $model.daysAgo)
                    Spacer()
                    if digest.total > 0 {
                        Menu {
                            Button("存到备忘录", action: actions.saveDigest)
                            Button("让 AI 总结…") { model.confirmingAI = true }
                        } label: { Text("整理成一篇").font(.system(size: 12)).foregroundStyle(Desk.chalk.opacity(0.8)).contentShape(.rect) }
                            .menuStyle(.button).buttonStyle(.plain).fixedSize()
                    }
                }
                if model.confirmingAI { confirmation } else if digest.total == 0 {
                    Text("\(model.dayName)还没有复制过东西").font(.system(size: 12.5)).foregroundStyle(Desk.chalk.opacity(0.7)).frame(maxWidth: .infinity).frame(height: 64)
                } else { found(digest) }
            }.padding(10)
        } else { ProgressView().controlSize(.small).frame(maxWidth: .infinity).frame(height: 110) }
    }

    private func found(_ digest: DayDigest) -> some View {
        let findings = digest.pending + digest.worth, shown = model.showsAll ? findings : Array(findings.prefix(3)), moments = Array(digest.moments.suffix(4).reversed())
        // 内容多了才滚动。
        let height = CGFloat(max(shown.count * 52, 28) + (findings.count > shown.count ? 24 : 0) + moments.count * 26 + 6)
        return ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                if findings.isEmpty { Text("复制过的东西里，没看到要跟进的").font(.system(size: 12)).foregroundStyle(Desk.chalk.opacity(0.7)).frame(height: 22) }
                ForEach(shown) { slip($0) }
                if findings.count > shown.count { Button("还有 \(findings.count - shown.count) 条") { model.showsAll = true }.buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Desk.chalk.opacity(0.8)).frame(height: 18) }
                VStack(spacing: 0) { ForEach(moments) { row($0) } }.padding(.top, 4)
            }
        }.scrollBounceBehavior(.basedOnSize).frame(height: min(290, height))
    }

    /// 一张小纸条：点字看原文，点按钮收好。
    private func slip(_ finding: DayDigest.Finding) -> some View {
        HStack(spacing: 6) {
            Button { actions.reveal(finding) } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(finding.line).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                    Text(details(finding)).font(.system(size: 11)).foregroundStyle(Desk.fadedInk).lineLimit(1)
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
            }.buttonStyle(.plain).help("在剪贴板里看原文")
            if let choice = Self.choices(finding.reason).first {
                Button { actions.keep(finding, choice.id) } label: { Text("放进\(choice.title)").font(.system(size: 11.5, weight: .semibold)).padding(.horizontal, 8).frame(height: 21) }.buttonStyle(KeyStyle(tone: .orange, radius: 6, depth: 2))
            }
            Button { actions.dismiss(finding) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Desk.fadedInk).frame(width: 20, height: 24).contentShape(.rect) }
                .buttonStyle(.plain).help("不用，别再提").accessibilityLabel("不用，别再提")
        }
        .padding(.leading, 10).padding(.trailing, 4).frame(height: 46).modifier(PaperSurface(radius: 4)).padding(.horizontal, 2)
        .contextMenu { ForEach(Self.choices(finding.reason), id: \.id) { choice in Button("放进\(choice.title)") { actions.keep(finding, choice.id) } } }
    }

    static func choices(_ reason: DayDigest.Reason) -> [(id: String, title: String)] {
        switch reason {
        case .event: [("calendar", "日历"), ("reminder", "待办")]
        case .todo: [("reminder", "待办")]
        case .contact, .address: [("note", "备忘录")]
        case .secret: [("secret", "钥匙串")]
        }
    }

    private func details(_ finding: DayDigest.Finding) -> String {
        switch finding.reason {
        case .event: finding.date.map { PromptCardController.when($0, allDay: !finding.hasTime) } ?? "像是一个安排"
        case .todo: "像是要做的事"
        case .contact: "联系方式"
        case .address: "地址"
        case .secret: "像是密钥"
        }
    }

    private func row(_ moment: DayDigest.Moment) -> some View {
        HStack(spacing: 8) {
            Text(moment.start.formatted(date: .omitted, time: .shortened)).font(.system(size: 11).monospacedDigit()).foregroundStyle(Desk.chalk.opacity(0.65)).frame(width: 38, alignment: .leading)
            if let id = moment.apps.first, let icon = AppInfo.icon(id) { Image(nsImage: icon).resizable().frame(width: 16, height: 16) }
            Text(SecretDetector.mentions(moment.sample) ? "（像密钥的内容）" : moment.sample).font(.system(size: 12)).foregroundStyle(Desk.chalk.opacity(0.9)).lineLimit(1)
            Spacer(minLength: 0)
        }.padding(.horizontal, 4).frame(height: 26)
    }

    private var confirmation: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("会把\(model.dayName)复制的文字发给\(aiName)。图片和像密钥、密码的内容不发。").font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Spacer()
                Button("取消") { model.confirmingAI = false }.buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Desk.fadedInk).frame(height: 24)
                Button(action: actions.summarise) { Text("发送并总结").font(.system(size: 12, weight: .semibold)).padding(.horizontal, 10).frame(height: 22) }.buttonStyle(KeyStyle(tone: .orange, radius: 6, depth: 2))
            }
        }.padding(12).modifier(PaperSurface(radius: 4)).padding(.horizontal, 2)
    }
}

/// 面板的开合和位置：图标看得见就贴着图标，看不见就放在屏幕顶端中间。
final class StatusPanelController {
    private var panel: FloatingPanel?
    private(set) var model: StatusModel?
    var isVisible: Bool { panel != nil }

    func show(_ model: StatusModel, view: StatusPanelView, below button: NSRect?) {
        self.model = model
        let panel = panel ?? FloatingPanel(level: .popUpMenu)
        self.panel = panel
        panel.allowsKey = true
        panel.onCancel = { [weak self] in self?.hide() }
        let host = FirstClickHostingView(rootView: AnyView(view.onGeometryChange(for: CGSize.self) { $0.size } action: { [weak self] in self?.place($0, below: button) }))
        panel.contentView = host
        place(host.fittingSize, below: button)
        panel.makeKeyAndOrderFront(nil)
    }

    /// 内容变多变少时，上边缘不动。
    private func place(_ size: CGSize, below button: NSRect?) {
        guard let panel, size.width > 0 else { return }
        let point = button.map { CGPoint(x: $0.midX, y: $0.midY) } ?? NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
        let area = screen?.visibleFrame ?? .zero
        let middle = button?.midX ?? area.midX, x = min(max(middle - size.width / 2, area.minX + 8), area.maxX - 8 - size.width)
        panel.setFrame(CGRect(x: x.rounded(), y: (area.maxY - 6 - size.height).rounded(), width: size.width, height: size.height), display: true)
    }

    func hide() {
        guard isVisible else { return }
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        model = nil
        Memory.relieve()
    }
}

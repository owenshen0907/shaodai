import AppKit
import ShunshouCore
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

struct StatusPanelView: View {
    @Bindable var model: StatusModel
    var actions = StatusActions()
    var historyKey: String?
    var screenshotKey: String?
    /// AI 结果会发给谁。
    var aiName = "AI"
    @FocusState private var typing: Bool

    static let width: CGFloat = 384

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(nsImage: AppIcon.menuBar).foregroundStyle(Look.accent)
                Text("顺手").font(.system(size: 14, weight: .semibold))
                Spacer()
                RoundButton(symbol: "gearshape", help: "设置", action: actions.openSettings)
                CloseButton(action: actions.close)
            }.padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 10)
            if let problem = model.problem { notice(problem, "处理", actions.fixProblem) }
            if model.conflicts > 0 { notice("有 \(model.conflicts) 个快捷键撞了", "看建议", actions.fixShortcuts) }
            if let version = model.newVersion { notice("\(version) 已经下好", "更新并重新打开", symbol: "arrow.down.circle.fill", tint: Look.accent, actions.update) }
            quick.padding(.horizontal, 14)
            system.padding(.horizontal, 14).padding(.top, 8)
            create.padding(14)
            Divider()
            digest
        }
        .frame(width: Self.width)
        .modifier(PanelSurface(radius: 16))
        .onAppear { typing = true }
    }

    private func notice(_ text: String, _ button: String, symbol: String = "exclamationmark.circle.fill", tint: Color = .orange, _ action: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(tint)
            Text(text).font(.system(size: 12.5))
            Spacer()
            Button(button, action: action).buttonStyle(PanelButton(isSmall: true))
        }.padding(.horizontal, 12).frame(height: 36).background(tint.opacity(0.13), in: .rect(cornerRadius: 9)).padding(.horizontal, 14).padding(.bottom, 10)
    }

    // MARK: 常用

    private var quick: some View {
        HStack(spacing: 8) {
            tile("剪贴板", "clipboard", historyKey, actions.openHistory)
            tile("截图", "camera.viewfinder", screenshotKey, actions.screenshot)
            tile("截图识字", "text.viewfinder", nil, actions.readText)
            tile(model.isRecording ? "暂停记录" : "继续记录", model.isRecording ? "pause" : "play", nil, actions.togglePause)
        }
    }

    private func tile(_ title: String, _ symbol: String, _ key: String?, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 16, weight: .medium)).frame(height: 20)
                Text(title).font(.system(size: 11.5))
                Text(key ?? " ").font(.system(size: 10.5)).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity).frame(height: 66).background(Look.card, in: .rect(cornerRadius: 11)).overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(Look.hairline, lineWidth: 0.5) }.contentShape(.rect)
        }.buttonStyle(.plain).accessibilityLabel(title)
    }

    /// 一排小按钮，开着的点亮。
    private var system: some View {
        HStack(spacing: 6) {
            ForEach([SystemAction.lock, .displaySleep, .keepAwake, .appearance, .mute, .muteMicrophone, .pickColor], id: \.self) { action in
                let isOn = model.lit.contains(action)
                Button { actions.system(action) } label: {
                    Image(systemName: action.symbol + (isOn && action == .keepAwake ? ".fill" : "")).font(.system(size: 13, weight: .medium)).foregroundStyle(isOn ? Look.onAccent : .primary.opacity(0.8))
                        .frame(maxWidth: .infinity).frame(height: 30).background(isOn ? Look.accent : .primary.opacity(0.06), in: .rect(cornerRadius: 9)).contentShape(.rect)
                }.buttonStyle(.plain).help(help(action, isOn)).accessibilityLabel(action.title).accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
    }

    private func help(_ action: SystemAction, _ isOn: Bool) -> String {
        if isOn, action == .keepAwake, let until = model.awakeUntil { return "保持唤醒到 \(until.formatted(date: .omitted, time: .shortened))，点一下关掉" }
        return isOn ? "\(action.title)开着，点一下关掉" : "\(action.title)：\(action.detail)"
    }

    // MARK: 新建

    private var isBlank: Bool { model.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var create: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .bottom, spacing: 8) {
                TextField("记一件事，例如 明天下午三点评审", text: $model.text, axis: .vertical).lineLimit(1...4).textFieldStyle(.plain).font(.system(size: 14)).focused($typing).onSubmit(submit)
                Button("建好", action: submit).buttonStyle(PanelButton(isPrimary: true, isSmall: true)).disabled(isBlank)
            }.padding(.leading, 11).padding(.trailing, 7).padding(.vertical, 8).background(.primary.opacity(0.06), in: .rect(cornerRadius: 10))
            HStack(spacing: 6) {
                ForEach(StatusModel.Target.allCases, id: \.self) { target in
                    let isOn = !isBlank && target == model.target
                    Button { if isBlank { model.picked = target; typing = true } else { model.picked = target } } label: {
                        Label(target.title, systemImage: target.symbol).font(.system(size: 11.5, weight: isOn ? .semibold : .regular)).foregroundStyle(isOn ? Look.onAccent : .primary.opacity(0.75))
                            .padding(.horizontal, 8).frame(height: 23).background(isOn ? Look.accent : .primary.opacity(0.06), in: .capsule).contentShape(.capsule)
                    }.buttonStyle(.plain).accessibilityAddTraits(isOn ? .isSelected : [])
                }
                Spacer(minLength: 0)
            }
            if !isBlank, model.target == .calendar, let start = EventDraft.parse(model.text).start {
                Text(PromptCardController.when(start, allDay: !EventDraft.parse(model.text).hasTime)).font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
        }
    }

    private func submit() {
        guard !isBlank else { return }
        actions.create(model.target, model.text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // MARK: 小结

    private var digest: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                SegmentBar(options: [(0, "今天"), (1, "昨天")], selection: $model.daysAgo)
                Spacer()
                if let digest = model.digest { Text(counts(digest)).font(.system(size: 11.5)).foregroundStyle(.secondary) }
            }.padding(.horizontal, 14).padding(.vertical, 10)
            if let digest = model.digest {
                if digest.total == 0 {
                    EmptyNote(art: .clipboard, title: "\(model.dayName)还没有复制过东西", height: 64).frame(height: 150)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            if digest.pending.isEmpty, digest.worth.isEmpty {
                                HStack(spacing: 14) {
                                    Artwork(name: .allClear, height: 52)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("没有看到要跟进的事").font(.system(size: 13.5, weight: .semibold))
                                        Text("只看得到复制过的内容，不代表真的没有。").font(.system(size: 11.5)).foregroundStyle(.secondary)
                                    }
                                }.padding(.vertical, 2)
                            } else { section("可能漏了", digest.pending, empty: "没有看到要跟进的事") }
                            if !digest.worth.isEmpty { section("值得记下", digest.worth, empty: nil) }
                            moments(digest.moments)
                        }.padding(.horizontal, 14).padding(.bottom, 12)
                    }.frame(height: min(330, height(digest)))
                    Divider()
                    footer
                }
            } else { ProgressView().controlSize(.small).frame(maxWidth: .infinity).frame(height: 150) }
        }
    }

    /// 面板跟着内容走，内容多了才滚动。
    private func height(_ digest: DayDigest) -> CGFloat {
        let rows = max(1, shown(digest.pending).count) + shown(digest.worth).count
        return 84 + CGFloat(rows) * 58 + CGFloat(min(digest.moments.count, 6)) * 30 + (digest.worth.isEmpty ? 0 : 36)
    }

    private func counts(_ digest: DayDigest) -> String {
        ["复制 \(digest.total) 条", digest.images > 0 ? "图片 \(digest.images)" : nil, digest.links > 0 ? "链接 \(digest.links)" : nil].compactMap { $0 }.joined(separator: " · ")
    }

    private func shown(_ findings: [DayDigest.Finding]) -> [DayDigest.Finding] { model.showsAll ? findings : Array(findings.prefix(3)) }

    @ViewBuilder private func section(_ title: String, _ findings: [DayDigest.Finding], empty: String?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            heading(title)
            if findings.isEmpty, let empty { Label(empty, systemImage: "checkmark.circle.fill").font(.system(size: 12.5)).foregroundStyle(.secondary) }
            ForEach(shown(findings)) { row($0) }
            if findings.count > 3, !model.showsAll { Button("还有 \(findings.count - 3) 条") { model.showsAll = true }.buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(.secondary) }
        }
    }

    private func heading(_ title: String) -> some View { Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary) }

    private func row(_ finding: DayDigest.Finding) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Button { actions.reveal(finding) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(finding.line).font(.system(size: 13)).lineLimit(1)
                    Text(details(finding)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
            }.buttonStyle(.plain).help("在剪贴板里看原文")
            ForEach(Self.choices(finding.reason), id: \.id) { choice in
                Button(choice.title) { actions.keep(finding, choice.id) }.buttonStyle(PanelButton(isSmall: true))
            }
            Button { actions.dismiss(finding) } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).frame(width: 20, height: 22).contentShape(.rect) }
                .buttonStyle(.plain).help("不用，别再提").accessibilityLabel("不用，别再提")
        }
        .padding(.leading, 11).padding(.trailing, 5).frame(height: 50)
        .background(Look.card, in: .rect(cornerRadius: 10)).overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Look.hairline, lineWidth: 0.5) }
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
        let kind = switch finding.reason {
        case .event: finding.date.map { PromptCardController.when($0, allDay: !finding.hasTime) } ?? "像是一个安排"
        case .todo: "像是要做的事"
        case .contact: "联系方式"
        case .address: "地址"
        case .secret: "像是密钥"
        }
        return [kind, finding.source.map { "来自" + AppInfo.name($0) }].compactMap { $0 }.joined(separator: " · ")
    }

    @ViewBuilder private func moments(_ moments: [DayDigest.Moment]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            heading("做过")
            ForEach(moments.suffix(6).reversed()) { moment in
                HStack(spacing: 8) {
                    Text(moment.start.formatted(date: .omitted, time: .shortened)).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(.secondary).frame(width: 42, alignment: .leading)
                    HStack(spacing: -4) { ForEach(moment.apps, id: \.self) { id in if let icon = AppInfo.icon(id) { Image(nsImage: icon).resizable().frame(width: 16, height: 16) } } }
                    Text(SecretDetector.mentions(moment.sample) ? "（像密钥的内容）" : moment.sample).font(.system(size: 12.5)).lineLimit(1)
                    Spacer(minLength: 4)
                    Text("\(moment.count) 条").font(.system(size: 11)).foregroundStyle(.secondary)
                }.frame(height: 24)
            }
        }
    }

    @ViewBuilder private var footer: some View {
        if model.confirmingAI {
            VStack(alignment: .leading, spacing: 8) {
                Text("会把\(model.dayName)复制的文字发给\(aiName)。图片和像密钥、密码的内容不发。").font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("取消") { model.confirmingAI = false }.buttonStyle(PanelButton(isSmall: true))
                    Button("发送并总结", action: actions.summarise).buttonStyle(PanelButton(isPrimary: true, isSmall: true))
                }
            }.padding(14)
        } else {
            HStack(spacing: 8) {
                Button("存到备忘录", action: actions.saveDigest).buttonStyle(PanelButton(isSmall: true))
                Button("让 AI 总结…") { model.confirmingAI = true }.buttonStyle(PanelButton(isSmall: true))
                Spacer()
                Text("按复制记录在本机整理").font(.system(size: 11)).foregroundStyle(.secondary)
            }.padding(.horizontal, 14).frame(height: 42)
        }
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

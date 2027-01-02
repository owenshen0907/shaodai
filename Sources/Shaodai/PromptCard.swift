import AppKit
import ShaodaiCore
import SwiftUI

/// 执行前要用户看一眼的小卡片：日程、提醒，或者「没选文字，用剪贴板这条？」。
@Observable
final class PromptModel {
    enum Kind: Equatable { case event, reminder, confirm(ActionItem), secret }
    var kind: Kind = .event
    var draft = EventDraft(title: "", notes: "", start: nil, duration: 3600, hasTime: false)
    var date = Date()
    var hasDate = true
    var allDay = false
    var text = ""
    var problem: String?
    var settingsPane: String?
    var working = false
}

struct PromptCardView: View {
    @Bindable var model: PromptModel
    var submit: () -> Void = {}
    var close: () -> Void = {}
    var openSettings: (String) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.system(size: 13, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 12) {
            switch model.kind {
            case .event, .reminder: draftFields
            case .confirm(let action):
                Text(model.text).font(.system(size: 13)).lineLimit(5).frame(maxWidth: .infinity, alignment: .leading)
                Text(ActionRunner.destination(action)).font(.callout).foregroundStyle(Desk.fadedInk)
            case .secret:
                TextField("名称", text: $model.draft.title, prompt: Text("起个名字，例如 公司测试环境")).textFieldStyle(.roundedBorder)
                Text(SecretDetector.masked(model.text)).font(.system(size: 12, design: .monospaced)).foregroundStyle(Desk.fadedInk)
                Text("只存在这台 Mac 的钥匙串里，历史里的那条会一起删掉。以后在剪贴板的「钥匙串」里取，要验证是你本人。")
                    .font(.callout).foregroundStyle(Desk.fadedInk).fixedSize(horizontal: false, vertical: true)
            }
            if let problem = model.problem {
                HStack {
                    Text(problem).font(.callout).foregroundStyle(Look.danger).fixedSize(horizontal: false, vertical: true)
                    if let pane = model.settingsPane { Button("打开系统设置") { openSettings(pane) }.controlSize(.small) }
                }
            }
            }.padding(14).frame(maxWidth: .infinity, alignment: .leading).modifier(PaperSurface())
            HStack(spacing: 8) {
                Spacer()
                Button("取消", action: close).buttonStyle(PanelButton()).keyboardShortcut(.cancelAction)
                Button(confirmTitle, action: submit).buttonStyle(PanelButton(isPrimary: true)).keyboardShortcut(.defaultAction)
                    .disabled(model.working || (needsTitle && model.draft.title.trimmingCharacters(in: .whitespaces).isEmpty))
            }
        }
        .padding(16)
        .frame(width: 340)
        .modifier(DeskSurface(radius: 16))
    }

    private var needsTitle: Bool { if case .confirm = model.kind { false } else { true } }

    private var title: String {
        switch model.kind {
        case .secret: "存进钥匙串"
        case .event: "加到日历"
        case .reminder: "加到提醒事项"
        case .confirm(let action): "没有选中文字，用剪贴板最新一条「\(action.title)」？"
        }
    }

    private var confirmTitle: String {
        switch model.kind { case .event, .reminder: "添加"; case .confirm: "继续"; case .secret: "存好" }
    }

    @ViewBuilder private var draftFields: some View {
        TextField("标题", text: $model.draft.title, axis: .vertical).lineLimit(1...3).textFieldStyle(.roundedBorder)
        if model.kind == .reminder { Toggle("设置时间", isOn: $model.hasDate) }
        if model.hasDate {
            HStack {
                DatePicker("时间", selection: $model.date, displayedComponents: model.allDay ? [.date] : [.date, .hourAndMinute]).labelsHidden()
                Spacer()
                Toggle(model.kind == .event ? "全天" : "只到这一天", isOn: $model.allDay)
            }
            if model.kind == .event, !model.allDay {
                Picker("时长", selection: $model.draft.duration) {
                    ForEach(durations, id: \.self) { Text(Self.label($0)).tag($0) }
                }.fixedSize()
            }
        }
    }

    private var durations: [TimeInterval] { Array(Set([900, 1800, 3600, 5400, 7200, model.draft.duration])).sorted() }

    private static func label(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        return minutes < 60 ? "\(minutes) 分钟" : minutes % 60 == 0 ? "\(minutes / 60) 小时" : "\(minutes / 60) 小时 \(minutes % 60) 分"
    }
}

final class PromptCardController {
    private var panel: FloatingPanel?
    private var model = PromptModel()
    private var confirmed: () -> Void = {}
    var toast: (String) -> Void = { _ in }
    var onSecretSaved: (String) -> Void = { _ in }
    /// 日程或待办建好了，参数是原文。
    var onScheduled: (String) -> Void = { _ in }

    var isVisible: Bool { panel != nil }

    func schedule(_ text: String, as kind: PromptModel.Kind, at point: CGPoint) {
        model = PromptModel()
        model.kind = kind
        model.text = text
        model.draft = EventDraft.parse(text)
        model.hasDate = kind == .event || model.draft.start != nil
        model.allDay = model.draft.start != nil && !model.draft.hasTime
        model.date = model.draft.start ?? Self.nextHour()
        show(at: point)
    }

    func confirm(_ action: ActionItem, text: String, at point: CGPoint, then: @escaping () -> Void) {
        model = PromptModel()
        model.kind = .confirm(action)
        model.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        confirmed = then
        show(at: point)
    }

    func keep(_ text: String, at point: CGPoint) {
        model = PromptModel()
        model.kind = .secret
        model.text = text
        model.draft.title = SecretDetector.name(for: text) ?? ""
        show(at: point)
    }

    /// 点了别处就收起。正在写入时不收：第一次用会弹系统授权框，点它也算点了别处，收掉就看不到结果了。
    func interruptedByUser() {
        if isVisible, !model.working { close() }
    }

    func close() {
        guard isVisible else { return }
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        confirmed = {}
        model = PromptModel()
        Memory.relieve()
    }

    private func submit() {
        if model.kind == .secret { return saveSecret() }
        guard model.kind == .event || model.kind == .reminder else {
            let then = confirmed
            close()
            return then()
        }
        let model = model
        var draft = model.draft
        draft.title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.start = model.hasDate ? model.date : nil
        model.working = true
        Task {
            defer { model.working = false }
            do {
                let allDay = model.allDay
                if model.kind == .event { try await AppleApps.addEvent(draft, allDay: allDay) } else { try await AppleApps.addReminder(draft, allDay: allDay) }
                let text = model.text
                close()
                onScheduled(text)
                toast((model.kind == .event ? "已加到日历" : "已加到提醒事项") + (draft.start.map { " · " + Self.when($0, allDay: allDay) } ?? ""))
            } catch {
                model.problem = error.localizedDescription
                if case AppleApps.Failure.denied(_, let pane) = error { model.settingsPane = pane }
                resize()
            }
        }
    }

    static func when(_ date: Date, allDay: Bool) -> String {
        date.formatted(allDay ? .dateTime.month().day().weekday() : .dateTime.month().day().weekday().hour().minute())
    }

    private func saveSecret() {
        let name = model.draft.title.trimmingCharacters(in: .whitespacesAndNewlines), text = model.text
        guard !SecretVault.contains(name) else {
            model.problem = "已经有一条叫「\(name)」，换个名字"
            return resize()
        }
        guard SecretVault.save(text.trimmingCharacters(in: .whitespacesAndNewlines), as: name) else {
            model.problem = "钥匙串没有存成功"
            return resize()
        }
        close()
        onSecretSaved(text)
        toast("已存进钥匙串：\(name)")
    }

    private func show(at point: CGPoint) {
        let panel = panel ?? FloatingPanel(level: .floating)
        self.panel = panel
        panel.allowsKey = true
        panel.isMovableByWindowBackground = true
        panel.onCancel = { [weak self] in self?.close() }
        let host = FirstClickHostingView(rootView: PromptCardView(model: model, submit: { [weak self] in self?.submit() },
                                                                  close: { [weak self] in self?.close() }, openSettings: AppleApps.openSettings))
        panel.contentView = host
        let size = host.fittingSize
        let area = (NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main)?.visibleFrame ?? .zero
        panel.setFrame(CGRect(origin: PopupPlacement.origin(for: size, near: point, in: area), size: size), display: true)
        panel.makeKeyAndOrderFront(nil)
    }

    private func resize() {
        guard let panel, let view = panel.contentView else { return }
        Task {
            await Task.yield()
            let size = view.fittingSize
            panel.setFrame(CGRect(x: panel.frame.minX, y: panel.frame.maxY - size.height, width: size.width, height: size.height), display: true)
        }
    }

    private static func nextHour() -> Date {
        Calendar.current.nextDate(after: Date(), matching: DateComponents(minute: 0), matchingPolicy: .nextTime) ?? Date()
    }
}

/// 界面收起后把空闲内存还给系统，而不是留在进程里。
enum Memory {
    static func relieve() {
        Task {
            // 等界面对象真正释放。
            try? await Task.sleep(for: .milliseconds(300))
            malloc_zone_pressure_relief(nil, 0)
        }
    }

    /// 与「活动监视器」里的内存一栏同一口径。
    static var footprint: Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint) : 0
    }
}

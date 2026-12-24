import AppKit
import ShaodaiCore
import SwiftUI

/// 录一个组合键。优先在拦截层收：别的应用正占着的键也录得到，而且不会真的触发它。
final class ShortcutRecorder {
    /// 由手势控制器提供；没有授权时退回只收自己窗口里的按键。
    var attach: ((@Sendable (KeyCombo) -> Bool)?) -> Void = { _ in }
    private var monitor: Any?
    private var resign: Any?

    /// 录到一个能用的组合，或者按了 Esc。普通打字不算。
    private nonisolated static func isAnswer(_ combo: KeyCombo) -> Bool { isCancel(combo) || combo.isUsable }
    private nonisolated static func isCancel(_ combo: KeyCombo) -> Bool { combo.keyCode == 53 && combo.modifiers.isEmpty }

    /// `passesThrough` 为 true 时按键照常往下传，用来查是谁占着。按 Esc 或切到别的应用算取消，回调 nil。
    func start(passesThrough: Bool = false, _ done: @escaping (KeyCombo?) -> Void) {
        stop()
        let finish: @MainActor @Sendable (KeyCombo?) -> Void = { [weak self] combo in
            guard self?.monitor != nil else { return }
            self?.stop()
            done(combo.flatMap { Self.isCancel($0) ? nil : $0 })
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let combo = KeyCombo(event.keyCode, .init(event.modifierFlags))
            if Self.isAnswer(combo) { finish(combo) }
            return passesThrough ? event : nil
        }
        resign = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { finish(nil) }
        }
        attach { combo in
            guard Self.isAnswer(combo) else { return false }
            DispatchQueue.main.async { MainActor.assumeIsolated { finish(combo) } }
            return !passesThrough
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let resign { NotificationCenter.default.removeObserver(resign) }
        monitor = nil
        resign = nil
        attach(nil)
    }
}

struct ShortcutsPage: View {
    @Bindable var settings: AppSettings
    var isTrusted = true
    var failed: Set<String> = []
    var recorder = ShortcutRecorder()
    /// 查到的结果，预览图会直接给。
    @State var finding: (combo: KeyCombo, result: ShortcutProbe.Result)?
    /// 正在等按键的地方：动作编号，或下面两个固定名字。
    @State private var listening: String?
    @State private var note: String?
    @State private var probe = ShortcutProbe()
    @State private var system = SystemShortcuts.enabled()
    /// 按建议改之前的样子，供撤销。
    @State private var before: ShortcutBook?
    @State var showsMore = false
    var installed: (String) -> Bool = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }

    private static let addCustom = "add-custom", check = "check"
    private static let pinned = ["history", "screenshot", "screenshot-text"]

    private var known: [(combo: KeyCombo, items: [KnownShortcut])] { KnownShortcut.grouped(KnownShortcut.all.filter { $0.bundleIDs.contains(where: installed) }) }
    private var listed: Set<KeyCombo> { Set(known.map(\.combo) + settings.shortcuts.custom) }

    var body: some View {
        Page(title: "快捷键", detail: "在任何应用里都能用。别的应用也注册了同一个键时，以「捎带」为准") {
            suggestions
            own
            more
            if let error = settings.saveError { Text(error).font(.system(size: 12)).foregroundStyle(Look.danger) }
        }
        .onDisappear(perform: cancel)
    }

    // MARK: 建议

    private var situation: ShortcutSituation { settings.shortcutSituation(failed: failed, system: system, installed: installed) }

    private var suggestions: some View {
        let advice = ShortcutAdvisor.advice(situation), conflicts = advice.filter(\.isConflict), tips = advice.filter { !$0.isConflict }
        return VStack(alignment: .leading, spacing: 22) {
            if conflicts.isEmpty {
                Block {
                    HStack(spacing: 16) {
                        Artwork(name: .keys, height: 46)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("没有撞键").font(.system(size: 14, weight: .semibold))
                            Text("「捎带」的快捷键都能用，也不和你装的应用抢。").font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        undoButton
                    }.padding(.horizontal, 16).padding(.vertical, 12)
                }
            } else {
                Block(title: "有 \(conflicts.count) 处撞键", note: isTrusted ? nil : "清理别的应用的键需要系统授权，请先在「通用」里打开。") {
                    undoButton
                    Button("全部按建议处理") { change { $0 = ShortcutAdvisor.resolved(situation) } }.buttonStyle(PanelButton(isPrimary: true, isSmall: true)).disabled(!isTrusted)
                } content: { list(conflicts) }
            }
            if !tips.isEmpty { Block("没撞键，顺便可以处理") { list(tips) } }
        }
    }

    private func list(_ advice: [ShortcutAdvice]) -> some View {
        ForEach(Array(advice.enumerated()), id: \.element.id) { index, item in
            if index > 0 { Line() }
            row(item)
        }
    }

    @ViewBuilder private var undoButton: some View {
        if let before { Button("撤销刚才的改动") { settings.shortcuts = before; self.before = nil }.buttonStyle(PanelButton(isSmall: true)) }
    }

    private func row(_ advice: ShortcutAdvice) -> some View {
        HStack(spacing: 14) {
            KeyCaps(combo: advice.combo).frame(width: 96, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(advice.title).font(.system(size: 13))
                Text(advice.detail).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            switch advice.fix {
            case .clear: Button("清掉") { change { $0.apply(advice.fix) } }.buttonStyle(PanelButton(isSmall: true)).disabled(!isTrusted)
            case .assign(let better, _): Button(advice.isConflict ? "改用 \(better.label)" : "用 \(better.label)") { change { $0.apply(advice.fix) } }.buttonStyle(PanelButton(isSmall: true))
            }
        }.padding(.horizontal, 14).padding(.vertical, 10)
    }

    private func change(_ body: (inout ShortcutBook) -> Void) {
        note = nil
        if before == nil { before = settings.shortcuts }
        body(&settings.shortcuts)
    }

    // MARK: 捎带自己的

    private var own: some View {
        let ids = (Self.pinned + settings.shortcuts.bindings.map(\.actionID).filter { !Self.pinned.contains($0) }).filter { settings.action($0) != nil }
        return Block(title: "捎带的快捷键", note: note) {
            if let listening, !Self.pinned.contains(listening), settings.shortcuts.combo(for: listening) == nil, let action = settings.action(listening) {
                Text("按下给「\(action.title)」用的键…").font(.system(size: 12)).foregroundStyle(.secondary)
                Button("取消", action: cancel).buttonStyle(PanelButton(isSmall: true))
            } else {
                Menu("给别的动作加") {
                    ForEach(settings.shelves, id: \.title) { shelf in
                        Menu(shelf.title) { ForEach(shelf.actions) { action in Button(action.title, systemImage: action.symbol) { listen(for: action.id) } } }
                    }
                }.controlSize(.small).fixedSize()
            }
        } content: {
            ForEach(Array(ids.enumerated()), id: \.element) { index, id in
                if index > 0 { Line(inset: 48) }
                if let action = settings.action(id) { row(action) }
            }
        }
    }

    private func row(_ action: ActionItem) -> some View {
        let combo = settings.shortcuts.combo(for: action.id), isLost = combo != nil && failed.contains(action.id)
        return VStack(alignment: .leading, spacing: 0) {
            Row(action.title, symbol: action.symbol) {
                if listening == action.id {
                    Text("按下新的组合键…").font(.system(size: 12)).foregroundStyle(.secondary)
                    Button("取消", action: cancel).buttonStyle(PanelButton(isSmall: true))
                } else {
                    ShortcutLink(combo: combo) { listen(for: action.id) }
                    if combo != nil { RemoveButton(help: "不用快捷键") { settings.shortcuts.assign(nil, to: action.id) } }
                }
            }
            if isLost, let combo {
                Text(isTrusted ? "\(combo.label) 被别的应用占死了，换一个试试。" : "\(combo.label) 被别的应用占着。完成授权后「捎带」可以抢过来，或者换一个。").font(.system(size: 12)).foregroundStyle(Look.danger).padding(.leading, 48).padding(.trailing, 14).padding(.bottom, 9)
            }
        }
    }

    // MARK: 别的应用占着的

    private var more: some View {
        Block(title: "别的应用占着的键", note: showsMore ? (isTrusted ? "清理后，按这个键不会再叫出它们，而是直接交给你正在用的应用。它们自己的设置不会被改动，关掉开关或退出「捎带」就恢复。" : "清理需要系统授权，请先在「通用」里打开。") : nil) {
            if showsMore {
                if !settings.shortcuts.cleared.isEmpty { Button("全部恢复") { settings.shortcuts.cleared = [] }.buttonStyle(PanelButton(isSmall: true)) }
                if listening == Self.addCustom {
                    Text("按下要清理的键…").font(.system(size: 12)).foregroundStyle(.secondary)
                    Button("取消", action: cancel).buttonStyle(PanelButton(isSmall: true))
                } else { Button("加一个键…") { listenForCustom() }.buttonStyle(PanelButton(isSmall: true)) }
            } else { Button("展开") { showsMore = true }.buttonStyle(PanelButton(isSmall: true)) }
        } content: {
            HStack(spacing: 12) {
                if listening == Self.check { Text("按下要查的键…").foregroundStyle(.secondary) }
                else if let finding { KeyCaps(combo: finding.combo); Text(describe(finding)).fixedSize(horizontal: false, vertical: true) }
                else {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("查一个键有没有人占")
                        Text("占着它的应用会真的响应一次").font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button(listening == Self.check ? "取消" : "查一下") { listening == Self.check ? cancel() : startCheck() }.buttonStyle(PanelButton(isSmall: true)).disabled(!isTrusted)
            }.font(.system(size: 13)).padding(.horizontal, 14).padding(.vertical, 9).frame(minHeight: 44)
            if showsMore {
                ForEach(known, id: \.combo) { combo, items in
                    Line()
                    otherRow(combo, icons: items.compactMap { item in item.bundleIDs.first(where: installed) }, text: Self.text(items))
                }
                ForEach(settings.shortcuts.custom.filter { combo in !known.contains { $0.combo == combo } }, id: \.self) { combo in
                    Line()
                    otherRow(combo, icons: [], text: "你加的", remove: {
                        settings.shortcuts.custom.removeAll { $0 == combo }
                        settings.shortcuts.cleared.remove(combo)
                    })
                }
            }
        }
    }

    private func otherRow(_ combo: KeyCombo, icons: [String], text: String, remove: (() -> Void)? = nil) -> some View {
        let isCleared = settings.shortcuts.cleared.contains(combo), owner = settings.shortcuts.actionID(for: combo).flatMap(settings.action)
        return HStack(spacing: 12) {
            KeyCaps(combo: combo).frame(width: 96, alignment: .leading)
            HStack(spacing: -4) { ForEach(icons, id: \.self) { id in if let icon = AppInfo.icon(id) { Image(nsImage: icon).resizable().frame(width: 18, height: 18) } } }
            Text(text).font(.system(size: 13)).lineLimit(2)
            Spacer()
            Text(owner.map { "捎带的「\($0.title)」在用" } ?? (isCleared ? "已清理" : "")).font(.system(size: 12)).foregroundStyle(.secondary)
            if let remove { RemoveButton(help: "从列表移除", action: remove) }
            Switch("清理 \(combo.label)", isOn: Binding(get: { isCleared }, set: { on in
                if on { settings.shortcuts.cleared.insert(combo) } else { settings.shortcuts.cleared.remove(combo) }
            })).disabled(!isTrusted)
        }.padding(.horizontal, 14).padding(.vertical, 8).frame(minHeight: 42)
    }

    /// 没有官方说明的写「可能」，不当成事实。
    private static func text(_ items: [KnownShortcut]) -> String {
        var parts: [String] = [], purposes: [String] = []
        for item in items where !purposes.contains(item.purpose) { purposes.append(item.purpose) }
        for purpose in purposes {
            let same = items.filter { $0.purpose == purpose }
            let official = same.filter(\.isOfficial).map(\.app), likely = same.filter { !$0.isOfficial }.map(\.app)
            let names = [official.isEmpty ? nil : official.joined(separator: "、"), likely.isEmpty ? nil : "可能还有" + likely.joined(separator: "、")].compactMap { $0 }
            parts.append(purpose + "：" + (official.isEmpty ? "可能是" + likely.joined(separator: "、") : names.joined(separator: "，")))
        }
        return parts.joined(separator: "；")
    }

    // MARK: 录入

    private func listen(for actionID: String) {
        note = nil
        listening = actionID
        recorder.start { combo in
            listening = nil
            if let combo { assign(combo, to: actionID) }
        }
    }

    private func assign(_ combo: KeyCombo, to actionID: String) {
        let lost = settings.shortcuts.assign(combo, to: actionID)
        note = lost.flatMap(settings.action).map { "\(combo.label) 原来给「\($0.title)」用，现在它没有快捷键了。" }
    }

    private func listenForCustom() {
        note = nil
        listening = Self.addCustom
        recorder.start { combo in
            listening = nil
            guard let combo else { return }
            if !listed.contains(combo) { settings.shortcuts.custom.append(combo) }
            settings.shortcuts.cleared.insert(combo)
        }
    }

    private func startCheck() {
        note = nil
        finding = nil
        guard probe.start() else { return note = "系统没有允许查看按键，请先完成授权。" }
        listening = Self.check
        recorder.start(passesThrough: true) { combo in
            listening = nil
            guard let combo else { return probe.stop() }
            Task { finding = (combo, await probe.finish(combo)) }
        }
    }

    private func cancel() {
        listening = nil
        recorder.stop()
        probe.stop()
    }

    private func describe(_ finding: (combo: KeyCombo, result: ShortcutProbe.Result)) -> String {
        if let action = settings.shortcuts.actionID(for: finding.combo).flatMap(settings.action) { return "「捎带」自己在用：\(action.title)" }
        switch finding.result {
        case .free: return "没有人占，可以放心用。"
        case .system(let name): return "被系统的「\(name)」占着。"
        case .unavailable: return "没有查成，再试一次。"
        case .taken:
            // 只说开着的应用里谁可能是，不下定论。
            let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
            let likely = KnownShortcut.all.filter { $0.combo == finding.combo && !$0.bundleIDs.allSatisfy { !running.contains($0) } }.map(\.app)
            return likely.isEmpty ? "被别的应用占着，查不出是哪一个。" : "被占着，可能是\(likely.joined(separator: "、"))。"
        }
    }
}

/// 一排键帽。
struct KeyCaps: View {
    let combo: KeyCombo
    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(combo.keys.enumerated()), id: \.offset) { _, key in
                Text(key).font(.system(size: 12, weight: .medium)).padding(.horizontal, 5).frame(minWidth: 21, minHeight: 21)
                    .background(.primary.opacity(0.09), in: .rect(cornerRadius: 5))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(combo.label)
    }
}

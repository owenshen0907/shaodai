import AppKit
import Observation
import ShunshouCore
import SwiftUI

@Observable
final class ResultModel {
    enum Phase: Equatable { case waiting, streaming, done, failed(String), needsSetup(String) }
    var title = ""
    var text = ""
    var phase: Phase = .waiting
    var canReplace = false
    /// 本机处理的结果没有「重新生成」。
    var canRetry = true
    var pinned = false
}

struct ResultCardView: View {
    @Bindable var model: ResultModel
    var copy: () -> Void = {}
    var replace: () -> Void = {}
    var retry: () -> Void = {}
    var openSettings: () -> Void = {}
    var close: () -> Void = {}

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(model.title).font(.system(size: 13, weight: .semibold))
                if model.phase == .waiting || model.phase == .streaming { ProgressView().controlSize(.mini) }
                Spacer()
                Button { model.pinned.toggle() } label: { Image(systemName: model.pinned ? "pin.fill" : "pin") }
                    .help(model.pinned ? "取消固定" : "固定，点别处也不关闭")
                Button(action: close) { Image(systemName: "xmark") }.help("关闭（Esc）")
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 14)
            .frame(height: 38)
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            if model.phase == .done || model.phase == .streaming {
                Divider()
                HStack(spacing: 8) {
                    Button("复制", action: copy)
                    if model.canReplace { Button("替换原文", action: replace) }
                    Spacer()
                    if model.canRetry { Button("重新生成", action: retry) }
                }
                .controlSize(.small)
                .disabled(model.phase != .done)
                .padding(.horizontal, 14)
                .frame(height: 40)
            }
        }
        .frame(width: 420, height: 300)
        .modifier(PanelSurface(radius: 12))
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .waiting:
            Text("正在等模型回答…").foregroundStyle(.secondary)
        case .streaming, .done:
            ScrollView {
                Text(model.text).font(.system(size: 13.5)).lineSpacing(4).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(14)
            }
        case .failed(let message):
            VStack(spacing: 12) {
                Text(message).multilineTextAlignment(.center)
                if !model.text.isEmpty { Text("已收到的部分：\(model.text)").font(.callout).foregroundStyle(.secondary).lineLimit(4) }
                HStack { Button("重试", action: retry); Button("检查设置", action: openSettings) }
            }.padding(24)
        case .needsSetup(let message):
            VStack(spacing: 12) {
                Text(message).multilineTextAlignment(.center)
                Button("去设置 AI", action: openSettings).buttonStyle(.borderedProminent)
            }.padding(24)
        }
    }
}

final class ResultCardController {
    private var panel: FloatingPanel?
    private let model = ResultModel()
    private let client = AIClient()
    private var task: Task<Void, Never>?
    private var request: AIRequest?
    private var config = AIConfig()
    private var replaceText: ((String) -> Void)?
    var openSettings: () -> Void = {}

    var isVisible: Bool { panel != nil }

    private func makePanel() -> FloatingPanel {
        let panel = FloatingPanel(level: .floating)
        panel.allowsKey = true
        panel.isMovableByWindowBackground = true
        panel.onCancel = { [weak self] in self?.close() }
        panel.contentView = FirstClickHostingView(rootView: ResultCardView(
            model: model,
            copy: { [weak self] in if let self { ClipboardWriter.write(text: self.model.text) } },
            replace: { [weak self] in
                guard let self else { return }
                let text = self.model.text, replace = self.replaceText
                self.close()
                replace?(text)
            },
            retry: { [weak self] in self?.run() },
            openSettings: { [weak self] in self?.close(); self?.openSettings() },
            close: { [weak self] in self?.close() }))
        return panel
    }

    func start(title: String, request: AIRequest, config: AIConfig, at point: CGPoint, replace: ((String) -> Void)?) {
        self.request = request
        self.config = config
        replaceText = replace
        model.title = title
        model.canReplace = replace != nil
        model.canRetry = true
        present(at: point)
        run()
    }

    /// 直接显示一段现成的结果。
    func show(title: String, text: String, at point: CGPoint) {
        task?.cancel()
        request = nil
        replaceText = nil
        model.title = title
        model.text = text
        model.canReplace = false
        model.canRetry = false
        model.phase = .done
        present(at: point)
    }

    private func present(at point: CGPoint) {
        let keepsPlace = self.panel != nil && model.pinned
        let panel = self.panel ?? makePanel()
        self.panel = panel
        if !keepsPlace {
            model.pinned = false
            let size = CGSize(width: 420, height: 300)
            let area = (NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main)?.visibleFrame ?? .zero
            // 放在选区下方，别挡住原文。
            var y = point.y - 18 - size.height
            if y < area.minY + 6 { y = min(point.y + 18, area.maxY - size.height - 6) }
            let x = min(max(point.x - 60, area.minX + 6), area.maxX - size.width - 6)
            panel.setFrame(CGRect(x: x, y: max(y, area.minY + 6), width: size.width, height: size.height), display: true)
        }
        panel.orderFrontRegardless()
    }

    func interruptedByUser() {
        if isVisible, !model.pinned { close() }
    }

    func close() {
        guard let panel else { return }
        task?.cancel()
        panel.orderOut(nil)
        panel.contentView = nil
        self.panel = nil
        model.text = ""
        model.phase = .waiting
        request = nil
        replaceText = nil
        Memory.relieve()
    }

    private func run() {
        guard let request else { return }
        task?.cancel()
        model.text = ""
        model.phase = .waiting
        let stream = client.stream(config: config, apiKey: Keychain.key(for: config.provider), request: request)
        task = Task { [model] in
            do {
                for try await piece in stream {
                    model.text += piece
                    model.phase = .streaming
                }
                if !Task.isCancelled { model.phase = .done }
            } catch {
                if Task.isCancelled { return }
                if case AIError.notConfigured(let reason) = error { model.phase = .needsSetup(reason) }
                else { model.phase = .failed(error.localizedDescription) }
            }
        }
    }
}

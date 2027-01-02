import AppKit
import Observation
import ShaodaiCore
import SwiftUI

@Observable
final class ResultModel {
    enum Phase: Equatable {
        case waiting, streaming, done, failed(String), needsSetup(String)
        /// 系统翻译：语言包还没装；正在按系统的框下载；系统不会这种语言。
        case needsLanguages(String), downloading, cannotTranslate(String)
    }
    var title = ""
    var text = ""
    var phase: Phase = .waiting
    var canReplace = false
    /// 本机处理的结果没有「重新生成」。
    var canRetry = true
    var pinned = false
    /// 正在让系统翻译的那一段。
    var job: SystemTranslation.Job?
    /// 不满意时换谁来译，例如「Claude」。只有系统翻译的结果才有。
    var alternative: String?
}

struct ResultCardView: View {
    @Bindable var model: ResultModel
    var copy: () -> Void = {}
    var replace: () -> Void = {}
    var retry: () -> Void = {}
    var openSettings: () -> Void = {}
    var close: () -> Void = {}
    var download: () -> Void = {}
    var useAlternative: () -> Void = {}
    var translated: (SystemTranslation.Job, Result<String, Error>) -> Void = { _, _ in }

    static let size = CGSize(width: 420, height: 300)

    /// 短的结果用矮一点的卡片，少挡住下面的内容。
    static func height(for text: String) -> CGFloat {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 4
        let box = (String(text.prefix(1500)) as NSString).boundingRect(with: CGSize(width: size.width - 52, height: 2000), options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                                       attributes: [.font: NSFont.systemFont(ofSize: 13.5), .paragraphStyle: style])
        return min(max(ceil(box.height) + 126, 146), size.height)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(model.title).font(.system(size: 13, weight: .semibold))
                if model.phase == .waiting || model.phase == .streaming { ProgressView().controlSize(.mini) }
                Spacer()
                EngravedButton(symbol: model.pinned ? "pin.fill" : "pin", help: model.pinned ? "取消固定" : "固定，点别处也不关闭") { model.pinned.toggle() }
                CloseButton(action: close)
            }
            .padding(.leading, 16).padding(.trailing, 10)
            .frame(height: 44)
            content.frame(maxWidth: .infinity, maxHeight: .infinity).modifier(PaperSurface()).padding(.horizontal, 12)
                .padding(.bottom, model.phase == .done || model.phase == .streaming ? 0 : 12)
            if model.phase == .done || model.phase == .streaming {
                HStack(spacing: 8) {
                    Button("复制", action: copy).buttonStyle(PanelButton(isPrimary: true, isSmall: true))
                    if model.canReplace { Button("替换原文", action: replace) }
                    Spacer()
                    if let name = model.alternative { Button("用 \(name) 重译", action: useAlternative) } else if model.canRetry { Button("重新生成", action: retry) }
                }
                .buttonStyle(PanelButton(isSmall: true))
                .disabled(model.phase != .done)
                .padding(.horizontal, 12)
                .frame(height: 44)
            }
        }
        .frame(width: Self.size.width).frame(maxHeight: .infinity)
        .background { if let job = model.job { TranslationHost(job: job) { translated(job, $0) } } }
        .modifier(DeskSurface(radius: 16))
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .waiting:
            Text(model.alternative == nil ? "正在等模型回答…" : "正在翻译…").foregroundStyle(.secondary)
        case .streaming, .done:
            ScrollView {
                Text(model.text).font(.system(size: 13.5)).lineSpacing(4).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(14)
            }
        case .failed(let message):
            VStack(spacing: 12) {
                Text(message).multilineTextAlignment(.center)
                if !model.text.isEmpty { Text("已收到的部分：\(model.text)").font(.callout).foregroundStyle(.secondary).lineLimit(4) }
                HStack(spacing: 8) {
                    Button("重试", action: retry).buttonStyle(PanelButton(isPrimary: true))
                    if model.alternative == nil { Button("检查设置", action: openSettings).buttonStyle(PanelButton()) } else { alternativeButton.buttonStyle(PanelButton()) }
                }
            }.padding(24)
        case .needsSetup(let message):
            VStack(spacing: 12) {
                Text(message).multilineTextAlignment(.center)
                Button("去设置 AI", action: openSettings).buttonStyle(PanelButton(isPrimary: true))
            }.padding(24)
        case .needsLanguages(let message):
            VStack(spacing: 14) {
                Text(message).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button("下载语言包", action: download).buttonStyle(PanelButton(isPrimary: true))
                    alternativeButton.buttonStyle(PanelButton())
                }
            }.padding(.horizontal, 24)
        case .downloading:
            Text("在系统的框里点「下载」，装好后会自动翻译").foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 24)
        case .cannotTranslate(let message):
            VStack(spacing: 14) {
                Text(message).multilineTextAlignment(.center)
                alternativeButton.buttonStyle(PanelButton(isPrimary: true))
            }.padding(.horizontal, 24)
        }
    }

    private var alternativeButton: some View { Button("这次用 \(model.alternative ?? "AI")", action: useAlternative) }
}

final class ResultCardController {
    private var panel: FloatingPanel?
    let model = ResultModel()
    private let client = AIClient()
    private var task: Task<Void, Never>?
    private var request: AIRequest?
    private var config = AIConfig()
    private var replaceText: ((String) -> Void)?
    /// 系统翻译这一次要译的，和换 AI 来译的办法。
    private var translation: (text: String, plan: TranslationPlan, useAI: () -> Void)?
    /// 卡片放在选区上方时，变高要往上长。
    private var growsUp = false
    var openSettings: () -> Void = {}

    var isVisible: Bool { panel != nil }

    private func makePanel() -> FloatingPanel {
        let panel = FloatingPanel(level: .floating)
        panel.allowsKey = true
        panel.isMovableByWindowBackground = true
        panel.onCancel = { [weak self] in self?.close() }
        let view = FirstClickHostingView(rootView: ResultCardView(
            model: model,
            copy: { [weak self] in if let self { ClipboardWriter.write(text: self.model.text) } },
            replace: { [weak self] in
                guard let self else { return }
                let text = self.model.text, replace = self.replaceText
                self.close()
                replace?(text)
            },
            retry: { [weak self] in
                guard let self else { return }
                if translation == nil { run() } else { checkLanguages() }
            },
            openSettings: { [weak self] in self?.close(); self?.openSettings() },
            close: { [weak self] in self?.close() },
            download: { [weak self] in self?.begin(downloads: true) },
            useAlternative: { [weak self] in
                guard let self, let useAI = translation?.useAI else { return }
                // 固定住的卡片留在原处，结果接着显示在里面。
                if !model.pinned { close() }
                useAI()
            },
            translated: { [weak self] in self?.translated($0, $1) }))
        // 大小由这里定，不让视图反过来改窗口。
        view.sizingOptions = []
        panel.contentView = view
        return panel
    }

    func start(title: String, request: AIRequest, config: AIConfig, at point: CGPoint, replace: ((String) -> Void)?) {
        self.request = request
        self.config = config
        endTranslation()
        replaceText = replace
        model.title = title
        model.canReplace = replace != nil
        model.canRetry = true
        present(at: point, height: ResultCardView.size.height)
        run()
    }

    // MARK: 系统翻译

    func translate(title: String, text: String, plan: TranslationPlan, alternative: String, at point: CGPoint, replace: ((String) -> Void)?, useAI: @escaping () -> Void) {
        task?.cancel()
        request = nil
        replaceText = replace
        translation = (text, plan, useAI)
        model.title = title
        model.canReplace = replace != nil
        model.alternative = alternative
        model.text = ""
        model.job = nil
        model.phase = .waiting
        present(at: point, height: 136)
        checkLanguages()
    }

    private func endTranslation() {
        translation = nil
        model.job = nil
        model.alternative = nil
    }

    private func checkLanguages(afterDownload: Bool = false) {
        guard let plan = translation?.plan else { return }
        task?.cancel()
        model.job = nil
        model.phase = .waiting
        task = Task { [weak self] in
            let readiness = await SystemTranslation.readiness(plan)
            guard let self, !Task.isCancelled else { return }
            let foreign = SystemTranslation.name(plan.source.hasPrefix("zh") ? plan.target : plan.source)
            switch readiness {
            case .ready: return begin(downloads: false)
            case .needsDownload:
                model.phase = .needsLanguages(afterDownload ? "语言包还没装好。系统会在后台接着下载，过一会儿再译。" : "第一次翻译\(foreign)，要先下载系统的语言包。\n下载一次，以后不联网也能用。")
            case .unsupported: model.phase = .cannotTranslate("系统自带的翻译还不会\(foreign)")
            }
            resize(to: 176)
        }
    }

    private func begin(downloads: Bool) {
        guard let translation else { return }
        let job = SystemTranslation.Job(text: translation.text, plan: translation.plan, downloads: downloads)
        model.phase = downloads ? .downloading : .waiting
        model.job = job
        guard !downloads else { return }
        task?.cancel()
        task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20 + translation.text.count / 500))
            guard let self, !Task.isCancelled, model.job == job else { return }
            fail("系统翻译一直没有回应")
        }
    }

    private func translated(_ job: SystemTranslation.Job, _ result: Result<String, Error>) {
        guard model.job == job else { return }
        task?.cancel()
        switch result {
        case .success(let text):
            model.job = nil
            model.text = text
            model.phase = .done
            resize(to: ResultCardView.height(for: text))
        // 用户关掉了下载的框，或者还在后台下。看一眼现在到底装好没有。
        case .failure where job.downloads: checkLanguages(afterDownload: true)
        case .failure(let error): fail("没有翻译成功：\(error.localizedDescription)")
        }
    }

    private func fail(_ message: String) {
        model.job = nil
        model.phase = .failed(message)
        resize(to: 176)
    }

    /// 直接显示一段现成的结果。
    func show(title: String, text: String, at point: CGPoint) {
        task?.cancel()
        request = nil
        replaceText = nil
        endTranslation()
        model.title = title
        model.text = text
        model.canReplace = false
        model.canRetry = false
        model.phase = .done
        present(at: point, height: ResultCardView.height(for: text))
    }

    private func present(at point: CGPoint, height: CGFloat) {
        let keepsPlace = self.panel != nil && model.pinned
        let panel = self.panel ?? makePanel()
        self.panel = panel
        if !keepsPlace {
            model.pinned = false
            let size = CGSize(width: ResultCardView.size.width, height: height)
            let area = (NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main)?.visibleFrame ?? .zero
            // 放在选区下方，别挡住原文。
            var y = point.y - 18 - size.height
            // 按最高的来算放哪边，译文长出来以后才不用换位置。
            growsUp = point.y - 18 - ResultCardView.size.height < area.minY + 6
            if growsUp { y = min(point.y + 18, area.maxY - ResultCardView.size.height - 6) }
            let x = min(max(point.x - 60, area.minX + 6), area.maxX - size.width - 6)
            panel.setFrame(CGRect(x: x, y: max(y, area.minY + 6), width: size.width, height: size.height), display: true)
        } else { resize(to: height) }
        panel.orderFrontRegardless()
    }

    private func resize(to height: CGFloat) {
        guard let panel, panel.frame.height != height else { return }
        var frame = panel.frame
        if !growsUp { frame.origin.y = frame.maxY - height }
        frame.size.height = height
        if let area = panel.screen?.visibleFrame { frame.origin.y = min(max(frame.minY, area.minY + 6), max(area.minY + 6, area.maxY - height - 6)) }
        panel.setFrame(frame, display: true)
    }

    func interruptedByUser() {
        // 正在系统的框里下载语言包，点到别处也不能收，收了就白下了。
        if isVisible, !model.pinned, model.phase != .downloading { close() }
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
        endTranslation()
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

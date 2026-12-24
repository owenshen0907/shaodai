import AppKit
import ShaodaiCore
import SwiftUI
import Translation

/// 系统自带的翻译：离线、免费，macOS 15 起才有。语言包由用户在系统的框里点下载。
enum SystemTranslation {
    enum Readiness { case ready, needsDownload, unsupported }

    static var isAvailable: Bool { if #available(macOS 15, *) { true } else { false } }

    static func readiness(_ plan: TranslationPlan) async -> Readiness {
        guard #available(macOS 15, *) else { return .unsupported }
        return switch await LanguageAvailability().status(from: .init(identifier: plan.source), to: .init(identifier: plan.target)) {
        case .installed: .ready
        case .supported: .needsDownload
        default: .unsupported
        }
    }

    static func name(_ code: String) -> String { Locale(identifier: "zh_CN").localizedString(forIdentifier: code) ?? code }

    nonisolated struct Job: Equatable, Identifiable, Sendable {
        let id = UUID()
        var text: String
        var plan: TranslationPlan
        /// 先让系统弹出下载语言包的框，装好了再翻译。
        var downloads: Bool
    }
}

/// 系统只把翻译交给界面上的视图，所以要在卡片里放一块看不见的。换一件事就换一个 `id`，旧的随之取消。
struct TranslationHost: View {
    let job: SystemTranslation.Job
    let finish: @MainActor (Result<String, Error>) -> Void

    /// 系统给的会话不能跨线程传，所以整段都不在主线程上，只把结果送回来。
    @available(macOS 15, *)
    private nonisolated static func action(_ job: SystemTranslation.Job, _ finish: @escaping @MainActor (Result<String, Error>) -> Void) -> (TranslationSession) async -> Void {
        { session in
            do {
                if job.downloads { try await session.prepareTranslation() }
                let text = try await session.translate(job.text).targetText
                await finish(.success(text))
            } catch { await finish(.failure(error)) }
        }
    }

    var body: some View {
        if #available(macOS 15, *) {
            Color.clear.translationTask(source: .init(identifier: job.plan.source), target: .init(identifier: job.plan.target), action: Self.action(job, finish))
                .id(job.id).accessibilityHidden(true)
        }
    }
}

/// 开发用：`--check-translation`。各个方向的语言包装了没有；装了就真的弹出卡片翻一句，看快慢。只用自带的例句。
enum TranslationCheck {
    private static let samples = [("en", "zh-Hans", "The meeting has been moved to Friday afternoon."), ("ja", "zh-Hans", "会議は金曜日の午後に変更になりました。"),
                                  ("zh-Hans", "ja", "会议改到周五下午了。"), ("zh-Hans", "en", "会议改到周五下午了。")]

    static func run() {
        Task {
            var failed = false
            for (source, target, text) in samples {
                let plan = TranslationPlan(source: source, target: target), label = "\(SystemTranslation.name(source)) → \(SystemTranslation.name(target))"
                switch await SystemTranslation.readiness(plan) {
                case .unsupported: print("\(label)：系统不支持")
                case .needsDownload: print("\(label)：支持，语言包还没下载")
                case .ready:
                    let card = ResultCardController(), start = ContinuousClock.now
                    card.translate(title: "翻译", text: text, plan: plan, alternative: "AI", at: NSEvent.mouseLocation, replace: nil) {}
                    while card.model.phase == .waiting { try? await Task.sleep(for: .milliseconds(10)) }
                    let took = start.duration(to: .now).formatted(.units(allowed: [.milliseconds]))
                    if card.model.phase == .done { print("\(label)：\(took)，\(card.model.text)") } else { failed = true; print("\(label)：没翻成，\(card.model.phase)") }
                    card.close()
                    if card.isVisible || card.model.job != nil { failed = true; print("\(label)：卡片没有收干净") }
                }
            }
            print(failed ? "没通过" : "通过")
            fflush(stdout)
            exit(failed ? 1 : 0)
        }
    }
}

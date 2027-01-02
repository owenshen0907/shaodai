// 和 PreviewRenderer 一样，只在调试版里有。
#if DEBUG
import AppKit
import ShaodaiCore
import SwiftUI

/// 演示和介绍用、平时预览里没有的几个状态，名字都以 demo- 开头。
/// 工具条提哪个动作、日程认成几点、时间戳换成什么，都走应用自己的判断，不在这里编结果。
extension PreviewRenderer {
    static let demoForeign = "Please update the pricing screenshots before Friday."
    static let demoTranslation = "请在周五之前更新价格页的截图。"

    static func demos(_ settings: AppSettings, history strip: HistoryModel, actions: HistoryActions, output: URL) async throws -> [(String, AnyView, Bool)] {
        var shots: [(String, AnyView, Bool)] = []
        settings.recentUse = [:]

        for (name, selected, hover) in [("translate", demoForeign, "翻译"), ("json", #"{"name":"捎带","platform":"macOS"}"#, nil), ("timestamp", "1798761600", nil)] as [(String, String, String?)] {
            let make = demoBar(settings, selected: selected, hover: hover)
            shots.append(("demo-bar-\(name)", AnyView(Wrapped(size: make().fittingSize, make: make)), false))
        }

        shots.append(("demo-card-translate", demoCard(translation()), false))
        let time = ResultModel()
        time.title = TextTransform.timestamp.title
        time.phase = .done
        time.canRetry = false
        time.text = TextTransform.timestamp.apply(to: "1798761600", timeZone: TimeZone(identifier: "Asia/Shanghai")!) ?? ""
        shots.append(("demo-card-timestamp", demoCard(time), false))

        let draft = EventDraft.parse("1月8日下午3点，首页评审")
        // 说不清时间的话，应用会弹卡片而不是这条提示。
        if !draft.isClear() { FileHandle.standardError.write(Data("demo-toast-event：这句话现在不算清楚了\n".utf8)) }
        let when = draft.start.map { PromptCardController.when($0, allDay: false) }
        for (name, message, buttons) in [
            ("event", ["加到日历", when, draft.title].compactMap { $0 }.joined(separator: " · "), ["改一下", "撤销"]),
            ("shrink", "Safari 里连着 \(PopupHabits.patience) 次没点过工具条，以后先只留小图标", ["还是弹整条"]),
            ("pinned", "钉住了。拖着挪，滚轮缩放，双击关掉", []),
        ] {
            let make = { Toast.view(message, buttons: buttons.map { Toast.Button($0) {} }) }
            shots.append(("demo-toast-\(name)", AnyView(Wrapped(size: make().fittingSize, make: make)), false))
        }

        // 底部那一条，窄到正好放五张，字才看得清；停在链接那张上。
        strip.selection = strip.items.first { $0.kind == .link }?.id
        if let image = strip.items.first(where: { $0.kind == .image }) { await strip.loadThumbnail(image.id, large: true) }
        let height = StripView.frame(at: .bottom, in: CGRect(x: 0, y: 0, width: 1440, height: 860), pointer: .zero).height
        shots.append(("demo-strip", AnyView(StripView(model: strip, actions: actions, place: .bottom, size: CGSize(width: 1122, height: height))), false))

        // 「识别文字」：画一张示例通知，真认一遍，字数和认出来的字都不靠编。
        let notice = demoNotice()
        let recognised = try await TextRecogniser.text(in: notice.png)
        let read = { Toast.view("已识别并复制 \(recognised.count) 个字", buttons: []) }
        shots.append(("demo-notice", AnyView(Image(nsImage: notice.image).resizable().frame(width: notice.image.size.width, height: notice.image.size.height)), false))
        shots.append(("demo-toast-read", AnyView(Wrapped(size: read().fittingSize, make: read)), false))
        // 应用只把认出来的字放进剪贴板，不另外弹窗，所以这里也只存成文字。
        try recognised.write(to: output.appendingPathComponent("demo-read.txt"), atomically: true, encoding: .utf8)

        let bar = demoBar(settings, selected: demoForeign, hover: "翻译")
        shots.append(("demo-hero", AnyView(DemoHero(barSize: bar().fittingSize, bar: bar, card: translation())), true))
        return shots
    }

    private static func demoNotice() -> (image: NSImage, png: Data) {
        let size = CGSize(width: 420, height: 190)
        let image = NSImage(size: size, flipped: true) { rect in
            NSColor(srgbRed: 0.09, green: 0.25, blue: 0.22, alpha: 1).setFill()
            rect.fill()
            for (index, line) in ["发布评审改到周五下午三点", "地点：三楼大会议室", "请提前看一遍更新说明"].enumerated() {
                (line as NSString).draw(at: CGPoint(x: 32, y: 34 + CGFloat(index) * 48),
                                        withAttributes: [.font: NSFont.systemFont(ofSize: index == 0 ? 28 : 22, weight: index == 0 ? .bold : .regular), .foregroundColor: NSColor.white])
            }
            return true
        }
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8, samplesPerPixel: 4,
                                      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        bitmap.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        image.draw(in: CGRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        return (image, bitmap.representation(using: .png, properties: [:])!)
    }

    private static func translation() -> ResultModel {
        let result = ResultModel()
        result.title = "翻译"
        result.phase = .done
        result.text = demoTranslation
        result.canReplace = true
        result.alternative = "Claude"
        return result
    }

    private static func demoCard(_ result: ResultModel) -> AnyView {
        AnyView(ResultCardView(model: result).frame(height: ResultCardView.height(for: result.text)))
    }

    /// 和划词后弹出来的一样：看内容提一个动作到最前面。`hover` 是指针停着的那一个。
    private static func demoBar(_ settings: AppSettings, selected: String, hover: String?) -> () -> NSView {
        let lead = TextTransform.suggestion(for: selected).map { "text-\($0.rawValue)" }
        let items = settings.bar(lead: lead) { ![.paste, .cut].contains($0.kind) }.front.map { BarItem(role: .action($0), title: $0.title, symbol: $0.symbol) }
            + [BarItem(role: .more([]), title: "", symbol: "ellipsis"), BarItem(role: .command {}, title: "", symbol: "arrow.down.right.and.arrow.up.left")]
        return {
            let view = BarView(items: items, press: { _, _ in })
            if let hover, let button = buttons(in: view).first(where: { $0.accessibilityLabel() == hover }) {
                button.mouseEntered(with: NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)!)
            }
            return view
        }
    }

    private static func buttons(in view: NSView) -> [NSButton] { view.subviews.flatMap { (($0 as? NSButton).map { [$0] } ?? []) + buttons(in: $0) } }
}

/// README 开头那张：左边选中一段话、工具条弹在上面，右边点了「翻译」、译文出现在下面。
private struct DemoHero: View {
    let barSize: CGSize
    let bar: () -> NSView
    let card: ResultModel

    var body: some View {
        HStack(alignment: .top, spacing: 24) {
            step("1", "选中一段话，工具条就在手边") {
                PreviewRenderer.Wrapped(size: barSize, make: bar).shadow(color: .black.opacity(0.28), radius: 10, y: 5)
                    .offset(x: 112, y: 116)
                pointer.offset(x: 208, y: 141)
            }
            step("2", "点「翻译」，译文就在下面") {
                ResultCardView(model: card).frame(height: ResultCardView.height(for: card.text)).shadow(color: .black.opacity(0.28), radius: 14, y: 8)
                    .offset(x: 6, y: 190)
            }
        }
        .padding(28)
        .frame(width: 960, height: 428)
        .background(Color(red: 0.933, green: 0.945, blue: 0.933))
        .environment(\.colorScheme, .light)
    }

    private var ink: Color { Color(red: 0.082, green: 0.157, blue: 0.133) }
    private var pointer: some View {
        Image(systemName: "cursorarrow").font(.system(size: 20, weight: .semibold)).foregroundStyle(.black).shadow(color: .white, radius: 1).shadow(color: .white, radius: 1)
    }

    private func step(_ number: String, _ title: String, @ViewBuilder overlay: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Text(number).font(.system(size: 13, weight: .bold)).foregroundStyle(.white).frame(width: 22, height: 22).background(Color(red: 0.094, green: 0.251, blue: 0.22), in: .circle)
                Text(title).font(.system(size: 17, weight: .semibold)).foregroundStyle(ink)
            }
            ZStack(alignment: .topLeading) {
                document
                overlay()
            }
        }
        .frame(width: 440, alignment: .leading)
    }

    private var document: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                ForEach([Color(red: 1, green: 0.37, blue: 0.34), Color(red: 1, green: 0.74, blue: 0.18), Color(red: 0.16, green: 0.79, blue: 0.25)], id: \.self) { Circle().fill($0).frame(width: 10, height: 10) }
                Spacer()
                Text("Release notes").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                Color.clear.frame(width: 44, height: 1)
            }
            .padding(.horizontal, 12).frame(height: 32).background(Color(white: 0.94))
            VStack(alignment: .leading, spacing: 18) {
                Text("Hi team, the new version is almost ready.")
                Text("We plan to ship it on Friday afternoon.")
                Text(PreviewRenderer.demoForeign).background(Color(red: 0.70, green: 0.84, blue: 1)).padding(.top, 38)
                Text("Let me know if anything is missing.")
                Text("Thanks!")
            }
            .font(.system(size: 14.5)).foregroundStyle(Color(white: 0.12)).padding(.horizontal, 24).padding(.top, 22)
            Spacer(minLength: 0)
        }
        .frame(width: 432, height: 332)
        .background(.white)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.black.opacity(0.08)))
    }
}
#endif

import AppKit
import Observation
import ShunshouCore
import SwiftUI

enum CaptureTool: CaseIterable {
    case rectangle, ellipse, arrow, pen, text, number, mosaic
    var title: String { switch self { case .rectangle: "方框"; case .ellipse: "圆圈"; case .arrow: "箭头"; case .pen: "画笔"; case .text: "文字"; case .number: "序号"; case .mosaic: "马赛克" } }
    var symbol: String { switch self { case .rectangle: "rectangle"; case .ellipse: "circle"; case .arrow: "arrow.up.right"; case .pen: "scribble.variable"; case .text: "textformat"; case .number: "1.circle"; case .mosaic: "checkerboard.rectangle" } }
}

/// 截完要怎么办。
enum CaptureOutcome { case copy, save, saveAs, recognise, pin, cancel }

enum CaptureCommand {
    case tool(CaptureTool), ink(CaptureMark.Ink), weight(CaptureMark.Weight), undo, redo, finish(CaptureOutcome)
}

/// 工具条要显示的状态。只由 `CaptureView` 改，工具条只发命令。
@Observable
final class CaptureModel {
    var tool: CaptureTool?
    var ink = CaptureMark.Ink.red
    var weight = CaptureMark.Weight.medium
    var canUndo = false
    var canRedo = false
    /// 指针停在哪个按钮上，名字显示在哪。系统的气泡提示在遮罩下面，看不见。
    @ObservationIgnored private(set) var tip: (text: String, x: CGFloat)?
    @ObservationIgnored var onTip: () -> Void = {}

    func hover(_ text: String, at x: CGFloat?) {
        if let x { tip = (text, x) } else if tip?.text == text { tip = nil } else { return }
        onTip()
    }
}

/// 选区旁边的那一条：左边标注，中间撤销，右边三种收尾。
struct CaptureBar: View {
    let model: CaptureModel
    let send: (CaptureCommand) -> Void
    static let height: CGFloat = 44

    var body: some View {
        HStack(spacing: 2) {
            ForEach(CaptureTool.allCases, id: \.self) { tool in
                BarButton(symbol: tool.symbol, tip: tool.title, isOn: model.tool == tool, model: model) { send(.tool(tool)) }
            }
            BarDivider()
            BarButton(symbol: "arrow.uturn.backward", tip: "撤销  ⌘Z", model: model) { send(.undo) }.disabled(!model.canUndo)
            BarButton(symbol: "arrow.uturn.forward", tip: "重做  ⇧⌘Z", model: model) { send(.redo) }.disabled(!model.canRedo)
            BarDivider()
            BarButton(symbol: "text.viewfinder", tip: "认出图里的文字并复制", model: model) { send(.finish(.recognise)) }
            BarButton(symbol: "pin", tip: "钉在屏幕上", model: model) { send(.finish(.pin)) }
            BarDivider()
            BarButton(symbol: "xmark", tip: "取消  Esc", model: model) { send(.finish(.cancel)) }
            BarButton(symbol: "square.and.arrow.down", title: "保存", tip: "存成文件  ⌘S，按住 ⌥ 点选位置", model: model) { send(.finish(NSEvent.modifierFlags.contains(.option) ? .saveAs : .save)) }
            BarButton(symbol: "checkmark", title: "复制", tip: "复制到剪贴板  ↩", isPrimary: true, model: model) { send(.finish(.copy)) }.padding(.leading, 4)
        }
        .padding(.horizontal, 6).frame(height: Self.height)
        .modifier(BarSurface()).coordinateSpace(.named("bar"))
    }
}

/// 选了标注工具以后多出来的一排：粗细和颜色。
struct CaptureOptions: View {
    let model: CaptureModel
    let send: (CaptureCommand) -> Void
    static let height: CGFloat = 38

    var body: some View {
        HStack(spacing: 4) {
            ForEach(CaptureMark.Weight.allCases, id: \.self) { weight in
                let isOn = model.weight == weight, name = ["细", "中", "粗"][weight.rawValue]
                Button { send(.weight(weight)) } label: {
                    Group {
                        if model.tool == .text { Text("字").font(.system(size: [11, 14, 18][weight.rawValue], weight: .semibold)) }
                        else { Circle().frame(width: [5, 9, 14][weight.rawValue]) }
                    }
                    .foregroundStyle(Color(nsColor: Palette.label).opacity(isOn ? 1 : 0.55))
                    .frame(width: 28, height: 28).background(isOn ? Color(nsColor: Palette.cell) : .clear, in: .rect(cornerRadius: 7)).contentShape(.rect)
                }.buttonStyle(.plain).accessibilityLabel(name).accessibilityAddTraits(isOn ? .isSelected : [])
            }
            BarDivider()
            ForEach(CaptureMark.Ink.allCases, id: \.self) { ink in
                let isOn = model.ink == ink
                Button { send(.ink(ink)) } label: {
                    Circle().fill(Color(nsColor: ink.color)).overlay { Circle().strokeBorder(Color.white.opacity(0.35), lineWidth: 1) }.frame(width: 17, height: 17)
                        .padding(3).overlay { if isOn { Circle().strokeBorder(Color(nsColor: Palette.label), lineWidth: 1.5) } }.frame(width: 26, height: 28).contentShape(.rect)
                }.buttonStyle(.plain).accessibilityLabel(ink.name).accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(.horizontal, 6).frame(height: Self.height).modifier(BarSurface())
    }
}

private struct BarSurface: ViewModifier {
    func body(content: Content) -> some View {
        // 遮罩是暗的，靠一圈细亮边把工具条和背景分开。
        content.background(Color(nsColor: Palette.board), in: .rect(cornerRadius: 12)).overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.18)) }.fixedSize()
    }
}

private struct BarDivider: View {
    var body: some View { Rectangle().fill(.white.opacity(0.16)).frame(width: 1, height: 20).padding(.horizontal, 5) }
}

private struct BarButton: View {
    let symbol: String
    var title: String?
    let tip: String
    var isOn = false
    var isPrimary = false
    let model: CaptureModel
    let action: () -> Void
    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let strong = isOn || isPrimary
        Button(action: action) {
            HStack(spacing: 5) {
                // 文字图标在中文系统里会变成「格式」两个字，这里固定用 Aa。
                Image(systemName: symbol).environment(\.locale, Locale(identifier: "en")).font(.system(size: 14, weight: .medium))
                if let title { Text(title).font(.system(size: 13, weight: isPrimary ? .semibold : .medium)) }
            }
            .foregroundStyle(strong ? Look.onAccent : Color(nsColor: Palette.label))
            .padding(.horizontal, title == nil ? 0 : 10).frame(minWidth: 32, minHeight: 32)
            .background(strong ? Look.accent.opacity(isHovering && isPrimary ? 0.85 : 1) : isHovering ? Color(nsColor: Palette.cell) : .clear, in: .rect(cornerRadius: 8))
            .opacity(isEnabled ? 1 : 0.35).contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityLabel(title ?? tip).accessibilityAddTraits(isOn ? .isSelected : [])
        .background { GeometryReader { proxy in
            Color.clear.onChange(of: isHovering) { model.hover(tip, at: isHovering ? proxy.frame(in: .named("bar")).midX : nil) }
        } }
        .onHover { isHovering = $0 }
    }
}

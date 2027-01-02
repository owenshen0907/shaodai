import AppKit
import SwiftUI

/// 拟物的几样东西：底板、便签纸、按键、抽屉、小灯。和九宫格同一块墨绿的板、同一颗暖橙的球。
/// 实物不分深浅色，所以颜色写死，不跟系统走。全用渐变画，不带贴图。
enum Desk {
    static let boardTop = Color(nsColor: Palette.boardTop)
    static let boardBottom = Color(nsColor: Palette.boardBottom)
    static let well = Color(nsColor: Palette.well)
    static let paperTop = Color(red: 0.996, green: 0.980, blue: 0.941)
    static let paperBottom = Color(red: 0.965, green: 0.938, blue: 0.880)
    static let ink = Color(red: 0.10, green: 0.15, blue: 0.135)
    static let fadedInk = Color(red: 0.36, green: 0.39, blue: 0.36)
    static let chalk = Color(red: 0.93, green: 0.96, blue: 0.95)
    static let paper = LinearGradient(colors: [paperTop, paperBottom], startPoint: .top, endPoint: .bottom)
}

/// 整块底板：上沿受光，四周一圈压边。
struct DeskSurface: ViewModifier {
    var radius: CGFloat
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(LinearGradient(colors: [Desk.boardTop, Desk.boardBottom], startPoint: .top, endPoint: .bottom), in: shape)
            .overlay { shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.32), .white.opacity(0.06)], startPoint: .top, endPoint: .bottom), lineWidth: 1) }
            .clipShape(shape)
            .environment(\.colorScheme, .dark)
    }
}

/// 一张压在板上的纸。
struct PaperSurface: ViewModifier {
    var radius: CGFloat = 6
    func body(content: Content) -> some View {
        content
            .foregroundStyle(Desk.ink)
            .background {
                RoundedRectangle(cornerRadius: radius).fill(Desk.paper)
                    .shadow(color: .black.opacity(0.5), radius: 3.5, y: 2)
            }
            .environment(\.colorScheme, .light)
    }
}

/// 夹住纸的金属夹子。
struct PaperClip: View {
    var body: some View {
        let metal = LinearGradient(colors: [Color(white: 0.93), Color(white: 0.66), Color(white: 0.80)], startPoint: .top, endPoint: .bottom)
        ZStack(alignment: .bottom) {
            Capsule().strokeBorder(metal, lineWidth: 3).frame(width: 34, height: 20).offset(y: -9)
            RoundedRectangle(cornerRadius: 4).fill(metal).frame(width: 82, height: 15)
                .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(.white.opacity(0.55), lineWidth: 0.5) }
                .shadow(color: .black.opacity(0.45), radius: 2, y: 1.5)
        }.accessibilityHidden(true)
    }
}

/// 有厚度的按键，按下去会陷一点。
struct KeyStyle: ButtonStyle {
    enum Tone { case cream, orange, dark }
    var tone = Tone.cream
    var radius: CGFloat = 12
    var depth: CGFloat = 4

    func makeBody(configuration: Configuration) -> some View { cap(isPressed: configuration.isPressed) { configuration.label } }

    func cap(isPressed: Bool, @ViewBuilder _ label: () -> some View) -> some View {
        let sunk = isPressed ? depth - 1 : 0, shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return label()
            .foregroundStyle(tone == .dark ? Desk.chalk : Desk.ink)
            .background { shape.fill(LinearGradient(colors: face, startPoint: .top, endPoint: .bottom)).overlay { shape.strokeBorder(.white.opacity(tone == .dark ? 0.14 : 0.7), lineWidth: 1).mask(LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .center)) } }
            .offset(y: sunk)
            .padding(.bottom, depth)
            .background { shape.fill(side).padding(.top, depth).shadow(color: .black.opacity(tone == .dark ? 0.4 : 0.28), radius: 2.5, y: 1.5) }
            .modifier(Dimmed()).contentShape(.rect)
    }

    /// 用不了的键淡下去。
    private struct Dimmed: ViewModifier {
        @Environment(\.isEnabled) private var isEnabled
        func body(content: Content) -> some View { content.opacity(isEnabled ? 1 : 0.45) }
    }

    private var face: [Color] {
        switch tone {
        case .cream: [Desk.paperTop, Color(red: 0.91, green: 0.88, blue: 0.81)]
        case .orange: [Color(red: 1, green: 0.76, blue: 0.43), Color(red: 1, green: 0.63, blue: 0.21)]
        case .dark: [Color(red: 0.20, green: 0.30, blue: 0.275), Color(red: 0.145, green: 0.225, blue: 0.205)]
        }
    }
    private var side: Color {
        switch tone {
        case .cream: Color(red: 0.68, green: 0.64, blue: 0.55)
        case .orange: Color(red: 0.74, green: 0.42, blue: 0.08)
        case .dark: Color(red: 0.06, green: 0.10, blue: 0.09)
        }
    }
}

/// 刻在板上的小圆按钮。
struct EngravedButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var isHovering = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .bold)).foregroundStyle(Desk.chalk.opacity(isHovering ? 1 : 0.72))
                .frame(width: 26, height: 26).background(Desk.well.opacity(isHovering ? 1 : 0.7), in: .circle)
                .overlay { Circle().strokeBorder(LinearGradient(colors: [.black.opacity(0.5), .white.opacity(0.2)], startPoint: .top, endPoint: .bottom), lineWidth: 1) }.contentShape(.circle)
        }.buttonStyle(.plain).onHover { isHovering = $0 }.help(help).accessibilityLabel(help)
    }
}

/// 指示灯。灭着也看得见在哪。
struct Lamp: View {
    let isOn: Bool
    var body: some View {
        Circle().fill(isOn ? Look.accent : .black.opacity(0.45)).frame(width: 6, height: 6)
            .overlay { Circle().strokeBorder(.white.opacity(isOn ? 0.5 : 0.14), lineWidth: 0.5) }
            .shadow(color: isOn ? Look.accent.opacity(0.9) : .clear, radius: 4)
    }
}

/// 陷进板里的槽：搜索框、一排选项。
struct Sunken: ViewModifier {
    var radius: CGFloat
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        content.background(scheme == .dark ? Desk.well.opacity(0.85) : Desk.ink.opacity(0.09), in: .rect(cornerRadius: radius))
            .overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(LinearGradient(colors: [.black.opacity(scheme == .dark ? 0.55 : 0.18), .white.opacity(scheme == .dark ? 0.16 : 0.6)], startPoint: .top, endPoint: .bottom), lineWidth: 1).allowsHitTesting(false) }
    }
}

/// 拨动开关：槽里一颗滑块，开着露出橙色。
struct RockerStyle: ToggleStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                Capsule().fill(configuration.isOn ? AnyShapeStyle(LinearGradient(colors: [Color(red: 0.90, green: 0.54, blue: 0.14), Look.accent], startPoint: .top, endPoint: .bottom)) : AnyShapeStyle(Desk.ink.opacity(0.32)))
                    .overlay { Capsule().strokeBorder(LinearGradient(colors: [.black.opacity(0.35), .white.opacity(0.35)], startPoint: .top, endPoint: .bottom), lineWidth: 1) }
                Circle().fill(LinearGradient(colors: [.white, Color(red: 0.88, green: 0.85, blue: 0.78)], startPoint: .top, endPoint: .bottom))
                    .shadow(color: .black.opacity(0.4), radius: 1.5, y: 1).frame(width: 18, height: 18).padding(2)
            }.frame(width: 38, height: 22).contentShape(.capsule).opacity(isEnabled ? 1 : 0.45)
        }.buttonStyle(.plain)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}

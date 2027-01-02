import AppKit
import ShaodaiCore
import SwiftUI

// 设置窗口的几样积木。每一页都用它们拼，不再各写各的间距和底色。

extension Look {
    private static func adaptive(_ light: NSColor, _ dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light })
    }
    /// 页面和纸的底色。侧栏是 `Desk` 的墨绿板。
    static let page = adaptive(NSColor(srgbRed: 0.918, green: 0.898, blue: 0.851, alpha: 1), NSColor(srgbRed: 0.106, green: 0.129, blue: 0.122, alpha: 1))
    static let surface = adaptive(NSColor(srgbRed: 0.992, green: 0.976, blue: 0.937, alpha: 1), NSColor(srgbRed: 0.149, green: 0.18, blue: 0.169, alpha: 1))
    static let board = Color(nsColor: Palette.board)
    /// 出错、删除用的红字。系统红在浅底上太淡，小字看不清。
    static let danger = adaptive(NSColor(srgbRed: 0.75, green: 0.11, blue: 0.09, alpha: 1), NSColor(srgbRed: 1, green: 0.5, blue: 0.45, alpha: 1))
}

/// 图标上那一撇和那颗球，放在墨绿底上。
struct BrandMark: View {
    var size: CGFloat = 26
    var body: some View {
        Image(nsImage: AppIcon.menuBar).resizable().scaledToFit().frame(width: size * 0.66, height: size * 0.66).foregroundStyle(Look.accent)
            .frame(width: size, height: size).background(Look.board, in: .rect(cornerRadius: size * 0.24)).accessibilityHidden(true)
    }
}

/// 一页的抬头：叫什么、做什么用，右边放这一页最要紧的那个控件。
struct PageHeader<Accessory: View>: View {
    let title: String
    let detail: String
    @ViewBuilder var accessory: Accessory
    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 24, weight: .bold)).accessibilityAddTraits(.isHeader)
                Text(detail).font(.system(size: 13)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            accessory
        }
    }
}

/// 能滚动的一页。
struct Page<Accessory: View, Content: View>: View {
    let title: String
    let detail: String
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                PageHeader(title: title, detail: detail) { accessory }
                content
            }
            .padding(.horizontal, 28).padding(.top, 30).padding(.bottom, 28).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

extension Page where Accessory == EmptyView {
    init(title: String, detail: String, @ViewBuilder content: () -> Content) { self.init(title: title, detail: detail, accessory: { EmptyView() }, content: content) }
}

/// 一组设置：标题在外面，内容在一张卡片里。
struct Block<Accessory: View, Content: View>: View {
    var title: String?
    var note: String?
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                HStack(spacing: 8) {
                    Text(title).font(.system(size: 13, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    accessory
                }.frame(minHeight: 22)
            }
            VStack(spacing: 0) { content }.frame(maxWidth: .infinity)
                .modifier(Sheet())
            if let note { Text(note).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        }
    }
}

extension Block where Accessory == EmptyView {
    init(_ title: String? = nil, note: String? = nil, @ViewBuilder content: () -> Content) { self.init(title: title, note: note, accessory: { EmptyView() }, content: content) }
}

/// 设置里的一张纸。这里要长时间看字，跟着系统的深浅色走。
struct Sheet: ViewModifier {
    func body(content: Content) -> some View {
        content.background { RoundedRectangle(cornerRadius: 9).fill(Look.surface).shadow(color: .black.opacity(0.2), radius: 2.5, y: 1.5) }
            .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(LinearGradient(colors: [.white.opacity(0.5), .white.opacity(0.05)], startPoint: .top, endPoint: .bottom), lineWidth: 1).opacity(0.4).allowsHitTesting(false) }
    }
}

/// 卡片里两行之间的线，左边和文字对齐。
struct Line: View {
    var inset: CGFloat = 14
    var body: some View { Rectangle().fill(.primary.opacity(0.08)).frame(height: 1).padding(.leading, inset) }
}

/// 卡片里的一行：左边说是什么，右边是控件。
struct Row<Control: View>: View {
    let title: String
    var detail: String?
    var symbol: String?
    @ViewBuilder var control: Control

    init(_ title: String, detail: String? = nil, symbol: String? = nil, @ViewBuilder control: () -> Control) {
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 12) {
            if let symbol { Image(systemName: symbol).font(.system(size: 15)).foregroundStyle(.secondary).frame(width: 22) }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13))
                if let detail { Text(detail).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 12)
            control
        }.padding(.horizontal, 14).padding(.vertical, 9).frame(minHeight: 44)
    }
}

struct SwitchRow: View {
    let title: String
    var detail: String?
    var symbol: String?
    @Binding var isOn: Bool
    init(_ title: String, detail: String? = nil, symbol: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.detail = detail
        self.symbol = symbol
        _isOn = isOn
    }
    var body: some View { Row(title, detail: detail, symbol: symbol) { Switch(title, isOn: $isOn) } }
}

struct Switch: View {
    let title: String
    @Binding var isOn: Bool
    init(_ title: String, isOn: Binding<Bool>) { self.title = title; _isOn = isOn }
    var body: some View { Toggle(title, isOn: $isOn).labelsHidden().toggleStyle(RockerStyle()) }
}

/// 卡片里几个互斥的选项，每个都能带一句说明。
struct ChoiceRow: View {
    let title: String
    var detail: String?
    let isOn: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle").font(.system(size: 17)).foregroundStyle(isOn ? AnyShapeStyle(Look.onAccent) : AnyShapeStyle(.tertiary), isOn ? AnyShapeStyle(Look.accent) : AnyShapeStyle(.clear)).frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13, weight: isOn ? .semibold : .regular))
                    if let detail { Text(detail).font(.system(size: 12)).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 0)
            }.padding(.horizontal, 14).padding(.vertical, 9).frame(minHeight: 44).contentShape(.rect)
        }.buttonStyle(.plain).accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// 一项状态：好了就安安静静一个勾，没好才给按钮。
struct StatusMark: View {
    let text: String
    var isGood = true
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: isGood ? "checkmark.circle.fill" : "exclamationmark.circle.fill").foregroundStyle(isGood ? .green : .orange)
            Text(text).foregroundStyle(.secondary)
        }.font(.system(size: 12)).fixedSize()
    }
}

/// 快捷键一行：键帽、改、去掉。改在「快捷键」页里做。
struct ShortcutLink: View {
    let combo: KeyCombo?
    let edit: () -> Void
    var body: some View {
        HStack(spacing: 8) {
            if let combo { KeyCaps(combo: combo) }
            Button(combo == nil ? "设置" : "修改", action: edit).buttonStyle(PanelButton(isSmall: true))
        }
    }
}

/// 墨绿的底板。深色外观下和页面颜色接近，靠一圈细边分开。
struct BoardSurface: ViewModifier {
    let radius: CGFloat
    func body(content: Content) -> some View { content.background(LinearGradient(colors: [Desk.boardTop, Desk.boardBottom], startPoint: .top, endPoint: .bottom), in: .rect(cornerRadius: radius)).overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(.white.opacity(0.1)).allowsHitTesting(false) } }
}

// MARK: 页首的示意

/// 划词：选中一段，工具条就在旁边。摆的是用户自己布局里的动作。
struct PopupDemo: View {
    let items: [(title: String, symbol: String)]
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 2) {
                ForEach(Array(items.prefix(5).enumerated()), id: \.offset) { _, item in
                    HStack(spacing: 6) {
                        Image(systemName: item.symbol).font(.system(size: 13, weight: .medium))
                        Text(item.title).font(.system(size: 13, weight: .medium)).lineLimit(1).fixedSize()
                    }.padding(.horizontal, 9).frame(height: 30)
                }
                Image(systemName: "ellipsis").font(.system(size: 13, weight: .semibold)).padding(.horizontal, 9)
            }
            .foregroundStyle(Color(nsColor: Palette.label))
            .padding(3).background(Color(nsColor: Palette.cell), in: .rect(cornerRadius: 10)).overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.14)) }
            .padding(.leading, 64)
            (Text("把想处理的").foregroundStyle(Color(nsColor: Palette.label).opacity(0.5)) + Text("这一段文字选中，松开鼠标").foregroundStyle(Look.onAccent) + Text("，动作就在手边。").foregroundStyle(Color(nsColor: Palette.label).opacity(0.5)))
                .font(.system(size: 17)).padding(.leading, 0)
                .background(alignment: .leading) {
                    // 照着同样的字排一遍，选中的底色才和文字对得齐。
                    HStack(spacing: 0) {
                        Text("把想处理的").hidden()
                        Text("这一段文字选中，松开鼠标").hidden().background(Look.accent, in: .rect(cornerRadius: 3))
                    }.font(.system(size: 17))
                }
                .overlay(alignment: .leading) {
                    HStack(spacing: 0) {
                        Text("把想处理的这一段文字选中，松开鼠标").font(.system(size: 17)).hidden()
                        Image(systemName: "cursorarrow").font(.system(size: 18)).foregroundStyle(.white).offset(x: -7, y: 17)
                    }
                }
        }
        .frame(maxWidth: .infinity).frame(height: 138)
        .modifier(BoardSurface(radius: 14)).accessibilityHidden(true)
    }
}

/// 截图：指针下的窗口自动套住，工具条贴在下面。
struct CaptureDemo: View {
    var body: some View {
        ZStack {
            window(CGSize(width: 210, height: 118), opacity: 0.45).offset(x: -150, y: -6)
            VStack(alignment: .trailing, spacing: 7) {
                window(CGSize(width: 270, height: 112), opacity: 1).overlay { frame }
                HStack(spacing: 11) {
                    ForEach([CaptureTool.rectangle, .arrow, .pen, .number, .mosaic], id: \.self) { Image(systemName: $0.symbol) }
                    Image(systemName: "square.and.arrow.down").padding(.leading, 5)
                    HStack(spacing: 4) { Image(systemName: "checkmark"); Text("复制").fontWeight(.semibold) }
                        .foregroundStyle(Look.onAccent).padding(.horizontal, 8).frame(height: 20).background(Look.accent, in: .rect(cornerRadius: 5))
                }
                .font(.system(size: 11, weight: .medium)).foregroundStyle(Color(nsColor: Palette.label))
                .padding(.leading, 11).padding(.trailing, 4).frame(height: 28).background(Color(nsColor: Palette.cell), in: .rect(cornerRadius: 8)).overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(0.14)) }
            }.offset(x: 60)
        }
        .frame(maxWidth: .infinity).frame(height: 184)
        .modifier(BoardSurface(radius: 14)).clipShape(.rect(cornerRadius: 14)).accessibilityHidden(true)
    }

    private func window(_ size: CGSize, opacity: Double) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 4) { ForEach(0..<3) { _ in Circle().fill(.black.opacity(0.18)).frame(width: 6, height: 6) } }
            ForEach([0.9, 0.62, 0.78], id: \.self) { part in RoundedRectangle(cornerRadius: 3).fill(.black.opacity(0.13)).frame(width: (size.width - 28) * part, height: 8) }
            Spacer(minLength: 0)
        }.padding(14).frame(width: size.width, height: size.height, alignment: .topLeading)
            .background(Color(white: 0.96).opacity(opacity), in: .rect(cornerRadius: 7))
    }

    private var frame: some View {
        GeometryReader { proxy in
            Rectangle().strokeBorder(Look.accent, lineWidth: 2)
            ForEach(CaptureSelection.Handle.allCases, id: \.self) { handle in
                Circle().fill(Look.accent).overlay { Circle().strokeBorder(.white, lineWidth: 1.5) }.frame(width: 9, height: 9).position(handle.point(in: CGRect(origin: .zero, size: proxy.size).insetBy(dx: 1, dy: 1)))
            }
        }.padding(-3)
    }
}

import AppKit
import ShunshouCore
import SwiftUI

/// 各个面板共用的外观。中间的大窗口、横条、竖条和菜单栏小面板都从这里取，看起来才是一套。
enum Look {
    static let accent = Color(nsColor: Palette.accent)
    static let onAccent = Color(nsColor: Palette.onAccent)
    /// 选中的一行或一张卡片。底色淡，文字颜色不用跟着翻。
    static let selected = accent.opacity(0.26)
    static let card = Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 1, alpha: 0.075) : NSColor(white: 1, alpha: 0.86) })
    static let hairline = Color.primary.opacity(0.1)
}

/// 面板右上角的关闭按钮。Esc、⌘W、点别处也能关，但不能指望用户知道。
struct CloseButton: View {
    let action: () -> Void
    @State private var isHovering = false
    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(isHovering ? Color.white : .primary.opacity(0.75))
                .frame(width: 26, height: 26).background(isHovering ? Color.red.opacity(0.85) : .primary.opacity(0.12), in: .circle).contentShape(.circle)
        }
        .buttonStyle(.plain).onHover { isHovering = $0 }.help("关闭（Esc）").accessibilityLabel("关闭")
    }
}

/// 圆形的小图标按钮，和关闭按钮一样大。
struct RoundButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(.primary.opacity(0.75))
                .frame(width: 26, height: 26).background(.primary.opacity(0.07), in: .circle).contentShape(.circle)
        }.buttonStyle(.plain).help(help).accessibilityLabel(help)
    }
}

/// 一排互斥的选项。分类、范围、日期都用它。
struct SegmentBar<Value: Hashable>: View {
    let options: [(value: Value, title: String)]
    @Binding var selection: Value
    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.value) { option in
                let isOn = option.value == selection
                Button { selection = option.value } label: {
                    Text(option.title).font(.system(size: 12, weight: isOn ? .semibold : .regular)).foregroundStyle(isOn ? Look.onAccent : .primary.opacity(0.8))
                        .padding(.horizontal, 10).frame(height: 22).background(isOn ? Look.accent : .clear, in: .capsule).contentShape(.capsule)
                }.buttonStyle(.plain).accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(2).background(.primary.opacity(0.07), in: .capsule).fixedSize()
    }
}

struct FilterBar: View {
    @Binding var filter: ClipFilter
    var body: some View { SegmentBar(options: ClipFilter.allCases.map { ($0, $0.title) }, selection: $filter).accessibilityLabel("分类") }
}

/// 面板里的搜索框。
struct SearchField: View {
    @Binding var text: String
    let prompt: String
    var focus: FocusState<Bool>.Binding
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            TextField(prompt, text: $text).textFieldStyle(.plain).font(.system(size: 14)).focused(focus)
            if !text.isEmpty { Button { text = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(.secondary).help("清空搜索词") }
        }
        .padding(.horizontal, 10).frame(height: 30).background(.primary.opacity(0.06), in: .rect(cornerRadius: 9))
    }
}

/// 面板里的按钮。主要动作用图标上那颗球的颜色，配深色字才看得清。
struct PanelButton: ButtonStyle {
    var isPrimary = false
    var isSmall = false
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: isSmall ? 11.5 : 13, weight: isPrimary ? .semibold : .regular)).lineLimit(1)
            .foregroundStyle(isPrimary ? Look.onAccent : configuration.role == .destructive ? Look.danger : .primary)
            .padding(.horizontal, isSmall ? 8 : 12).frame(height: isSmall ? 22 : 28)
            .background(isPrimary ? Look.accent : .primary.opacity(0.08), in: .rect(cornerRadius: isSmall ? 6 : 8))
            .opacity(isEnabled ? configuration.isPressed ? 0.7 : 1 : 0.4).contentShape(.rect)
    }
}

/// 按键提示：键帽加一句话。
struct KeyHint: View {
    let key: String
    let text: String
    init(_ key: String, _ text: String) { self.key = key; self.text = text }
    var body: some View {
        HStack(spacing: 4) {
            Text(key).font(.system(size: 10.5, weight: .medium)).padding(.horizontal, 5).frame(height: 17).background(.primary.opacity(0.08), in: .rect(cornerRadius: 4))
            Text(text).font(.system(size: 11))
        }.foregroundStyle(.secondary).fixedSize()
    }
}

/// 空着的时候画一张小图。两张蒙版分别上色，深色浅色都合适。
struct Artwork: View {
    enum Name: String { case clipboard, allClear = "all-clear", archive, keys, secret }
    let name: Name
    var height: CGFloat = 92

    private static var cache: [String: NSImage] = [:]
    private static func image(_ file: String) -> NSImage? {
        if let cached = cache[file] { return cached }
        let folders = [Bundle.main.resourceURL?.appendingPathComponent("Art"), URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("App/Art")]
        guard let image = folders.lazy.compactMap({ $0.flatMap { NSImage(contentsOf: $0.appendingPathComponent(file + ".png")) } }).first else { return nil }
        image.isTemplate = true
        cache[file] = image
        return image
    }
    static func forget() { cache = [:] }

    var body: some View {
        ZStack {
            if let ink = Self.image("\(name.rawValue)-ink") { Image(nsImage: ink).resizable().scaledToFit().foregroundStyle(.primary.opacity(0.78)) }
            if let ball = Self.image("\(name.rawValue)-ball") { Image(nsImage: ball).resizable().scaledToFit().foregroundStyle(Look.accent) }
        }.frame(height: height).accessibilityHidden(true)
    }
}

/// 空状态：小图、一句结论、一句怎么办。
struct EmptyNote: View {
    let art: Artwork.Name
    let title: String
    var detail: String?
    var height: CGFloat = 92
    var body: some View {
        VStack(spacing: 6) {
            Artwork(name: art, height: height).padding(.bottom, 4)
            Text(title).font(.system(size: 14, weight: .semibold))
            if let detail { Text(detail).font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 320) }
        }.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 一条内容长什么样：图片铺满，文件画图标，颜色画色块，链接突出域名，其余是文字。
struct ClipFace: View {
    let item: ClipItem
    let thumbnail: NSImage?
    var lines = 6

    var body: some View {
        switch item.kind {
        case .image:
            if let thumbnail { Image(nsImage: thumbnail).resizable().scaledToFit().clipShape(.rect(cornerRadius: 6)).frame(maxWidth: .infinity, maxHeight: .infinity) } else { Color.clear }
        case .file:
            VStack(spacing: 7) {
                Image(nsImage: AppInfo.fileIcon(item.title)).resizable().scaledToFit().frame(width: 52, height: 52)
                Text(item.title).font(.system(size: 12.5)).lineLimit(2).truncationMode(.middle).multilineTextAlignment(.center)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        case .link:
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Image(systemName: "link").font(.system(size: 11, weight: .semibold)).foregroundStyle(Look.accent)
                    Text(host).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                }
                Text(item.title).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(max(1, lines - 2)).truncationMode(.tail)
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case .text:
            if let color = Self.color(item.title) {
                VStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 8).fill(color).overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Look.hairline) }
                    Text(item.title).font(.system(size: 13, design: .monospaced))
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Text(item.title).font(.system(size: 13)).lineSpacing(2.5).lineLimit(lines).truncationMode(.tail).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }

    private var host: String {
        let host = URL(string: item.title.trimmingCharacters(in: .whitespaces))?.host() ?? item.title
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// 只认带 # 的六位色值，免得把普通编号当成颜色。
    static func color(_ text: String) -> Color? {
        guard text.count == 7, text.hasPrefix("#"), let value = Int(text.dropFirst(), radix: 16) else { return nil }
        return Color(red: Double(value >> 16 & 255) / 255, green: Double(value >> 8 & 255) / 255, blue: Double(value & 255) / 255)
    }
}

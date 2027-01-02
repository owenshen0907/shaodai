#!/usr/bin/env swift
// 下载页的链接分享图（1200×630）。工具条和译文卡片是应用用示例数据出的预览图
// （PreviewDemos.swift 里的 demo- 场景），这里只管摆放。
// 应用外观改了要重出：
//   swift build
//   "$(swift build --show-bin-path)/Shaodai" --render-previews <目录> demo-
//   swift scripts/make_share_image.swift <目录>
import AppKit

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let images = root.appendingPathComponent("site/public/images")

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func load(_ url: URL) -> NSImage {
    guard let image = NSImage(contentsOf: url) else { fail("读不到 \(url.path)") }
    return image
}

guard CommandLine.arguments.count == 2 else { fail("用法：swift scripts/make_share_image.swift <预览图目录>") }
let previews = URL(fileURLWithPath: CommandLine.arguments[1])
let bar = load(previews.appendingPathComponent("demo-bar-translate-light.png"))
let card = load(previews.appendingPathComponent("demo-card-translate-light.png"))
let icon = load(images.appendingPathComponent("icon-256.png"))

// 和 site.css 同一组颜色。
func rgb(_ value: Int, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(value >> 16 & 0xff) / 255, green: CGFloat(value >> 8 & 0xff) / 255, blue: CGFloat(value & 0xff) / 255, alpha: alpha)
}
let paper = rgb(0xeef1ee), ink = rgb(0x152822), muted = rgb(0x4c5f58), amber = rgb(0xf2ad4e)

func font(_ name: String, _ size: CGFloat) -> NSFont {
    guard let font = NSFont(name: name, size: size) else { fail("这台电脑没有字体 \(name)") }
    return font
}

let size = CGSize(width: 1200, height: 630)
let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
context.translateBy(x: 0, y: size.height)
context.scaleBy(x: 1, y: -1)
context.interpolationQuality = .high
NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)

func fill(_ rect: CGRect, _ color: NSColor, radius: CGFloat = 0) {
    color.setFill()
    NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
}

@discardableResult
func write(_ text: String, at point: CGPoint, font: NSFont, color: NSColor, draw: Bool = true) -> CGFloat {
    let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
    if draw { string.draw(at: point) }
    return string.size().width
}

// 阴影的偏移不跟着翻转走，负数是往下。
func shadowed(_ blur: CGFloat, _ drop: CGFloat, _ alpha: CGFloat, _ body: () -> Void) {
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -drop), blur: blur, color: NSColor.black.withAlphaComponent(alpha).cgColor)
    context.beginTransparencyLayer(auxiliaryInfo: nil)
    body()
    context.endTransparencyLayer()
    context.restoreGState()
}

func place(_ image: NSImage, _ rect: CGRect) {
    // 只缩不放，放大了界面上的字会糊。
    let pixels = image.representations.map(\.pixelsWide).max() ?? 0
    if CGFloat(pixels) < rect.width { fail("预览图只有 \(pixels) 像素宽，不够放到 \(Int(rect.width))；要在高分屏上出图") }
    image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
}

fill(CGRect(origin: .zero, size: size), paper)

// 左边：名字和一句话。左下角留空，X 会在那里盖一条标题。
let left: CGFloat = 56
place(icon, CGRect(x: left, y: 100, width: 72, height: 72))
write("捎带", at: CGPoint(x: left + 86, y: 111), font: font("STSongti-SC-Bold", 38), color: ink)

let headline = font("STSongti-SC-Bold", 61)
let marked = write("选中文字", at: .zero, font: headline, color: ink, draw: false)
fill(CGRect(x: left - 4, y: 224, width: marked + 8, height: 74), amber.withAlphaComponent(0.55))
write("选中文字，", at: CGPoint(x: left, y: 218), font: headline, color: ink)
write("下一步就在手边", at: CGPoint(x: left, y: 306), font: headline, color: ink)
write("开源的 Mac 菜单栏小工具", at: CGPoint(x: left, y: 424), font: font("PingFangSC-Regular", 30), color: muted)
write("划词翻译 · 剪贴板历史 · 截图", at: CGPoint(x: left, y: 472), font: font("PingFangSC-Regular", 26), color: muted)

// 右边：一个示例窗口，选中一句话，工具条在上，译文在下。
let window = CGRect(x: 528, y: 56, width: 616, height: 518)
shadowed(28, 10, 0.14) { fill(window, .white, radius: 16) }
context.saveGState()
NSBezierPath(roundedRect: window, xRadius: 16, yRadius: 16).addClip()
fill(CGRect(x: window.minX, y: window.minY, width: window.width, height: 48), rgb(0xf0f0f0))
context.restoreGState()
for (index, color) in [0xff5f57, 0xffbd2e, 0x28c940].enumerated() {
    fill(CGRect(x: window.minX + 20 + CGFloat(index) * 22, y: window.minY + 17, width: 14, height: 14), rgb(color), radius: 7)
}
let title = font("HelveticaNeue-Medium", 17)
write("Release notes", at: CGPoint(x: window.midX - write("Release notes", at: .zero, font: title, color: ink, draw: false) / 2, y: window.minY + 14), font: title, color: rgb(0x6f6f6f))

let body = NSFont.systemFont(ofSize: 22)
let text = window.minX + 30
write("We plan to ship it on Friday afternoon.", at: CGPoint(x: text, y: 142), font: body, color: rgb(0x1f1f1f))

// 和应用预览里的 demoForeign 是同一句，卡片里是它的译文。
let selected = "Please update the pricing screenshots before Friday."
let width = write(selected, at: .zero, font: body, color: ink, draw: false)
fill(CGRect(x: text - 2, y: 280, width: width + 4, height: 30), rgb(0xb3d6ff))
write(selected, at: CGPoint(x: text, y: 282), font: body, color: rgb(0x1f1f1f))

let barScale: CGFloat = 1.9
let barRect = CGRect(x: text + 24, y: 196, width: bar.size.width * barScale, height: bar.size.height * barScale)
shadowed(22, 8, 0.3) { place(bar, barRect) }

let cardWidth: CGFloat = 576
shadowed(30, 12, 0.3) {
    place(card, CGRect(x: window.midX - cardWidth / 2, y: 332, width: cardWidth, height: card.size.height * cardWidth / card.size.width))
}

// 指针停在「翻译」上（工具条的第二个按钮）。
let pointer = NSImage(systemSymbolName: "cursorarrow", accessibilityDescription: nil)!
    .withSymbolConfiguration(.init(pointSize: 36, weight: .semibold).applying(.init(paletteColors: [.black])))!
context.saveGState()
context.setShadow(offset: .zero, blur: 3, color: NSColor.white.cgColor)
pointer.draw(in: CGRect(origin: CGPoint(x: barRect.minX + barRect.width * 0.37, y: barRect.midY + 8), size: pointer.size),
             from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
context.restoreGState()

guard let png = context.makeImage().flatMap({ NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }) else { fail("出图失败") }
let output = images.appendingPathComponent("share.png")
do { try png.write(to: output) } catch { fail("写不进 \(output.path)") }
print("\(output.path)（\(png.count / 1000) KB）")

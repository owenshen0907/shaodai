import AppKit
import ScreenCaptureKit
import ShunshouCore

/// 某一刻一块屏幕的样子。截图从头到尾都在这张定格的图上操作，菜单、悬停效果也不会跑掉。
struct CaptureFrame {
    /// 在屏幕坐标系里的位置，用来放遮罩窗口。
    var frame: CGRect
    var image: CGImage
    var scale: CGFloat
    /// 能自动选中的窗口，以这块屏幕左上角为原点。
    var windows: [CGRect]
    var bounds: CGRect { CGRect(origin: .zero, size: frame.size) }
}

/// 「录屏」授权。没有它也能截图，只是要借系统自带的框选，不能自动选窗口和标注。
enum ScreenAccess {
    static var isAllowed: Bool { CGPreflightScreenCaptureAccess() }

    static func request() {
        CGRequestScreenCaptureAccess()
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }

    static func frames() async throws -> [CaptureFrame] {
        let displays = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true).displays
        let windows = onScreenWindows()
        var frames: [CaptureFrame] = []
        for screen in NSScreen.screens {
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID, let display = displays.first(where: { $0.displayID == id }) else { continue }
            let filter = SCContentFilter(display: display, excludingWindows: []), options = SCStreamConfiguration()
            options.width = Int(screen.frame.width * screen.backingScaleFactor)
            options.height = Int(screen.frame.height * screen.backingScaleFactor)
            options.showsCursor = false
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: options)
            let place = CGDisplayBounds(id), bounds = CGRect(origin: .zero, size: screen.frame.size)
            let local = windows.map { CaptureWindow(frame: $0.frame.offsetBy(dx: -place.minX, dy: -place.minY), layer: $0.layer, alpha: $0.alpha) }
            frames.append(CaptureFrame(frame: screen.frame, image: image, scale: screen.backingScaleFactor, windows: CaptureWindow.pickable(local, in: bounds)))
        }
        return frames
    }

    /// 只取位置和层次，不取标题。
    private static func onScreenWindows() -> [CaptureWindow] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[CFString: Any]] ?? []
        // 台前调度给每个缩略图垫了一层自己的窗口，选中它没有意义。
        let ignored = Set(["com.apple.WindowManager", "com.apple.dock"].flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0).map(\.processIdentifier) })
        return list.compactMap { info in
            guard !ignored.contains(info[kCGWindowOwnerPID] as? pid_t ?? 0), let box = info[kCGWindowBounds] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: box) else { return nil }
            return CaptureWindow(frame: frame, layer: info[kCGWindowLayer] as? Int ?? 0, alpha: info[kCGWindowAlpha] as? Double ?? 1)
        }
    }
}

extension CaptureMark.Ink {
    var color: NSColor {
        switch self {
        case .red: NSColor(srgbRed: 1, green: 0.23, blue: 0.19, alpha: 1)
        case .orange: Palette.accent
        case .green: NSColor(srgbRed: 0.16, green: 0.72, blue: 0.36, alpha: 1)
        case .blue: NSColor(srgbRed: 0.04, green: 0.5, blue: 1, alpha: 1)
        case .black: NSColor(white: 0.08, alpha: 1)
        case .white: .white
        }
    }
    var name: String { switch self { case .red: "红"; case .orange: "橙"; case .green: "绿"; case .blue: "蓝"; case .black: "黑"; case .white: "白" } }
    /// 压在这个颜色上的字。
    var onColor: NSColor { self == .white || self == .orange ? Palette.onAccent : .white }
}

/// 标注怎么画。屏幕上看到的和存下来的走同一份，不会两个样。坐标以左上角为原点。
enum CaptureRenderer {
    static func font(_ weight: CaptureMark.Weight) -> NSFont { .systemFont(ofSize: weight.font, weight: .semibold) }

    static func size(of text: String, weight: CaptureMark.Weight, maxWidth: CGFloat) -> CGSize {
        let box = (text as NSString).boundingRect(with: CGSize(width: max(20, maxWidth), height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font(weight)])
        return CGSize(width: ceil(box.width) + 1, height: ceil(box.height))
    }

    /// 整张图缩成一格一格的，打码时再放大盖回去。只用到时才算。
    static func mosaic(of frame: CaptureFrame) -> CGImage? {
        ImageCodec.downscaled(frame.image, maxPixel: max(8, Int(max(frame.bounds.width, frame.bounds.height) / 12)))
    }

    static func draw(_ marks: [CaptureMark], mosaic: CGImage?, in bounds: CGRect, context: CGContext) {
        // 马赛克垫在最下面，后画的方框、文字才不会被它盖住。
        for mark in marks { if case .mosaic(let rect) = mark.shape, let mosaic { fill(rect, with: mosaic, in: bounds, context) } }
        for mark in marks { draw(mark, context) }
    }

    private static func fill(_ rect: CGRect, with mosaic: CGImage, in bounds: CGRect, _ context: CGContext) {
        context.saveGState()
        context.clip(to: rect)
        context.interpolationQuality = .none
        context.translateBy(x: 0, y: bounds.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(mosaic, in: CGRect(origin: .zero, size: bounds.size))
        context.restoreGState()
    }

    private static func draw(_ mark: CaptureMark, _ context: CGContext) {
        let color = mark.ink.color.cgColor, line = mark.weight.line
        context.saveGState()
        defer { context.restoreGState() }
        context.setStrokeColor(color)
        context.setFillColor(color)
        context.setLineWidth(line)
        context.setLineJoin(.round)
        context.setLineCap(.round)
        switch mark.shape {
        case .mosaic: break
        case .rectangle(let rect): context.stroke(rect)
        case .ellipse(let rect): context.strokeEllipse(in: rect)
        case .arrow(let from, let to):
            context.addPath(arrow(from, to, width: line))
            context.fillPath()
        case .pen(let points):
            context.addPath(smooth(points))
            context.strokePath()
        case .text(let text, let origin, let size):
            write(text, in: CGRect(origin: origin, size: CGSize(width: size.width + 1, height: size.height)), font: font(mark.weight), color: mark.ink.color, context)
        case .number(let number, let center):
            let radius = mark.weight.badge, badge = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            context.fillEllipse(in: badge)
            let label = String(number), font = NSFont.systemFont(ofSize: radius * (number > 9 ? 0.95 : 1.15), weight: .bold), size = (label as NSString).size(withAttributes: [.font: font])
            write(label, in: CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width + 1, height: size.height), font: font, color: mark.ink.onColor, context)
        }
    }

    private static func write(_ text: String, in rect: CGRect, font: NSFont, color: NSColor, _ context: CGContext) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        (text as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font, .foregroundColor: color])
        NSGraphicsContext.restoreGraphicsState()
    }

    /// 尾巴细、头上粗的实心箭头，比一根线加两撇更看得清指向。
    private static func arrow(_ from: CGPoint, _ to: CGPoint, width: CGFloat) -> CGPath {
        let length = hypot(to.x - from.x, to.y - from.y), head = min(length * 0.6, 10 + width * 3.2), half = head * 0.52, neck = max(1.5, width * 0.75)
        let path = CGMutablePath()
        path.addLines(between: [CGPoint(x: 0, y: -0.8), CGPoint(x: length - head * 0.82, y: -neck), CGPoint(x: length - head, y: -half), CGPoint(x: length, y: 0), CGPoint(x: length - head, y: half), CGPoint(x: length - head * 0.82, y: neck), CGPoint(x: 0, y: 0.8)])
        path.closeSubpath()
        var turn = CGAffineTransform(translationX: from.x, y: from.y).rotated(by: atan2(to.y - from.y, to.x - from.x))
        return path.copy(using: &turn) ?? path
    }

    /// 相邻两点取中间连起来，手画的线才顺。
    private static func smooth(_ points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first, let last = points.last else { return path }
        path.move(to: first)
        for (a, b) in zip(points, points.dropFirst()) { path.addQuadCurve(to: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), control: a) }
        path.addLine(to: last)
        return path
    }

    /// 把选区裁出来，标注画上去。自己另开一块画布，不会牵着整屏的大图不放。
    static func image(of frame: CaptureFrame, rect: CGRect, marks: [CaptureMark], mosaic: CGImage?) -> CGImage? {
        let pixels = CaptureLayout.pixels(rect, scale: frame.scale, image: CGSize(width: frame.image.width, height: frame.image.height))
        guard !pixels.isEmpty, let part = frame.image.cropping(to: pixels) else { return nil }
        let own = frame.image.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil }
        guard let space = own ?? CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: Int(pixels.width), height: Int(pixels.height), bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(part, in: CGRect(origin: .zero, size: pixels.size))
        context.translateBy(x: 0, y: pixels.height)
        context.scaleBy(x: frame.scale, y: -frame.scale)
        context.translateBy(x: -pixels.minX / frame.scale, y: -pixels.minY / frame.scale)
        draw(marks, mosaic: mosaic, in: frame.bounds, context: context)
        return context.makeImage()
    }
}

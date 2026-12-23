import CoreGraphics
import Foundation

// 截图用的坐标都以这块屏幕的左上角为原点，单位是点。

/// 屏幕上的一个窗口，按从前到后的顺序给。
public struct CaptureWindow: Equatable, Sendable {
    public var frame: CGRect
    public var layer: Int
    public var alpha: Double

    public init(frame: CGRect, layer: Int = 0, alpha: Double = 1) {
        self.frame = frame
        self.layer = layer
        self.alpha = alpha
    }

    /// 指针移上去能自动选中的。程序坞、菜单栏、桌面不算；盖住整个屏幕的透明浮层也不算，否则底下的窗口永远选不到。
    public static func pickable(_ all: [CaptureWindow], in bounds: CGRect) -> [CGRect] {
        all.compactMap { window in
            guard window.alpha > 0.05, (0..<20).contains(window.layer) || (25...102).contains(window.layer) else { return nil }
            let visible = window.frame.intersection(bounds)
            guard !visible.isNull, visible.width >= 40, visible.height >= 30 else { return nil }
            if window.layer > 0, visible.width * visible.height > bounds.width * bounds.height * 0.9 { return nil }
            return visible
        }
    }
}

/// 选区：指针移动时自动套住窗口，单击就选中它；拖动则自己框。选好以后还能拖边、拖角、整个移动。
public struct CaptureSelection: Equatable, Sendable {
    public enum Handle: CaseIterable, Sendable {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left
        var x: CGFloat { switch self { case .topLeft, .left, .bottomLeft: 0; case .top, .bottom: 0.5; default: 1 } }
        var y: CGFloat { switch self { case .topLeft, .top, .topRight: 0; case .left, .right: 0.5; default: 1 } }
        public func point(in rect: CGRect) -> CGPoint { CGPoint(x: rect.minX + rect.width * x, y: rect.minY + rect.height * y) }
    }

    private enum Grip: Equatable { case pressed(CGPoint), drawing(CGPoint), handle(Handle, CGRect, CGPoint), moving(CGRect, CGPoint) }

    public let bounds: CGRect
    public let windows: [CGRect]
    /// 高亮的窗口，或已经选好的范围。
    public private(set) var rect: CGRect?
    /// 已经选好，可以标注、保存了。
    public private(set) var isSelected = false
    private var grip: Grip?

    /// 手抖几个点不算拖动。
    static let threshold: CGFloat = 4
    static let minimum: CGFloat = 6
    static let reach: CGFloat = 9

    public init(bounds: CGRect, windows: [CGRect]) {
        self.bounds = bounds
        self.windows = windows
    }

    public var isDragging: Bool { switch grip { case nil, .pressed: false; default: true } }

    private func window(at point: CGPoint) -> CGRect { windows.first { $0.contains(point) } ?? bounds }

    /// 指针移动。选好以后不再跟着变。
    public mutating func hover(_ point: CGPoint) { if !isSelected, grip == nil { rect = window(at: point) } }

    /// 指针去了别的屏幕。
    public mutating func leave() { if !isSelected, grip == nil { rect = nil } }

    public func handle(at point: CGPoint) -> Handle? {
        guard isSelected, let rect else { return nil }
        let corners = Handle.allCases.filter { $0.x != 0.5 && $0.y != 0.5 }, sides = Handle.allCases.filter { !corners.contains($0) }
        if let corner = corners.first(where: { let p = $0.point(in: rect); return abs(p.x - point.x) <= Self.reach && abs(p.y - point.y) <= Self.reach }) { return corner }
        // 整条边都能拖，不用对准中间那个点。
        guard rect.insetBy(dx: -Self.reach, dy: -Self.reach).contains(point) else { return nil }
        return sides.first { $0.y == 0.5 ? abs(rect.minX + rect.width * $0.x - point.x) <= Self.reach / 2 : abs(rect.minY + rect.height * $0.y - point.y) <= Self.reach / 2 }
    }

    /// `locked`：已经画了标注，不能再另起一个选区。
    public mutating func press(_ point: CGPoint, locked: Bool = false) {
        if isSelected, let rect {
            if let handle = handle(at: point) { return grip = .handle(handle, rect, point) }
            if rect.contains(point) { return grip = .moving(rect, point) }
            if locked { return }
        }
        grip = .pressed(point)
    }

    /// `square`：按住 ⇧，框成正方形。
    public mutating func drag(_ raw: CGPoint, square: Bool = false) {
        let point = CGPoint(x: min(max(raw.x, bounds.minX), bounds.maxX), y: min(max(raw.y, bounds.minY), bounds.maxY))
        switch grip {
        case .pressed(let start):
            guard hypot(point.x - start.x, point.y - start.y) > Self.threshold else { return }
            isSelected = false
            grip = .drawing(start)
            rect = Self.box(start, point, square: square, in: bounds)
        case .drawing(let start): rect = Self.box(start, point, square: square, in: bounds)
        case .handle(let handle, let old, let start): rect = Self.resized(old, handle, by: CGVector(dx: point.x - start.x, dy: point.y - start.y), in: bounds)
        case .moving(let old, let start): rect = Self.inside(old.offsetBy(dx: point.x - start.x, dy: point.y - start.y), bounds)
        case nil: break
        }
    }

    public mutating func release(_ point: CGPoint) {
        defer { grip = nil }
        switch grip {
        case .pressed: rect = window(at: point); isSelected = true
        case .drawing:
            // 拖得太小多半是误触，当成单击。
            if let rect, rect.width >= Self.minimum, rect.height >= Self.minimum { isSelected = true } else { rect = window(at: point); isSelected = true }
        default: break
        }
    }

    /// 方向键微调。`resizing` 时动右下角。
    public mutating func nudge(dx: CGFloat, dy: CGFloat, resizing: Bool = false) {
        guard isSelected, let rect else { return }
        self.rect = resizing ? Self.resized(rect, .bottomRight, by: CGVector(dx: dx, dy: dy), in: bounds) : Self.inside(rect.offsetBy(dx: dx, dy: dy), bounds)
    }

    /// 回到还没选的时候。
    public mutating func reset(_ point: CGPoint) { isSelected = false; grip = nil; rect = window(at: point) }

    private static func box(_ a: CGPoint, _ b: CGPoint, square: Bool, in bounds: CGRect) -> CGRect {
        var width = b.x - a.x, height = b.y - a.y
        if square {
            let room = min(width < 0 ? a.x - bounds.minX : bounds.maxX - a.x, height < 0 ? a.y - bounds.minY : bounds.maxY - a.y)
            let side = min(max(abs(width), abs(height)), room)
            width = width < 0 ? -side : side
            height = height < 0 ? -side : side
        }
        return CGRect(x: min(a.x, a.x + width), y: min(a.y, a.y + height), width: abs(width), height: abs(height))
    }

    /// 拖过对边时停在最小尺寸，不翻面。
    private static func resized(_ old: CGRect, _ handle: Handle, by delta: CGVector, in bounds: CGRect) -> CGRect {
        var (left, right, top, bottom) = (old.minX, old.maxX, old.minY, old.maxY)
        if handle.x == 0 { left = max(bounds.minX, min(left + delta.dx, right - minimum)) }
        if handle.x == 1 { right = min(bounds.maxX, max(right + delta.dx, left + minimum)) }
        if handle.y == 0 { top = max(bounds.minY, min(top + delta.dy, bottom - minimum)) }
        if handle.y == 1 { bottom = min(bounds.maxY, max(bottom + delta.dy, top + minimum)) }
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    private static func inside(_ rect: CGRect, _ bounds: CGRect) -> CGRect {
        CGRect(x: min(max(rect.minX, bounds.minX), bounds.maxX - rect.width), y: min(max(rect.minY, bounds.minY), bounds.maxY - rect.height), width: rect.width, height: rect.height)
    }
}

/// 截图上的一处标注。
public struct CaptureMark: Equatable, Sendable, Identifiable {
    public enum Shape: Equatable, Sendable {
        case rectangle(CGRect), ellipse(CGRect), arrow(CGPoint, CGPoint), pen([CGPoint]), mosaic(CGRect)
        /// 文字的左上角和排好以后的大小。
        case text(String, CGPoint, CGSize)
        case number(Int, CGPoint)
    }
    public enum Ink: String, CaseIterable, Sendable { case red, orange, green, blue, black, white }
    public enum Weight: Int, CaseIterable, Sendable {
        case thin, medium, thick
        public var line: CGFloat { [2, 4, 7][rawValue] }
        public var font: CGFloat { [16, 22, 32][rawValue] }
        public var badge: CGFloat { [11, 14, 19][rawValue] }
    }

    public let id: Int
    public var shape: Shape
    public var ink: Ink
    public var weight: Weight

    public init(id: Int = 0, _ shape: Shape, ink: Ink = .red, weight: Weight = .medium) {
        self.id = id
        self.shape = shape
        self.ink = ink
        self.weight = weight
    }

    public func moved(by d: CGVector) -> CaptureMark {
        func shift(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x + d.dx, y: p.y + d.dy) }
        var copy = self
        copy.shape = switch shape {
        case .rectangle(let r): .rectangle(r.offsetBy(dx: d.dx, dy: d.dy))
        case .ellipse(let r): .ellipse(r.offsetBy(dx: d.dx, dy: d.dy))
        case .mosaic(let r): .mosaic(r.offsetBy(dx: d.dx, dy: d.dy))
        case .arrow(let a, let b): .arrow(shift(a), shift(b))
        case .pen(let points): .pen(points.map(shift))
        case .text(let text, let p, let size): .text(text, shift(p), size)
        case .number(let n, let p): .number(n, shift(p))
        }
        return copy
    }

    /// 点得中才能拖着挪。方框、圆圈和马赛克只认边上，里面还能接着画别的。
    public func contains(_ p: CGPoint) -> Bool {
        let reach = max(6, weight.line / 2 + 4)
        switch shape {
        case .rectangle(let r), .mosaic(let r): return r.insetBy(dx: -reach, dy: -reach).contains(p) && !r.insetBy(dx: reach, dy: reach).contains(p)
        case .ellipse(let r):
            func inside(_ r: CGRect) -> Bool { r.width > 0 && r.height > 0 && pow((p.x - r.midX) / (r.width / 2), 2) + pow((p.y - r.midY) / (r.height / 2), 2) <= 1 }
            return inside(r.insetBy(dx: -reach, dy: -reach)) && !(r.width > reach * 2 && r.height > reach * 2 && inside(r.insetBy(dx: reach, dy: reach)))
        case .arrow(let a, let b): return Self.distance(p, a, b) <= reach
        case .pen(let points): return zip(points, points.dropFirst()).contains { Self.distance(p, $0, $1) <= reach }
        case .text(_, let origin, let size): return CGRect(origin: origin, size: size).insetBy(dx: -4, dy: -4).contains(p)
        case .number(_, let center): return hypot(p.x - center.x, p.y - center.y) <= weight.badge + 3
        }
    }

    /// 手一抖画出来的、什么都没写的，不算。
    public var isTrivial: Bool {
        switch shape {
        case .rectangle(let r), .ellipse(let r), .mosaic(let r): max(r.width, r.height) < 5
        case .arrow(let a, let b): hypot(a.x - b.x, a.y - b.y) < 8
        case .pen(let points): points.count < 2
        case .text(let text, _, _): text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .number: false
        }
    }

    private static func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y, length = dx * dx + dy * dy
        let t = length == 0 ? 0 : min(1, max(0, ((p.x - a.x) * dx + (p.y - a.y) * dy) / length))
        return hypot(p.x - a.x - t * dx, p.y - a.y - t * dy)
    }
}

/// 一张截图上的全部标注，能撤销、重做。
public struct CaptureMarks: Equatable, Sendable {
    public private(set) var all: [CaptureMark] = []
    private var past: [[CaptureMark]] = [], future: [[CaptureMark]] = []
    private var lastID = 0

    public init() {}
    public var isEmpty: Bool { all.isEmpty }
    public var canUndo: Bool { !past.isEmpty }
    public var canRedo: Bool { !future.isEmpty }
    /// 序号接着现有最大的往下数。
    public var nextNumber: Int { (all.compactMap { if case .number(let n, _) = $0.shape { n } else { nil } }.max() ?? 0) + 1 }

    /// 后画的在上面，先选中它。
    public func mark(at point: CGPoint) -> CaptureMark? { all.last { $0.contains(point) } }

    public mutating func add(_ mark: CaptureMark) {
        guard !mark.isTrivial else { return }
        remember()
        lastID += 1
        all.append(CaptureMark(id: lastID, mark.shape, ink: mark.ink, weight: mark.weight))
    }
    public mutating func replace(_ mark: CaptureMark) {
        guard let index = all.firstIndex(where: { $0.id == mark.id }), all[index] != mark else { return }
        remember()
        if mark.isTrivial { all.remove(at: index) } else { all[index] = mark }
    }
    public mutating func remove(_ id: Int) {
        guard all.contains(where: { $0.id == id }) else { return }
        remember()
        all.removeAll { $0.id == id }
    }
    public mutating func undo() { if let last = past.popLast() { future.append(all); all = last } }
    public mutating func redo() { if let next = future.popLast() { past.append(all); all = next } }

    private mutating func remember() { past.append(all); future = [] }
}

public enum CaptureLayout {
    /// 工具条贴着选区右下角；下面放不下就到上面，都放不下就进到选区里面。
    /// `extra` 是选了工具以后多出来的那一排，先留好地方，免得一展开整条就跳走。`growsDown` 表示它在主条下面。
    public static func toolbar(_ size: CGSize, extra: CGFloat, for rect: CGRect, in bounds: CGRect, gap: CGFloat = 8) -> (origin: CGPoint, growsDown: Bool) {
        let x = max(min(rect.maxX, bounds.maxX - gap) - size.width, bounds.minX + gap), need = gap + size.height + extra + gap
        if rect.maxY + need <= bounds.maxY { return (CGPoint(x: x, y: rect.maxY + gap), true) }
        if rect.minY - need >= bounds.minY { return (CGPoint(x: x, y: rect.minY - gap - size.height), false) }
        return (CGPoint(x: x, y: min(rect.maxY, bounds.maxY) - gap - size.height), false)
    }

    /// 尺寸标签在左上角外面，顶到屏幕边就放进里面。
    public static func label(_ size: CGSize, for rect: CGRect, in bounds: CGRect, gap: CGFloat = 6) -> CGPoint {
        CGPoint(x: min(max(rect.minX, bounds.minX + gap), bounds.maxX - size.width - gap), y: rect.minY - gap - size.height >= bounds.minY ? rect.minY - gap - size.height : rect.minY + gap)
    }

    /// 对齐到整像素，图里不会多出半透明的边。
    public static func pixels(_ rect: CGRect, scale: CGFloat, image: CGSize) -> CGRect {
        let left = (rect.minX * scale).rounded(), top = (rect.minY * scale).rounded()
        return CGRect(x: left, y: top, width: max(1, (rect.maxX * scale).rounded() - left), height: max(1, (rect.maxY * scale).rounded() - top))
            .intersection(CGRect(origin: .zero, size: image))
    }
}

public enum CaptureFile {
    /// 和系统截图一样按时间命名；同一秒里有重名就加序号，不覆盖。
    public static func url(in folder: URL, at date: Date = Date(), calendar: Calendar = .current, exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> URL {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let name = String(format: "截图 %04d-%02d-%02d %02d.%02d.%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
        let first = folder.appendingPathComponent(name + ".png")
        guard exists(first) else { return first }
        return (2...).lazy.map { folder.appendingPathComponent("\(name) \($0).png") }.first { !exists($0) }!
    }
}

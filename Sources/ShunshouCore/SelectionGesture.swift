import CoreGraphics
import Foundation

/// 从鼠标按下/抬起判断「这一下像不像在选文字」。
/// 只有像的时候才去取词，避免每次点击都打扰前台应用。
public struct SelectionGesture: Sendable {
    public enum Trigger: Equatable, Sendable { case drag, doubleClick, tripleClick, shiftClick }

    /// 手抖和点击时的微小位移不算拖选。
    public static let minimumDrag: CGFloat = 6

    private var downPoint: CGPoint?
    private var downWindowFrame: CGRect?
    private var shiftHeld = false

    public init() {}

    public mutating func mouseDown(at point: CGPoint, shift: Bool, windowFrame: CGRect?) {
        downPoint = point
        shiftHeld = shift
        downWindowFrame = windowFrame
    }

    public mutating func mouseUp(at point: CGPoint, clickCount: Int, windowFrame: CGRect?) -> Trigger? {
        guard let start = downPoint else { return nil }
        let startFrame = downWindowFrame
        downPoint = nil
        downWindowFrame = nil

        // 窗口的位置或大小变了，说明在拖窗口，不是在选字。
        if let startFrame, let windowFrame, startFrame != windowFrame { return nil }

        if hypot(point.x - start.x, point.y - start.y) >= Self.minimumDrag { return .drag }
        if clickCount >= 3 { return .tripleClick }
        if clickCount == 2 { return .doubleClick }
        return shiftHeld ? .shiftClick : nil
    }
}

public enum PopupPlacement {
    /// 坐标系与 AppKit 一致（原点在左下）。优先放在鼠标上方，放不下就放下方，且不超出屏幕。
    public static func origin(for size: CGSize, near anchor: CGPoint, in visible: CGRect,
                              gap: CGFloat = 14, margin: CGFloat = 6) -> CGPoint {
        var y = anchor.y + gap
        if y + size.height > visible.maxY - margin { y = anchor.y - gap - size.height }
        y = min(max(y, visible.minY + margin), max(visible.minY + margin, visible.maxY - margin - size.height))
        let maxX = max(visible.minX + margin, visible.maxX - margin - size.width)
        let x = min(max(anchor.x - size.width / 2, visible.minX + margin), maxX)
        return CGPoint(x: x.rounded(), y: y.rounded())
    }

    /// 放在指针右下方，留出一段距离。网页自己的按钮多半在选区上方或紧挨着指针。右边或下边放不下就换到另一侧。
    public static func corner(for size: CGSize, near anchor: CGPoint, in visible: CGRect, offset: CGPoint = CGPoint(x: 22, y: 26), margin: CGFloat = 6) -> CGPoint {
        var x = anchor.x + offset.x, y = anchor.y - offset.y - size.height
        if x + size.width > visible.maxX - margin { x = anchor.x - offset.x - size.width }
        if y < visible.minY + margin { y = anchor.y + offset.y }
        return CGPoint(x: x.rounded(), y: y.rounded())
    }
}

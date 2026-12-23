import AppKit
import ShunshouCore
import SwiftUI

/// 盖在一块屏幕上的截图层：底下是定格的画面，上面依次是压暗、标注、选区边框和工具条。
/// 选区怎么变由 `CaptureSelection` 算，这里只管收鼠标键盘和画出来。
final class CaptureView: NSView, NSTextViewDelegate {
    private enum Drag { case selection, drawing(CaptureMark, CGPoint), moving(CaptureMark, CGPoint) }

    let frameInfo: CaptureFrame
    let model = CaptureModel()
    /// 选好就直接收尾，用在「截图识字」：不需要标注。
    let finishesAtOnce: Bool
    var onFinish: (CaptureOutcome, CaptureView) -> Void = { _, _ in }
    /// 开始在这块屏幕上选了，别的屏幕要收起自己的选区。
    var onClaim: (CaptureView) -> Void = { _ in }

    private(set) var selection: CaptureSelection
    private(set) var marks = CaptureMarks()
    private var drag: Drag?
    /// 刚点中的那一处标注，可以删、改颜色、改粗细。
    private var focused: Int?
    private var editing: (mark: CaptureMark?, origin: CGPoint)?
    private var editor: NSTextView?
    private(set) lazy var mosaic = CaptureRenderer.mosaic(of: frameInfo)

    private let screen = PassiveView(), marksView = MarksView(), chrome = PassiveView()
    private let dim = CAShapeLayer(), border = CAShapeLayer(), handles = CAShapeLayer(), lens = CALayer(), lensCross = CAShapeLayer()
    private let sizeLabel = PillView(), hint = PillView(), tip = PillView()
    private var bar: FirstClickHostingView<CaptureBar>?, options: FirstClickHostingView<CaptureOptions>?

    init(_ frame: CaptureFrame, ink: CaptureMark.Ink = .red, weight: CaptureMark.Weight = .medium, finishesAtOnce: Bool = false) {
        frameInfo = frame
        self.finishesAtOnce = finishesAtOnce
        selection = CaptureSelection(bounds: frame.bounds, windows: frame.windows)
        super.init(frame: frame.bounds)
        model.ink = ink
        model.weight = weight
        model.onTip = { [weak self] in self?.layOut() }
        wantsLayer = true
        for view in [screen, marksView, chrome] { view.frame = bounds; view.wantsLayer = true; addSubview(view) }
        marksView.paint = { [weak self] in self?.paint($0) }

        let picture = CALayer()
        picture.contents = frame.image
        picture.frame = bounds
        dim.fillColor = NSColor.black.withAlphaComponent(0.5).cgColor
        dim.fillRule = .evenOdd
        for layer in [picture, dim] { screen.layer?.addSublayer(layer) }

        border.fillColor = nil
        border.strokeColor = Palette.accent.cgColor
        handles.fillColor = Palette.accent.cgColor
        handles.strokeColor = NSColor.white.cgColor
        handles.lineWidth = 1.5
        lens.contents = frame.image
        lens.magnificationFilter = .nearest
        lens.bounds = CGRect(x: 0, y: 0, width: 112, height: 112)
        lens.cornerRadius = 10
        lens.masksToBounds = true
        lens.borderWidth = 1.5
        lens.borderColor = NSColor.white.withAlphaComponent(0.85).cgColor
        let cross = CGMutablePath()
        cross.addLines(between: [CGPoint(x: 56, y: 0), CGPoint(x: 56, y: 112)])
        cross.addLines(between: [CGPoint(x: 0, y: 56), CGPoint(x: 112, y: 56)])
        lensCross.path = cross
        lensCross.strokeColor = Palette.accent.withAlphaComponent(0.8).cgColor
        lens.addSublayer(lensCross)
        for layer in [border, handles, lens] { chrome.layer?.addSublayer(layer) }
        for pill in [sizeLabel, hint, tip] { chrome.addSubview(pill) }
        hint.text = finishesAtOnce ? "点一下窗口，或拖出一块，认出里面的文字    Esc 取消" : "点一下选中窗口，或拖出一块    Esc 取消"
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        layOut()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: 对外

    func hover(_ point: CGPoint) {
        selection.hover(point)
        layOut()
    }

    /// 选区去了别的屏幕。
    func yield() {
        endEditing(keeping: false)
        marks = CaptureMarks()
        model.tool = nil
        selection.reset(.zero)
        selection.leave()
        layOut()
    }

    func result() -> CGImage? {
        endEditing()
        guard let rect = selection.rect else { return nil }
        return CaptureRenderer.image(of: frameInfo, rect: rect, marks: marks.all, mosaic: needsMosaic ? mosaic : nil)
    }

    private var needsMosaic: Bool { marks.all.contains { if case .mosaic = $0.shape { true } else { false } } }

    /// 出预览图用：直接摆成选好、画好的样子。
    func stage(from: CGPoint, to: CGPoint, marks staged: [CaptureMark] = [], tool: CaptureTool? = nil) {
        selection.press(from)
        selection.drag(to)
        selection.release(to)
        staged.forEach { marks.add($0) }
        model.tool = tool
        layOut()
    }

    // MARK: 命令

    func send(_ command: CaptureCommand) {
        switch command {
        case .tool(let tool):
            endEditing()
            focused = nil
            model.tool = model.tool == tool ? nil : tool
        case .ink(let ink):
            model.ink = ink
            restyle()
        case .weight(let weight):
            model.weight = weight
            restyle()
        case .undo:
            endEditing()
            focused = nil
            marks.undo()
        case .redo:
            focused = nil
            marks.redo()
        case .finish(let outcome):
            endEditing()
            return onFinish(outcome, self)
        }
        layOut()
    }

    /// 改颜色、粗细时，正在写的字和刚点中的标注跟着变。
    private func restyle() {
        if let editor {
            editor.font = CaptureRenderer.font(model.weight)
            editor.textColor = model.ink.color
            editor.insertionPointColor = model.ink.color
            fitEditor()
        } else if let id = focused, var mark = marks.all.first(where: { $0.id == id }) {
            mark.ink = model.ink
            mark.weight = model.weight
            if case .text(let text, let origin, _) = mark.shape { mark.shape = .text(text, origin, CaptureRenderer.size(of: text, weight: mark.weight, maxWidth: room(at: origin))) }
            marks.replace(mark)
        }
    }

    // MARK: 鼠标

    private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    override func mouseMoved(with event: NSEvent) {
        let point = point(event)
        if !selection.isSelected { selection.hover(point); layOut() }
        cursor(at: point).set()
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) { selection.leave(); layOut() }

    private func cursor(at point: CGPoint) -> NSCursor {
        guard selection.isSelected, let rect = selection.rect else { return .crosshair }
        if [bar, options].contains(where: { $0?.isHidden == false && $0?.frame.contains(point) == true }) { return .arrow }
        if let editor, editor.frame.contains(point) { return .iBeam }
        if let handle = selection.handle(at: point) {
            switch handle {
            case .left, .right: return .resizeLeftRight
            case .top, .bottom: return .resizeUpDown
            // 斜着的系统光标要 macOS 15。
            default:
                guard #available(macOS 15, *) else { return .crosshair }
                return .frameResize(position: [.topLeft: .topLeft, .topRight: .topRight, .bottomLeft: .bottomLeft][handle] ?? .bottomRight, directions: .all)
            }
        }
        if marks.mark(at: point) != nil { return .openHand }
        guard rect.contains(point) else { return marks.isEmpty ? .crosshair : .arrow }
        return model.tool == nil ? .openHand : model.tool == .text ? .iBeam : .crosshair
    }

    override func mouseDown(with event: NSEvent) {
        let point = point(event)
        window?.makeKey()
        // 正在写字时，点别处就是写完了。
        if editor != nil { endEditing(); return layOut() }
        guard selection.isSelected, let rect = selection.rect else {
            onClaim(self)
            selection.press(point)
            drag = .selection
            return
        }
        if selection.handle(at: point) == nil {
            if let mark = marks.mark(at: point) {
                if event.clickCount == 2, case .text = mark.shape { return beginEditing(mark) }
                focused = mark.id
                model.ink = mark.ink
                model.weight = mark.weight
                drag = .moving(mark, point)
                return layOut()
            }
            focused = nil
            if let tool = model.tool {
                guard rect.contains(point) else { return layOut() }
                if tool == .text { return beginEditing(at: point) }
                drag = .drawing(started(tool, at: point), point)
                return layOut()
            }
            if event.clickCount == 2, rect.contains(point) { return send(.finish(.copy)) }
        }
        selection.press(point, locked: !marks.isEmpty)
        drag = .selection
    }

    private func started(_ tool: CaptureTool, at point: CGPoint) -> CaptureMark {
        let empty = CGRect(origin: point, size: .zero)
        let shape: CaptureMark.Shape = switch tool {
        case .rectangle: .rectangle(empty)
        case .ellipse: .ellipse(empty)
        case .mosaic: .mosaic(empty)
        case .arrow: .arrow(point, point)
        case .number: .number(marks.nextNumber, point)
        case .pen, .text: .pen([point])
        }
        return CaptureMark(shape, ink: model.ink, weight: model.weight)
    }

    override func mouseDragged(with event: NSEvent) {
        let raw = point(event), square = event.modifierFlags.contains(.shift)
        switch drag {
        case .selection: selection.drag(raw, square: square)
        case .moving(let mark, let start): preview = mark.moved(by: CGVector(dx: raw.x - start.x, dy: raw.y - start.y))
        case .drawing(let mark, let start):
            guard let rect = selection.rect else { return }
            let point = CGPoint(x: min(max(raw.x, rect.minX), rect.maxX), y: min(max(raw.y, rect.minY), rect.maxY))
            drag = .drawing(Self.stretched(mark, from: start, to: point, square: square), start)
        case nil: return
        }
        layOut(loupe: raw)
    }

    private static func stretched(_ mark: CaptureMark, from start: CGPoint, to point: CGPoint, square: Bool) -> CaptureMark {
        var width = point.x - start.x, height = point.y - start.y
        if square { let side = min(abs(width), abs(height)); width = width < 0 ? -side : side; height = height < 0 ? -side : side }
        let box = CGRect(x: min(start.x, start.x + width), y: min(start.y, start.y + height), width: abs(width), height: abs(height))
        var copy = mark
        switch mark.shape {
        case .rectangle: copy.shape = .rectangle(box)
        case .ellipse: copy.shape = .ellipse(box)
        case .mosaic: copy.shape = .mosaic(box)
        case .arrow: copy.shape = .arrow(start, point)
        case .number(let number, _): copy.shape = .number(number, point)
        case .pen(let points): copy.shape = .pen(points + [point])
        case .text: break
        }
        return copy
    }

    /// 正在拖着挪的那一处，松手才算数。
    private var preview: CaptureMark?

    override func mouseUp(with event: NSEvent) {
        let point = point(event)
        switch drag {
        case .selection:
            let wasSelected = selection.isSelected
            selection.release(point)
            if finishesAtOnce, !wasSelected, selection.isSelected { drag = nil; return onFinish(.recognise, self) }
        case .moving: if let preview { marks.replace(preview) }
        case .drawing(let mark, _): marks.add(mark)
        case nil: return
        }
        drag = nil
        preview = nil
        layOut()
        cursor(at: point).set()
    }

    /// 右键退一步：还没画就重新选，还没选就取消。
    override func rightMouseDown(with event: NSEvent) {
        guard selection.isSelected else { return onFinish(.cancel, self) }
        guard marks.isEmpty, editor == nil else { return }
        model.tool = nil
        selection.reset(point(event))
        layOut()
    }

    // MARK: 键盘

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard editor == nil, event.modifierFlags.contains(.command) else { return super.performKeyEquivalent(with: event) }
        let shift = event.modifierFlags.contains(.shift)
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "c" where selection.isSelected: send(.finish(.copy))
        case "s" where selection.isSelected: send(.finish(shift ? .saveAs : .save))
        case "z": send(shift ? .redo : .undo)
        default: return false
        }
        return true
    }

    override func keyDown(with event: NSEvent) {
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1, resizing = event.modifierFlags.contains(.option)
        switch event.keyCode {
        case 53: return send(.finish(.cancel))
        case 36, 76: if selection.isSelected { return send(.finish(finishesAtOnce ? .recognise : .copy)) }
        case 51, 117: if let id = focused { marks.remove(id); focused = nil }
        case 123: selection.nudge(dx: -step, dy: 0, resizing: resizing)
        case 124: selection.nudge(dx: step, dy: 0, resizing: resizing)
        case 125: selection.nudge(dx: 0, dy: step, resizing: resizing)
        case 126: selection.nudge(dx: 0, dy: -step, resizing: resizing)
        default: return
        }
        layOut()
    }

    // MARK: 写字

    private func room(at origin: CGPoint) -> CGFloat { max(40, (selection.rect?.maxX ?? bounds.maxX) - origin.x) }

    private func beginEditing(_ mark: CaptureMark? = nil, at point: CGPoint = .zero) {
        var origin = CGPoint(x: point.x, y: point.y - model.weight.font * 0.6), text = ""
        if let mark, case .text(let old, let place, _) = mark.shape { origin = place; text = old; model.ink = mark.ink; model.weight = mark.weight; model.tool = .text }
        let view = NSTextView(frame: CGRect(origin: origin, size: CGSize(width: 20, height: 20)))
        view.isRichText = false
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.isHorizontallyResizable = true
        view.textContainer?.widthTracksTextView = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.allowsUndo = true
        view.delegate = self
        view.wantsLayer = true
        view.layer?.borderColor = Palette.accent.cgColor
        view.layer?.borderWidth = 1
        view.string = text
        addSubview(view)
        editing = (mark, origin)
        editor = view
        focused = nil
        restyle()
        window?.makeFirstResponder(view)
        layOut()
    }

    private func fitEditor() {
        guard let editor, let editing else { return }
        let room = room(at: editing.origin), size = CaptureRenderer.size(of: editor.string.isEmpty ? "字" : editor.string + (editor.string.hasSuffix("\n") ? " " : ""), weight: model.weight, maxWidth: room)
        editor.textContainer?.containerSize = CGSize(width: room, height: .greatestFiniteMagnitude)
        editor.frame = CGRect(origin: editing.origin, size: CGSize(width: min(room, size.width + 8), height: size.height))
    }

    func textDidChange(_ notification: Notification) { fitEditor(); layOut() }

    /// 回车换行，Esc 写完。输入法选字时的回车和 Esc 归输入法，到不了这里。
    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(cancelOperation(_:)) else { return false }
        endEditing()
        layOut()
        return true
    }

    private func endEditing(keeping: Bool = true) {
        guard let editor, let editing else { return }
        self.editor = nil
        self.editing = nil
        // 还在选字的拼音也算写进去了，不然会丢。
        if editor.hasMarkedText() { editor.unmarkText() }
        let text = editor.string.trimmingCharacters(in: .newlines)
        editor.removeFromSuperview()
        window?.makeFirstResponder(self)
        guard keeping else { return }
        let size = CaptureRenderer.size(of: text, weight: model.weight, maxWidth: room(at: editing.origin))
        let mark = CaptureMark(id: editing.mark?.id ?? 0, .text(text, editing.origin, size), ink: model.ink, weight: model.weight)
        if editing.mark == nil { marks.add(mark) } else { marks.replace(mark) }
    }

    // MARK: 画

    /// 这一刻要画的全部标注，包括正在画、正在挪的。
    private var visibleMarks: [CaptureMark] {
        var all = marks.all.filter { $0.id != editing?.mark?.id }
        if let preview, let index = all.firstIndex(where: { $0.id == preview.id }) { all[index] = preview }
        if case .drawing(let mark, _) = drag { all.append(mark) }
        return all
    }

    private func paint(_ context: CGContext) {
        let all = visibleMarks, coded = all.contains { if case .mosaic = $0.shape { true } else { false } }
        CaptureRenderer.draw(all, mosaic: coded ? mosaic : nil, in: bounds, context: context)
    }

    private func layOut(loupe: CGPoint? = nil) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        model.canUndo = marks.canUndo
        model.canRedo = marks.canRedo
        let rect = selection.rect, selected = selection.isSelected, isBusy = drag != nil && selection.isDragging

        let shade = CGMutablePath()
        shade.addRect(bounds)
        if let rect { shade.addRect(rect) }
        dim.path = shade

        border.isHidden = rect == nil
        handles.isHidden = !selected
        if let rect {
            border.lineWidth = selected ? 1.5 : 3
            // 线画在外面一圈，不压住选中的内容；整屏时往里收，不然看不见。
            let edge = rect.insetBy(dx: -border.lineWidth / 2, dy: -border.lineWidth / 2).intersection(bounds.insetBy(dx: border.lineWidth / 2, dy: border.lineWidth / 2))
            border.path = CGPath(rect: edge, transform: nil)
            let dots = CGMutablePath()
            for handle in CaptureSelection.Handle.allCases {
                let p = handle.point(in: edge)
                dots.addEllipse(in: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8))
            }
            handles.path = dots
            marksView.frame = rect
            marksView.bounds = rect
            marksView.needsDisplay = true
        }
        marksView.isHidden = rect == nil

        sizeLabel.isHidden = rect == nil
        if let rect {
            let pixels = CaptureLayout.pixels(rect, scale: frameInfo.scale, image: CGSize(width: frameInfo.image.width, height: frameInfo.image.height))
            sizeLabel.text = "\(Int(pixels.width)) × \(Int(pixels.height))"
            sizeLabel.frame = CGRect(origin: CaptureLayout.label(sizeLabel.fittingSize, for: rect, in: bounds), size: sizeLabel.fittingSize)
        }
        hint.isHidden = selected || isBusy || rect == nil
        hint.frame = CGRect(x: (bounds.width - hint.fittingSize.width) / 2, y: bounds.maxY - hint.fittingSize.height - 90, width: hint.fittingSize.width, height: hint.fittingSize.height)

        layOutLens(isBusy ? loupe : nil)
        layOutBars(selected && !isBusy && !finishesAtOnce ? rect : nil)
    }

    /// 拖边框时放大指针底下那一小块，好对准。
    private func layOutLens(_ point: CGPoint?) {
        lens.isHidden = point == nil
        guard let point else { return }
        let side: CGFloat = 14, size = lens.bounds.width
        lens.contentsRect = CGRect(x: (point.x - side / 2) / bounds.width, y: (point.y - side / 2) / bounds.height, width: side / bounds.width, height: side / bounds.height)
        let x = point.x + 20 + size > bounds.maxX ? point.x - 20 - size : point.x + 20, y = point.y + 20 + size > bounds.maxY ? point.y - 20 - size : point.y + 20
        lens.position = CGPoint(x: x + size / 2, y: y + size / 2)
        lensCross.frame = lens.bounds
    }

    private func layOutBars(_ rect: CGRect?) {
        guard let rect else {
            bar?.isHidden = true
            options?.isHidden = true
            tip.isHidden = true
            return
        }
        let main = bar ?? FirstClickHostingView(rootView: CaptureBar(model: model) { [weak self] in self?.send($0) })
        let extra = options ?? FirstClickHostingView(rootView: CaptureOptions(model: model) { [weak self] in self?.send($0) })
        if bar == nil { bar = main; options = extra; addSubview(main); addSubview(extra) }
        let size = main.fittingSize, second = extra.fittingSize, place = CaptureLayout.toolbar(size, extra: second.height + 6, for: rect, in: bounds)
        main.isHidden = false
        main.frame = CGRect(origin: place.origin, size: size)
        extra.isHidden = model.tool == nil && focused == nil && editor == nil || model.tool == .mosaic
        extra.frame = CGRect(x: place.origin.x, y: place.growsDown ? place.origin.y + size.height + 6 : place.origin.y - 6 - second.height, width: second.width, height: second.height)
        tip.isHidden = model.tip == nil
        if let hovered = model.tip {
            tip.text = hovered.text
            let label = tip.fittingSize, x = min(max(place.origin.x + hovered.x - label.width / 2, 6), bounds.maxX - label.width - 6)
            // 放在展开那一排的对面，不会挡住。
            let above = place.origin.y - 5 - label.height, below = place.origin.y + size.height + 5
            tip.frame = CGRect(origin: CGPoint(x: x, y: place.growsDown || below + label.height > bounds.maxY ? above : below), size: label)
        }
    }
}

/// 只显示，不接鼠标。
private class PassiveView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class MarksView: PassiveView {
    var paint: (CGContext) -> Void = { _ in }
    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.clip(to: bounds)
        paint(context)
    }
}

/// 深色小标签：尺寸、提示、按钮名字。
private final class PillView: PassiveView {
    var text = "" { didSet { if text != oldValue { needsDisplay = true } } }
    private var content: NSAttributedString { NSAttributedString(string: text, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium), .foregroundColor: Palette.label]) }
    override var fittingSize: NSSize { let size = content.size(); return CGSize(width: ceil(size.width) + 16, height: 24) }
    override func draw(_ dirtyRect: NSRect) {
        Palette.board.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
        let size = content.size()
        content.draw(at: CGPoint(x: 8, y: (bounds.height - size.height) / 2))
    }
}

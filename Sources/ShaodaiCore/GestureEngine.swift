import CoreGraphics
import Foundation

/// 手势状态机：吃进按键和鼠标事件，决定哪些要拦下、该执行哪一格。
/// 不碰系统接口，时间和坐标都由外面传入，坐标 y 轴向上。
public struct GestureEngine: Sendable {
    public enum Target: Equatable, Sendable { case action, group(String), empty }

    public struct Config: Equatable, Sendable {
        /// 按住修饰键加字母。
        public var keys = false
        /// 按住修饰键移动指针。
        public var holdMove = false
        /// 按住右键滑动。
        public var rightSwipe = false
        public var keyCells: [Slot: Target] = [:]
        public var swipeCells: [Slot: Target] = [:]
        public var groups: [String: [Slot: Target]] = [:]
        public init() {}
    }

    /// 浮层要画的样子。
    public struct Overlay: Equatable, Sendable {
        public var origin: CGPoint
        public var trigger: Trigger
        public var group: String?
        public var highlight: Slot?

        public init(origin: CGPoint, trigger: Trigger, group: String?, highlight: Slot?) {
            self.origin = origin
            self.trigger = trigger
            self.group = group
            self.highlight = highlight
        }
    }

    public enum Output: Equatable, Sendable {
        /// `group` 是所在的分组，nil 表示第一层。
        case perform(slot: Slot, group: String?, trigger: Trigger, at: CGPoint)
        /// 停在分组上就松手了：改成弹出工具条让用户点。
        case showGroup(String, at: CGPoint)
        /// 不是滑动，把原来的右键还给应用。
        case releaseRightClick
    }

    public enum Event: Equatable, Sendable {
        /// `held` 指定的修饰键是否按着；`others` 是否还按着别的修饰键。
        case modifiers(held: Bool, others: Bool)
        case keyDown(UInt16, isRepeat: Bool)
        case keyUp(UInt16)
        case rightDown, rightDragged, rightUp
        /// 点了别的鼠标键、滚动等：说明用户在用修饰键做别的事。
        case interrupted
        /// 定时送来的指针位置。
        case moved
    }

    public struct Response: Equatable, Sendable {
        public var swallow = false
        public var outputs: [Output] = []
    }

    static let escape: UInt16 = 53
    /// 按住这么久才出浮层，平时用 ⌥ 的组合键不会闪一下。
    static let holdDelay = 0.18
    /// 右键按住不动超过这么久，就当作普通右键拖动交还给应用。
    static let rightHoldLimit = 0.4
    static let selectDistance: CGFloat = 28
    static let groupDistance: CGFloat = 76
    /// 滑进分组时手往往还在往前冲，这段时间里起点跟着走。
    static let glideLimit = 0.25

    private enum Phase: Equatable { case idle, holding, blocked, rightPressed, rightSwiping, rightReleased }

    private struct Track {
        var trigger: Trigger
        var origin: CGPoint
        var since: Double
        var last: CGPoint
        var visible = false
        var group: String?
        var highlight: Slot?
        /// 已经用按键执行过，松手时不再按位置执行。
        var usedKeys = false
        var glide: (slot: Slot, until: Double)?
    }

    public var config = Config()
    private var phase = Phase.idle
    private var track: Track?
    private var swallowedKeys: Set<UInt16> = []

    public init() {}

    /// 需要定时送指针位置。
    public var isActive: Bool { track != nil }

    public var overlay: Overlay? {
        guard let track, track.visible else { return nil }
        return Overlay(origin: track.origin, trigger: track.trigger, group: track.group, highlight: track.highlight)
    }

    public mutating func reset() {
        phase = .idle
        track = nil
        swallowedKeys = []
    }

    public mutating func handle(_ event: Event, at point: CGPoint, time: Double) -> Response {
        switch event {
        case .modifiers(let held, let others): return modifiers(held: held, others: others, at: point, time: time)
        case .keyDown(let code, let isRepeat): return keyDown(code, isRepeat: isRepeat, at: point)
        case .keyUp(let code): return Response(swallow: swallowedKeys.remove(code) != nil)
        case .rightDown:
            guard config.rightSwipe, phase == .idle || phase == .rightReleased else { cancelHold(); return Response() }
            phase = .rightPressed
            track = Track(trigger: .swipe, origin: point, since: time, last: point)
            return Response(swallow: true)
        case .rightDragged:
            guard phase == .rightPressed || phase == .rightSwiping else { return Response() }
            move(to: point, time: time)
            return Response(swallow: true)
        case .rightUp:
            let was = phase
            guard was == .rightPressed || was == .rightSwiping else {
                if was == .rightReleased { phase = .idle }
                return Response()
            }
            move(to: point, time: time)
            defer { reset() }
            guard phase == .rightSwiping else { return Response(outputs: [.releaseRightClick]) }
            return Response(swallow: true, outputs: finish(at: point))
        case .interrupted:
            cancelHold()
            return Response()
        case .moved:
            if phase == .rightPressed, let track, time - track.since >= Self.rightHoldLimit {
                self.track = nil
                phase = .rightReleased
                return Response(outputs: [.releaseRightClick])
            }
            move(to: point, time: time)
            return Response()
        }
    }

    private mutating func cancelHold() {
        guard phase == .holding else { return }
        phase = .blocked
        track = nil
    }

    private mutating func modifiers(held: Bool, others: Bool, at point: CGPoint, time: Double) -> Response {
        guard phase != .rightPressed, phase != .rightSwiping, phase != .rightReleased else { return Response() }
        guard held else {
            defer { phase = .idle; track = nil }
            guard phase == .holding else { return Response() }
            move(to: point, time: time)
            return Response(outputs: finish(at: point))
        }
        if others { phase = .blocked; track = nil; return Response() }
        if phase == .idle, config.keys || config.holdMove {
            phase = .holding
            track = Track(trigger: .key, origin: point, since: time, last: point)
        }
        return Response()
    }

    private mutating func keyDown(_ code: UInt16, isRepeat: Bool, at point: CGPoint) -> Response {
        if isRepeat { return Response(swallow: swallowedKeys.contains(code)) }
        guard phase == .holding, var track else { return Response() }
        if code == Self.escape {
            let visible = track.visible
            cancelHold()
            if visible { swallowedKeys.insert(code) }
            return Response(swallow: visible)
        }
        guard config.keys, let slot = Slot.keyCodes[code] else { cancelHold(); return Response() }

        func swallow(_ outputs: [Output] = []) -> Response {
            swallowedKeys.insert(code)
            track.highlight = nil
            self.track = track
            return Response(swallow: true, outputs: outputs)
        }
        switch target(slot, in: track) {
        case .action:
            let output = Output.perform(slot: slot, group: track.group, trigger: .key, at: point)
            track.group = nil
            track.visible = false
            track.usedKeys = true
            return swallow([output])
        case .group(let id):
            track.group = id
            track.visible = true
            track.usedKeys = false
            track.origin = point
            return swallow()
        case .empty where track.group != nil:
            // 分组的中间一格用来返回；分组里的其他空格不往应用里漏字。
            if slot == .s { track.group = nil }
            return swallow()
        case .empty:
            cancelHold()
            return Response()
        }
    }

    private func target(_ slot: Slot, in track: Track) -> Target {
        if let group = track.group { return config.groups[group]?[slot] ?? .empty }
        return (track.trigger == .swipe ? config.swipeCells : config.keyCells)[slot] ?? .empty
    }

    private mutating func move(to point: CGPoint, time: Double) {
        guard var track, !track.usedKeys else { return }
        defer { self.track = track }
        if phase == .holding, !track.visible {
            // 按下修饰键之前的惯性移动不算数。
            track.origin = point
            track.last = point
            if time - track.since >= Self.holdDelay { track.visible = true }
            return
        }
        if phase == .holding, !config.holdMove { return }
        if let glide = track.glide {
            let ahead = Slot.direction(from: track.last, to: point, minimum: 2) == glide.slot
            track.last = point
            if ahead, time < glide.until { track.origin = point; return }
            track.glide = nil
        }
        track.last = point
        track.highlight = Slot.direction(from: track.origin, to: point, minimum: Self.selectDistance)
        guard let slot = track.highlight else { return }
        if phase == .rightPressed { phase = .rightSwiping; track.visible = true }
        if track.group == nil, case .group(let id) = target(slot, in: track),
           hypot(point.x - track.origin.x, point.y - track.origin.y) >= Self.groupDistance {
            track.group = id
            track.origin = point
            track.highlight = nil
            track.glide = (slot, time + Self.glideLimit)
        }
    }

    private func finish(at point: CGPoint) -> [Output] {
        guard let track, track.visible, !track.usedKeys else { return [] }
        guard let slot = track.highlight else {
            // 刚进分组就松手：把分组留在屏幕上。
            return track.group.map { [.showGroup($0, at: point)] } ?? []
        }
        switch target(slot, in: track) {
        case .action: return [.perform(slot: slot, group: track.group, trigger: track.trigger == .swipe ? .swipe : .key, at: point)]
        case .group(let id): return [.showGroup(id, at: point)]
        case .empty: return []
        }
    }
}

/// 指针推到屏幕的角或边上并停住。边只认中间一半，免得去够菜单栏、滚动条时误触。
public struct EdgeDetector: Sendable {
    static let reach: CGFloat = 2
    static let rearm: CGFloat = 40
    public static let cornerDwell = 0.25, edgeDwell = 0.4, slowDwell = 1.1
    /// 鼠标点得没那么准，比停留的范围宽一点。
    static let clickReach: CGFloat = 5

    /// 放了动作的位置。其余的当作不存在。
    public var active: Set<Slot> = []
    /// 其中会打断手上事情的（锁屏、睡眠），要多停一会儿。
    public var slow: Set<Slot> = []
    private var pending: (slot: Slot, screen: CGRect, since: Double)?
    private var fired: (slot: Slot, screen: CGRect)?

    public init() {}

    /// 正在某个位置上等，还要等多久。
    public var waiting: Double? { pending.map { dwell($0.slot) } }
    /// 正在等的是哪个会打断人的位置，用来在旁边显示还差多久。
    public var warning: (slot: Slot, screen: CGRect)? { pending.flatMap { slow.contains($0.slot) ? ($0.slot, $0.screen) : nil } }

    private func dwell(_ slot: Slot) -> Double { slow.contains(slot) ? Self.slowDwell : slot.isCorner ? Self.cornerDwell : Self.edgeDwell }

    /// 刚解锁、刚唤醒时指针多半还停在角上，这时不能又锁一次。
    public mutating func settle(at point: CGPoint, screens: [CGRect]) {
        pending = nil
        fired = screens.first { $0.insetBy(dx: -1, dy: -1).contains(point) }.flatMap { screen in Self.slot(of: screen, at: point, screens: screens).map { ($0, screen) } }
    }

    /// 点两下算数的几小块，y 轴向上。两块屏幕相接的那一侧不算。
    public static func zones(for slots: Set<Slot>, screens: [CGRect]) -> [ClickZone] {
        screens.flatMap { screen in
            Slot.allCases.filter { $0 != .s && slots.contains($0) }.compactMap { slot in
                let x = [screen.minX, slot.isCorner ? 0 : screen.midX - screen.width / 4, screen.maxX - clickReach][slot.column]
                let y = [screen.maxY - clickReach, slot.isCorner ? 0 : screen.midY - screen.height / 4, screen.minY][slot.row]
                let rect = CGRect(x: x, y: y, width: slot.column == 1 ? screen.width / 2 : clickReach, height: slot.row == 1 ? screen.height / 2 : clickReach)
                let outside = CGPoint(x: rect.midX + CGFloat(slot.column - 1) * 9, y: rect.midY + CGFloat(1 - slot.row) * 9)
                return !slot.isCorner && screens.contains { $0.contains(outside) } ? nil : ClickZone(slot: slot, rect: rect)
            }
        }
    }

    /// `screens` 是各屏幕的完整范围，y 轴向上。停够时间返回那个位置，离开后才能再次触发。
    public mutating func update(_ point: CGPoint, screens: [CGRect], time: Double) -> Slot? {
        if let last = fired {
            guard Self.distance(from: point, to: last.slot, of: last.screen) > Self.rearm else { return nil }
            fired = nil
        }
        guard let screen = screens.first(where: { $0.insetBy(dx: -1, dy: -1).contains(point) }),
              let slot = Self.slot(of: screen, at: point, screens: screens), active.contains(slot) else { pending = nil; return nil }
        guard let pending, pending.slot == slot, pending.screen == screen else { self.pending = (slot, screen, time); return nil }
        guard time - pending.since >= dwell(slot) else { return nil }
        self.pending = nil
        fired = (slot, screen)
        return slot
    }

    private static func slot(of screen: CGRect, at point: CGPoint, screens: [CGRect]) -> Slot? {
        let left = point.x - screen.minX <= reach, right = screen.maxX - point.x <= reach
        let bottom = point.y - screen.minY <= reach, top = screen.maxY - point.y <= reach
        switch (left, right, bottom, top) {
        case (true, _, _, true): return .q
        case (_, true, _, true): return .e
        case (true, _, true, _): return .z
        case (_, true, true, _): return .c
        default: break
        }
        let inMiddleX = abs(point.x - screen.midX) <= screen.width / 4, inMiddleY = abs(point.y - screen.midY) <= screen.height / 4
        let (slot, outside): (Slot, CGPoint)
        if left, inMiddleY { (slot, outside) = (.a, CGPoint(x: screen.minX - 6, y: point.y)) }
        else if right, inMiddleY { (slot, outside) = (.d, CGPoint(x: screen.maxX + 6, y: point.y)) }
        else if top, inMiddleX { (slot, outside) = (.w, CGPoint(x: point.x, y: screen.maxY + 6)) }
        else if bottom, inMiddleX { (slot, outside) = (.x, CGPoint(x: point.x, y: screen.minY - 6)) }
        else { return nil }
        // 旁边接着另一块屏幕，指针只是路过。
        return screens.contains { $0.contains(outside) } ? nil : slot
    }

    private static func distance(from point: CGPoint, to slot: Slot, of screen: CGRect) -> CGFloat {
        let dx = slot.column == 0 ? point.x - screen.minX : slot.column == 2 ? screen.maxX - point.x : 0
        let dy = slot.row == 0 ? screen.maxY - point.y : slot.row == 2 ? point.y - screen.minY : 0
        return screen.insetBy(dx: -1, dy: -1).contains(point) ? hypot(dx, dy) : .infinity
    }
}

/// 能点的一小块。
public struct ClickZone: Equatable, Sendable {
    public var slot: Slot
    public var rect: CGRect
    public init(slot: Slot, rect: CGRect) {
        self.slot = slot
        self.rect = rect
    }
}

/// 在屏幕角上连点两下。第一下先扣住：第二下没来，就原样补发，角上本来的按钮（苹果菜单、时钟）照样能点。
public struct CornerClicks: Sendable {
    public static let gap = 0.35
    public enum Event: Sendable { case down, dragged, up }
    public struct Response: Equatable, Sendable {
        /// 这一下不交给应用。
        public var swallow = false
        /// 把之前扣住的先补发出去。
        public var release = false
        public var fired: Slot?
    }

    public var zones: [ClickZone] = []
    private var first: (slot: Slot, rect: CGRect, time: Double, isDown: Bool)?
    /// 已经算数了，等最后一次抬起。
    private var isFinishing = false

    public init() {}

    /// 扣着一下没放，过一会儿要回来看。
    public var isHolding: Bool { first != nil }

    public mutating func handle(_ event: Event, at point: CGPoint, time: Double) -> Response {
        switch event {
        case .down:
            isFinishing = false
            if let first, time - first.time <= Self.gap, first.rect.contains(point) {
                self.first = nil
                isFinishing = true
                return Response(swallow: true, fired: first.slot)
            }
            let release = first != nil
            first = zones.first { $0.rect.contains(point) }.map { ($0.slot, $0.rect, time, true) }
            return Response(swallow: first != nil, release: release)
        case .up:
            if isFinishing { isFinishing = false; return Response(swallow: true) }
            guard first?.isDown == true else { return Response() }
            first?.isDown = false
            return Response(swallow: true)
        case .dragged:
            if isFinishing { return Response(swallow: true) }
            guard let first, first.isDown else { return Response() }
            if first.rect.insetBy(dx: -2, dy: -2).contains(point) { return Response(swallow: true) }
            self.first = nil
            return Response(release: true)
        }
    }

    /// 等过了时间：该补发就返回 true。
    public mutating func expire(at time: Double) -> Bool {
        guard let first, time - first.time > Self.gap else { return false }
        self.first = nil
        return true
    }
}

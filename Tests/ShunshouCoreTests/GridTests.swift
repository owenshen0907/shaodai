import CoreGraphics
import Foundation
import Testing
@testable import ShunshouCore

@Suite struct LayoutTests {
    @Test func directionsMatchKeyboardPositions() {
        let expected: [(CGFloat, CGFloat, Slot)] = [(-1, 1, .q), (0, 1, .w), (1, 1, .e), (-1, 0, .a), (1, 0, .d), (-1, -1, .z), (0, -1, .x), (1, -1, .c)]
        for (x, y, slot) in expected {
            #expect(Slot.direction(from: .zero, to: CGPoint(x: x * 60, y: y * 60), minimum: 28) == slot)
            // 位置也要对得上：左边的格子在左列，上面的在第一行。
            #expect(slot.column == Int(x) + 1 && slot.row == 1 - Int(y))
        }
        #expect(Slot.direction(from: .zero, to: CGPoint(x: 10, y: 10), minimum: 28) == nil)
    }

    @Test func overridesFallBackLayerByLayer() {
        var layout = GridLayout.standard
        let editor = "com.microsoft.VSCode"
        layout.set(.action("app"), at: .c, in: LayoutScope(app: editor))
        layout.set(.action("trigger"), at: .c, in: LayoutScope(trigger: .corner))
        layout.set(.action("both"), at: .c, in: LayoutScope(app: editor, trigger: .key))
        func cell(_ app: String?, _ trigger: Trigger?) -> Cell { layout.cell(.c, in: LayoutScope(app: app, trigger: trigger)).cell }
        #expect(cell(editor, .key) == .action("both"))
        #expect(cell(editor, .corner) == .action("app"))
        #expect(cell("com.apple.Safari", .corner) == .action("trigger"))
        #expect(cell("com.apple.Safari", .key) == .action("copy"))
        // 没单独改过的格子沿用外层，外层改了也跟着变。
        layout.set(.action("new"), at: .w, in: LayoutScope())
        #expect(layout.cell(.w, in: LayoutScope(app: editor, trigger: .key)).cell == .action("new"))
        layout.set(nil, at: .c, in: LayoutScope(app: editor, trigger: .key))
        #expect(cell(editor, .key) == .action("app"))
        layout.set(nil, at: .w, in: LayoutScope())
        #expect(layout.base[.w] == .action("search"))
    }

    @Test func emptyCellIsDifferentFromInherited() {
        var layout = GridLayout.standard
        layout.set(.empty, at: .c, in: LayoutScope(app: "a"))
        #expect(layout.cell(.c, in: LayoutScope(app: "a")).cell == .empty)
        layout.set(nil, at: .c, in: LayoutScope(app: "a"))
        #expect(layout.cell(.c, in: LayoutScope(app: "a")).cell == .action("copy"))
        #expect(layout.overrides == GridLayout.standard.overrides)
    }

    @Test func groupsDoNotNestAndRemovalClearsCells() {
        var layout = GridLayout.standard
        layout.setGroupCell(.group("apple"), at: .c, group: "assistants")
        #expect(layout.group("assistants")?.cells[.c] == nil)
        layout.set(.group("apple"), at: .x, in: LayoutScope(app: "a"))
        layout.removeGroup("apple")
        #expect(layout.base[.e] == .empty)
        #expect(layout.cell(.x, in: LayoutScope(app: "a")).cell == .empty)
    }

    @Test(arguments: Kit.all) func kitsOnlyUseExistingActions(kit: Kit) {
        let known = Set(ActionItem.defaults.map(\.id)), layout = kit.layout
        for cells in [layout.base] + layout.groups.map(\.cells) + layout.overrides.map(\.cells) {
            for cell in cells.values {
                switch cell {
                case .action(let id): #expect(known.contains(id), "\(kit.title)：\(id)")
                case .group(let id): #expect(layout.group(id) != nil, "\(kit.title)：\(id)")
                case .empty: break
                }
            }
        }
        #expect(layout.groups.allSatisfy { $0.cells[.s] == nil }, "分组中间一格留给返回")
        #expect([.a, .s, .z, .c].allSatisfy { layout.base[$0] == Kit.all[0].base[$0] }, "换模板后常用的四格位置不变")
        #expect(layout.editedSlots.isEmpty)
    }

    @Test func switchingKitKeepsWhatTheUserChanged() throws {
        let developer = try #require(Kit.find("developer")), office = try #require(Kit.find("office"))
        var layout = developer.layout
        layout.set(.action("codex"), at: .x, in: LayoutScope())
        layout.set(.action("explain"), at: .c, in: LayoutScope(app: "com.apple.dt.Xcode"))
        layout.setGroupCell(.action("search-figma"), at: .z, group: "dev-search")
        layout.groups.append(ActionGroup(id: "mine", title: "我的"))
        #expect(layout.editedSlots == [.x])

        let next = layout.applying(office)
        #expect(next.kit == "office" && next.base[.x] == .action("codex"))
        #expect(next.base[.q] == .group("office-write") && next.group("office-write") != nil)
        #expect(next.cell(.c, in: LayoutScope(app: "com.apple.dt.Xcode")).cell == .action("explain"))
        #expect(next.group("mine") != nil && next.group("dev-search")?.cells[.z] == .action("search-figma"), "改过的分组不能丢")
        #expect(next.group("dev-code") == nil, "没改过也没用到的分组不留着")

        #expect(layout.applying(office, keepsEdits: false) == office.layout)
    }

    @Test func fileIsReadableAndRoundTrips() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = LayoutStore(fileURL: dir.appendingPathComponent("layout.json"))
        #expect(store.load() == .standard)
        var layout = GridLayout.standard
        layout.set(.empty, at: .z, in: LayoutScope(app: "a", trigger: .swipe))
        try store.save(layout)
        #expect(store.load() == layout)
        let text = try String(contentsOf: store.fileURL, encoding: .utf8)
        #expect(text.contains(#""q" : "group:assistants""#))
    }
}

@Suite struct GestureEngineTests {
    /// 起点在 (500, 500)，外层布局：q 是分组，w 空，其余是动作。
    private func engine() -> GestureEngine {
        var config = GestureEngine.Config()
        config.keys = true
        config.holdMove = true
        config.rightSwipe = true
        var cells = Dictionary(uniqueKeysWithValues: Slot.allCases.map { ($0, GestureEngine.Target.action) })
        cells[.q] = .group("g")
        cells[.w] = .empty
        config.keyCells = cells
        config.swipeCells = cells
        config.groups = ["g": [.q: .action, .e: .action]]
        var engine = GestureEngine()
        engine.config = config
        return engine
    }
    private let start = CGPoint(x: 500, y: 500)
    private func at(_ dx: CGFloat, _ dy: CGFloat) -> CGPoint { CGPoint(x: 500 + dx, y: 500 + dy) }
    private let c: UInt16 = 8, q: UInt16 = 12, e: UInt16 = 14, w: UInt16 = 13, s: UInt16 = 1, h: UInt16 = 4

    @Test func letterRunsAtOnceAndRepeatsAreSwallowed() {
        var g = engine()
        #expect(g.handle(.modifiers(held: true, others: false), at: start, time: 0) == .init())
        #expect(g.handle(.keyDown(c, isRepeat: false), at: start, time: 0.02) == .init(swallow: true, outputs: [.perform(slot: .c, group: nil, trigger: .key, at: start)]))
        #expect(g.handle(.keyDown(c, isRepeat: true), at: start, time: 0.5) == .init(swallow: true))
        #expect(g.handle(.keyUp(c), at: start, time: 0.6) == .init(swallow: true))
        // 不松开修饰键可以接着按；松开时不会再按指针位置执行一次。
        #expect(g.handle(.keyDown(c, isRepeat: false), at: start, time: 0.7).outputs.count == 1)
        _ = g.handle(.moved, at: at(80, 0), time: 1)
        #expect(g.handle(.modifiers(held: false, others: false), at: at(80, 0), time: 1.1) == .init())
        #expect(g.handle(.keyDown(c, isRepeat: false), at: start, time: 1.2) == .init(), "没按修饰键时字母照常输入")
    }

    @Test func otherUsesOfTheModifierPassThrough() {
        for event in [GestureEngine.Event.interrupted, .keyDown(h, isRepeat: false), .keyDown(w, isRepeat: false), .modifiers(held: true, others: true)] {
            var g = engine()
            _ = g.handle(.modifiers(held: true, others: false), at: start, time: 0)
            #expect(g.handle(event, at: start, time: 0.1) == .init())
            #expect(!g.isActive)
            // 作废后，直到松开重按之前都不再拦任何东西。
            #expect(g.handle(.keyDown(c, isRepeat: false), at: start, time: 0.2) == .init())
            #expect(g.handle(.modifiers(held: false, others: false), at: at(80, 0), time: 0.5) == .init())
            _ = g.handle(.modifiers(held: true, others: false), at: start, time: 1)
            #expect(g.handle(.keyDown(c, isRepeat: false), at: start, time: 1.1).swallow)
        }
    }

    @Test func holdAndMoveSelectsByDirection() {
        var g = engine()
        _ = g.handle(.modifiers(held: true, others: false), at: at(-300, 0), time: 0)
        _ = g.handle(.moved, at: start, time: 0.1)
        #expect(g.overlay == nil, "刚按下时不闪浮层")
        _ = g.handle(.moved, at: start, time: 0.2)
        #expect(g.overlay == .init(origin: start, trigger: .key, group: nil, highlight: nil))
        _ = g.handle(.moved, at: at(50, 4), time: 0.3)
        #expect(g.overlay?.highlight == .d)
        #expect(g.handle(.modifiers(held: false, others: false), at: at(50, 4), time: 0.4).outputs == [.perform(slot: .d, group: nil, trigger: .key, at: at(50, 4))])
        #expect(g.overlay == nil && !g.isActive)
    }

    @Test func returningToTheMiddleCancels() {
        var g = engine()
        _ = g.handle(.rightDown, at: start, time: 0)
        _ = g.handle(.rightDragged, at: at(50, 0), time: 0.1)
        _ = g.handle(.rightDragged, at: at(3, 0), time: 0.2)
        #expect(g.handle(.rightUp, at: at(3, 0), time: 0.3) == .init(swallow: true), "滑过又退回来，不执行也不弹右键菜单")
    }

    @Test func plainRightClickIsGivenBack() {
        var g = engine()
        #expect(g.handle(.rightDown, at: start, time: 0).swallow)
        #expect(g.handle(.rightUp, at: at(4, 4), time: 0.1) == .init(swallow: false, outputs: [.releaseRightClick]))
        #expect(!g.isActive)
    }

    @Test func holdingRightButtonStillBecomesNormalDrag() {
        var g = engine()
        _ = g.handle(.rightDown, at: start, time: 0)
        #expect(g.handle(.moved, at: start, time: 0.41) == .init(swallow: false, outputs: [.releaseRightClick]))
        #expect(g.handle(.rightDragged, at: at(90, 0), time: 0.5) == .init())
        #expect(g.handle(.rightUp, at: at(90, 0), time: 0.6) == .init())
        #expect(g.handle(.rightDown, at: start, time: 1).swallow)
    }

    @Test func fastFlickWithoutIntermediateEventsStillWorks() {
        var g = engine()
        _ = g.handle(.rightDown, at: start, time: 0)
        #expect(g.handle(.rightUp, at: at(0, -60), time: 0.03) == .init(swallow: true, outputs: [.perform(slot: .x, group: nil, trigger: .swipe, at: at(0, -60))]))
    }

    @Test func slidingIntoGroupThenPickingSecondLevel() {
        var g = engine()
        _ = g.handle(.rightDown, at: start, time: 0)
        _ = g.handle(.rightDragged, at: at(-40, 40), time: 0.05)
        #expect(g.overlay?.highlight == .q && g.overlay?.group == nil)
        _ = g.handle(.rightDragged, at: at(-60, 60), time: 0.08)
        #expect(g.overlay?.group == "g")
        // 惯性继续往前冲，不能直接选中分组里同方向的那格。
        _ = g.handle(.rightDragged, at: at(-110, 110), time: 0.12)
        #expect(g.overlay?.origin == at(-110, 110) && g.overlay?.highlight == nil)
        _ = g.handle(.rightDragged, at: at(-109, 110), time: 0.2)
        _ = g.handle(.rightDragged, at: at(-70, 150), time: 0.3)
        #expect(g.overlay?.highlight == .e)
        #expect(g.handle(.rightUp, at: at(-70, 150), time: 0.35).outputs == [.perform(slot: .e, group: "g", trigger: .swipe, at: at(-70, 150))])
    }

    @Test func releasingOnGroupKeepsItOnScreen() {
        var g = engine()
        _ = g.handle(.rightDown, at: start, time: 0)
        #expect(g.handle(.rightUp, at: at(-30, 30), time: 0.05).outputs == [.showGroup("g", at: at(-30, 30))])
        _ = g.handle(.modifiers(held: true, others: false), at: start, time: 1)
        #expect(g.handle(.keyDown(q, isRepeat: false), at: start, time: 1.02) == .init(swallow: true))
        #expect(g.overlay?.group == "g")
        #expect(g.handle(.modifiers(held: false, others: false), at: start, time: 1.3).outputs == [.showGroup("g", at: start)])
    }

    @Test func twoLettersReachTheSecondLevel() {
        var g = engine()
        _ = g.handle(.modifiers(held: true, others: false), at: start, time: 0)
        _ = g.handle(.keyDown(q, isRepeat: false), at: start, time: 0.1)
        #expect(g.handle(.keyDown(c, isRepeat: false), at: start, time: 0.2) == .init(swallow: true), "分组里的空格不往应用里漏字")
        #expect(g.handle(.keyDown(e, isRepeat: false), at: start, time: 0.3).outputs == [.perform(slot: .e, group: "g", trigger: .key, at: start)])
        #expect(g.handle(.keyDown(c, isRepeat: false), at: start, time: 0.4).outputs == [.perform(slot: .c, group: nil, trigger: .key, at: start)], "执行完回到第一层")
        _ = g.handle(.keyDown(q, isRepeat: false), at: start, time: 0.5)
        _ = g.handle(.keyDown(s, isRepeat: false), at: start, time: 0.6)
        #expect(g.overlay?.group == nil && g.overlay != nil, "中间一格返回第一层")
    }

    @Test func escapeCancelsOnlyWhenOverlayIsShowing() {
        var g = engine()
        _ = g.handle(.modifiers(held: true, others: false), at: start, time: 0)
        #expect(!g.handle(.keyDown(53, isRepeat: false), at: start, time: 0.05).swallow)
        g.reset()
        _ = g.handle(.modifiers(held: true, others: false), at: start, time: 1)
        _ = g.handle(.moved, at: start, time: 1.3)
        #expect(g.handle(.keyDown(53, isRepeat: false), at: start, time: 1.4).swallow)
        #expect(g.overlay == nil)
    }

    @Test func overlayAppearsEvenIfMovingIsTurnedOff() {
        var g = engine()
        g.config.holdMove = false
        _ = g.handle(.modifiers(held: true, others: false), at: start, time: 0)
        _ = g.handle(.moved, at: start, time: 0.3)
        _ = g.handle(.moved, at: at(90, 0), time: 0.4)
        #expect(g.overlay != nil && g.overlay?.highlight == nil)
        #expect(g.handle(.modifiers(held: false, others: false), at: at(90, 0), time: 0.5).outputs.isEmpty)
    }

    @Test func disabledGesturesTouchNothing() {
        var g = GestureEngine()
        #expect(g.handle(.modifiers(held: true, others: false), at: start, time: 0) == .init())
        #expect(g.handle(.keyDown(c, isRepeat: false), at: start, time: 0.1) == .init())
        #expect(g.handle(.rightDown, at: start, time: 1) == .init())
        #expect(!g.isActive)
    }
}

@Suite struct EdgeTests {
    /// 两块屏幕左右相接。
    private let screens = [CGRect(x: 0, y: 0, width: 1000, height: 800), CGRect(x: 1000, y: 0, width: 1000, height: 800)]

    private func fires(_ point: CGPoint, active: Set<Slot> = Set(Slot.allCases)) -> Slot? {
        var d = EdgeDetector()
        d.active = active
        _ = d.update(point, screens: screens, time: 0)
        return d.update(point, screens: screens, time: 1)
    }

    @Test func firesAfterDwellAndRearmsAfterLeaving() {
        var d = EdgeDetector()
        d.active = [.q, .c]
        let corner = CGPoint(x: 0, y: 799.5)
        #expect(d.update(corner, screens: screens, time: 0) == nil)
        #expect(d.update(corner, screens: screens, time: 0.1) == nil)
        #expect(d.update(corner, screens: screens, time: 0.3) == .q)
        #expect(d.update(corner, screens: screens, time: 2) == nil, "停着不动只触发一次")
        _ = d.update(CGPoint(x: 300, y: 300), screens: screens, time: 3)
        _ = d.update(CGPoint(x: 1999.5, y: 0), screens: screens, time: 4)
        #expect(d.update(CGPoint(x: 1999.5, y: 0), screens: screens, time: 4.3) == .c)
    }

    @Test func edgesOnlyCountInTheMiddleAndAtTheOuterSide() {
        #expect(fires(CGPoint(x: 0, y: 400)) == .a)
        #expect(fires(CGPoint(x: 0, y: 700)) == nil, "靠近角的一段不算边")
        #expect(fires(CGPoint(x: 500, y: 799.5)) == .w)
        #expect(fires(CGPoint(x: 1500, y: 0)) == .x)
        #expect(fires(CGPoint(x: 1999.5, y: 400)) == .d)
        #expect(fires(CGPoint(x: 999.5, y: 400)) == nil, "两块屏幕之间不是边")
    }

    @Test func passingThroughAndUnassignedPlacesDoNothing() {
        var d = EdgeDetector()
        d.active = [.z]
        _ = d.update(CGPoint(x: 0, y: 0), screens: screens, time: 0)
        _ = d.update(CGPoint(x: 200, y: 0), screens: screens, time: 0.2)
        #expect(d.update(CGPoint(x: 0, y: 0), screens: screens, time: 0.4) == nil)
        #expect(fires(CGPoint(x: 0, y: 400), active: [.q]) == nil)
    }
}

/// 锁屏、睡眠一类会打断人的位置，以及在角上连点两下。
@Suite struct CornerTests {
    private let screens = [CGRect(x: 0, y: 0, width: 1000, height: 800), CGRect(x: 1000, y: 0, width: 1000, height: 800)]
    private let topRight = CGPoint(x: 1999.5, y: 799.5)

    @Test func disruptiveCornersWaitLongerAndCanBeEscaped() {
        var d = EdgeDetector()
        d.active = [.e, .z]
        d.slow = [.e]
        _ = d.update(topRight, screens: screens, time: 0)
        #expect(d.warning?.slot == .e && d.waiting == EdgeDetector.slowDwell)
        #expect(d.update(topRight, screens: screens, time: 0.6) == nil, "还没到时间，只提示")
        _ = d.update(CGPoint(x: 1900, y: 700), screens: screens, time: 0.8)
        #expect(d.warning == nil, "移开就取消")
        _ = d.update(topRight, screens: screens, time: 1)
        #expect(d.update(topRight, screens: screens, time: 2.2) == .e)
        _ = d.update(CGPoint(x: 0, y: 0), screens: screens, time: 3)
        #expect(d.warning == nil, "不打断人的位置不提示")
        #expect(d.update(CGPoint(x: 0, y: 0), screens: screens, time: 3.3) == .z)
    }

    /// 锁屏后指针还在角上，解锁时不能又锁一次；离开再回来才算。
    @Test func comingBackDoesNotFireAgain() {
        var d = EdgeDetector()
        d.active = [.e]
        d.slow = [.e]
        d.settle(at: topRight, screens: screens)
        _ = d.update(topRight, screens: screens, time: 10)
        #expect(d.update(topRight, screens: screens, time: 20) == nil)
        _ = d.update(CGPoint(x: 1500, y: 400), screens: screens, time: 21)
        _ = d.update(topRight, screens: screens, time: 22)
        #expect(d.update(topRight, screens: screens, time: 23.2) == .e)
        d.settle(at: CGPoint(x: 1500, y: 400), screens: screens)
        _ = d.update(topRight, screens: screens, time: 30)
        #expect(d.update(topRight, screens: screens, time: 31.2) == .e, "停在别处时不影响下一次")
    }

    @Test func clickZonesSitOnTheOuterRim() {
        let zones = EdgeDetector.zones(for: [.e, .d, .a, .s], screens: screens)
        #expect(zones.filter { $0.slot == .e }.map(\.rect) == [CGRect(x: 995, y: 795, width: 5, height: 5), CGRect(x: 1995, y: 795, width: 5, height: 5)])
        #expect(zones.filter { $0.slot == .d }.map(\.rect) == [CGRect(x: 1995, y: 200, width: 5, height: 400)], "两块屏幕之间不算边")
        #expect(zones.filter { $0.slot == .a }.map(\.rect.minX) == [0])
        #expect(!zones.contains { $0.slot == .s })
    }

    private func clicks() -> CornerClicks {
        var clicks = CornerClicks()
        clicks.zones = EdgeDetector.zones(for: [.e], screens: screens)
        return clicks
    }

    @Test func twoClicksFireAndNeverReachTheApp() {
        var c = clicks()
        #expect(c.handle(.down, at: topRight, time: 0) == .init(swallow: true))
        #expect(c.handle(.up, at: topRight, time: 0.05) == .init(swallow: true))
        #expect(c.handle(.down, at: topRight, time: 0.2) == .init(swallow: true, fired: .e))
        #expect(c.handle(.up, at: topRight, time: 0.25) == .init(swallow: true))
        let late = c.expire(at: 9)
        #expect(!c.isHolding && !late)
    }

    @Test func singleClickIsGivenBack() {
        var c = clicks()
        _ = c.handle(.down, at: topRight, time: 0)
        _ = c.handle(.up, at: topRight, time: 0.05)
        let results = [0.3, 0.4, 0.5].map { c.expire(at: $0) }
        #expect(results == [false, true, false], "等过了时间才补发，而且只补一次")
        #expect(c.handle(.down, at: topRight, time: 0.6) == .init(swallow: true), "隔太久的算新的第一下")
    }

    @Test func draggingOrClickingElsewhereReleasesTheFirst() {
        var c = clicks()
        _ = c.handle(.down, at: topRight, time: 0)
        #expect(c.handle(.dragged, at: CGPoint(x: 1998, y: 798), time: 0.05) == .init(swallow: true), "手抖不算拖动")
        #expect(c.handle(.dragged, at: CGPoint(x: 1900, y: 700), time: 0.1) == .init(release: true))
        #expect(c.handle(.up, at: CGPoint(x: 1900, y: 700), time: 0.2) == .init(), "之后原样交给应用")
        _ = c.handle(.down, at: topRight, time: 1)
        _ = c.handle(.up, at: topRight, time: 1.05)
        #expect(c.handle(.down, at: CGPoint(x: 500, y: 400), time: 1.1) == .init(release: true), "先补发第一下，再放行这一下")
        #expect(c.handle(.up, at: CGPoint(x: 500, y: 400), time: 1.2) == .init())
    }

    @Test func clicksElsewhereAreNeverTouched() {
        var c = clicks()
        for event in [CornerClicks.Event.down, .dragged, .up] { #expect(c.handle(event, at: CGPoint(x: 1980, y: 799), time: 0) == .init()) }
        var idle = CornerClicks()
        #expect(idle.handle(.down, at: topRight, time: 0) == .init(), "没放动作的角完全不拦")
    }
}

@Suite struct SystemActionTests {
    @Test func everySystemActionIsInTheLibrary() {
        for action in SystemAction.allCases {
            let item = ActionItem.defaults.first { $0.id == action.id }
            #expect(item?.system == action)
            #expect(item?.kind.needsContent == false, "不需要选中文字")
        }
        #expect(ActionFilter.visible(ActionItem.defaults, in: .init(text: "x", isEditable: true, clipboardHasContent: true)).allSatisfy { $0.kind != .system }, "划词工具条上不占位置")
    }

    /// 用旧版本存下的布局：格子一个不动，只多一组「系统」；用户删掉以后不会又冒出来。
    @Test func oldLayoutsGainTheSystemGroupOnce() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(#"{"version":1,"base":{"q":"paste","e":"group:apple"},"groups":[{"id":"apple","title":"记下来","symbol":"tray","cells":{"q":"note"}}],"overrides":[{"scope":{"trigger":"corner"},"cells":{"e":"history"}}]}"#.utf8).write(to: file)
        let store = LayoutStore(fileURL: file)
        var layout = store.load()
        #expect(layout.groups.map(\.id) == ["apple", "system"])
        #expect(layout.cell(.e, in: LayoutScope(trigger: .corner)).cell == .action("history"), "用户自己放的不动")
        #expect(layout.cell(.e, in: LayoutScope(trigger: .tap)).cell == .empty, "没设过的连点不能落到九宫格那一层")
        layout.removeGroup("system")
        try store.save(layout)
        #expect(store.load().groups.map(\.id) == ["apple"])
    }
}

@Suite struct ExtensionTests {
    private func json(_ change: (inout [String: Any]) -> Void = { _ in }) throws -> Data {
        var value: [String: Any] = ["format": 1, "id": "com.example.demo", "name": "示例", "version": "1.0", "author": "某人", "actions": [
            ["id": "look", "title": "查词", "symbol": "book", "kind": "url", "template": "https://example.com/?q={text}"],
        ]]
        change(&value)
        return try JSONSerialization.data(withJSONObject: value)
    }
    private func action(_ kind: String, _ template: String) -> [[String: Any]] { [["id": "a", "title": "动作", "symbol": "star", "kind": kind, "template": template]] }

    @Test func installsAndRemoves() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ExtensionStore(directory: dir), item = try ActionExtension.parse(json())
        #expect(store.load().isEmpty)
        try store.install(item)
        #expect(store.load() == [item])
        #expect(item.items.map(\.id) == ["ext:com.example.demo/look"])
        try Data("坏的".utf8).write(to: dir.appendingPathComponent("broken.json"))
        #expect(store.load() == [item], "一个坏文件不影响其他扩展")
        try store.remove(item.id)
        #expect(store.load().isEmpty)
    }

    @Test func rejectsAnythingBeyondDeclarations() throws {
        let bad: [(String, (inout [String: Any]) -> Void)] = [
            ("脚本网址", { $0["actions"] = action("url", "javascript:alert({text})") }),
            ("本地文件", { $0["actions"] = action("url", "file:///{text}") }),
            ("明文网址", { $0["actions"] = action("url", "http://example.com/?q={text}") }),
            ("系统动作", { $0["actions"] = action("paste", "x") }),
            ("未知类型", { $0["actions"] = action("shell", "rm") }),
            ("空内容", { $0["actions"] = action("ai", "  ") }),
            ("编号能跳出目录", { $0["id"] = "../../evil" }),
            ("主页不是 https", { $0["homepage"] = "javascript:1" }),
            ("名称带换行", { $0["name"] = "a\nb" }),
            ("新版格式", { $0["format"] = 2 }),
            ("没有动作", { $0["actions"] = [[String: Any]]() }),
        ]
        for (name, change) in bad {
            #expect(throws: ActionExtension.Problem.self, "\(name)") { try ActionExtension.parse(json(change)) }
        }
    }

    /// 仓库里收录的扩展都要能装上。
    @Test func bundledExtensionsAreValid() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../extensions").standardizedFileURL
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "json" }
        #expect(!files.isEmpty)
        for file in files {
            let item = try ActionExtension.parse(Data(contentsOf: file))
            #expect(file.lastPathComponent == "\(item.id).json", "文件名要和编号一致")
        }
    }
}

@Suite struct AppleDraftTests {
    private func parts(_ date: Date?) -> [Int] {
        guard let date else { return [] }
        let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return [c.year!, c.month!, c.day!, c.hour!, c.minute!]
    }

    @Test func readsDateTimeAndTitle() {
        let draft = EventDraft.parse("2027年3月5日 14:00-15:30 项目评审\n地点：三楼")
        #expect(parts(draft.start) == [2027, 3, 5, 14, 0])
        #expect(draft.duration == 5400 && draft.hasTime)
        #expect(draft.title == "项目评审")
        #expect(draft.notes.contains("地点：三楼"))
        #expect(EventDraft.parse("周四下午3点跟客户开会").title == "跟客户开会")
        #expect(EventDraft.parse("明日10時から定例会議").title == "定例会議")
    }

    @Test func dayWithoutTimeIsAllDay() {
        let draft = EventDraft.parse("2027年3月5日交报价单")
        #expect(draft.start != nil && !draft.hasTime)
        #expect(draft.title == "交报价单")
    }

    @Test func labelLinesBorrowTheTitleFromElsewhere() {
        #expect(EventDraft.parse("新年会のご案内\n日時：2027年1月12日 18:00").title == "新年会のご案内")
    }

    @Test func textWithoutDateStillWorks() {
        let draft = EventDraft.parse("  买牛奶  ")
        #expect(draft.start == nil && draft.title == "买牛奶" && !draft.hasTime)
    }

    @Test func noteTextIsEscaped() {
        #expect(NoteFormatter.html(from: "a<b>&\n\n第二行") == "<div>a&lt;b&gt;&amp;</div><div><br></div><div>第二行</div>")
    }
}

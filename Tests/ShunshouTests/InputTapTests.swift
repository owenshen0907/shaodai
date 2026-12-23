import AppKit
import ShunshouCore
import Testing
@testable import Shunshou

/// 直接把按键事件交给拦截层，不往系统里发，不影响正在用电脑的人。
struct InputTapTests {
    private let optionA = KeyCombo(0, .option)

    private func press(owned: Set<KeyCombo>) async -> (isSwallowed: Bool, outputs: [GestureEngine.Output]) {
        var outputs: [GestureEngine.Output] = []
        let tap = InputTap(onActive: {}, onShortcut: { _ in }, onOutput: { outputs += $0 })
        var config = GestureEngine.Config()
        config.keys = true
        config.keyCells = [.a: .action]
        tap.update(config, hold: .leftOption, intercepted: [], grabbed: [:], owned: owned, frontPID: 0, mainScreenHeight: 1000)
        // 0x20 是左 ⌥ 的设备位。
        let held = CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | 0x20)
        let down = CGEvent(keyboardEventSource: nil, virtualKey: 58, keyDown: true)!, letter = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true)!
        down.flags = held
        letter.flags = held
        _ = tap.handle(nil, .flagsChanged, down)
        let isSwallowed = tap.handle(nil, .keyDown, letter)
        let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false)!, released = CGEvent(keyboardEventSource: nil, virtualKey: 58, keyDown: false)!
        up.flags = held
        released.flags = []
        _ = tap.handle(nil, .keyUp, up)
        _ = tap.handle(nil, .flagsChanged, released)
        try? await Task.sleep(for: .milliseconds(50))
        return (isSwallowed, outputs)
    }

    /// 截图设成 ⌥A 却没反应：按键被九宫格当成「粘贴」吃掉了。
    @Test func ownShortcutBeatsTheGrid() async {
        let grid = await press(owned: [])
        #expect(grid.isSwallowed && grid.outputs.count == 1)
        let shortcut = await press(owned: [optionA])
        #expect(!shortcut.isSwallowed && shortcut.outputs.isEmpty)
    }

    /// 屏幕角连点两下：两下都不交给应用，只执行一次；没放动作的角原样放行。
    @Test func doubleClickInTheCornerFiresOnce() async {
        var outputs: [GestureEngine.Output] = []
        let tap = InputTap(onActive: {}, onShortcut: { _ in }, onOutput: { outputs += $0 })
        let zone = ClickZone(slot: .e, rect: CGRect(x: 995, y: 995, width: 5, height: 5))
        func click(at point: CGPoint) -> [Bool] {
            [CGEventType.leftMouseDown, .leftMouseUp].map { type in tap.handle(nil, type, CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)!) }
        }
        tap.update(.init(), hold: .leftOption, intercepted: [], grabbed: [:], owned: [], frontPID: 0, mainScreenHeight: 1000, clickZones: [zone])
        #expect(click(at: CGPoint(x: 998, y: 1)) == [true, true])
        #expect(click(at: CGPoint(x: 998, y: 1)) == [true, true])
        #expect(click(at: CGPoint(x: 500, y: 500)) == [false, false])
        try? await Task.sleep(for: .milliseconds(50))
        #expect(outputs == [.perform(slot: .e, group: nil, trigger: .tap, at: CGPoint(x: 998, y: 999))])
        tap.update(.init(), hold: .leftOption, intercepted: [], grabbed: [:], owned: [], frontPID: 0, mainScreenHeight: 1000)
        #expect(click(at: CGPoint(x: 998, y: 1)) == [false, false])
    }
}

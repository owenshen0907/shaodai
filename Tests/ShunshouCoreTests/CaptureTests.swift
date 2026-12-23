import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import ShunshouCore

@Suite struct CaptureTests {
    let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
    let front = CGRect(x: 100, y: 100, width: 300, height: 200), back = CGRect(x: 50, y: 50, width: 700, height: 600)
    var start: CaptureSelection { CaptureSelection(bounds: screen, windows: [front, back]) }

    @Test func pointerPicksTheFrontWindow() {
        var s = start
        s.hover(CGPoint(x: 150, y: 150)); #expect(s.rect == front)
        s.hover(CGPoint(x: 600, y: 500)); #expect(s.rect == back)
        s.hover(CGPoint(x: 990, y: 790)); #expect(s.rect == screen, "空白处选整个屏幕")
        #expect(!s.isSelected)
        s.leave(); #expect(s.rect == nil)
    }

    @Test func clickTakesTheWindowAndDragDrawsABox() {
        var s = start
        s.press(CGPoint(x: 150, y: 150)); s.drag(CGPoint(x: 152, y: 151)); s.release(CGPoint(x: 152, y: 151))
        #expect(s.isSelected && s.rect == front, "手抖两个点仍是单击")
        s = start
        s.press(CGPoint(x: 500, y: 400)); s.drag(CGPoint(x: 300, y: 250)); s.release(CGPoint(x: 300, y: 250))
        #expect(s.isSelected && s.rect == CGRect(x: 300, y: 250, width: 200, height: 150), "往左上拖也行")
        s = start
        s.press(CGPoint(x: 900, y: 100)); s.drag(CGPoint(x: 1200, y: 160), square: true)
        #expect(s.rect == CGRect(x: 900, y: 100, width: 100, height: 100), "正方形不会超出屏幕")
    }

    @Test func selectionCanBeAdjusted() {
        var s = start
        s.press(CGPoint(x: 150, y: 150)); s.release(CGPoint(x: 150, y: 150))
        s.hover(CGPoint(x: 600, y: 500)); #expect(s.rect == front, "选好以后不再跟着指针变")
        #expect(s.handle(at: CGPoint(x: 400, y: 300)) == .bottomRight && s.handle(at: CGPoint(x: 250, y: 100)) == .top && s.handle(at: CGPoint(x: 250, y: 200)) == nil)
        s.press(CGPoint(x: 400, y: 300)); s.drag(CGPoint(x: 450, y: 340)); s.release(CGPoint(x: 450, y: 340))
        #expect(s.rect == CGRect(x: 100, y: 100, width: 350, height: 240))
        s.press(CGPoint(x: 100, y: 200)); s.drag(CGPoint(x: 900, y: 200)); s.release(CGPoint(x: 900, y: 200))
        #expect(s.rect?.width == CaptureSelection.minimum && s.rect?.maxX == 450, "拖过对边不翻面")
        s = start
        s.press(CGPoint(x: 150, y: 150)); s.release(CGPoint(x: 150, y: 150))
        s.press(CGPoint(x: 200, y: 200)); s.drag(CGPoint(x: 0, y: 0)); s.release(.zero)
        #expect(s.rect == CGRect(x: 0, y: 0, width: 300, height: 200), "移动时不出屏幕")
        s.nudge(dx: 1, dy: 10); #expect(s.rect?.origin == CGPoint(x: 1, y: 10))
        s.nudge(dx: 5, dy: 0, resizing: true); #expect(s.rect?.width == 305)
    }

    @Test func drawnSelectionIsNotLostOnceMarked() {
        var s = start
        s.press(CGPoint(x: 150, y: 150)); s.release(CGPoint(x: 150, y: 150))
        s.press(CGPoint(x: 700, y: 600), locked: true); s.drag(CGPoint(x: 800, y: 700)); s.release(CGPoint(x: 800, y: 700))
        #expect(s.rect == front)
        s.press(CGPoint(x: 700, y: 600)); s.drag(CGPoint(x: 800, y: 700)); s.release(CGPoint(x: 800, y: 700))
        #expect(s.rect == CGRect(x: 700, y: 600, width: 100, height: 100), "没有标注时可以重新框")
    }

    @Test func onlyRealWindowsArePickable() {
        let rects = CaptureWindow.pickable([
            .init(frame: screen, layer: 25), .init(frame: screen, layer: 20), .init(frame: CGRect(x: 0, y: 0, width: 1000, height: 30), layer: 24),
            .init(frame: CGRect(x: 300, y: 30, width: 200, height: 300), layer: 101), .init(frame: front, alpha: 0), .init(frame: CGRect(x: 0, y: 0, width: 20, height: 20)),
            .init(frame: CGRect(x: 900, y: 700, width: 400, height: 400)), .init(frame: screen, layer: -2147483603), .init(frame: screen),
        ], in: screen)
        #expect(rects == [CGRect(x: 300, y: 30, width: 200, height: 300), CGRect(x: 900, y: 700, width: 100, height: 100), screen], "菜单能选，超出屏幕的只算看得见的部分，全屏窗口算")
    }

    @Test func marksUndoRedoAndMove() throws {
        var marks = CaptureMarks()
        marks.add(CaptureMark(.rectangle(CGRect(x: 10, y: 10, width: 100, height: 80))))
        marks.add(CaptureMark(.number(marks.nextNumber, CGPoint(x: 200, y: 200))))
        marks.add(CaptureMark(.number(marks.nextNumber, CGPoint(x: 240, y: 200))))
        marks.add(CaptureMark(.arrow(.zero, CGPoint(x: 2, y: 2))))
        #expect(marks.all.count == 3 && marks.nextNumber == 3, "太短的箭头不算")
        #expect(marks.mark(at: CGPoint(x: 60, y: 50)) == nil && marks.mark(at: CGPoint(x: 10, y: 50)) != nil, "空心框只认线")
        let box = try #require(marks.mark(at: CGPoint(x: 10, y: 50)))
        marks.replace(box.moved(by: CGVector(dx: 5, dy: 5)))
        #expect(marks.all[0].shape == .rectangle(CGRect(x: 15, y: 15, width: 100, height: 80)))
        marks.undo(); #expect(marks.all[0] == box)
        marks.redo(); marks.remove(box.id); #expect(marks.all.count == 2 && !marks.canRedo)
        marks.undo(); marks.undo(); marks.undo(); marks.undo(); marks.undo()
        #expect(marks.isEmpty && !marks.canUndo && marks.canRedo)
    }

    @Test func everyShapeCanBeGrabbed() {
        let r = CGRect(x: 0, y: 0, width: 100, height: 60)
        #expect(CaptureMark(.ellipse(r)).contains(CGPoint(x: 50, y: 0)) && !CaptureMark(.ellipse(r)).contains(CGPoint(x: 50, y: 30)) && !CaptureMark(.ellipse(r)).contains(CGPoint(x: 1, y: 1).applying(.init(translationX: -9, y: -9))))
        #expect(CaptureMark(.mosaic(r)).contains(CGPoint(x: 50, y: 58)) && !CaptureMark(.mosaic(r)).contains(CGPoint(x: 50, y: 30)), "马赛克里面还能接着画")
        #expect(CaptureMark(.arrow(.zero, CGPoint(x: 100, y: 0))).contains(CGPoint(x: 50, y: 4)) && !CaptureMark(.arrow(.zero, CGPoint(x: 100, y: 0))).contains(CGPoint(x: 50, y: 20)))
        #expect(CaptureMark(.pen([.zero, CGPoint(x: 10, y: 0), CGPoint(x: 10, y: 50)])).contains(CGPoint(x: 12, y: 30)))
        #expect(CaptureMark(.text("好", CGPoint(x: 20, y: 20), CGSize(width: 30, height: 20))).contains(CGPoint(x: 35, y: 30)))
    }

    @Test func toolbarStaysOnScreen() {
        let bar = CGSize(width: 400, height: 44)
        func place(_ rect: CGRect) -> (CGPoint, Bool) { let p = CaptureLayout.toolbar(bar, extra: 44, for: rect, in: screen); return (p.origin, p.growsDown) }
        #expect(place(CGRect(x: 300, y: 100, width: 500, height: 300)) == (CGPoint(x: 400, y: 408), true))
        #expect(place(CGRect(x: 10, y: 500, width: 60, height: 230)) == (CGPoint(x: 8, y: 448), false), "下面放不下展开后的两排，就到上面")
        #expect(place(screen) == (CGPoint(x: 592, y: 748), false), "整屏时进到里面")
        #expect(CaptureLayout.label(CGSize(width: 80, height: 20), for: screen, in: screen) == CGPoint(x: 6, y: 6))
    }

    @Test func pngKeepsPixelsAndSize() throws {
        let context = try #require(CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try #require(context.makeImage()), png = try #require(ImageCodec.png(image, scale: 2))
        #expect(ImageCodec.pixelSize(of: png) == CGSize(width: 200, height: 100))
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil)), info = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        #expect(((info[kCGImagePropertyDPIWidth] as? Double) ?? 0).rounded() == 144, "两倍屏的截图贴出去不会大一倍")
        #expect(ImageCodec.downscaled(image, maxPixel: 20)?.width == 20)
    }

    @Test func pixelsAreWholeAndInsideTheImage() {
        #expect(CaptureLayout.pixels(CGRect(x: 10.3, y: 0, width: 100.2, height: 50), scale: 2, image: CGSize(width: 2000, height: 1600)) == CGRect(x: 21, y: 0, width: 200, height: 100))
        #expect(CaptureLayout.pixels(CGRect(x: 990, y: 790, width: 10, height: 10), scale: 2, image: CGSize(width: 1998, height: 1600)) == CGRect(x: 1980, y: 1580, width: 18, height: 20))
    }

    @Test func fileNamesNeverOverwrite() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let folder = URL(fileURLWithPath: "/tmp/x"), date = Date(timeIntervalSince1970: 1_798_000_000)
        let first = CaptureFile.url(in: folder, at: date, calendar: calendar) { _ in false }
        #expect(first.lastPathComponent.hasPrefix("截图 20") && first.pathExtension == "png" && !first.lastPathComponent.contains(":"))
        let third = CaptureFile.url(in: folder, at: date, calendar: calendar) { !$0.lastPathComponent.contains(" 3.png") }
        #expect(third.lastPathComponent == first.deletingPathExtension().lastPathComponent + " 3.png")
    }
}

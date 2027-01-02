import AppKit

/// 把普通窗口摆到最前面。捎带平时不算「正在用的应用」，系统可以不理会它要切到前面的请求；
/// 只靠 `NSApp.activate()`，窗口就会开在别的应用后面。
enum Front {
    static func show(_ window: NSWindow) {
        // 上次开在别的桌面，也跟到眼前这个来。
        window.collectionBehavior.insert(.moveToActiveSpace)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        // 没切过来也要看得见。
        window.orderFrontRegardless()
    }
}

/// 开发用：`--check-front`。别的应用在前面时开一个空窗口，看它是不是在所有普通窗口的最上面。不到一秒就收起。
enum FrontCheck {
    static func run() {
        Task {
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 360, height: 200), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.title = "捎带自检"
            window.center()
            let wasActive = NSApp.isActive
            if CommandLine.arguments.contains("old") { NSApp.activate(); window.makeKeyAndOrderFront(nil) } else { Front.show(window) }
            try? await Task.sleep(for: .milliseconds(600))
            let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
            let normal = list.filter { $0[kCGWindowLayer as String] as? Int == 0 }
            let place = normal.firstIndex { $0[kCGWindowNumber as String] as? Int == window.windowNumber }
            print("开窗前在前面：\(wasActive)，现在在前面：\(NSApp.isActive)，窗口排第 \(place.map { $0 + 1 } ?? 0)，共 \(normal.count) 个")
            window.orderOut(nil)
            fflush(stdout)
            exit(place == 0 && !wasActive ? 0 : 1)
        }
    }
}

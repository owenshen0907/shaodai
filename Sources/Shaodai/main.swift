import AppKit

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
// 带开关启动的都是开发用的自检，不碰真实数据。
if !CommandLine.arguments.dropFirst().contains(where: { $0.hasPrefix("--") }) { OldApp.takeOver() }
let controller = AppController()
app.delegate = controller
app.run()

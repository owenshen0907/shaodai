import Foundation
import ShunshouCore

/// 系统扩展的统一入口，负责和访达接上头。
@_silgen_name("NSExtensionMain") private func extensionMain(_ count: Int32, _ arguments: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Int32

// 开发用：`ShunshouFinder --probe <文件夹>`。同一个程序、同一个沙盒，不经过访达，只看能不能问到菜单。
if let index = CommandLine.arguments.firstIndex(of: "--probe"), index + 1 < CommandLine.arguments.count {
    let entries = MenuClient.menu(.init(place: .container, folder: CommandLine.arguments[index + 1], items: []))
    print(NSHomeDirectory().contains("/Containers/") ? "在沙盒里" : "不在沙盒里")
    print(entries?.map { ([$0.title] + $0.children.map { "  " + $0.title }).joined(separator: "\n") }.joined(separator: "\n") ?? "没有问到菜单")
    exit(entries?.isEmpty == false ? 0 : 1)
}
exit(extensionMain(CommandLine.argc, CommandLine.unsafeArgv))

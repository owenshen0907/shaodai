import AppKit
import ShunshouCore

/// 开发用：`<打好包的应用>/Contents/MacOS/Shunshou --check-finder`。
/// 把访达扩展的程序在它自己的沙盒里跑一次，看能不能从这里问到菜单。访达里显不显示要打开扩展后真机看。
enum FinderCheck {
    static func run() {
        let host = FinderMenuHost(settings: AppSettings(), toast: Toast())
        host.start()
        // 平时用的那份顺手开着时，端口在它手里，问到的就是它。
        print(host.isRunning ? "端口：这里开的" : "端口：正在运行的顺手")
        guard let program = Bundle.main.builtInPlugInsURL?.appendingPathComponent("ShunshouFinder.appex/Contents/MacOS/ShunshouFinder"), FileManager.default.isExecutableFile(atPath: program.path) else {
            print("没通过：应用里没有访达扩展")
            fflush(stdout)
            exit(1)
        }
        let process = Process()
        process.executableURL = program
        process.arguments = ["--probe", "/"]
        process.terminationHandler = { finished in
            print(finished.terminationStatus == 0 ? "通过" : "没通过")
            fflush(stdout)
            exit(finished.terminationStatus)
        }
        fflush(stdout)
        do { try process.run() } catch { print("没通过：扩展的程序跑不起来"); exit(1) }
        _ = Unmanaged.passRetained(host)
    }
}

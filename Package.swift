// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Shunshou",
    platforms: [.macOS(.v14)],
    targets: [
        // 纯逻辑：不碰窗口、权限和系统事件，全部可以单测。
        .target(
            name: "ShunshouCore",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .executableTarget(
            name: "Shunshou",
            dependencies: ["ShunshouCore"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        // 访达右键菜单的扩展，打包时放进应用的 PlugIns 里。
        .executableTarget(
            name: "ShunshouFinder",
            dependencies: ["ShunshouCore"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .testTarget(name: "ShunshouCoreTests", dependencies: ["ShunshouCore"]),
        .testTarget(name: "ShunshouTests", dependencies: ["Shunshou", "ShunshouCore"],
                    swiftSettings: [.defaultIsolation(MainActor.self)]),
    ]
)

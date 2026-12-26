// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Shaodai",
    platforms: [.macOS(.v14)],
    targets: [
        // 纯逻辑：不碰窗口、权限和系统事件，全部可以单测。
        .target(
            name: "ShaodaiCore",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .executableTarget(
            name: "Shaodai",
            dependencies: ["ShaodaiCore"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        // 访达右键菜单的扩展，打包时放进应用的 PlugIns 里。
        .executableTarget(
            name: "ShaodaiFinder",
            dependencies: ["ShaodaiCore"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        // 命令行 shaodai，打包时放进应用的 Helpers 里。这里不能就叫 shaodai：磁盘不分大小写，会和应用的程序撞名。
        .executableTarget(name: "ShaodaiCLI", dependencies: ["ShaodaiCore"]),
        .testTarget(name: "ShaodaiCoreTests", dependencies: ["ShaodaiCore"]),
        .testTarget(name: "ShaodaiTests", dependencies: ["Shaodai", "ShaodaiCore"],
                    swiftSettings: [.defaultIsolation(MainActor.self)]),
    ]
)

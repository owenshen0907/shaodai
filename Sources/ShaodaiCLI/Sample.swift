#if DEBUG
import AppKit
import ShaodaiCore

/// 给 `scripts/cli_drill.sh` 用的一份假历史。全是编的，不读真实历史和剪贴板。
enum Sample {
    static func make(in directory: URL) async throws {
        let store = try ClipStore(directory: directory), calendar = Calendar.current
        let today = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: Date())!
        @discardableResult func add(_ items: [[String: Data]], _ app: String?, days: Int = 0, minutes: Int) async throws -> Int64 {
            try await store.save(ClipDraftBuilder.build(items: items, sourceBundleID: app)!, at: calendar.date(byAdding: .day, value: -days, to: today)!.addingTimeInterval(Double(minutes) * 60))
        }
        func text(_ value: String) -> [[String: Data]] { [[PasteType.string: Data(value.utf8)]] }
        func files(_ paths: [String]) -> [[String: Data]] { paths.map { [PasteType.fileURL: URL(fileURLWithPath: $0).dataRepresentation] } }

        let pinned = try await add(text("〒150-0002 東京都渋谷区渋谷2丁目"), "com.apple.Notes", days: 9, minutes: 0)
        try await store.setPinned(true, id: pinned)
        try await add([[PasteType.png: picture(1800, 1200, detailed: true)]], "com.apple.Safari", days: 3, minutes: 5)
        _ = try await store.reduceImages(RetentionPolicy(originalImageDays: 1))
        try await add(text("评审结论：先做本机版，跨设备放到下一期"), "com.apple.Notes", minutes: 0)
        try await add(text("https://www.swift.org/documentation/"), "com.apple.Safari", minutes: 12)
        try await add([[PasteType.png: picture(800, 600)]], "com.apple.Preview", minutes: 20)
        try await add(files(["/Users/sample/客户资料/会议纪要-12月.pdf", "/Users/sample/客户资料/首页草图.png"]), "com.apple.finder", minutes: 31)
        try await add(text(String(repeating: "划词工具的难点不在弹窗，而在于稳定地拿到选中的文字。", count: 9000)), "com.apple.Safari", minutes: 40)
        // 下面这些一条都不该给出去。
        try await add(text("sk-ant-" + String(repeating: "aB3dE5fG7h", count: 5)), "com.apple.Terminal", minutes: 41)
        try await add(text("您的验证码为 482913，5 分钟内有效"), "com.apple.MobileSMS", minutes: 42)
        try await add(text("卡号 4111 1111 1111 1111"), "com.apple.Notes", minutes: 43)
        try await add(text("公司群里的一句普通的话"), "com.example.workchat", minutes: 44)
        try await add(text("先在公司群里复制，又在备忘录里复制了一次"), "com.example.workchat", minutes: 45)
        try await add(text("先在公司群里复制，又在备忘录里复制了一次"), "com.apple.Notes", minutes: 46)
        try await add([[PasteType.png: picture(640, 480)]], "com.example.workchat", minutes: 47)
        try await add(text("一句看不出是密码的话"), "com.apple.Passwords", minutes: 48)

        let settings: [String: Any] = [ShareSettings.enabledKey: true, ShareSettings.blockedKey: ["com.example.workchat"]]
        try PropertyListSerialization.data(fromPropertyList: settings, format: .xml, options: 0).write(to: directory.appendingPathComponent("settings.plist"))
    }

    private static func picture(_ width: Int, _ height: Int, detailed: Bool = false) -> Data {
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        for step in 0..<(detailed ? 4000 : 6) {
            NSColor(hue: Double(step % 37) / 37, saturation: 0.6, brightness: 0.9, alpha: 1).setFill()
            CGRect(x: step == 0 ? 0 : (step * 131) % width, y: step == 0 ? 0 : (step * 89) % height, width: step == 0 ? width : 60, height: step == 0 ? height : 40).fill()
        }
        if detailed, let pixels = bitmap.bitmapData {
            // 加点噪点，像照片一样压不小，过期后才会换成缩影。
            var state: UInt32 = 7
            for index in 0..<bitmap.bytesPerRow * height where index % 4 != 3 {
                state = state &* 1_664_525 &+ 1_013_904_223
                pixels[index] = UInt8(max(0, Int(pixels[index]) - Int(state >> 27)))
            }
        }
        return bitmap.representation(using: .png, properties: [:])!
    }
}
#endif

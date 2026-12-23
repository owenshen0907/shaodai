import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 访达的右键菜单。扩展跑在沙盒里，只管把菜单摆出来、把点了哪一项传回来；
/// 摆什么、怎么做都由顺手决定，两边隔着一个系统消息端口说话。
public enum FinderBridge {
    public static let portName = "com.owen.shunshou.finder.menu"
    public static let menu: Int32 = 1, pick: Int32 = 2
    /// 一次选中几千个文件时，路径会很长。超过就不接。
    public static let maxBytes = 4 << 20

    public struct Request: Codable, Equatable, Sendable {
        public enum Place: String, Codable, Sendable { case items, container, sidebar }
        public var place: Place
        /// 右键所在的文件夹。
        public var folder: String?
        /// 选中的文件和文件夹。点在空白处时是空的。
        public var items: [String]
        /// 点了哪一项；问菜单时没有。
        public var picked: String?

        public init(place: Place, folder: String?, items: [String], picked: String? = nil) {
            self.place = place
            self.folder = folder
            self.items = items
            self.picked = picked
        }

        /// 只认完整路径，别的一概不理。
        public var isValid: Bool { ([folder].compactMap { $0 } + items).allSatisfy { $0.hasPrefix("/") && !$0.contains("\0") } }
        /// 菜单作用的对象：选中的那些，没选就是所在的文件夹。
        public var targets: [String] { place == .items ? items : [folder].compactMap { $0 } }
    }

    public struct Entry: Codable, Equatable, Sendable {
        public var id: String
        public var title: String
        public var symbol: String
        public var children: [Entry]
        public init(_ id: String, _ title: String, _ symbol: String, children: [Entry] = []) {
            self.id = id
            self.title = title
            self.symbol = symbol
            self.children = children
        }
    }
}

/// 能新建的文件。
public enum NewFileKind: String, CaseIterable, Sendable {
    case txt, md, docx, xlsx, pptx
    public var title: String {
        switch self {
        case .txt: "文本文件"
        case .md: "Markdown"
        case .docx: "Word 文档"
        case .xlsx: "Excel 表格"
        case .pptx: "PPT 演示文稿"
        }
    }
    public var symbol: String {
        switch self {
        case .txt: "doc.plaintext"
        case .md: "text.document"
        case .docx: "doc.richtext"
        case .xlsx: "tablecells"
        case .pptx: "rectangle.on.rectangle"
        }
    }
    /// 空的也能打开；后三种得有一份空白的底子。
    public var needsTemplate: Bool { ![.txt, .md].contains(self) }
}

public enum FreeName {
    /// 不覆盖已有的文件：有重名就在后面加数字，和访达一样从 2 开始。
    public static func url(in folder: URL, name: String, type: String, exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> URL {
        for number in 1... {
            let url = folder.appendingPathComponent((number == 1 ? name : "\(name) \(number)") + "." + type)
            if !exists(url) { return url }
        }
        fatalError()
    }
}

/// 「在这里打开」里的一个应用。
public struct FinderOpener: Equatable, Sendable, Identifiable {
    public enum Kind: Equatable, Sendable {
        /// 终端只收文件夹；编辑器文件和文件夹都收。
        case terminal, editor
        /// 编程助手，用动作库里的链接带上文件夹。
        case assistant
    }
    public var id: String
    public var title: String
    public var kind: Kind
    public init(_ id: String, _ title: String, _ kind: Kind) {
        self.id = id
        self.title = title
        self.kind = kind
    }

    public var symbol: String {
        switch kind {
        case .terminal: "terminal"
        case .editor: "chevron.left.forwardslash.chevron.right"
        case .assistant: "sparkles"
        }
    }

    /// 认得的应用。没装的不摆出来。
    public static let known: [FinderOpener] = [
        .init("com.apple.Terminal", "终端", .terminal), .init("com.googlecode.iterm2", "iTerm", .terminal), .init("com.mitchellh.ghostty", "Ghostty", .terminal),
        .init("dev.warp.Warp-Stable", "Warp", .terminal), .init("com.github.wez.wezterm", "WezTerm", .terminal),
        .init("com.microsoft.VSCode", "VS Code", .editor), .init("com.todesktop.230313mzl4w4u92", "Cursor", .editor), .init("com.exafunction.windsurf", "Windsurf", .editor),
        .init("dev.zed.Zed", "Zed", .editor), .init("com.sublimetext.4", "Sublime Text", .editor),
        .init("claude-code", "Claude Code", .assistant), .init("claude-code-terminal", "Claude 终端版", .assistant), .init("codex", "Codex", .assistant),
    ]
}

public struct FinderMenu: Equatable, Sendable {
    /// 设置里能单独关掉的几块。
    public enum Feature: String, CaseIterable, Sendable {
        case newFile, open, path, image, hidden, system
        public var title: String {
            switch self {
            case .newFile: "新建文件"
            case .open: "在这里打开"
            case .path: "拷贝路径和文件名"
            case .image: "处理图片"
            case .hidden: "显示或隐藏隐藏文件"
            case .system: "系统"
            }
        }
        public var detail: String {
            switch self {
            case .newFile: "空白处右键：文本、Markdown、Word、Excel、PPT"
            case .open: "用终端、编辑器或编程助手打开这个文件夹"
            case .path: "选中几个就一行一个"
            case .image: "选中图片时：认出文字、转 JPG 或 PNG、缩小一半，原图不动"
            case .hidden: "和按 ⇧⌘. 一样"
            case .system: "空白处或桌面上右键：锁屏、熄屏、睡眠、保持唤醒、切换深浅色"
            }
        }
        public var symbol: String {
            switch self {
            case .newFile: "doc.badge.plus"
            case .open: "arrow.up.forward.app"
            case .path: "link"
            case .image: "photo"
            case .hidden: "eye"
            case .system: "power"
            }
        }
    }

    public var features: Set<Feature>
    public var openers: [FinderOpener]
    public init(features: Set<Feature> = Set(Feature.allCases), openers: [FinderOpener] = []) {
        self.features = features
        self.openers = openers
    }

    /// 没有 GIF：动图转完只剩一帧。
    static let imageTypes: Set<String> = ["png", "jpg", "jpeg", "heic", "heif", "tiff", "tif", "bmp", "webp"]
    static let system: [SystemAction] = [.lock, .displaySleep, .sleep, .keepAwake, .appearance]

    public static func isImage(_ path: String) -> Bool { imageTypes.contains((path as NSString).pathExtension.lowercased()) }

    /// 只摆用得上的，最多四五项，不把访达原来的菜单挤得太长。
    public func entries(for request: FinderBridge.Request) -> [FinderBridge.Entry] {
        guard request.isValid, !request.targets.isEmpty else { return [] }
        var entries: [FinderBridge.Entry] = []
        let isBlank = request.place == .container
        if isBlank, features.contains(.newFile) {
            entries.append(.init("new", Feature.newFile.title, Feature.newFile.symbol, children: NewFileKind.allCases.map { .init("new:\($0.rawValue)", $0.title, $0.symbol) }))
        }
        if features.contains(.open), !openers.isEmpty {
            let title = request.place == .items ? "用别的应用打开" : Feature.open.title
            if openers.count == 1, let only = openers.first { entries.append(.init("open:\(only.id)", "在 \(only.title) 里打开", only.symbol)) }
            else { entries.append(.init("open", title, Feature.open.symbol, children: openers.map { .init("open:\($0.id)", $0.title, $0.symbol) })) }
        }
        if features.contains(.path) {
            entries.append(.init("path", request.targets.count > 1 ? "拷贝 \(request.targets.count) 个路径" : "拷贝路径", "link"))
            if request.place == .items { entries.append(.init("name", "拷贝文件名", "tag")) }
        }
        if request.place == .items, features.contains(.image), request.items.allSatisfy(Self.isImage) {
            entries.append(.init("image", Feature.image.title, Feature.image.symbol, children: [
                .init("image:text", "认出文字并拷贝", "text.viewfinder"), .init("image:jpg", "转成 JPG", "photo"), .init("image:png", "转成 PNG", "photo"), .init("image:half", "缩小一半", "arrow.down.right.and.arrow.up.left"),
            ]))
        }
        if isBlank, features.contains(.hidden) { entries.append(.init("hidden", Feature.hidden.title, Feature.hidden.symbol)) }
        if isBlank, features.contains(.system) {
            entries.append(.init("system", Feature.system.title, Feature.system.symbol, children: Self.system.map { .init("system:\($0.rawValue)", $0.title, $0.symbol) }))
        }
        return entries
    }

    /// 传回来的编号是不是这次真的摆出来过的。
    public func allows(_ request: FinderBridge.Request) -> Bool {
        guard let picked = request.picked else { return false }
        return entries(for: request).contains { $0.children.isEmpty ? $0.id == picked : $0.children.contains { $0.id == picked } }
    }
}

/// 右键处理图片：另存一份，原图不动。
public enum ImageFile {
    public enum Job: String, CaseIterable, Sendable { case jpg, png, half }

    /// 新文件的名字（不带扩展名）、扩展名和内容。认不出的图片返回 nil。
    public static func run(_ job: Job, on file: URL) -> (name: String, type: String, data: Data)? {
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe), let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        let type: UTType = switch job {
        case .jpg: .jpeg
        case .png: .png
        // 缩小时尽量保持原来的格式；系统写不出来的（WebP）换成 PNG。
        case .half: [UTType.jpeg, .png, .heic, .tiff].first { $0.identifier == CGImageSourceGetType(source) as String? } ?? .png
        }
        guard let result = job == .half ? ImageCodec.downscaled(image, maxPixel: max(1, max(image.width, image.height) / 2)) : image else { return nil }
        // 手机拍的照片靠方向标记摆正，丢了就横过来；拍摄地点这类信息不带过去。
        var properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.9]
        properties[kCGImagePropertyOrientation] = info[kCGImagePropertyOrientation]
        if job != .half {
            properties[kCGImagePropertyDPIWidth] = info[kCGImagePropertyDPIWidth]
            properties[kCGImagePropertyDPIHeight] = info[kCGImagePropertyDPIHeight]
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, result, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        let name = file.deletingPathExtension().lastPathComponent
        return (job == .half ? "\(name) 缩小" : name, type == .jpeg ? "jpg" : type.preferredFilenameExtension ?? "png", output as Data)
    }
}

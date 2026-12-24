import AppKit
import ApplicationServices

/// 所有辅助功能调用都在这里串行执行，不占主线程；目标应用卡住时最多等 `timeout`。
///
/// 取词顺序与 Text Marker 兜底改写自 SelectedTextKit（MIT，© 2024 tisfeng）。
/// 与原库的区别：不记录选中内容、不调系统音量、只读指定进程、每次调用都有超时。
actor AXReader {
    struct Snapshot: Sendable {
        var text: String?
        var isEditable = false
        /// 密码框：不取词，也不走任何兜底。
        var isSecure = false
        /// 原生输入框明确表示「没有选中」，不需要再去试复制。
        var isDefinitelyEmpty = false
        /// 网页所在的网站，只有域名（和端口）。
        var host: String?
    }

    enum CopyResult: Sendable { case pressed, disabled, missing }

    private static let timeout: Float = 0.3
    private static let nativeTextRoles: Set<String> = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole]

    private var copyItems: [pid_t: AXUIElement] = [:]
    private var awakened: Set<pid_t> = []

    /// Electron / Chromium 默认不建辅助功能树，先请它打开，之后的取词就能走正路。
    func awaken(pid: pid_t) {
        guard awakened.insert(pid).inserted else { return }
        AXUIElementSetAttributeValue(application(pid), "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }

    /// 刚拿到授权时调用：之前的尝试都没有生效。
    func reset() {
        copyItems = [:]
        awakened = []
    }

    func forget(pid: pid_t) {
        copyItems[pid] = nil
        awakened.remove(pid)
    }

    func snapshot(pid: pid_t, isWebBased: Bool) -> Snapshot {
        var result = Snapshot()
        guard let focused: AXUIElement = element(application(pid), kAXFocusedUIElementAttribute) else { return result }
        AXUIElementSetMessagingTimeout(focused, Self.timeout)

        let role: String? = value(focused, kAXRoleAttribute)
        if value(focused, kAXSubroleAttribute) == (kAXSecureTextFieldSubrole as String) {
            result.isSecure = true
            return result
        }
        var settable: DarwinBoolean = false
        if AXUIElementIsAttributeSettable(focused, kAXSelectedTextAttribute as CFString, &settable) == .success, settable.boolValue {
            result.isEditable = true
        } else if let role, Self.nativeTextRoles.contains(role),
                  AXUIElementIsAttributeSettable(focused, kAXValueAttribute as CFString, &settable) == .success {
            result.isEditable = settable.boolValue
        }

        if isWebBased { result.host = host(of: focused) }

        let direct: String? = value(focused, kAXSelectedTextAttribute)
        if let direct, !direct.isEmpty {
            result.text = direct
        } else if let marked = markedText(focused), !marked.isEmpty {
            result.text = marked
        } else if direct != nil, !isWebBased, let role, Self.nativeTextRoles.contains(role) {
            result.isDefinitelyEmpty = true
        }
        return result
    }

    /// 直接按应用菜单里的「拷贝」。没选中内容时菜单项是灰的，不会像模拟 ⌘C 那样误触发或响提示音。
    func pressCopyMenu(pid: pid_t) -> CopyResult {
        guard let item = copyItems[pid] ?? findCopyItem(pid) else { return .missing }
        copyItems[pid] = item
        guard let enabled: Bool = value(item, kAXEnabledAttribute) else {
            copyItems[pid] = nil
            return .missing
        }
        guard enabled else { return .disabled }
        return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success ? .pressed : .missing
    }

    /// 按快捷键 ⌘C 认菜单项，不依赖界面语言。「编辑」一般是第 4 个菜单，从那里往两边找。
    private func findCopyItem(_ pid: pid_t) -> AXUIElement? {
        guard let bar: AXUIElement = element(application(pid), kAXMenuBarAttribute) else { return nil }
        let menus = children(bar)
        for index in [3, 2, 4, 1, 5] where index < menus.count {
            for menu in children(menus[index]) {
                for item in children(menu) {
                    guard (value(item, kAXMenuItemCmdCharAttribute) as String?)?.uppercased() == "C",
                          (value(item, kAXMenuItemCmdModifiersAttribute) as Int?) == 0 else { continue }
                    return item
                }
            }
        }
        return nil
    }

    /// 从焦点一路往上找最外层的网页区；嵌在里面的框架不算，用户看到的网站是外面那个。
    private func host(of focused: AXUIElement) -> String? {
        var current = focused, found: URL?
        for _ in 0..<60 {
            let role: String? = value(current, kAXRoleAttribute)
            if role == "AXWebArea", let url: URL = value(current, kAXURLAttribute) { found = url }
            if role == kAXWindowRole {
                if found == nil { found = (value(current, kAXDocumentAttribute) as String?).flatMap(URL.init) }
                break
            }
            guard let parent = element(current, kAXParentAttribute) else { break }
            AXUIElementSetMessagingTimeout(parent, Self.timeout)
            current = parent
        }
        guard let found, ["http", "https"].contains(found.scheme), let host = found.host() else { return nil }
        return found.port.map { "\(host):\($0)" } ?? host
    }

    private func markedText(_ element: AXUIElement) -> String? {
        var range: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, "AXSelectedTextMarkerRange" as CFString, &range) == .success, let range else { return nil }
        var text: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, "AXStringForTextMarkerRange" as CFString, range, &text) == .success else { return nil }
        return text as? String
    }

    private func application(_ pid: pid_t) -> AXUIElement {
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, Self.timeout)
        return element
    }

    private func value<T>(_ element: AXUIElement, _ attribute: String) -> T? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &result) == .success else { return nil }
        return result as? T
    }

    private func element(_ parent: AXUIElement, _ attribute: String) -> AXUIElement? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(parent, attribute as CFString, &result) == .success,
              let result, CFGetTypeID(result) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(result, to: AXUIElement.self)
    }

    private func children(_ element: AXUIElement) -> [AXUIElement] { value(element, kAXChildrenAttribute) ?? [] }
}

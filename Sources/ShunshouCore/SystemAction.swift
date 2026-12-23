import Foundation

/// 对这台电脑做的事，跟选中的内容无关。动作库里的 `template` 就是它的名字。
public enum SystemAction: String, CaseIterable, Codable, Sendable {
    case lock, displaySleep, sleep, screenSaver, keepAwake
    case appearance, showDesktop, mute, muteMicrophone, pickColor, eject

    public var id: String { "system-\(rawValue)" }

    public var title: String {
        switch self {
        case .lock: "锁屏"
        case .displaySleep: "熄屏"
        case .sleep: "睡眠"
        case .screenSaver: "屏幕保护"
        case .keepAwake: "保持唤醒"
        case .appearance: "切换深浅色"
        case .showDesktop: "显示桌面"
        case .mute: "静音"
        case .muteMicrophone: "麦克风静音"
        case .pickColor: "取色"
        case .eject: "推出磁盘"
        }
    }

    public var symbol: String {
        switch self {
        case .lock: "lock"
        case .displaySleep: "display"
        case .sleep: "moon.zzz"
        case .screenSaver: "sparkles.tv"
        case .keepAwake: "cup.and.saucer"
        case .appearance: "circle.lefthalf.filled"
        case .showDesktop: "menubar.dock.rectangle"
        case .mute: "speaker.slash"
        case .muteMicrophone: "mic.slash"
        case .pickColor: "eyedropper"
        case .eject: "eject"
        }
    }

    public var detail: String {
        switch self {
        case .lock: "立即锁定，回来要输密码或指纹"
        case .displaySleep: "只关显示器，电脑照常跑"
        case .sleep: "整台电脑睡下"
        case .screenSaver: "打开系统的屏幕保护"
        case .keepAwake: "不会自己熄屏和睡眠，再点一次关掉"
        case .appearance: "整个系统在浅色和深色之间换"
        case .showDesktop: "把窗口都让开，再点一次回来"
        case .mute: "扬声器静音，再点一次恢复"
        case .muteMicrophone: "所有应用都听不到你，再点一次恢复"
        case .pickColor: "吸屏幕上任意一点的颜色，复制成 #RRGGBB"
        case .eject: "推出移动硬盘、U 盘和打开着的安装盘"
        }
    }

    /// 会打断手上的事。指针推到屏幕角上时多等一会儿，并让人看见，来得及移开。
    public var isDisruptive: Bool { [.lock, .displaySleep, .sleep, .screenSaver].contains(self) }
    /// 手一动屏幕就又亮了，所以要等手离开再做。
    public var waitsForStillness: Bool { [.displaySleep, .sleep, .screenSaver].contains(self) }
}

extension ActionItem {
    public var system: SystemAction? { kind == .system ? SystemAction(rawValue: template) : nil }

    init(_ action: SystemAction) { self.init(id: action.id, title: action.title, symbol: action.symbol, kind: .system, template: action.rawValue) }
}

import AppKit
import CoreAudio
import IOKit.pwr_mgt
import ShunshouCore

/// 锁屏、睡眠、静音这些对整台电脑做的事。
/// 锁屏和切换深浅色没有公开接口，用的是系统自己在用的那两个函数；取不到时各有退路或如实说做不了。
@Observable
final class SystemControl {
    enum Outcome: Equatable {
        case done(String?), failed(String)
    }

    /// 正在保持唤醒，到什么时候为止；nil 是一直。
    private(set) var isAwake = false
    private(set) var awakeUntil: Date?
    @ObservationIgnored private var assertion = IOPMAssertionID(0)
    @ObservationIgnored private var awakeTimer: Task<Void, Never>?
    @ObservationIgnored private var sampler: NSColorSampler?
    /// 有的麦克风没有静音开关，只能把音量拧到 0，恢复时要知道原来多大。
    @ObservationIgnored private var microphoneVolume: [AudioObjectID: Float32] = [:]

    func perform(_ action: SystemAction) async -> Outcome {
        if action.waitsForStillness { await Self.waitForStillness() }
        switch action {
        case .lock: return await lock()
        case .displaySleep: return Self.run("/usr/bin/pmset", ["displaysleepnow"]) ? .done(nil) : .failed("没有关掉显示器")
        case .sleep:
            let port = IOPMFindPowerManagement(mach_port_t(MACH_PORT_NULL))
            defer { IOServiceClose(port) }
            return port != 0 && IOPMSleepSystem(port) == kIOReturnSuccess ? .done(nil) : .failed("系统没有让电脑睡眠")
        case .screenSaver:
            return await Self.open("/System/Library/CoreServices/ScreenSaverEngine.app") ? .done(nil) : .failed("没有打开屏幕保护")
        case .keepAwake:
            guard !isAwake else { stopAwake(); return .done("不再保持唤醒") }
            return keepAwake() ? .done("保持唤醒：不会自己熄屏和睡眠。合上盖子还是会睡") : .failed("系统没有答应保持唤醒")
        case .appearance: return Self.toggleAppearance() ? .done(nil) : .failed("这个版本的系统上切换不了深浅色")
        case .showDesktop: return await Self.open("/System/Applications/Mission Control.app", arguments: ["1"]) ? .done(nil) : .failed("没有显示桌面")
        case .mute: return toggleMute(input: false)
        case .muteMicrophone: return toggleMute(input: true)
        case .pickColor: return await pickColor()
        case .eject: return await Self.eject()
        }
    }

    // MARK: 锁屏

    /// 解锁前什么都不该再触发。
    static var isLocked: Bool { (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false }

    private static let lockNow: (@convention(c) () -> Int32)? = function("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", "SACLockScreenImmediate")

    static var canLockDirectly: Bool { lockNow != nil }

    private func lock() async -> Outcome {
        _ = Self.lockNow?()
        if await Self.becomesLocked() { return .done(nil) }
        // 函数没起作用，就替用户按一次系统的「锁定屏幕」。
        Keyboard.send(KeyCombo(12, [.control, .command]))
        return await Self.becomesLocked() ? .done(nil) : .failed("没有锁上，请按 ⌃⌘Q")
    }

    private static func becomesLocked() async -> Bool {
        for _ in 0..<15 {
            if isLocked { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return isLocked
    }

    /// 鼠标还在动、按键还没松开就熄屏，屏幕马上又亮。等半秒没动静，最多等三秒。
    private static func waitForStillness() async {
        guard let any = CGEventType(rawValue: ~0) else { return }
        for _ in 0..<30 where CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any) < 0.5 { try? await Task.sleep(for: .milliseconds(100)) }
    }

    // MARK: 保持唤醒

    @discardableResult
    func keepAwake(for seconds: TimeInterval? = nil) -> Bool {
        stopAwake()
        let reason = "顺手：保持唤醒" as CFString
        guard IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), reason, &assertion) == kIOReturnSuccess else { return false }
        isAwake = true
        guard let seconds else { return true }
        awakeUntil = Date(timeIntervalSinceNow: seconds)
        awakeTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.stopAwake() }
        }
        return true
    }

    func stopAwake() {
        awakeTimer?.cancel()
        awakeTimer = nil
        awakeUntil = nil
        guard isAwake else { return }
        IOPMAssertionRelease(assertion)
        isAwake = false
    }

    // MARK: 深浅色

    private static let skyLight = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
    private static let readDark: (@convention(c) () -> Bool)? = function(skyLight, "SLSGetAppearanceThemeLegacy")
    private static let writeDark: (@convention(c) (Bool) -> Void)? = function(skyLight, "SLSSetAppearanceThemeLegacy")

    private static func toggleAppearance() -> Bool {
        guard let readDark, let writeDark else { return false }
        let before = readDark()
        writeDark(!before)
        return readDark() != before
    }

    private static func function<Function>(_ library: String, _ name: String) -> Function? {
        guard let handle = dlopen(library, RTLD_LAZY), let symbol = dlsym(handle, name) else { return nil }
        return unsafeBitCast(symbol, to: Function.self)
    }

    // MARK: 声音

    private func toggleMute(input: Bool) -> Outcome {
        let name = input ? "麦克风" : "扬声器"
        guard let device = AudioDevice.standard(input: input) else { return .failed("没有找到\(name)") }
        if let isMuted = device.isMuted, device.setMuted(!isMuted) { return .done("\(name)已\(isMuted ? "恢复" : "静音")") }
        guard let volume = device.volume else { return .failed("这个\(name)不能用软件静音") }
        let restored = microphoneVolume[device.id] ?? 0.7
        if volume > 0 { microphoneVolume[device.id] = volume }
        return device.setVolume(volume > 0 ? 0 : restored) ? .done("\(name)已\(volume > 0 ? "静音" : "恢复")") : .failed("这个\(name)不能用软件静音")
    }

    /// 小面板上要不要点亮那一格。
    func isOn(_ action: SystemAction) -> Bool {
        switch action {
        case .keepAwake: isAwake
        case .mute: Self.isSilent(input: false)
        case .muteMicrophone: Self.isSilent(input: true)
        default: false
        }
    }

    private static func isSilent(input: Bool) -> Bool {
        guard let device = AudioDevice.standard(input: input) else { return false }
        return device.isMuted == true || device.volume == 0
    }

    // MARK: 取色、推出

    private func pickColor() async -> Outcome {
        let sampler = NSColorSampler()
        self.sampler = sampler
        let color = await sampler.sample()
        self.sampler = nil
        guard let hex = color.flatMap(Self.hex) else { return .done(nil) }
        ClipboardWriter.write(text: hex)
        return .done("已复制 \(hex)")
    }

    static func hex(_ color: NSColor) -> String? {
        guard let color = color.usingColorSpace(.sRGB) else { return nil }
        return "#" + [color.redComponent, color.greenComponent, color.blueComponent].map { String(format: "%02X", Int((min(max($0, 0), 1) * 255).rounded())) }.joined()
    }

    @concurrent private static func eject() async -> Outcome {
        let volumes = removable()
        guard !volumes.isEmpty else { return .done("没有可以推出的磁盘") }
        for (url, _) in volumes { try? NSWorkspace.shared.unmountAndEjectDevice(at: url) }
        // 一块硬盘有几个分区时，推出一个会带走其余的，所以只看最后还剩哪些。
        let left = Set(removable().map(\.0.path)), stuck = volumes.filter { left.contains($0.0.path) }
        return stuck.isEmpty ? .done("已推出 \(volumes.map(\.1).joined(separator: "、"))") : .failed("「\(stuck.map(\.1).joined(separator: "、"))」正在使用，没有推出")
    }

    /// 移动硬盘、U 盘、打开着的安装盘。网络盘不动。
    nonisolated static func removable() -> [(URL, String)] {
        let keys: [URLResourceKey] = [.volumeIsEjectableKey, .volumeIsRemovableKey, .volumeIsInternalKey, .volumeIsLocalKey, .volumeIsRootFileSystemKey, .volumeNameKey]
        return (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: .skipHiddenVolumes) ?? []).compactMap { url in
            guard let info = try? url.resourceValues(forKeys: Set(keys)), info.volumeIsRootFileSystem != true, info.volumeIsLocal == true,
                  info.volumeIsEjectable == true || info.volumeIsRemovable == true || info.volumeIsInternal == false else { return nil }
            return (url, info.volumeName ?? url.lastPathComponent)
        }
    }

    // MARK: 工具

    private static func open(_ path: String, arguments: [String] = []) async -> Bool {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.arguments = arguments
        return (try? await NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: configuration)) != nil
    }

    private static func run(_ tool: String, _ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}

/// 系统现在用的扬声器或麦克风。
struct AudioDevice {
    let id: AudioObjectID
    let isInput: Bool

    static func standard(input: Bool) -> AudioDevice? {
        var address = AudioObjectPropertyAddress(mSelector: input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id = AudioObjectID(kAudioObjectUnknown), size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr, id != kAudioObjectUnknown else { return nil }
        return AudioDevice(id: id, isInput: input)
    }

    var isMuted: Bool? { read(kAudioDevicePropertyMute, UInt32(0)).map { $0 != 0 } }
    func setMuted(_ on: Bool) -> Bool { write(kAudioDevicePropertyMute, UInt32(on ? 1 : 0)) }
    var volume: Float32? { read(kAudioDevicePropertyVolumeScalar, Float32(0)) }
    func setVolume(_ value: Float32) -> Bool { write(kAudioDevicePropertyVolumeScalar, value) }

    private func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: isInput ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    }

    private func read<Value: BitwiseCopyable>(_ selector: AudioObjectPropertySelector, _ initial: Value) -> Value? {
        var address = address(selector), value = initial, size = UInt32(MemoryLayout<Value>.size)
        guard AudioObjectHasProperty(id, &address), AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private func write<Value: BitwiseCopyable>(_ selector: AudioObjectPropertySelector, _ value: Value) -> Bool {
        var address = address(selector), value = value, settable: DarwinBoolean = false
        guard AudioObjectHasProperty(id, &address), AudioObjectIsPropertySettable(id, &address, &settable) == noErr, settable.boolValue else { return false }
        return AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<Value>.size), &value) == noErr
    }
}

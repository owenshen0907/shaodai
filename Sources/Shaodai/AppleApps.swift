import AppKit
import EventKit
import ShaodaiCore

/// 写进系统自带的日历、提醒事项、备忘录，以及运行快捷指令。
/// 都只在用户点了动作之后才去要授权，用完就放掉连接。
enum AppleApps {
    enum Failure: LocalizedError {
        case denied(String, pane: String), message(String)
        var errorDescription: String? {
            switch self {
            case .denied(let name, _): "还没有允许「捎带」写入\(name)"
            case .message(let text): text
            }
        }
    }

    /// 日历只申请「仅添加」，读不到已有的日程。
    static func addEvent(_ draft: EventDraft, allDay: Bool) async throws {
        let store = EKEventStore()
        guard try await access({ store.requestWriteOnlyAccessToEvents(completion: $0) }) else { throw Failure.denied("日历", pane: "Privacy_Calendars") }
        guard let calendar = store.defaultCalendarForNewEvents, let start = draft.start else { throw Failure.message("系统日历里没有可以写入的日历") }
        let event = EKEvent(eventStore: store)
        event.title = draft.title
        event.notes = draft.notes == draft.title ? nil : draft.notes
        event.isAllDay = allDay
        event.startDate = start
        event.endDate = allDay ? start : start.addingTimeInterval(draft.duration)
        event.calendar = calendar
        try store.save(event, span: .thisEvent)
    }

    static func addReminder(_ draft: EventDraft, allDay: Bool) async throws {
        let store = EKEventStore()
        guard try await access({ store.requestFullAccessToReminders(completion: $0) }) else { throw Failure.denied("提醒事项", pane: "Privacy_Reminders") }
        guard let calendar = store.defaultCalendarForNewReminders() else { throw Failure.message("提醒事项里没有可以写入的列表") }
        let reminder = EKReminder(eventStore: store)
        reminder.title = draft.title
        reminder.notes = draft.notes == draft.title ? nil : draft.notes
        reminder.calendar = calendar
        if let start = draft.start {
            let parts: Set<Calendar.Component> = allDay ? [.year, .month, .day] : [.year, .month, .day, .hour, .minute]
            reminder.dueDateComponents = Calendar.current.dateComponents(parts, from: start)
            if !allDay { reminder.addAlarm(EKAlarm(absoluteDate: start)) }
        }
        try store.save(reminder, commit: true)
    }

    /// 授过权才能不问就写；第一次要先弹系统的授权框。
    static func isAuthorised(for kind: EKEntityType) -> Bool {
        let status = EKEventStore.authorizationStatus(for: kind)
        return status == .fullAccess || kind == .event && status == .writeOnly
    }

    /// 借系统自带的「服务」新建，不用授权，也不产生文件。对方没有响应时返回 false。
    static func newDocument(_ text: String) -> Bool { perform("New TextEdit Window Containing Selection", with: text) }
    static func newSticky(_ text: String) -> Bool { perform("Make Sticky", with: text) }

    private static func perform(_ service: String, with text: String) -> Bool {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.declareTypes([.string], owner: nil)
        pasteboard.setString(text, forType: .string)
        return NSPerformService(service, pasteboard)
    }

    private static func access(_ request: (@escaping @Sendable (Bool, (any Error)?) -> Void) -> Void) async throws -> Bool {
        try await withCheckedThrowingContinuation { done in
            request { granted, error in
                if let error { done.resume(throwing: error) } else { done.resume(returning: granted) }
            }
        }
    }

    /// 备忘录没有公开的写入接口，用它自带的脚本命令新建。内容作为参数传，不拼进脚本。
    static func addNote(_ text: String) async throws {
        let id = "com.apple.Notes"
        if NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { throw Failure.message("没有找到备忘录") }
            let options = NSWorkspace.OpenConfiguration()
            options.activates = false
            options.addsToRecentItems = false
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: options)
        }
        let html = NoteFormatter.html(from: text)
        // 等对方回应可能要几秒，不能占着主线程。
        let status = await Task.detached { sendNote(html, to: id) }.value
        switch status {
        case noErr: return
        case OSStatus(errAEEventNotPermitted), OSStatus(errAEEventWouldRequireUserConsent): throw Failure.denied("备忘录", pane: "Privacy_Automation")
        default: throw Failure.message("备忘录没有接受这条内容（\(status)）")
        }
    }

    nonisolated private static func sendNote(_ html: String, to id: String) -> OSStatus {
        func code(_ text: String) -> OSType { text.utf8.reduce(0) { $0 << 8 | OSType($1) } }
        let target = NSAppleEventDescriptor(bundleIdentifier: id)
        // 第一次会由系统询问用户。
        if let address = target.aeDesc {
            let permission = AEDeterminePermissionToAutomateTarget(address, typeWildCard, typeWildCard, true)
            guard permission == noErr else { return permission }
        }
        let event = NSAppleEventDescriptor(eventClass: code("core"), eventID: code("crel"), targetDescriptor: target,
                                           returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        event.setParam(NSAppleEventDescriptor(typeCode: code("note")), forKeyword: code("kocl"))
        let properties = NSAppleEventDescriptor.record()
        properties.setDescriptor(NSAppleEventDescriptor(string: html), forKeyword: code("body"))
        event.setParam(properties, forKeyword: code("prdt"))
        do {
            let reply = try event.sendEvent(options: [.waitForReply, .neverInteract], timeout: 15)
            return reply.paramDescriptor(forKeyword: keyErrorNumber)?.int32Value ?? noErr
        } catch { return OSStatus((error as NSError).code) }
    }

    /// 内容从标准输入给，不写临时文件，也不出现在进程参数里。
    static func runShortcut(_ name: String, input: String) async throws {
        let ok: Bool = try await withCheckedThrowingContinuation { done in
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
            process.arguments = ["run", name, "--input-path", "-"]
            process.standardInput = pipe
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { done.resume(returning: $0.terminationStatus == 0) }
            do { try process.run() } catch { return done.resume(throwing: error) }
            let data = Data(input.utf8), writer = pipe.fileHandleForWriting
            DispatchQueue.global().async {
                try? writer.write(contentsOf: data)
                try? writer.close()
            }
        }
        guard ok else { throw Failure.message("快捷指令「\(name)」没有运行成功，看看名字对不对") }
    }

    static func openSettings(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }
}

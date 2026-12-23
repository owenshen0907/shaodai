import Foundation

/// 小结要看的一条记录。文字只取开头。
public struct DigestClip: Equatable, Sendable {
    public var id: Int64
    public var kind: ClipKind
    public var title: String
    public var text: String
    public var source: String?
    public var usedAt: Date
    public init(id: Int64, kind: ClipKind, title: String, text: String, source: String?, usedAt: Date) {
        self.id = id
        self.kind = kind
        self.title = title
        self.text = text
        self.source = source
        self.usedAt = usedAt
    }
}

/// 一天的小结。全在本机按规则认，不联网；只说得出「复制过什么」，不冒充完整的工作日志。
public struct DayDigest: Equatable, Sendable {
    public enum Reason: String, Sendable { case event, todo, contact, address, secret }

    /// 一条线索，点得回原来的记录。
    public struct Finding: Identifiable, Equatable, Sendable {
        public var clipID: Int64
        public var reason: Reason
        /// 摆出来的一行。密钥只露头尾。
        public var line: String
        /// 认出来的时间，只有日程才有。
        public var date: Date?
        public var hasTime = false
        public var source: String?
        public var id: String { "\(clipID)-\(reason.rawValue)" }
    }

    /// 连着做的一段事。
    public struct Moment: Identifiable, Equatable, Sendable {
        public var start: Date
        public var end: Date
        public var count: Int
        /// 用得最多的在前，最多两个。
        public var apps: [String]
        public var sample: String
        public var id: Date { start }
    }

    public var total = 0
    public var images = 0
    public var links = 0
    public var moments: [Moment] = []
    /// 像是要做、还没处理的。
    public var pending: [Finding] = []
    /// 值得单独记下来的。
    public var worth: [Finding] = []

    public init() {}

    static let gap: TimeInterval = 40 * 60

    /// `handled` 是已经建过日程、待办，或者点了「不用」的记录。
    public static func build(_ clips: [DigestClip], handled: Set<Int64> = [], now: Date = Date()) -> DayDigest {
        var digest = DayDigest()
        let clips = clips.sorted { $0.usedAt < $1.usedAt }
        digest.total = clips.count
        digest.images = clips.count { $0.kind == .image }
        digest.links = clips.count { $0.kind == .link }
        digest.moments = moments(clips)
        var seen: Set<String> = []
        for clip in clips.reversed() where !handled.contains(clip.id) && clip.kind == .text {
            guard let finding = finding(in: clip, now: now), seen.insert(finding.line).inserted else { continue }
            if finding.reason == .event || finding.reason == .todo { digest.pending.append(finding) } else { digest.worth.append(finding) }
        }
        // 有时间的先看，越近越前。
        digest.pending.sort { ($0.date ?? .distantFuture) < ($1.date ?? .distantFuture) }
        return digest
    }

    private static func moments(_ clips: [DigestClip]) -> [Moment] {
        var groups: [[DigestClip]] = []
        for clip in clips {
            if let last = groups.last?.last, clip.usedAt.timeIntervalSince(last.usedAt) < gap { groups[groups.count - 1].append(clip) } else { groups.append([clip]) }
        }
        return groups.map { group in
            let counts = Dictionary(group.compactMap(\.source).map { ($0, 1) }, uniquingKeysWith: +)
            let apps = counts.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(2).map(\.key)
            // 文字比「图片 640×400」更能说明当时在做什么。
            let sample = group.last { $0.kind != .image }?.title ?? group[group.count - 1].title
            return Moment(start: group[0].usedAt, end: group[group.count - 1].usedAt, count: group.count, apps: apps, sample: sample)
        }
    }

    // MARK: 认线索

    static let longest = 600

    static func finding(in clip: DigestClip, now: Date) -> Finding? {
        let text = clip.text.trimmingCharacters(in: .whitespacesAndNewlines)
        func make(_ reason: Reason, _ line: String, date: Date? = nil, hasTime: Bool = false) -> Finding {
            Finding(clipID: clip.id, reason: reason, line: shorten(line), date: date, hasTime: hasTime, source: clip.source)
        }
        if let name = SecretDetector.name(for: text) { return make(.secret, "\(name)  \(SecretDetector.masked(text))") }
        // 长文章和代码里的日期、「需要」多半不是给自己的事。
        guard !text.isEmpty, text.count <= longest, !looksLikeCode(text) else { return nil }
        let draft = EventDraft.parse(text)
        if let start = draft.start, start > now, start < now.addingTimeInterval(400 * 86400), draft.namesDay || draft.hasTime {
            return make(.event, draft.title, date: start, hasTime: draft.hasTime)
        }
        if let line = lines(text).first(where: { matches($0, todoPattern) }) { return make(.todo, line) }
        if let line = lines(text).first(where: { matches($0, addressPattern) }) { return make(.address, line) }
        if let line = lines(text).first(where: { matches($0, contactPattern) }) { return make(.contact, line) }
        return nil
    }

    private static let todoPattern = #"记得|别忘|不要忘|待办|截止|尽快|麻烦[你您]|需要[你您]|请[你您]?(帮忙?|协助)?(确认|提供|补充|回复|处理|安排|完成|提交|发送|发一|准备|查看|检查|更新|修改)|[前内](完成|提交|给到?|发|回复|确认)|\bTODO\b|忘れずに|お願いします|までに"#
    private static let addressPattern = #"〒\s?\d{3}-?\d{4}|[都道府県].{1,12}[区市町村].{0,20}\d|(省|市|自治区).{1,20}(区|县|市|镇).{1,30}(路|街|道|巷|弄|村).{0,12}\d|(区|县).{1,20}(路|街|道|巷|弄).{0,10}\d+\s?号"#
    private static let contactPattern = #"(?<!\d)1[3-9]\d[ -]?\d{4}[ -]?\d{4}(?!\d)|(?<![\d-])0\d{1,3}-\d{2,4}-\d{4}(?![\d-])|[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}"#

    private static func matches(_ line: String, _ pattern: String) -> Bool { line.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
    private static func lines(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.count >= 4 }
    }

    static func looksLikeCode(_ text: String) -> Bool {
        let marks = ["{", "}", ";", "=>", "->", "==", "()", "</", "//", "import ", "func ", "def ", "const ", "return ", "$ ", "--"]
        return marks.count { text.contains($0) } >= 2
    }

    private static func shorten(_ line: String) -> String {
        let flat = line.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return flat.count > 80 ? String(flat.prefix(80)) + "…" : flat
    }

    // MARK: 交给别处

    /// 存进备忘录的样子。
    public func plainText(day: String, appName: (String) -> String) -> String {
        let clock = Date.FormatStyle(date: .omitted, time: .shortened)
        var parts = ["\(day)小结", "复制了 \(total) 条，其中图片 \(images)、链接 \(links)。"]
        if !moments.isEmpty {
            parts += ["", "做过"] + moments.map { moment in
                let apps = moment.apps.map(appName).joined(separator: "、")
                return "· \(moment.start.formatted(clock)) \(apps.isEmpty ? "" : apps + "：")\(moment.sample)（\(moment.count) 条）"
            }
        }
        func line(_ finding: Finding) -> String {
            let date = finding.date.map { $0.formatted(finding.hasTime ? .dateTime.month().day().hour().minute() : .dateTime.month().day()) + " " } ?? ""
            return "· \(date)\(finding.line)"
        }
        if !pending.isEmpty { parts += ["", "可能还没处理"] + pending.map(line) }
        let notes = worth.filter { $0.reason != .secret }
        if !notes.isEmpty { parts += ["", "值得记下"] + notes.map(line) }
        return parts.joined(separator: "\n")
    }

    /// 发给模型的内容。像密钥的一条都不带；每条只取开头，总长有上限。
    public static func prompt(for clips: [DigestClip], appName: (String) -> String, limit: Int = 6000) -> String {
        var lines: [String] = [], length = 0
        for clip in clips.sorted(by: { $0.usedAt < $1.usedAt }) where clip.kind != .image && !SecretDetector.mentions(clip.text) {
            let body = clip.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let line = "\(clip.usedAt.formatted(date: .omitted, time: .shortened)) [\(clip.source.map(appName) ?? "未知应用")] \(body.prefix(200))"
            guard length + line.count <= limit else { break }
            length += line.count
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }
}

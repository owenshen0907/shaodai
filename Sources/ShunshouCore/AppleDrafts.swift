import Foundation

/// 从一段文字里认出的日程或提醒，保存前给用户看、可以改。
public struct EventDraft: Equatable, Sendable {
    public var title: String
    public var notes: String
    /// 没认出日期就是 nil。
    public var start: Date?
    public var duration: TimeInterval
    /// 文字里有没有写几点。没写就按全天算。
    public var hasTime: Bool
    /// 文字里有没有写哪一天。只写了几点时，日期是猜的。
    public var namesDay: Bool

    /// 标题、日子、几点都清楚，而且还没过去，可以不问就建。
    public func isClear(now: Date = Date()) -> Bool {
        guard let start else { return false }
        return namesDay && hasTime && start > now && title.count >= 2
    }

    /// 待办可以没有日期；写了日期，就得说清是哪一天，而且没过去。
    public func isClearReminder(now: Date = Date()) -> Bool {
        guard title.count >= 2 else { return false }
        guard let start else { return !hasTime }
        return namesDay && (hasTime ? start > now : start >= Calendar.current.startOfDay(for: now))
    }

    public init(title: String, notes: String, start: Date?, duration: TimeInterval, hasTime: Bool, namesDay: Bool = false) {
        self.title = title
        self.notes = notes
        self.start = start
        self.duration = duration
        self.hasTime = hasTime
        self.namesDay = namesDay
    }

    public static func parse(_ text: String, now: Date = Date()) -> EventDraft {
        let content = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue)
        // 长文里只看开头，避免把正文深处提到的日期当成日程。
        let head = String(content.prefix(2000))
        let match = detector?.firstMatch(in: head, range: NSRange(head.startIndex..., in: head))
        var range = match.flatMap { Range($0.range, in: head) }
        var start = match?.date
        let phrase = range.map { String(head[$0]) } ?? ""
        let hasTime = phrase.range(of: #"\d\s*[:：点點时時]|[一二三四五六七八九十两]\s*[点點时時]|\d\s*(am|pm)|noon|midnight|正午|中午"#,
                                   options: [.regularExpression, .caseInsensitive]) != nil
        var namesDay = phrase.range(of: #"\d\s*[月/.-]\s*\d|\d\s*[日号號]|今[天日晚早]|明[天日晚早]|后天|後天|大后天|(周|星期|礼拜|週)[一二三四五六日天]|[月火水木金土日]曜|あさって|あした|きょう|today|tonight|tomorrow|(mon|tues|wednes|thurs|fri|satur|sun)day|\b(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)"#,
                                    options: [.regularExpression, .caseInsensitive]) != nil
        if let found = range, let date = start {
            let before = head[..<found.lowerBound]
            // 系统认不出「明年」，会当成最近的那个日子。年份按字面改过来。
            if let (word, offset) = [("明年", 1), ("来年", 1), ("后年", 2), ("今年", 0), ("去年", -1)].first(where: { before.hasSuffix($0.0) }) {
                var parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
                parts.year = Calendar.current.component(.year, from: now) + offset
                start = Calendar.current.date(from: parts)
                range = head.index(found.lowerBound, offsetBy: -word.count)..<found.upperBound
            }
            // 「下下周三」只认出「下周三」；今天就是周三时，说「周三」也分不清是今天还是下周。都不当成说清楚了。
            let isBareWeekday = phrase.range(of: #"^(周|星期|礼拜|週)[一二三四五六日天]|^[月火水木金土日]曜|^(mon|tues|wednes|thurs|fri|satur|sun)day"#, options: [.regularExpression, .caseInsensitive]) != nil
            if ["下", "上", "再"].contains(where: before.hasSuffix) || isBareWeekday && Calendar.current.component(.weekday, from: date) == Calendar.current.component(.weekday, from: now) { namesDay = false }
        }
        return EventDraft(title: title(of: head, removing: range), notes: content, start: start,
                          duration: (match?.duration).flatMap { $0 > 0 ? $0 : nil } ?? 3600, hasTime: hasTime, namesDay: namesDay)
    }

    /// 取含日期那一行（没有就取第一行），去掉日期本身和连接用的字。
    private static func title(of text: String, removing range: Range<String.Index>?) -> String {
        let line = range.map { text.lineRange(for: $0) } ?? text.lineRange(for: text.startIndex..<text.startIndex)
        let whole = clean(String(text[line]))
        guard let range else { return limit(whole) }
        let rest = clean(String(text[line.lowerBound..<range.lowerBound]) + " " + String(text[range.upperBound..<line.upperBound]))
        let isLabel = rest.hasSuffix("：") || rest.hasSuffix(":")
        return limit(rest.count < 2 || isLabel ? firstOtherLine(in: text, excluding: line) ?? whole : rest)
    }

    private static func firstOtherLine(in text: String, excluding line: Range<String.Index>) -> String? {
        let others = text[..<line.lowerBound].split(whereSeparator: \.isNewline) + text[line.upperBound...].split(whereSeparator: \.isNewline)
        return others.map { clean(String($0)) }.first { $0.count >= 2 }
    }

    private static func clean(_ text: String) -> String {
        var result = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        for word in ["之前", "以前", "までに", "から", "に", "，", "、", ",", "。", "-", "–"] where result.hasPrefix(word) {
            result = String(result.dropFirst(word.count)).trimmingCharacters(in: .whitespaces)
        }
        return result.trimmingCharacters(in: CharacterSet(charactersIn: " ，、,。"))
    }

    private static func limit(_ text: String) -> String { text.count > 80 ? String(text.prefix(80)) + "…" : text }
}

public enum NoteFormatter {
    /// 备忘录的正文是 HTML。原文一律转义，不让里面的标签生效。
    public static func html(from text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { line in
                let escaped = line.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                    .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
                return "<div>\(escaped.isEmpty ? "<br>" : escaped)</div>"
            }.joined()
    }
}

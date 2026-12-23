import Foundation

/// 在本机处理文字，不联网，不用 AI。
public enum TextTransform: String, CaseIterable, Sendable {
    case jsonPretty, jsonCompact, timestamp, urlDecode, urlEncode, base64Decode, base64Encode, camelCase, snakeCase
    case joinLines, tidySpaces, spaceCJK, uniqueLines, sortLines, uppercase, lowercase, extractLinks, count

    public var title: String {
        switch self {
        case .jsonPretty: "JSON 排版"
        case .jsonCompact: "JSON 压成一行"
        case .timestamp: "时间戳转换"
        case .urlDecode: "网址解码"
        case .urlEncode: "网址编码"
        case .base64Decode: "Base64 解码"
        case .base64Encode: "Base64 编码"
        case .camelCase: "转成驼峰"
        case .snakeCase: "转成下划线"
        case .joinLines: "去掉换行"
        case .tidySpaces: "去掉多余空格"
        case .spaceCJK: "中英文间加空格"
        case .uniqueLines: "去掉重复行"
        case .sortLines: "按行排序"
        case .uppercase: "全部大写"
        case .lowercase: "全部小写"
        case .extractLinks: "提取网址"
        case .count: "数字数"
        }
    }

    public var symbol: String {
        switch self {
        case .jsonPretty: "curlybraces"
        case .jsonCompact: "arrow.down.right.and.arrow.up.left"
        case .timestamp: "clock"
        case .urlDecode, .urlEncode: "percent"
        case .base64Decode, .base64Encode: "number"
        case .camelCase, .snakeCase: "character.cursor.ibeam"
        case .joinLines: "text.append"
        case .tidySpaces: "text.aligncenter"
        case .spaceCJK: "arrow.left.and.right.text.vertical"
        case .uniqueLines: "line.3.horizontal.decrease"
        case .sortLines: "arrow.up.arrow.down"
        case .uppercase: "textformat.size.larger"
        case .lowercase: "textformat.size.smaller"
        case .extractLinks: "link"
        case .count: "textformat.123"
        }
    }

    /// 结果是用来看的，不该拿去替换原文。
    public var isReadOnly: Bool { [.count, .timestamp, .extractLinks].contains(self) }

    /// 选中的内容明显就是这一类，值得直接摆到工具条最前面。
    public static func suggestion(for text: String) -> TextTransform? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.utf16.count <= 200_000 else { return nil }
        if let first = trimmed.first, "{[".contains(first), trimmed.count > 8, jsonPretty.apply(to: trimmed) != nil { return .jsonPretty }
        if (trimmed.count == 10 || trimmed.count == 13), trimmed.hasPrefix("1"), timestamp.apply(to: trimmed) != nil { return .timestamp }
        if trimmed.range(of: "(%[0-9A-Fa-f]{2}){2,}", options: .regularExpression) != nil { return .urlDecode }
        return nil
    }

    /// 处理不了就返回 nil，由调用方说明原因。
    public func apply(to text: String, timeZone: TimeZone = .current) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        switch self {
        case .jsonPretty, .jsonCompact: return Self.reformatJSON(trimmed, pretty: self == .jsonPretty)
        case .timestamp: return Self.convertTime(trimmed, timeZone)
        case .urlDecode: return trimmed.removingPercentEncoding
        case .urlEncode: return trimmed.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-._~")))
        case .base64Decode:
            var value = trimmed.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/").filter { !$0.isWhitespace }
            value += String(repeating: "=", count: (4 - value.count % 4) % 4)
            return Data(base64Encoded: value).flatMap { String(data: $0, encoding: .utf8) }
        case .base64Encode: return Data(trimmed.utf8).base64EncodedString()
        case .camelCase, .snakeCase:
            let words = Self.words(trimmed)
            guard !words.isEmpty else { return nil }
            return self == .snakeCase ? words.joined(separator: "_") : words[0] + words.dropFirst().map(\.capitalized).joined()
        case .joinLines:
            // 中文行之间直接接上，西文行之间补一个空格。
            let lines = trimmed.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            return lines.dropFirst().reduce(lines.first ?? "") { result, line in
                let joinsDirectly = result.last.map(Self.isCJK) == true || line.first.map(Self.isCJK) == true
                return result + (joinsDirectly ? "" : " ") + line
            }
        case .tidySpaces:
            return trimmed.components(separatedBy: .newlines).map {
                $0.replacingOccurrences(of: "[ \\t\\u00A0\\u3000]+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
            }.joined(separator: "\n").replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
        case .spaceCJK:
            let cjk = "\\u4E00-\\u9FFF\\u3040-\\u30FF"
            return trimmed.replacingOccurrences(of: "([\(cjk)])([A-Za-z0-9])", with: "$1 $2", options: .regularExpression)
                .replacingOccurrences(of: "([A-Za-z0-9%])([\(cjk)])", with: "$1 $2", options: .regularExpression)
        case .uniqueLines:
            var seen: Set<String> = []
            return trimmed.components(separatedBy: .newlines).filter { $0.isEmpty || seen.insert($0).inserted }.joined(separator: "\n")
        case .sortLines: return trimmed.components(separatedBy: .newlines).sorted { $0.localizedStandardCompare($1) == .orderedAscending }.joined(separator: "\n")
        case .uppercase: return trimmed.uppercased()
        case .lowercase: return trimmed.lowercased()
        case .extractLinks:
            guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
            var seen: Set<String> = []
            let links = detector.matches(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)).compactMap { $0.url?.absoluteString }.filter { seen.insert($0).inserted }
            return links.isEmpty ? nil : links.joined(separator: "\n")
        case .count:
            let hanzi = trimmed.filter(Self.isCJK).count
            let words = trimmed.split { !($0.isLetter || $0.isNumber || $0 == "'") || Self.isCJK($0) }.count
            let lines = trimmed.components(separatedBy: .newlines).count
            return "汉字和假名 \(hanzi)\n西文单词和数字 \(words)\n总字符 \(trimmed.count)（不含空白 \(trimmed.filter { !$0.isWhitespace }.count)）\n行数 \(lines)"
        }
    }

    /// 保持原来的键顺序和数字写法：只在字符串外面增减空白，不经过解析再输出。
    private static func reformatJSON(_ text: String, pretty: Bool) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)), object is [Any] || object is [String: Any] else { return nil }
        var result = "", depth = 0, inString = false, escaped = false
        let characters = Array(text)
        func newline() { if pretty { result += "\n" + String(repeating: "  ", count: depth) } }
        var index = 0
        while index < characters.count {
            let character = characters[index]
            defer { index += 1 }
            if inString {
                result.append(character)
                if escaped { escaped = false } else if character == "\\" { escaped = true } else if character == "\"" { inString = false }
                continue
            }
            if character.isWhitespace { continue }
            switch character {
            case "\"": inString = true; result.append(character)
            case "{", "[":
                result.append(character)
                let next = characters[(index + 1)...].first { !$0.isWhitespace }
                if next == "}" || next == "]" { depth += 1 } else { depth += 1; newline() }
            case "}", "]":
                depth -= 1
                if let last = result.last, last != "{", last != "[" { newline() }
                result.append(character)
            case ",": result.append(character); newline()
            case ":": result += pretty ? ": " : ":"
            default: result.append(character)
            }
        }
        return result
    }

    private static func convertTime(_ text: String, _ timeZone: TimeZone) -> String? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        if let number = Double(text), text.allSatisfy(\.isNumber), text.count == 10 || text.count == 13 {
            let date = Date(timeIntervalSince1970: text.count == 13 ? number / 1000 : number)
            return "\(formatter.string(from: date))（\(timeZone.identifier)）\n\(ISO8601DateFormatter().string(from: date))"
        }
        for format in ["yyyy-MM-dd HH:mm:ss", "yyyy/MM/dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return "\(Int(date.timeIntervalSince1970))\n\(Int(date.timeIntervalSince1970 * 1000))" }
        }
        return ISO8601DateFormatter().date(from: text).map { "\(Int($0.timeIntervalSince1970))\n\(Int($0.timeIntervalSince1970 * 1000))" }
    }

    private static func words(_ text: String) -> [String] {
        text.replacingOccurrences(of: "([a-z0-9])([A-Z])", with: "$1 $2", options: .regularExpression)
            .replacingOccurrences(of: "([A-Z]+)([A-Z][a-z])", with: "$1 $2", options: .regularExpression)
            .split { !($0.isLetter || $0.isNumber) }.map { $0.lowercased() }
    }

    static func isCJK(_ character: Character) -> Bool {
        character.unicodeScalars.first.map { (0x4E00...0x9FFF).contains($0.value) || (0x3040...0x30FF).contains($0.value) || (0x3400...0x4DBF).contains($0.value) || (0x3001...0x3002).contains($0.value) || (0xFF00...0xFFEF).contains($0.value) } ?? false
    }
}

/// 认出像密钥的内容。只看格式，不联网，也不判断是否有效。
public enum SecretDetector {
    private static let patterns: [(String, String)] = [
        ("Anthropic 密钥", "^sk-ant-[A-Za-z0-9_-]{20,}$"),
        ("OpenAI 密钥", "^sk-(proj-|svcacct-)?[A-Za-z0-9_-]{20,}$"),
        ("GitHub 令牌", "^(gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{40,})$"),
        ("AWS 访问密钥", "^(AKIA|ASIA)[A-Z0-9]{16}$"),
        ("Google API 密钥", "^AIza[A-Za-z0-9_-]{35}$"),
        ("Slack 令牌", "^xox[abprs]-[A-Za-z0-9-]{20,}$"),
        ("Stripe 密钥", "^(sk|rk|pk)_(live|test)_[A-Za-z0-9]{16,}$"),
        ("登录令牌", "^eyJ[A-Za-z0-9_-]{10,}\\.[A-Za-z0-9_-]{10,}\\.[A-Za-z0-9_-]{10,}$"),
        ("私钥", "^-----BEGIN [A-Z ]*PRIVATE KEY-----"),
    ]

    /// 返回建议的名字；不像密钥就返回 nil。
    public static func name(for text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (16...8192).contains(trimmed.utf8.count) else { return nil }
        return patterns.first { trimmed.range(of: $0.1, options: .regularExpression) != nil }?.0
    }

    /// 一段话里夹着像密钥的东西也算。要发出去之前用它把关。
    public static func mentions(_ text: String) -> Bool {
        if name(for: text) != nil || text.contains("PRIVATE KEY-----") { return true }
        let pieces = text.split { $0.isWhitespace || "\"'`=:,;()[]{}<>，。：；「」".contains($0) }
        if pieces.contains(where: { name(for: String($0)) != nil }) { return true }
        return text.range(of: #"(密码|口令|验证码|パスワード|password|passwd|secret|token|api[_-]?key)\s*(是|为|は)?\s*[:：=]?\s*[A-Za-z0-9]"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// 列表里显示的样子：看得出是哪一个，但看不到内容。
    public static func masked(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 16, !trimmed.hasPrefix("-----") else { return "••••••••" }
        return "\(trimmed.prefix(6))••••\(trimmed.suffix(4))"
    }
}

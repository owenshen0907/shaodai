import Foundation

/// 一段文字该不该给别的软件看。只看样子，不联网；拿不准就当成要紧的，宁可多挡。
/// 规则改了，`docs/cli.md` 的「不给的」要一起改。
public enum SensitiveText {
    /// 文件只给名字，名字里常有相机编号、日期，所以不套「单独一串」那几条。
    public static func isSensitive(_ text: String, isFileName: Bool = false) -> Bool {
        let text = normalized(text)
        if SecretDetector.name(for: text) != nil || anywhere.contains(where: { $0.matches(text) }) || numbers(in: text) { return true }
        return !isFileName && standsAlone(text)
    }

    // MARK: 夹在哪里都算

    private struct Pattern: Sendable {
        let regex: NSRegularExpression
        /// 表达式都写死在这个文件里，写错了测试第一条就会崩。
        init(_ pattern: String, _ options: NSRegularExpression.Options = []) { regex = try! NSRegularExpression(pattern: pattern, options: options) }
        func matches(_ text: String) -> Bool { regex.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) != nil }
    }

    // 每一段重复都写了上限：不然一长串没有空白的字，会从每个字开始各扫一遍到底。
    /// 一段看得见的英文、数字和符号，中间没有空白。
    private static let value = #"[\x21-\x7e]{4,200}"#
    /// 验证码的样子：4–8 位数字、123 456、G-123456，或者带数字的大写字母。
    private static let code = #"(?<![A-Za-z0-9])(?:\d{4,8}|\d{3}[ -]\d{3,4}|[A-Za-z]{1,3}-\d{4,8}|(?=[A-Z]{0,8}\d)[A-Z0-9]{4,8})(?![A-Za-z0-9])"#
    private static let codeWords = #"(?:验证码|校验码|动态码|动态密码|确认码|激活码|安全码|认证码|驗證碼|認証コード|確認コード|ワンタイムパスワード|OTP|2FA|(?i:\b(?:verification|security|confirmation|authentication|login|sign-?in|one[- ]time) (?:code|password|passcode)))"#

    private static let anywhere: [Pattern] = [
        // 各家的密钥和令牌，按固定的开头认。
        Pattern(#"(?<![A-Za-z0-9])(?:"# + [
            #"sk-[A-Za-z0-9_-]{20,}"#, #"gh[pousr]_[A-Za-z0-9]{30,}"#, #"github_pat_[A-Za-z0-9_]{40,}"#, #"glpat-[A-Za-z0-9_-]{16,}"#,
            #"(?:AKIA|ASIA)[A-Z0-9]{16}"#, #"LTAI[A-Za-z0-9]{12,}"#, #"AKID[A-Za-z0-9]{13,}"#,
            #"AIza[A-Za-z0-9_-]{30,}"#, #"ya29\.[A-Za-z0-9_-]{20,}"#, #"GOCSPX-[A-Za-z0-9_-]{20,}"#,
            #"xox[a-z]-[A-Za-z0-9-]{10,}"#, #"xapp-[A-Za-z0-9-]{20,}"#, #"(?:sk|rk|pk)_(?:live|test)_[A-Za-z0-9]{10,}"#, #"whsec_[A-Za-z0-9+/]{16,}"#,
            #"eyJ[A-Za-z0-9_-]{10,2000}\.[A-Za-z0-9_-]{10,}"#, #"SG\.[A-Za-z0-9_-]{16,200}\.[A-Za-z0-9_-]{16,}"#,
            #"(?:hf|npm|ntn|secret|sbp|dop_v1|gsk|r8|figd|lin_api)_[A-Za-z0-9_-]{20,}"#, #"(?:pypi|xai)-[A-Za-z0-9_-]{20,}"#,
            #"AGE-SECRET-KEY-1[A-Z0-9]{20,}"#, #"\d{8,10}:[A-Za-z0-9_-]{35}"#, #"(?:0x)?[0-9a-fA-F]{64}(?![0-9a-fA-F])"#,
        ].joined(separator: "|") + ")"),
        Pattern(#"PRIVATE KEY(?: BLOCK)?-----|otpauth(?:-migration)?://"#, .caseInsensitive),
        // 带密码的连接串、登录用的请求头、谁拿到都能往里发消息的机器人地址。
        Pattern(#"[a-z][a-z0-9+.-]{0,20}://[^\s/:@"'<>]{0,200}:[^\s/@"'<>]{1,200}@"#, .caseInsensitive),
        Pattern(#"\b(?:bearer|basic)\s+(?=\S{0,200}\d)[A-Za-z0-9._~+/=-]{16,}|\bcookie\s*:\s*[^\s=]{1,100}=\S"#, .caseInsensitive),
        Pattern(#"hooks\.slack\.com/services/|/open-apis/bot/v2/hook/|qyapi\.weixin\.qq\.com/cgi-bin/webhook/|oapi\.dingtalk\.com/robot/send|discord(?:app)?\.com/api/webhooks/"#, .caseInsensitive),
        // 网址里的登录参数。小红书的链接都带 xsec_token，不是登录用的，放行。
        Pattern(#"(?:[?&#;]|%3F|%26|%23)(?!xsec_token)(?:(?:[\w-]{0,60}[_-]|access|auth|refresh|id|login|user|client)?(?:token|secret|password|passwd|passphrase|pwd|api_?key|access_?key|private_?key|ticket|credential|signature|jwt)|auth|authorization|key|sig|sign|pass|code|otp|session|session_?id|sid)(?:=|%3D)[^&#\s]{4,}"#, .caseInsensitive),
        Pattern(#"/[\w-]{0,60}(?:reset|verify|verification|confirm|invite|magic|activate|unsubscribe)[\w-]{0,60}/[\w-]{20,}"#, .caseInsensitive),
        // 写明了「密码是…」。没有「是」和冒号时，后面要带数字才算，免得「密码 reset 流程」也被挡。
        Pattern(#"(?:密码|密碼|口令|密钥|秘钥|私钥|令牌|暗号|提取码|パスワード|暗証番号)\s*(?:(?:(?:是|为|は|:|=|\|)\s*)+["'“「『]?"# + value + #"|(?=[\x21-\x7e]{0,200}\d)"# + value + ")"),
        Pattern(#"(?<![A-Za-z])(?<!xsec_)(?:(?:auth|access|refresh|client|session|user|app|api|db|admin|root|login|id|my|secret|key)[_-]?){0,3}(?:password|passwd|passcode|passphrase|pwd|secret|token|(?:api|access|private|secret)[_ -]?key|credential)(?:_(?:key|value|id))?["'\]]*\s*(?:=\s*["'`]?"# + value
            + #"|:\s*["'`]?(?:(?=[\x21-\x7e]{0,200}[\d!@#$%^&*+=])"# + value + "|" + value + #"\s*$))"#, [.caseInsensitive, .anchorsMatchLines]),
        Pattern(#"\b(?:password|passwd|passcode|passphrase|pwd|pin)(?: code)?\s+(?:is\s*:?\s*["'“]?(?:(?=[\x21-\x7e]{0,200}\d)"# + value + "|" + value + #"\s*$)|(?=[\x21-\x7e]{0,200}\d)"# + value + #")|\b(?:secret|token|key)\s+is\s*:?\s*["'“]?(?=[\x21-\x7e]{0,200}\d)"# + value, [.caseInsensitive, .anchorsMatchLines]),
        // 直接写在命令里的密码。mysql 的 -p 后面紧跟着才是密码，大写的 -P 是端口。
        Pattern(#"\b(?:curl|wget|http)\b[^\n]{0,300}?\s(?:-u|--user)[ =]?["']?[^\s:"']{1,100}:[^\s"']+|\b(?:mysql|mysqldump|mysqladmin|mariadb|sshpass)\b[^\n]{0,300}?\s-p ?(?<=-p|sshpass -p )[^\s-]\S*"#),
        Pattern(#"(?<!\S)--(?:password|passwd|pass|token|api-?key|secret|auth-token|access-token)[ =]["']?(?![-<$])[\x21-\x7e]{4,}"#, .caseInsensitive),
        Pattern(#"\bpin(?: ?code)?\s*[:=]\s*\d{4,8}\b"#, .caseInsensitive),
        // 验证码：前后 60 个字里有像码的就算。
        Pattern(codeWords + #"[\s\S]{0,60}?"# + code + "|" + code + #"[\s\S]{0,60}?"# + codeWords),
        Pattern(#"\bcode(?:\s+is\s*:?|\s*[:=]|\s*\n)\s*(?:[a-z]{1,3}-)?\d{3}[ -]?\d{1,5}\b|\byour [\w ]{0,20}code\b[\s\S]{0,40}?\b\d{4,8}\b|\b\d{4,8}\b[\s\S]{0,40}?\byour [\w ]{0,20}code\b"#, .caseInsensitive),
    ]

    // MARK: 卡号和证件号

    private static let digitRuns = Pattern(#"(?<!\d)\d(?:[ .-]?\d){11,}(?!\d)"#)
    /// 18 位带出生日期；15 位是老的。中间可以有空格。
    private static let chineseID = Pattern(#"(?<![0-9A-Za-z])[1-9]\d{5}[ -]?(?:(?:18|19|20)\d{2}[ -]?(?:0[1-9]|1[0-2])[ -]?(?:0[1-9]|[12]\d|3[01])[ -]?\d{3}[ -]?[0-9Xx]|\d{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01])\d{3})(?![0-9A-Za-z])"#)

    private static func numbers(in text: String) -> Bool {
        if chineseID.matches(text) { return true }
        let source = text as NSString
        return digitRuns.regex.matches(in: text, range: NSRange(location: 0, length: source.length)).contains { match in
            let groups = source.substring(with: match.range).split { !$0.isNumber }.map { $0.compactMap(\.wholeNumberValue) }
            // 卡号前后可能紧挨着别的数字，所以每一段都试。
            return groups.indices.contains { start in
                var digits: [Int] = [], sizes: [Int] = []
                for group in groups[start...] {
                    digits += group
                    sizes.append(group.count)
                    if digits.count > 19 { return false }
                    if isCard(digits, sizes) || isMyNumber(digits, sizes) { return true }
                }
                return false
            }
        }
    }

    /// 位数、开头和校验位都对，才算银行卡。银联卡不看校验位。
    private static func isCard(_ digits: [Int], _ sizes: [Int]) -> Bool {
        // 分开写的只认卡面上的写法：4-4-4-4、4-6-5、6-13 这几种。
        let isPrinted = sizes.count == 1 || sizes.dropLast().allSatisfy { $0 == 4 } && sizes.last! <= 4 || [[4, 6, 5], [4, 6, 4]].contains(sizes) || sizes.count == 2 && sizes[0] == 6
        guard isPrinted, digits.count >= 13 else { return false }
        let two = digits[0] * 10 + digits[1], four = two * 100 + digits[2] * 10 + digits[3], count = digits.count
        if two == 62, count >= 16 { return true }
        let fits = switch digits[0] {
        case 4: [13, 16, 19].contains(count)
        case 5, 6, 9: count >= 16
        case 3: [34, 37].contains(two) && count == 15 || two == 35 && count == 16 || [30, 36, 38, 39].contains(two) && count == 14
        case 2: (2221...2720).contains(four) && count == 16
        default: false
        }
        guard fits else { return false }
        return digits.reversed().enumerated().reduce(0) { sum, item in
            let doubled = item.element * 2
            return sum + (item.offset % 2 == 0 ? item.element : doubled > 9 ? doubled - 9 : doubled)
        } % 10 == 0
    }

    /// 日本的个人编号：12 位，最后一位是校验位。
    private static func isMyNumber(_ digits: [Int], _ sizes: [Int]) -> Bool {
        guard sizes == [12] || sizes == [4, 4, 4] else { return false }
        let rest = digits.dropLast().reversed().enumerated().reduce(0) { $0 + $1.element * ($1.offset < 6 ? $1.offset + 2 : $1.offset - 4) } % 11
        return digits[11] == (rest <= 1 ? 0 : 11 - rest)
    }

    // MARK: 单独一串

    private static let loneCode = Pattern(#"^(?:[A-Za-z]{1,3}-)?\d{4,8}$|^\d{3}[ -]\d{3,4}$|^(?=.*\d)(?:[A-Za-z2-7]{4}[ -]){3,}[A-Za-z2-7]{4}$"#)
    /// 网址、邮箱、路径、域名，还有 max_tokens=4096 这种参数，不是密码。带登录参数的网址前面已经挡掉了。
    private static let address = Pattern(#"^(?:(?![\w.-]*(?:pass|pwd|key|code|pin|otp|secret))[a-z_][\w.-]{0,60}=(?:\d{1,12}(?:\.\d{1,6})?|true|false)|[a-z][a-z0-9+.-]*://\S+|(?:mailto:)?[^@\s]+@[\w-]+(?:\.[\w-]+)+|~?\.{0,2}/\S*|(?:[a-z0-9-]+\.)+[a-z]{2,}(?:[/:?#]\S*)?)$"#)
    private static let longSecret = Pattern(#"(?<![\w/+=.-])(?=[\w+/-]*[a-z])(?=[\w+/-]*[A-Z])(?=(?:[\w+/-]*?\d){3})[\w+/-]{32,}"#)

    private static func standsAlone(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        if loneCode.matches(text) || isRecoveryPhrase(text) { return true }
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if lines.count == 1, isPassword(text, strict: false) { return true }
        if isCodeList(lines) { return true }
        // 账号和密码一起复制时，密码常常自己占一行，或者跟在账号后面。
        if lines.count <= 30, lines.contains(where: { isPassword($0, strict: true) }) { return true }
        if lines.count == 1, text.count <= 120, text.split(separator: " ").contains(where: { hasSymbolInside(String($0)) }) { return true }
        // 夹在段落里的长随机串。网址里的编号不算。
        return text.split(whereSeparator: \.isWhitespace).contains { !$0.contains("://") && $0.utf8.count >= 32 && longSecret.matches(String($0)) }
    }

    private static let backupCode = Pattern(#"^\d{4}[ -]\d{4}$"#)

    /// 一串备用码：至少四行，每行一样长，又有字母又有数字的占多数；或者全是 1234 5678 这样的。
    private static func isCodeList(_ lines: [String]) -> Bool {
        let lines = lines.map { line in line.firstMatch(of: /^\d{1,2}[.)] ?/).map { String(line[$0.range.upperBound...]) } ?? line }
        guard (4...40).contains(lines.count), let size = lines.first?.utf8.count, (6...24).contains(size), lines.allSatisfy({ $0.utf8.count == size }) else { return false }
        if lines.allSatisfy(backupCode.matches) { return true }
        let isPlain = lines.allSatisfy { $0.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) || $0 == 0x2D } }
        return isPlain && lines.filter { $0.contains(where: \.isLetter) && $0.contains(where: \.isNumber) }.count * 4 >= lines.count * 3
    }

    /// `strict` 用在多行里：清单里的型号、版本号放过，只挡真像随机生成的。
    private static func isPassword(_ token: String, strict: Bool) -> Bool {
        guard (6...256).contains(token.utf8.count), token.utf8.allSatisfy({ (0x21...0x7E).contains($0) }), !address.matches(token) else { return false }
        let letters = token.filter(\.isLetter), digits = token.filter(\.isNumber)
        let hasSymbol = token.trimmingCharacters(in: .punctuationCharacters).contains(where: strongSymbols.contains) || token.last.map { "$^+=~!".contains($0) } == true && !digits.isEmpty
        if hasSymbol, !letters.isEmpty, !strict || !digits.isEmpty && token.count >= 8 { return true }
        let parts = token.split { "-_.".contains($0) }.map(String.init), mixed = parts.filter { $0.contains(where: \.isLetter) && $0.contains(where: \.isNumber) }
        // xxxxx-xxxxx 这种恢复码、序列号。
        if mixed.filter({ $0.count >= 4 }).count >= 2 { return true }
        if token.count >= 32, token.allSatisfy({ $0.isHexDigit || $0 == "-" }) { return true }
        guard strict else { return mixed.contains { $0.count >= 6 } }
        return mixed.contains { part in
            let switches = zip(part, part.dropFirst()).filter { $0.isNumber != $1.isNumber }.count
            return part.count >= 10 && switches >= 2 && part.contains(where: \.isUppercase) && part.contains(where: \.isLowercase)
        }
    }

    private static let strongSymbols: Set<Character> = ["!", "@", "#", "$", "%", "^", "&", "*", "+", "=", "~", "?"]

    /// 一句话里的一个词：去掉两头的标点，中间还夹着符号，又有字母和数字。
    private static func hasSymbolInside(_ word: String) -> Bool {
        let word = word.trimmingCharacters(in: .punctuationCharacters)
        guard (8...128).contains(word.utf8.count), word.utf8.allSatisfy({ (0x21...0x7E).contains($0) }), !address.matches(word) else { return false }
        return word.contains(where: strongSymbols.contains) && word.contains(where: \.isLetter) && word.contains(where: \.isNumber)
    }

    /// 钱包助记词：正好 12、15、18、21、24 个小写英文词，可以带编号。普通句子总有一两个字母的词，不会撞上。
    private static func isRecoveryPhrase(_ text: String) -> Bool {
        guard text.utf8.count <= 400 else { return false }
        let words = text.split { $0.isWhitespace || $0 == "," }.map { $0.drop { $0.isNumber }.drop { ".)".contains($0) } }.filter { !$0.isEmpty }
        return [12, 15, 18, 21, 24].contains(words.count) && words.allSatisfy { (3...8).contains($0.count) && $0.utf8.allSatisfy { (0x61...0x7A).contains($0) } }
    }

    // MARK: 换个写法也认得

    /// 全角换成半角，各种横线换成一种，去掉看不见的字符。
    static func normalized(_ text: String) -> String {
        func plain(_ value: UInt32) -> UInt32? {
            switch value {
            case 0xFF01...0xFF5E: value - 0xFEE0
            case 0xA0, 0x2000...0x200A, 0x202F, 0x3000: 0x20
            case 0x2010...0x2015, 0x2212: 0x2D
            case 0xAD, 0x200B...0x200F, 0x202A...0x202E, 0x2060, 0xFEFF: 0
            default: nil
            }
        }
        guard text.unicodeScalars.contains(where: { $0.value >= 0xA0 && plain($0.value) != nil }) else { return text }
        var result = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            guard let value = plain(scalar.value) else { result.append(scalar); continue }
            if value > 0, let scalar = Unicode.Scalar(value) { result.append(scalar) }
        }
        return String(result)
    }
}

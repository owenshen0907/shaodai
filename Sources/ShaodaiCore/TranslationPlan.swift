import Foundation
import NaturalLanguage

/// 内置的「翻译」和「翻成英文」可以交给系统自带的翻译。这里只判断从什么语言翻到什么语言，不翻译。
public struct TranslationPlan: Equatable, Hashable, Sendable {
    /// 语言代码，例如 `ja`、`zh-Hans`。
    public var source: String
    public var target: String
    public init(source: String, target: String) { self.source = source; self.target = target }

    public enum Answer: Equatable, Sendable {
        case translate(TranslationPlan)
        /// 本来就是要翻成的那种语言。
        case alreadyThere
        /// 看不出是什么语言，例如只有数字。
        case unknown
    }

    /// 用户改过提示词，说明要的不只是翻译，照旧交给 AI。
    public static func covers(_ action: ActionItem) -> Bool {
        action.kind == .ai && ["translate", "translate-en"].contains(action.id) && ActionItem.defaults.first { $0.id == action.id }?.template == action.template
    }

    /// 和提示词说的一致：外文译成中文，中文译成日语；「翻成英文」一律译成英文。
    public static func answer(for action: ActionItem, text: String) -> Answer {
        guard let source = language(of: text) else { return .unknown }
        let target = action.id == "translate-en" ? "en" : source.hasPrefix("zh") ? "ja" : "zh-Hans"
        return source == target ? .alreadyThere : .translate(.init(source: source, target: target))
    }

    /// 先数字母再问系统：几个字的短句，系统常把中文和日文认错。
    public static func language(of text: String) -> String? {
        let sample = String(text.prefix(2000))
        var kana = 0, han = 0, hangul = 0, words = 0, isInWord = false
        for scalar in sample.unicodeScalars {
            var continues = false
            switch scalar.value {
            case 0x3041...0x3096, 0x30A1...0x30FA, 0x31F0...0x31FF, 0xFF66...0xFF9D: kana += 1
            case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x323AF: han += 1
            case 0x1100...0x11FF, 0xAC00...0xD7A3: hangul += 1
            // 日文的长音、叠字符号不单独算词。
            case 0x3005, 0x30FC, 0xFF70: break
            default:
                guard scalar.properties.isAlphabetic else { break }
                if !isInWord { words += 1 }
                continues = true
            }
            isInWord = continues
        }
        if hangul > 0, hangul >= han + kana, hangul >= words { return "ko" }
        // 中文里偶尔夹一个「の」不算日文。
        if kana > 0, kana * 8 >= han, kana + han >= words { return "ja" }
        let recognizer = NLLanguageRecognizer()
        if han > 0, han >= words {
            recognizer.languageConstraints = [.simplifiedChinese, .traditionalChinese, .japanese]
            recognizer.processString(sample)
            return recognizer.dominantLanguage?.rawValue ?? "zh-Hans"
        }
        guard words > 0 else { return nil }
        recognizer.processString(sample)
        guard let (language, confidence) = recognizer.languageHypotheses(withMaximum: 1).first else { return nil }
        // 一两个词很难认准，多半是英文。
        return confidence < 0.6 && isASCII(sample) ? "en" : language.rawValue
    }

    private static func isASCII(_ text: String) -> Bool { !text.unicodeScalars.contains { $0.properties.isAlphabetic && !$0.isASCII } }
}

import Foundation

/// 在哪些网站、哪些应用里，选中文字后不弹整条工具条。
/// 有些网站自己就会弹按钮，两个叠在一起谁都不好点。
public struct PopupRules: Codable, Equatable, Sendable {
    public enum Style: String, Codable, CaseIterable, Sendable {
        /// 只留一个小图标，点了才展开。
        case icon
        case hidden
    }

    public enum Place: Codable, Hashable, Sendable {
        /// 只记域名，不记具体网址。
        case site(String)
        case app(String)
    }

    public struct Rule: Codable, Equatable, Identifiable, Sendable {
        public var place: Place
        public var style: Style
        public var id: Place { place }
    }

    public private(set) var rules: [Rule] = []
    public init() {}

    /// 认得出网站就只管这个网站，不牵连整个浏览器。
    public static func place(app: String, host: String?) -> Place { host.flatMap(site).map(Place.site) ?? .app(app) }

    /// 去掉 www.，全部小写。本机地址带端口才分得清是哪个项目，所以端口留着。
    public static func site(_ host: String) -> String? {
        let host = host.lowercased(), name = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        return name.isEmpty ? nil : name
    }

    /// 网站的规则优先于应用的；子域名跟着上级走，越具体的越优先。
    public func rule(app: String, host: String?) -> Rule? {
        if let site = host.flatMap(Self.site) {
            let matches = rules.compactMap { rule -> (length: Int, rule: Rule)? in
                guard case .site(let name) = rule.place, site == name || site.hasSuffix("." + name) else { return nil }
                return (name.count, rule)
            }
            if let best = matches.max(by: { $0.length < $1.length }) { return best.rule }
        }
        return rules.first { $0.place == .app(app) }
    }

    /// nil 表示恢复成照常弹出。
    public mutating func set(_ style: Style?, for place: Place) {
        guard let style else { return rules.removeAll { $0.place == place } }
        if let index = rules.firstIndex(where: { $0.place == place }) { rules[index].style = style } else { rules.append(Rule(place: place, style: style)) }
    }
}

import Foundation

/// 工具条上摆哪几个。九宫格靠手记位置，不能动；工具条靠眼睛看，摆常用的就行，其余收进「更多」。
public enum BarPlan {
    /// 还没用出习惯之前摆的。
    public static let usual = ["copy", "translate", "search"]
    public static let limit = 4
    /// 用过这么多次才算习惯，偶尔点一次不会把别的挤下去。
    public static let habit = 3

    /// - Parameters:
    ///   - available: 现在能用的动作，越靠前越优先。
    ///   - counts: 最近每个动作用了几次。
    ///   - lead: 看内容猜出来多半想做的那件，摆最前面。
    public static func pick(from available: [String], counts: [String: Int], lead: String? = nil) -> [String] {
        let known = Set(available)
        let candidates = usual.filter(known.contains) + available.filter { !usual.contains($0) && counts[$0, default: 0] >= habit }
        let ranked = candidates.enumerated().filter { $0.element != lead }
            .sorted { (counts[$0.element, default: 0], $1.offset) > (counts[$1.element, default: 0], $0.offset) }.map(\.element)
        return Array(((lead.map { [$0] } ?? []) + ranked).prefix(limit))
    }
}

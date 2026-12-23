import CoreGraphics
import Foundation

/// 九宫格的一格。键盘上的位置、滑动方向和屏幕的角是同一回事。
public enum Slot: String, Codable, CodingKeyRepresentable, CaseIterable, Sendable {
    case q, w, e, a, s, d, z, x, c

    public var column: Int { Self.allCases.firstIndex(of: self)! % 3 }
    /// 0 是最上面一行。
    public var row: Int { Self.allCases.firstIndex(of: self)! / 3 }
    public var letter: String { rawValue.uppercased() }
    /// 四个角；另外四格是边，中间一格两样都不是。
    public var isCorner: Bool { column != 1 && row != 1 }

    /// 物理键位（ANSI 键码）。按位置而不是按字母，换键盘布局后方向仍然对得上。
    public var keyCode: UInt16 { Self.keyCodes.first { $0.value == self }!.key }
    public static let keyCodes: [UInt16: Slot] = [12: .q, 13: .w, 14: .e, 0: .a, 1: .s, 2: .d, 6: .z, 7: .x, 8: .c]

    /// 从起点滑出的方向；没滑出 `minimum` 就是还没选。y 轴向上。
    public static func direction(from origin: CGPoint, to point: CGPoint, minimum: CGFloat) -> Slot? {
        let dx = point.x - origin.x, dy = point.y - origin.y
        guard hypot(dx, dy) >= minimum else { return nil }
        let sector = Int((atan2(dy, dx) / (.pi / 4)).rounded())
        return [Slot.d, .e, .w, .q, .a, .z, .x, .c][(sector + 8) % 8]
    }
}

/// `corner` 是推到屏幕角上停一下，`tap` 是在角上连点两下。两样各放各的动作。
public enum Trigger: String, Codable, CaseIterable, Sendable {
    case key, swipe, corner, tap
    /// 跟着屏幕走，不随前台应用变。
    public var isEdge: Bool { self == .corner || self == .tap }
}

/// 格子里放的东西。存成一个字符串：`translate`、`group:assistants`，空串表示特意留空。
public enum Cell: Equatable, Sendable, Codable {
    case action(String), group(String), empty

    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        self = value.isEmpty ? .empty : value.hasPrefix("group:") ? .group(String(value.dropFirst(6))) : .action(value)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .action(let id): try container.encode(id)
        case .group(let id): try container.encode("group:\(id)")
        case .empty: try container.encode("")
        }
    }
}

/// 放在一格里的第二层九宫格。中间那格留给「返回」。
public struct ActionGroup: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var symbol: String
    public var cells: [Slot: Cell]

    public init(id: String = UUID().uuidString, title: String, symbol: String = "square.grid.3x3", cells: [Slot: Cell] = [:]) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.cells = cells
    }
}

/// 改动适用的范围。两个都空就是「所有应用、所有手法」。
public struct LayoutScope: Codable, Hashable, Sendable {
    public var app: String?
    public var trigger: Trigger?
    public init(app: String? = nil, trigger: Trigger? = nil) {
        self.app = app
        self.trigger = trigger
    }
}

public struct GridLayout: Codable, Equatable, Sendable {
    public struct Override: Codable, Equatable, Sendable {
        public var scope: LayoutScope
        public var cells: [Slot: Cell]
    }

    /// 2：多了「系统」这一组。
    public static let currentVersion = 2
    public var version = GridLayout.currentVersion
    public var base: [Slot: Cell]
    public var overrides: [Override] = []
    public var groups: [ActionGroup]
    /// 从哪一套岗位模板来的，用来认出用户改过哪些格子。
    public var kit: String?

    public init(base: [Slot: Cell], groups: [ActionGroup] = [], overrides: [Override] = [], kit: String? = nil) {
        self.base = base
        self.groups = groups
        self.overrides = overrides
        self.kit = kit
    }

    public static let standard = Kit.all[0].layout

    public func group(_ id: String) -> ActionGroup? { groups.first { $0.id == id } }

    /// 从最具体的范围往外找，返回内容和它来自哪一层。
    public func cell(_ slot: Slot, in scope: LayoutScope) -> (cell: Cell, from: LayoutScope) {
        for layer in Self.layers(for: scope) {
            if let found = overrides.first(where: { $0.scope == layer })?.cells[slot] { return (found, layer) }
        }
        // 连点会拦下点击，没有特意放动作的位置必须是空的，不能落回九宫格那一层。
        if scope.trigger == .tap { return (.empty, scope) }
        return (base[slot] ?? .empty, LayoutScope())
    }

    public func cells(in scope: LayoutScope) -> [Slot: Cell] {
        Dictionary(uniqueKeysWithValues: Slot.allCases.map { ($0, cell($0, in: scope).cell) })
    }

    /// 传 nil 表示恢复成沿用上一层。最外层没有上一层，恢复成默认布局。
    public mutating func set(_ cell: Cell?, at slot: Slot, in scope: LayoutScope) {
        guard scope != LayoutScope() else { return base[slot] = cell ?? (Kit.find(kit) ?? Kit.all[0]).base[slot] }
        let index = overrides.firstIndex { $0.scope == scope } ?? {
            overrides.append(Override(scope: scope, cells: [:]))
            return overrides.count - 1
        }()
        overrides[index].cells[slot] = cell
        if overrides[index].cells.isEmpty { overrides.remove(at: index) }
    }

    public mutating func setGroupCell(_ cell: Cell, at slot: Slot, group id: String) {
        guard let index = groups.firstIndex(where: { $0.id == id }) else { return }
        // 只有两层：分组里不再放分组。
        if case .group = cell { return }
        groups[index].cells[slot] = cell
    }

    /// 删掉分组，所有放着它的格子变空。
    public mutating func removeGroup(_ id: String) {
        groups.removeAll { $0.id == id }
        for (slot, cell) in base where cell == .group(id) { base[slot] = .empty }
        for index in overrides.indices {
            for (slot, cell) in overrides[index].cells where cell == .group(id) { overrides[index].cells[slot] = .empty }
        }
    }

    /// 旧版本存下的布局补上后来新增的分组，摆法一格都不动。只补一次，用户删掉以后不再加回来。
    func upgraded() -> GridLayout {
        guard version < Self.currentVersion else { return self }
        var result = self
        if group(Kit.system.id) == nil { result.groups.append(Kit.system) }
        result.version = Self.currentVersion
        return result
    }

    private static func layers(for scope: LayoutScope) -> [LayoutScope] {
        var layers: [LayoutScope] = []
        if let app = scope.app {
            if scope.trigger != nil { layers.append(scope) }
            layers.append(LayoutScope(app: app))
        }
        if let trigger = scope.trigger { layers.append(LayoutScope(trigger: trigger)) }
        return layers
    }
}

public struct LayoutStore: Sendable {
    public let fileURL: URL
    public init(fileURL: URL) { self.fileURL = fileURL }
    public func load() -> GridLayout { (JSONFile.load(from: fileURL) ?? GridLayout.standard).upgraded() }
    public func save(_ layout: GridLayout) throws { try JSONFile.save(layout, to: fileURL) }
}

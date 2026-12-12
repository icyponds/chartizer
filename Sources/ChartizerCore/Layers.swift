import Foundation

/// Visual order of what's drawn on the price chart, back to front. Keys: "volume", "price", "ma" (the moving
/// averages), "st:<study id>" (an overlay indicator), "cmp:<symbol>" (a compare), "drawings". Only keys the user has
/// moved are stored; anything else takes its shipped place (`rank`). Indicator panes hold one indicator each, so
/// order only matters on the price chart.
enum LayerMove: String, CaseIterable, Identifiable {
    case front, forward, backward, back
    var id: String { rawValue }
    var title: String {
        switch self {
        case .front: "Bring to front"
        case .forward: "Bring forward"
        case .backward: "Send backward"
        case .back: "Send to back"
        }
    }
    var icon: String {
        switch self {
        case .front: "square.3.layers.3d.top.filled"
        case .forward: "square.2.layers.3d.top.filled"
        case .backward: "square.2.layers.3d.bottom.filled"
        case .back: "square.3.layers.3d.bottom.filled"
        }
    }
}

enum Layers {
    /// Shipped order: volume, volume profiles, price, averages, other overlays, compares, drawings.
    static func rank(_ key: String, studies: [Study]) -> Int {
        switch key {
        case "volume": return 0
        case "price": return 2
        case "ma": return 3
        case "drawings": return 6
        default:
            if key.hasPrefix("cmp:") { return 5 }
            if key.hasPrefix("st:"), let s = studies.first(where: { "st:\($0.id)" == key }) {
                return s.kind == .vpFixed || s.kind == .vpVisible ? 1 : 4
            }
            return 4
        }
    }

    /// The keys present on a chart, in shipped order.
    static func present(studies: [Study], hasAverages: Bool, compares: [String]) -> [String] {
        var keys = ["volume", "price"]
        if hasAverages { keys.append("ma") }
        keys += studies.filter(\.kind.overlay).map { "st:\($0.id)" }
        keys += compares.map { "cmp:\($0)" }
        keys.append("drawings")
        return keys.enumerated().sorted { (rank($0.element, studies: studies), $0.offset) < (rank($1.element, studies: studies), $1.offset) }
            .map(\.element)
    }

    /// The present keys back to front: the stored order first, then each key the user hasn't moved placed after
    /// the last key ranked at or below it.
    static func resolve(_ order: [String], present: [String], studies: [Study]) -> [String] {
        var out = order.filter { present.contains($0) }
        for k in present where !out.contains(k) {
            let r = rank(k, studies: studies)
            if let i = out.lastIndex(where: { rank($0, studies: studies) <= r }) { out.insert(k, at: i + 1) }
            else { out.insert(k, at: 0) }
        }
        return out
    }

    /// The order after moving `key`, or nil when it can't move that way.
    static func moved(_ order: [String], key: String, _ move: LayerMove, present: [String], studies: [Study]) -> [String]? {
        var cur = resolve(order, present: present, studies: studies)
        guard let i = cur.firstIndex(of: key) else { return nil }
        let to: Int
        switch move {
        case .front: to = cur.count - 1
        case .back: to = 0
        case .forward: to = i + 1
        case .backward: to = i - 1
        }
        guard to >= 0, to < cur.count, to != i else { return nil }
        cur.remove(at: i); cur.insert(key, at: to)
        return cur
    }

    /// Whether `key` can move that way (for disabling menu items).
    static func canMove(_ order: [String], key: String, _ move: LayerMove, present: [String], studies: [Study]) -> Bool {
        moved(order, key: key, move, present: present, studies: studies) != nil
    }

    /// A key's name for people and agents.
    static func title(_ key: String, studies: [Study]) -> String {
        switch key {
        case "volume": return "Volume"
        case "price": return "Price"
        case "ma": return "Moving averages"
        case "drawings": return "Drawings"
        default:
            if key.hasPrefix("cmp:") { return "Compare " + key.dropFirst(4) }
            if let s = studies.first(where: { "st:\($0.id)" == key }) { return s.kind.rawValue }
            return key
        }
    }
}

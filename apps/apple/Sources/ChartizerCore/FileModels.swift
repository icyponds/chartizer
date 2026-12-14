import Foundation

// The saved-file models run in the Rust core (core/chartizer-core: watchlist.rs, layouts.rs, portfolios.rs, theme.rs,
// strategies.rs, sync.rs; core/chartizer-ffi/src/swift_files.rs). Swift reads and writes the bytes and keeps the typed
// mirrors the UI observes; the core parses the files the way the Swift decoders did, applies the edits and writes the
// text, byte for byte what the Swift encoders wrote (FileModelTests checks it against the recorded Swift answers).

extension RustCore {
    /// `v` as Swift's encoder writes it (compact), sent as text so its numbers reach the core exactly.
    static func encoded<T: Encodable>(_ v: T) -> String? {
        (try? JSONEncoder().encode(v)).map { String(decoding: $0, as: UTF8.self) }
    }

    static func listsJSON(_ lists: [Watchlist], _ selected: UUID?) -> [String: Any] {
        ["lists": lists.map { ["id": $0.id.uuidString, "name": $0.name, "symbols": $0.symbols] as [String: Any] },
         "selected": selected?.uuidString ?? NSNull()]
    }

    static func lists(_ reply: [String: Any]) -> (lists: [Watchlist], selected: UUID?)? {
        guard let a = reply["lists"] as? [[String: Any]] else { return nil }
        var out: [Watchlist] = []
        for d in a {
            guard let id = (d["id"] as? String).flatMap(UUID.init(uuidString:)), let n = d["name"] as? String, let s = d["symbols"] as? [String] else { return nil }
            out.append(Watchlist(id: id, name: n, symbols: s))
        }
        return (out, (reply["selected"] as? String).flatMap(UUID.init(uuidString:)))
    }
}

extension LocalWatchlists {
    /// watchlists.json's contents as the app reads them; nil when unreadable or without a list.
    static func decode(_ d: Data) -> (lists: [Watchlist], selected: UUID?)? {
        guard let reply = RustCore.call("wlLoad", ["text": String(decoding: d, as: UTF8.self)]) else { return nil }
        return RustCore.lists(reply)
    }

    /// The file's text for these lists.
    static func text(_ lists: [Watchlist], selected: UUID?) -> String? {
        RustCore.call("wlSave", RustCore.listsJSON(lists, selected))?["text"] as? String
    }
}

extension Watchlist {
    /// A section edit (`{"op": "add" | "move" | "addSection" | "renameSection" | "removeSection" | "deleteSection", …}`).
    mutating func apply(_ op: [String: Any]) {
        var l = [self], sel: UUID? = id
        _ = Self.apply(["op": "edit", "edit": op], lists: &l, selected: &sel)
        if let w = l.first { self = w }
    }

    /// One of Store's list edits on `lists` and `selected` (watchlist.rs `Lists::apply`); returns the symbol to show
    /// when the edit opens one. Leaves both untouched when nothing changed.
    @discardableResult
    static func apply(_ op: [String: Any], lists: inout [Watchlist], selected: inout UUID?) -> String? {
        var req = RustCore.listsJSON(lists, selected)
        req["op"] = op
        guard let reply = RustCore.call("wlApply", req), let r = RustCore.lists(reply) else { return nil }
        if r.lists != lists { lists = r.lists }
        if r.selected != selected { selected = r.selected }
        return reply["symbol"] as? String
    }
}

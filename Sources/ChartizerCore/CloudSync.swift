import SwiftUI

// Sync of the config files through a shared folder: iCloud Drive (Mac: ~/Library/Mobile Documents/com~apple~CloudDocs/
// Chartizer; iPhone: the same folder, picked once in the Files picker). No CloudKit, so no paid developer account.
//
// The app keeps working on its local files (offline too). Every few seconds the engine compares each local file, its
// copy in the folder and the version both had at the last sync (the "base", kept locally), and merges three-way:
// item by item (a watchlist, a layout, a strategy, a setting), symbols added or removed on either side both count,
// and when both sides changed the same item the newer file wins. Nothing is lost for a deletion on one side and an
// edit on the other: the edit is kept. Before the folder's copy is overwritten it is kept as <name>.bak.

@MainActor final class CloudSync {
    static let shared = CloudSync()

    /// Files that sync, with the keys that stay per device (what this screen shows, panel widths, the sync switch).
    static let files: [(name: String, localOnly: Set<String>)] = [
        ("watchlists.json", ["selectedListID"]),
        ("layouts.json", ["current"]),
        ("strategies.json", []),
        ("portfolios.json", []),
        ("themes.json", []),
        ("settings.json", ["symbol", "interval", "watchlistWidth", "compareSymbols", "provider", "zoom"]),
        ("prefs.json", ["watchlist.colWidths", "aiControl", "sync.enabled", "sync.bookmark", "options.columns", "options.columns.phone",
                        "fin.tab"]),
    ]

    enum State: String { case off, idle, syncing, error, needsFolder }
    private(set) var state: State = .off
    private(set) var lastSync: Date?
    private(set) var lastError: String?
    private(set) var lastChanges: [String] = []
    weak var store: Store?
    private var timer: Timer?
    private var scopedURL: URL?

    var enabled: Bool { LocalPrefs.shared.bool("sync.enabled", default: Defaults.iCloudSync) }

    /// The synced folder: CHARTIZER_SYNC_DIR (tests), the picked folder on iPhone, iCloud Drive/Chartizer on the Mac.
    /// Test copies (another bundle id) use "Chartizer (test copy)" so they never touch the real files.
    var folder: URL? {
        if let p = ProcessInfo.processInfo.environment["CHARTIZER_SYNC_DIR"] { return URL(fileURLWithPath: p, isDirectory: true) }
        #if os(macOS)
        let name = Bundle.main.bundleIdentifier == "local.chartizer" ? "Chartizer" : "Chartizer (test copy)"
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
        #else
        return scopedURL ?? resolveBookmark()
        #endif
    }

    private var localDir: URL { LocalWatchlists.url.deletingLastPathComponent() }
    private var baseDir: URL { localDir.appendingPathComponent(".sync-base", isDirectory: true) }

    // MARK: Switching on and off

    func start(store: Store) {
        self.store = store
        if enabled { begin() } else { state = .off }
    }

    func setEnabled(_ on: Bool) {
        LocalPrefs.shared.set(on, forKey: "sync.enabled")
        if on { begin() } else { stop() }
    }

    private func begin() {
        guard folder != nil else { state = .needsFolder; return }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in MainActor.assumeIsolated { _ = CloudSync.shared.syncNow() } }
        syncNow()
    }

    private func stop() {
        timer?.invalidate(); timer = nil
        state = .off
    }

    #if os(iOS)
    /// The folder picked in the Files picker (iCloud Drive/Chartizer), remembered as a security-scoped bookmark.
    func setFolder(_ url: URL) {
        _ = url.startAccessingSecurityScopedResource()
        scopedURL = url
        if let b = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            LocalPrefs.shared.set(b.base64EncodedString(), forKey: "sync.bookmark")
        }
        if enabled { begin() }
    }

    private func resolveBookmark() -> URL? {
        guard let s = LocalPrefs.shared.string(forKey: "sync.bookmark"), let d = Data(base64Encoded: s) else { return nil }
        var stale = false
        guard let u = try? URL(resolvingBookmarkData: d, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
        _ = u.startAccessingSecurityScopedResource()
        scopedURL = u
        return u
    }
    #endif

    // MARK: Syncing

    /// One pass over every file. Returns the files that changed here (reloaded) or there (written).
    @discardableResult func syncNow() -> [String] {
        guard enabled, let dir = folder else { state = enabled ? .needsFolder : .off; return [] }
        state = .syncing
        var changed: [String] = [], reload: Set<String> = []
        do {
            (changed, reload) = try Self.pass(local: localDir, folder: dir, base: baseDir)
            state = .idle; lastError = nil; lastSync = Date()
        } catch {
            state = .error; lastError = error.localizedDescription
        }
        if !changed.isEmpty { lastChanges = changed }
        if !reload.isEmpty { store?.reloadSynced(reload) }
        return changed
    }

    /// One pass over every file between this device's folder `local`, the shared `folder` and the last synced versions
    /// in `base`. Returns what changed and the local files to reload.
    ///
    /// Files are compared without this device's own keys (`localOnly`): two devices that differ only there (each has
    /// another watchlist selected, say) are in sync. Comparing whole files made them rewrite the folder in turn on
    /// every pass, each putting back its own keys.
    static func pass(local localDir: URL, folder dir: URL, base baseDir: URL) throws -> (changed: [String], reload: Set<String>) {
        var changed: [String] = [], reload: Set<String> = []
        try coordinatedCreate(dir)
        try FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        for (name, localOnly) in files {
            let lURL = localDir.appendingPathComponent(name), rURL = dir.appendingPathComponent(name)
            let bURL = baseDir.appendingPathComponent(name)
            let L = try? Data(contentsOf: lURL)
            let R = coordinatedRead(rURL)
            let B = try? Data(contentsOf: bURL)
            // Compared as JSON, so a file saved with keys in another order isn't a change.
            let lr = equal(L, R, ignoring: localOnly), lb = equal(L, B, ignoring: localOnly), rb = equal(R, B, ignoring: localOnly)
            if lr { if let L, !equal(L, B) { try L.write(to: bURL, options: .atomic) }; continue }
            if lb, let R {                        // changed there only
                let merged = try keepLocalOnly(R, from: L, keys: localOnly)
                try merged.write(to: lURL, options: .atomic); try merged.write(to: bURL, options: .atomic)
                if !equal(merged, R, ignoring: localOnly) { try coordinatedWrite(merged, to: rURL) }
                reload.insert(name); changed.append("\(name) ← iCloud")
            } else if rb || R == nil, let L {     // changed here only (or the folder doesn't have it yet)
                try coordinatedWrite(L, to: rURL); try L.write(to: bURL, options: .atomic)
                changed.append("\(name) → iCloud")
            } else if let L, let R {                  // changed on both sides: merge
                let lNewer = modified(lURL) >= modified(rURL)
                let merged = try mergeJSON(base: B, local: L, remote: R, localNewer: lNewer, localOnly: localOnly)
                if merged != L { try merged.write(to: lURL, options: .atomic); reload.insert(name) }
                if !equal(merged, R, ignoring: localOnly) { try coordinatedWrite(merged, to: rURL) }
                try merged.write(to: bURL, options: .atomic)
                changed.append("\(name) merged")
            }
        }
        return (changed, reload)
    }

    /// Equal as JSON; with `ignoring`, top-level keys of an object that are left out of the comparison.
    static func equal(_ a: Data?, _ b: Data?, ignoring: Set<String>) -> Bool {
        if ignoring.isEmpty || a == b { return equal(a, b) }
        guard let a, let b, var x = try? JSONSerialization.jsonObject(with: a, options: [.fragmentsAllowed]) as? [String: Any],
              var y = try? JSONSerialization.jsonObject(with: b, options: [.fragmentsAllowed]) as? [String: Any] else { return equal(a, b) }
        for k in ignoring { x[k] = nil; y[k] = nil }
        return same(x, y)
    }

    static func equal(_ a: Data?, _ b: Data?) -> Bool {
        if a == b { return true }
        guard let a, let b, let x = try? JSONSerialization.jsonObject(with: a, options: [.fragmentsAllowed]),
              let y = try? JSONSerialization.jsonObject(with: b, options: [.fragmentsAllowed]) else { return false }
        return same(x, y)
    }

    private static func modified(_ u: URL) -> Date {
        (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }

    /// Takes the folder's version but keeps this device's own keys.
    private static func keepLocalOnly(_ remote: Data, from local: Data?, keys: Set<String>) throws -> Data {
        guard !keys.isEmpty, let local, var r = try? JSONSerialization.jsonObject(with: remote) as? [String: Any],
              let l = try? JSONSerialization.jsonObject(with: local) as? [String: Any] else { return remote }
        for k in keys { r[k] = l[k] }
        return try JSONSerialization.data(withJSONObject: r, options: [.prettyPrinted, .sortedKeys])
    }

    // MARK: File coordination (iCloud Drive may be writing the same file)

    private static func coordinatedRead(_ u: URL) -> Data? {
        #if os(macOS) || os(iOS)
        try? FileManager.default.startDownloadingUbiquitousItem(at: u)
        #endif
        var out: Data?, err: NSError?
        NSFileCoordinator().coordinate(readingItemAt: u, options: [], error: &err) { out = try? Data(contentsOf: $0) }
        return out
    }

    private static func coordinatedWrite(_ d: Data, to u: URL) throws {
        var err: NSError?, thrown: Error?
        NSFileCoordinator().coordinate(writingItemAt: u, options: .forReplacing, error: &err) { url in
            do {
                let fm = FileManager.default
                if fm.fileExists(atPath: url.path) {
                    let bak = url.appendingPathExtension("bak")
                    try? fm.removeItem(at: bak); try? fm.copyItem(at: url, to: bak)
                }
                try d.write(to: url, options: .atomic)
            } catch { thrown = error }
        }
        if let e = err ?? thrown { throw e }
    }

    private static func coordinatedCreate(_ dir: URL) throws {
        var err: NSError?, thrown: Error?
        NSFileCoordinator().coordinate(writingItemAt: dir, options: [], error: &err) {
            do { try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true) } catch { thrown = error }
        }
        if let e = err ?? thrown { throw e }
    }

    // MARK: Three-way JSON merge

    static func mergeJSON(base: Data?, local: Data, remote: Data, localNewer: Bool, localOnly: Set<String> = []) throws -> Data {
        let b = base.flatMap { try? JSONSerialization.jsonObject(with: $0, options: [.fragmentsAllowed]) }
        let l = try JSONSerialization.jsonObject(with: local, options: [.fragmentsAllowed])
        let r = try JSONSerialization.jsonObject(with: remote, options: [.fragmentsAllowed])
        var m = merge(b, l, r, localNewer)
        if var d = m as? [String: Any], let ld = l as? [String: Any] { for k in localOnly { d[k] = ld[k] }; m = d }
        return try JSONSerialization.data(withJSONObject: m, options: [.prettyPrinted, .sortedKeys, .fragmentsAllowed])
    }

    private static func same(_ a: Any?, _ b: Any?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (x?, y?): return (x as AnyObject).isEqual(y)
        default: return false
        }
    }

    static func merge(_ b: Any?, _ l: Any?, _ r: Any?, _ localNewer: Bool) -> Any? {
        if same(l, r) { return l }
        if same(l, b) { return r }
        if same(r, b) { return l }
        // Both changed.
        if let ld = l as? [String: Any], let rd = r as? [String: Any] {
            let bd = b as? [String: Any] ?? [:]
            var out: [String: Any] = [:]
            for k in Set(ld.keys).union(rd.keys) {
                switch (ld[k], rd[k]) {
                case (nil, let rv?): if !same(rv, bd[k]) || bd[k] == nil { out[k] = rv }      // deleted here, kept if edited there
                case (let lv?, nil): if !same(lv, bd[k]) || bd[k] == nil { out[k] = lv }
                case let (lv?, rv?): out[k] = merge(bd[k], lv, rv, localNewer)
                default: break
                }
            }
            return out
        }
        if let la = l as? [Any], let ra = r as? [Any] {
            if let m = mergeByID(b as? [Any] ?? [], la, ra, localNewer) { return m }
            if let m = mergeStrings(b as? [Any] ?? [], la, ra, localNewer) { return m }
        }
        return localNewer ? l : r
    }

    /// Arrays of objects with an "id" (watchlists, layouts, strategies): merged item by item.
    private static func mergeByID(_ b: [Any], _ l: [Any], _ r: [Any], _ localNewer: Bool) -> [Any]? {
        func byID(_ a: [Any]) -> [(String, Any)]? {
            var out: [(String, Any)] = []
            for x in a { guard let d = x as? [String: Any], let id = d["id"] as? String else { return nil }; out.append((id, x)) }
            return out
        }
        guard var lb = byID(l), let rb = byID(r) else { return nil }
        let bb = Dictionary(byID(b) ?? [], uniquingKeysWith: { a, _ in a })
        // First sync between two devices: items with the same name but different ids (each device's starter
        // "Watchlist", say) are the same item; they take the folder's id and their contents are combined. Items
        // without a name (moving averages) are the same item when everything but the id is equal, so each device's
        // default set doesn't end up on both twice.
        if bb.isEmpty {
            let rIDs = Set(rb.map(\.0))
            func sansID(_ x: Any) -> NSDictionary? { (x as? [String: Any]).map { var d = $0; d["id"] = nil; return d as NSDictionary } }
            for (k, (id, item)) in lb.enumerated() where !rIDs.contains(id) {
                let name = (item as? [String: Any])?["name"] as? String
                guard let match = rb.first(where: { r in
                          if let name { return (r.1 as? [String: Any])?["name"] as? String == name }
                          return sansID(r.1).map { $0.isEqual(sansID(item)) } ?? false
                      }),
                      !lb.contains(where: { $0.0 == match.0 }), var d = item as? [String: Any] else { continue }
                d["id"] = match.0
                lb[k] = (match.0, d)
            }
        }
        let lm = Dictionary(lb, uniquingKeysWith: { a, _ in a }), rm = Dictionary(rb, uniquingKeysWith: { a, _ in a })
        let order = (localNewer ? lb + rb : rb + lb).map(\.0)
        var seen = Set<String>(), out: [Any] = []
        for id in order where seen.insert(id).inserted {
            switch (lm[id], rm[id]) {
            case let (lv?, rv?): if let m = merge(bb[id], lv, rv, localNewer) { out.append(m) }
            case (let lv?, nil): if bb[id] == nil || !same(lv, bb[id]) { out.append(lv) }   // removed there unless edited here
            case (nil, let rv?): if bb[id] == nil || !same(rv, bb[id]) { out.append(rv) }
            default: break
            }
        }
        return out
    }

    /// Arrays of strings (a watchlist's symbols): additions and removals from both sides.
    private static func mergeStrings(_ b: [Any], _ l: [Any], _ r: [Any], _ localNewer: Bool) -> [Any]? {
        guard let ls = l as? [String], let rs = r as? [String] else { return nil }
        let bs = Set(b as? [String] ?? [])
        let first = localNewer ? ls : rs, other = localNewer ? rs : ls
        let otherSet = Set(other), firstSet = Set(first)
        var out = first.filter { !(bs.contains($0) && !otherSet.contains($0)) }   // drop what the other side removed
        for (i, s) in other.enumerated() where !firstSet.contains(s) && !bs.contains(s) {   // add what the other side added
            let anchor = i > 0 ? out.firstIndex(of: other[i - 1]).map { $0 + 1 } : 0
            out.insert(s, at: min(anchor ?? out.count, out.count))
        }
        return out
    }

    // MARK: Export / import (without iCloud)

    /// Every synced file in one JSON document.
    func exportBundle() throws -> Data {
        var files: [String: Any] = [:]
        for (name, _) in Self.files {
            if let d = try? Data(contentsOf: localDir.appendingPathComponent(name)),
               let o = try? JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed]) { files[name] = o }
        }
        return try JSONSerialization.data(withJSONObject: ["chartizer": 1, "files": files], options: [.prettyPrinted, .sortedKeys])
    }

    /// Merges an exported document into this device's files (nothing here is dropped). Returns the files changed.
    @discardableResult func importBundle(_ data: Data) throws -> [String] {
        guard let o = try JSONSerialization.jsonObject(with: data) as? [String: Any], let files = o["files"] as? [String: Any] else {
            throw NSError(domain: "Chartizer", code: 1, userInfo: [NSLocalizedDescriptionKey: "Not a Chartizer settings file"])
        }
        var changed: [String] = []
        for (name, localOnly) in Self.files {
            guard let incoming = files[name] else { continue }
            let rd = try JSONSerialization.data(withJSONObject: incoming, options: [.prettyPrinted, .sortedKeys, .fragmentsAllowed])
            let u = localDir.appendingPathComponent(name)
            let merged: Data
            if let ld = try? Data(contentsOf: u) {
                merged = try Self.mergeJSON(base: nil, local: ld, remote: rd, localNewer: false, localOnly: localOnly)
                if merged == ld { continue }
            } else { merged = rd }
            try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
            try merged.write(to: u, options: .atomic)
            changed.append(name)
        }
        if !changed.isEmpty { store?.reloadSynced(Set(changed)) }
        return changed
    }

    var status: [String: Any] {
        ["enabled": enabled, "state": state.rawValue, "folder": folder?.path ?? NSNull(),
         "last_sync": lastSync.map { ISO8601DateFormatter().string(from: $0) } ?? NSNull(),
         "last_changes": lastChanges, "error": lastError ?? NSNull(), "files": Self.files.map(\.name)]
    }
}

extension Store {
    /// Reads synced files back in after a merge brought in changes from another device.
    func reloadSynced(_ names: Set<String>) {
        if names.contains("watchlists.json"), let w = LocalWatchlists.load() {
            if watchlists != w.lists { watchlists = w.lists }
            if let id = selectedListID, !w.lists.contains(where: { $0.id == id }) { selectedListID = w.lists.first?.id }
            syncPortfoliosList()
        }
        if names.contains("layouts.json") { loadLayouts() }
        if names.contains("strategies.json") { options.saved = StrategiesFile.load() }
        if names.contains("portfolios.json") { let p = PortfoliosFile.load(); if p != portfolios { portfolios = p } }
        if names.contains("themes.json") { CustomThemes.shared.reload(); dropMissingCustomThemes() }
        if names.contains("prefs.json") {
            LocalPrefs.shared.reload()
            let raw = LocalPrefs.shared.stringArray(forKey: "tf.favorites")
            favoriteIntervals = raw.map { r in Interval.allCases.filter { r.contains($0.rawValue) } } ?? Defaults.favoriteIntervals
            hiddenSeries = Set(LocalPrefs.shared.stringArray(forKey: "chart.hidden") ?? [])
            let lo = LocalPrefs.shared.stringArray(forKey: "chart.layers") ?? Defaults.layerOrder
            if lo != layerOrder { layerOrder = lo }
            let tz = LocalPrefs.shared.string(forKey: "chart.timeZone") ?? Defaults.chartTimeZone
            if tz != chartTimeZone { chartTimeZone = tz }
            let sl = LocalPrefs.shared.bool("chart.showLocalTime", default: Defaults.showLocalTime)
            if sl != showLocalTime { showLocalTime = sl }
            let rm = (LocalPrefs.shared.object(forKey: "chart.rightMargin") as? Int) ?? Defaults.rightMargin
            if rm != rightMargin { rightMargin = rm }
            collapsedSections = Set(LocalPrefs.shared.stringArray(forKey: "watchlist.collapsed") ?? [])
        }
        if names.contains("settings.json") { reloadSharedUIState() }
    }
}

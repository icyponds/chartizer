import SwiftUI

/// The user's own files (watchlists, layouts, settings, prefs.json, portfolios, strategies, themes, the grid), read
/// and written by the core's one rule (chartizer_core::userfile): a file that doesn't read is moved aside next to
/// itself (`<name>-damaged-<date and time>.json`), never written over, and the user is told; saves are whole (a
/// temporary file renamed over the old one). A synced file that didn't read comes back from the sync folder's copy
/// when that one reads ("restored from your sync folder"). The same rule runs on Linux, Windows and Android.
enum UserFile {
    /// The file's bytes; nil when it is missing, or didn't read and was moved aside. A synced file that didn't read is
    /// restored from the sync folder's copy when sync is on and that copy reads (the core checks it and gives the
    /// notice). prefs.json isn't: it holds the sync switch.
    static func read(_ url: URL) -> Data? {
        let shell = url.lastPathComponent != "prefs.json"
        guard let r = RustCore.call("userFileRead", ["path": url.path, "shellRestore": shell]) else { return nil }
        if let t = r["text"] as? String { return Data(t.utf8) }
        guard let name = r["restore"] as? String else { return nil }
        let copy: Any = CloudSync.folderCopy(name) ?? NSNull()
        return (RustCore.call("userFileRestore", ["path": url.path, "text": copy])?["text"] as? String).map { Data($0.utf8) }
    }

    /// Saves the file whole; false when it couldn't be (told through `notices` too).
    @discardableResult static func write(_ d: Data, to url: URL) -> Bool {
        RustCore.call("userFileSave", ["path": url.path, "text": String(decoding: d, as: UTF8.self)]).map { $0["error"] == nil } ?? false
    }

    /// What happened to the user's files since the last call (a damaged file moved aside, a save that failed).
    static func notices() -> [String] {
        RustCore.call("userFileNotices", [:])?["notices"] as? [String] ?? []
    }
}

/// Shows `UserFile.notices` in an alert as they come (checked every two seconds).
struct UserFileNotices: ViewModifier {
    @StateVar private var shown: [String] = []

    func body(content: Content) -> some View {
        content
            .task {
                while !Task.isCancelled {
                    let n = UserFile.notices()
                    if !n.isEmpty { shown += n }
                    try? await Task.sleep(for: .seconds(2))
                }
            }
            .alert("Your files", isPresented: Binding(get: { !shown.isEmpty }, set: { if !$0 { shown = [] } })) {
                Button("OK") { shown = [] }
            } message: {
                Text(shown.joined(separator: "\n\n"))
            }
    }
}

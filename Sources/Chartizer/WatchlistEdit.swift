import SwiftUI
import AppKit

// Section editing for watchlists. Sections are "###NAME" rows: a section holds every
// ticker below its header until the next header. Tickers above the first header belong to no section.

extension Watchlist {
    static func isHeader(_ s: String) -> Bool { s.hasPrefix("###") }
    static func header(_ name: String) -> String { "###" + name.trimmingCharacters(in: .whitespaces).uppercased() }

    var sections: [String] { symbols.filter(Self.isHeader).map { String($0.dropFirst(3)) } }

    func section(of symbol: String) -> String? {
        guard let i = symbols.firstIndex(of: symbol) else { return nil }
        return symbols[..<i].last(where: Self.isHeader).map { String($0.dropFirst(3)) }
    }

    /// Index just past the last row of a section (where a new ticker for that section goes).
    private func endIndex(ofSection name: String) -> Int? {
        guard let h = symbols.firstIndex(of: "###" + name) else { return nil }
        return symbols[(h + 1)...].firstIndex(where: Self.isHeader) ?? symbols.count
    }

    /// Adds a ticker at the end of a section, or at the very end of the list when section is nil.
    mutating func add(_ symbol: String, toSection name: String?) {
        guard !symbol.isEmpty, !symbols.contains(symbol) else { return }
        if let name, let at = endIndex(ofSection: name) { symbols.insert(symbol, at: at) } else { symbols.append(symbol) }
    }

    mutating func move(_ symbol: String, toSection name: String?) {
        guard symbols.contains(symbol) else { return }
        symbols.removeAll { $0 == symbol }
        add(symbol, toSection: name)
    }

    /// New section at the end, or right above `before` (a ticker row).
    mutating func addSection(_ name: String, before: String? = nil) {
        let h = Self.header(name)
        guard h.count > 3, !symbols.contains(h) else { return }
        if let b = before, let i = symbols.firstIndex(of: b) { symbols.insert(h, at: i) } else { symbols.append(h) }
    }

    mutating func renameSection(_ old: String, to new: String) {
        let h = Self.header(new)
        guard h.count > 3, !symbols.contains(h), let i = symbols.firstIndex(of: "###" + old) else { return }
        symbols[i] = h
    }

    /// Removes the header only; its tickers join the section above.
    mutating func removeSection(_ name: String) { symbols.removeAll { $0 == "###" + name } }

    /// Removes the header and every ticker in the section.
    mutating func deleteSectionAndTickers(_ name: String) {
        guard let h = symbols.firstIndex(of: "###" + name), let end = endIndex(ofSection: name) else { return }
        symbols.removeSubrange(h..<end)
    }
}

extension Store {
    func editCurrentList(_ change: (inout Watchlist) -> Void) {
        guard let i = watchlists.firstIndex(where: { $0.id == currentList?.id }) else { return }
        change(&watchlists[i])
    }

    /// Adds a ticker (or formula) to the current list, in a section or at the end, and opens it.
    func add(_ raw: String, toSection section: String?) {
        // Keep spaces inside formulas ("US10Y - US02Y"); plain tickers have none.
        let s = raw.trimmingCharacters(in: .whitespaces).uppercased()
        guard !s.isEmpty else { return }
        editCurrentList { $0.add(s, toSection: section) }
        selectedSymbol = s
    }
}

/// "Add to watchlist" button that asks which section to put the ticker in.
struct AddToWatchlistMenu: View {
    @Environment(Store.self) private var store
    let symbol: () -> String
    var onDone: () -> Void = {}

    var body: some View {
        let sections = store.currentList?.sections ?? []
        if sections.isEmpty {
            Button("Add to watchlist") { store.add(symbol(), toSection: nil); onDone() }
        } else {
            Menu("Add to watchlist…") {
                Section("Add to section") {
                    ForEach(sections, id: \.self) { s in
                        Button(s.capitalized) { store.add(symbol(), toSection: s); onDone() }
                    }
                }
                Divider()
                Button("Add to end of list") { store.add(symbol(), toSection: nil); onDone() }
            }
            .fixedSize()
        }
    }
}

/// Name prompt used for new / renamed sections.
struct SectionNameSheet: View {
    let title: String
    @StateVar var name: String
    var placeholder = "Section name"
    let onSave: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            TextField(placeholder, text: $name).textFieldStyle(.roundedBorder).frame(width: 260)
                .onSubmit { save() }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save() }.keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(16)
        .dismissOnOutsideClick()
    }

    private func save() {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        onSave(n); dismiss()
    }
}


// MARK: - Click outside to close

/// For sheets: a click anywhere outside the sheet (on the main window) closes it, as does Esc.
struct DismissOnOutsideClick: ViewModifier {
    @Environment(\.dismiss) private var dismiss
    @StateVar private var monitor: Any?
    @StateVar private var host = WindowBox()

    final class WindowBox { weak var window: NSWindow? }

    func body(content: Content) -> some View {
        content
            .background(WindowGrabber(box: host))
            .background(Button("") { dismiss() }.keyboardShortcut(.cancelAction).opacity(0).frame(width: 0, height: 0))
            .onAppear {
                guard monitor == nil else { return }
                let box = host
                monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { e in
                    // Clicks on other windows (the chart window behind the sheet) close it; menus and popovers don't count.
                    if let mine = box.window, let w = e.window, w !== mine, w.attachedSheet === mine || mine.sheetParent === w {
                        DispatchQueue.main.async { dismiss() }
                        return nil
                    }
                    return e
                }
            }
            .onDisappear { if let m = monitor { NSEvent.removeMonitor(m); monitor = nil } }
    }

    private struct WindowGrabber: NSViewRepresentable {
        let box: WindowBox
        func makeNSView(context: Context) -> NSView {
            let v = NSView()
            DispatchQueue.main.async { box.window = v.window }
            return v
        }
        func updateNSView(_ v: NSView, context: Context) { if box.window == nil { box.window = v.window } }
    }
}

extension View {
    func dismissOnOutsideClick() -> some View { modifier(DismissOnOutsideClick()) }
}

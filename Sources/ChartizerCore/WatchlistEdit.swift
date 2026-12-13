import SwiftUI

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
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).glassButton()
                Button("Save") { save() }.keyboardShortcut(.defaultAction).glassProminentButton()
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

extension Store {
    /// Adds a symbol to any watchlist (not the automatic Portfolios list), in a section or at the end.
    func add(_ raw: String, toList id: UUID, section: String?) {
        let s = raw.trimmingCharacters(in: .whitespaces).uppercased()
        guard !s.isEmpty, let i = watchlists.firstIndex(where: { $0.id == id }), !watchlists[i].isPortfolios,
              !watchlists[i].symbols.contains(s) else { return }
        watchlists[i].add(s, toSection: section)
        Task { await refreshQuotes() }
    }
}

/// A search result's buttons: + (add to the current watchlist, into a section, or to another list; a check when it's
/// already in the list) and compare (the toolbar's compare icon).
struct SearchHitButtons: View {
    @Environment(Store.self) private var store
    let symbol: String
    var onDone: () -> Void = {}
    /// Replaces the default compare (add it and call onDone), e.g. to show the chart afterwards on iPhone.
    var onCompare: ((String) -> Void)? = nil

    var body: some View {
        HStack(spacing: 2) {
            let list = store.currentList
            if let list, list.symbols.contains(symbol.uppercased()) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.secondary).frame(width: 26, height: 22)
                    .help("In \(list.name)")
            } else {
                Menu {
                    if let list, !list.isPortfolios {
                        Section("Add to \(list.name)") {
                            ForEach(list.sections, id: \.self) { s in
                                Button(s.capitalized) { store.add(symbol, toSection: s); onDone() }
                            }
                            Button(list.sections.isEmpty ? "Add" : "End of list") { store.add(symbol, toSection: nil); onDone() }
                        }
                    }
                    let others = store.watchlists.filter { $0.id != list?.id && !$0.isPortfolios }
                    if !others.isEmpty {
                        Menu("Other watchlist") {
                            ForEach(others) { w in
                                if w.sections.isEmpty {
                                    Button(w.name) { store.add(symbol, toList: w.id, section: nil); onDone() }
                                        .disabled(w.symbols.contains(symbol.uppercased()))
                                } else {
                                    Menu(w.name) {
                                        ForEach(w.sections, id: \.self) { s in Button(s.capitalized) { store.add(symbol, toList: w.id, section: s); onDone() } }
                                        Button("End of list") { store.add(symbol, toList: w.id, section: nil); onDone() }
                                    }
                                    .disabled(w.symbols.contains(symbol.uppercased()))
                                }
                            }
                        }
                    }
                } label: {
                    Image(systemName: "plus").frame(width: 26, height: 22)
                }
                .borderlessMenu()
                .menuIndicator(.hidden)
                #if os(macOS)
                .fixedSize()
                #endif
                .help("Add to watchlist (⌥Return)")
            }
            Button { if let onCompare { onCompare(symbol) } else { store.addCompare(symbol); onDone() } } label: {
                Image(systemName: "plus.circle").frame(width: 26, height: 22)
            }
            .buttonStyle(.borderless)
            .help("Compare with the chart (⌘Return)")
        }
    }
}

import SwiftUI

/// Portfolios: pick one, edit its holdings, start and options, see how the weights drifted, chart it.
struct PortfolioView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @StateVar private var selected: UUID?
    @StateVar private var draft = Portfolio(name: "")
    @StateVar private var confirmDelete = false

    private var saved: Portfolio? { store.portfolios.first { $0.id == selected } }
    private var dirty: Bool { saved.map { $0 != draft } ?? true }

    var body: some View {
        #if os(iOS)
        NavigationStack {
            content
                .navigationTitle("Portfolios").navigationBarTitleDisplayMode(.inline)
                .scrollDismissesKeyboard(.interactively)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                    ToolbarItem(placement: .primaryAction) { newButton }
                    // The number pad has no return key.
                    ToolbarItemGroup(placement: .keyboard) {
                        Spacer()
                        Button("Done") { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
                    }
                }
        }
        #else
        VStack(spacing: 0) {
            HStack {
                Text("Portfolios").font(.title3.weight(.semibold))
                Spacer()
                newButton
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding([.horizontal, .top], 16).padding(.bottom, 8)
            content
        }
        .frame(width: 600, height: 640)
        #endif
    }

    private var newButton: some View {
        Button { newPortfolio() } label: { Label("New portfolio", systemImage: "plus") }
    }

    @ViewBuilder private var content: some View {
        Form {
            if !store.portfolios.isEmpty {
                Picker("Portfolio", selection: Binding(get: { selected }, set: { pick($0) })) {
                    ForEach(store.portfolios) { Text($0.name).tag(Optional($0.id)) }
                    if saved == nil { Text("New: \(draft.name)").tag(Optional<UUID>.none) }
                }
            }
            Section("Start") {
                TextField("Name", text: $draft.name)
                DatePicker("Bought on", selection: $draft.start, in: ...Date(), displayedComponents: .date)
                LabeledContent("Starting value") {
                    TextField("", value: $draft.startValue, format: .number).multilineTextAlignment(.trailing)
                    #if os(iOS)
                        .keyboardType(.decimalPad)
                    #endif
                }
                LabeledContent("Base currency") {
                    TextField("USD", text: $draft.base).multilineTextAlignment(.trailing)
                }
                Picker("Rebalance", selection: $draft.rebalance) { ForEach(Rebalance.allCases) { Text($0.title).tag($0) } }
                Toggle("Dividends (total return)", isOn: $draft.dividends)
            }
            Section {
                ForEach($draft.holdings) { $h in HoldingRow(holding: $h) { draft.holdings.removeAll { $0.id == h.id } } }
                Button { draft.holdings.append(Holding(symbol: "", weight: max(0, min(100, 100 - draft.longWeight)))) } label: {
                    Label("Add holding", systemImage: "plus.circle")
                }
            } header: { Text("Holdings") } footer: {
                Text(String(format: "Long %.4g %% · short %.4g %% · cash %.4g %%. A short's proceeds are held as cash. Currency only for holdings not in %@.",
                            draft.longWeight, draft.shortWeight, draft.cashWeight, draft.base.isEmpty ? "USD" : draft.base.uppercased()))
            }
            if let r = saved.flatMap({ PortfolioBook.shared.result($0.id) }), !dirty, r.weights.last?.count == draft.holdings.count {
                composition(r)
            }
            Section {
                ForEach(draft.problems, id: \.self) { Text($0).foregroundStyle(.orange) }
                HStack {
                    Button(saved == nil ? "Save" : "Save changes") { save() }.disabled(!dirty || !draft.problems.isEmpty)
                    if saved != nil && dirty { Button("Revert") { if let s = saved { draft = s } } }
                    Spacer()
                    if saved != nil { Button("Delete", role: .destructive) { confirmDelete = true } }
                }
                if let s = saved, !dirty {
                    Button { store.selectedSymbol = s.symbol; dismiss() } label: { Label("Chart \(s.symbol)", systemImage: "chart.xyaxis.line") }
                    Button {
                        if store.selectedSymbol != s.symbol { store.selectedSymbol = s.symbol }
                        store.addCompare(s.geoSymbol); dismiss()
                    } label: { Label("Compare with its geometric-mean index", systemImage: "plus.forwardslash.minus") }
                    Button {
                        if store.selectedSymbol != s.symbol { store.selectedSymbol = s.symbol }
                        if !store.studies.contains(where: { $0.kind == .netVolume }) { store.studies.append(store.newStudy(.netVolume)) }
                        dismiss()
                    } label: { Label("Show net dollar volume", systemImage: "chart.bar") }
                }
            } footer: {
                Text("Value is buy-and-hold from the start: shares are fixed at the first bar's open and the weights drift (or reset when rebalancing). Candle highs and lows are bounds: every holding at its extreme at once.")
            }
        }
        .formStyle(.grouped)
        .onAppear {
            let cur = store.selectedSymbol.flatMap { store.portfolio($0) } ?? store.portfolios.first
            if let cur { pick(cur.id) } else { newPortfolio() }
        }
        .confirmationDialog("Delete \(draft.name)?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) {
                store.portfolios.removeAll { $0.id == selected }
                if let f = store.portfolios.first { pick(f.id) } else { newPortfolio() }
            }
        }
    }

    private func composition(_ r: PortfolioResult) -> some View {
        Section {
            ForEach(Array(draft.holdings.enumerated()), id: \.element.id) { k, h in
                HStack {
                    Text(SymbolMap.display(h.symbol)).frame(maxWidth: .infinity, alignment: .leading)
                    Text(String(format: "%@%.1f %%", h.short ? "−" : "", h.weight)).foregroundStyle(.secondary).frame(width: 70, alignment: .trailing)
                    Text(String(format: "%.1f %%", (r.weights.last?[k] ?? 0) * 100)).frame(width: 70, alignment: .trailing)
                    Text(r.pnl.indices.contains(k) ? signed(r.pnl[k]) : "–")
                        .foregroundStyle((r.pnl[safe: k] ?? 0) >= 0 ? Color(hex: Palette.up) : Color(hex: Palette.down))
                        .frame(width: 90, alignment: .trailing)
                }
                .monospacedDigit()
            }
            if let v = r.bars.last?.close {
                HStack {
                    Text("Value").frame(maxWidth: .infinity, alignment: .leading)
                    Text(String(format: "%.2f (%@%.2f %%)", v, v >= draft.startValue ? "+" : "", (v / draft.startValue - 1) * 100)).monospacedDigit()
                }.font(.callout.weight(.semibold))
            }
        } header: {
            HStack {
                Text("Now"); Spacer()
                Text("start").frame(width: 70, alignment: .trailing); Text("now").frame(width: 70, alignment: .trailing)
                Text("P&L").frame(width: 90, alignment: .trailing)
            }
        } footer: {
            if let s = r.startedAt {
                Text("Started \(s.formatted(date: .abbreviated, time: .omitted))" + (r.rebalances.isEmpty ? "" : ", rebalanced \(r.rebalances.count)×") + " (as of the last chart of it).")
            }
        }
    }

    private func signed(_ v: Double) -> String { (v >= 0 ? "+" : "−") + String(format: "%.2f", abs(v)) }

    private func pick(_ id: UUID?) {
        selected = id
        if let p = store.portfolios.first(where: { $0.id == id }) { draft = p }
    }

    private func newPortfolio() {
        selected = nil
        draft = Portfolio(name: store.newPortfolioName(), holdings: [Holding(symbol: "SPY", weight: 60), Holding(symbol: "TLT", weight: 40)])
    }

    private func save() {
        draft.base = draft.base.trimmingCharacters(in: .whitespaces).uppercased()
        if draft.base.isEmpty { draft.base = "USD" }
        draft.holdings = draft.holdings.map { var h = $0; h.symbol = h.symbol.trimmingCharacters(in: .whitespaces).uppercased()
            h.currency = h.currency.map { $0.trimmingCharacters(in: .whitespaces).uppercased() }.flatMap { $0.isEmpty ? nil : $0 }; return h }
        if let i = store.portfolios.firstIndex(where: { $0.id == draft.id }) { store.portfolios[i] = draft } else { store.portfolios.append(draft) }
        selected = draft.id
    }
}

private struct HoldingRow: View {
    @Binding var holding: Holding
    let remove: () -> Void

    private var symbol: some View {
        TextField("Symbol", text: $holding.symbol)
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.characters).textFieldStyle(.roundedBorder)
            #endif
    }
    private var weight: some View {
        HStack(spacing: 3) {
            TextField("%", value: $holding.weight, format: .number).multilineTextAlignment(.trailing).frame(width: 60)
                #if os(iOS)
                .keyboardType(.decimalPad).textFieldStyle(.roundedBorder)
                #endif
            Text("%").foregroundStyle(.secondary)
        }
    }
    private var side: some View {
        Picker("", selection: $holding.short) { Text("Long").tag(false); Text("Short").tag(true) }
            .labelsHidden().pickerStyle(.segmented).frame(maxWidth: 140)
    }
    private var currency: some View {
        TextField("Currency", text: Binding(get: { holding.currency ?? "" }, set: { holding.currency = $0.isEmpty ? nil : $0 }))
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.characters).textFieldStyle(.roundedBorder).frame(width: 96)
            #else
            .frame(width: 64)
            #endif
            .help("Only for a holding that doesn't trade in the base currency (EUR, JPY…)")
    }
    private var removeButton: some View {
        Button(role: .destructive, action: remove) { Image(systemName: "minus.circle.fill") }
            .buttonStyle(.borderless).foregroundStyle(.red)
    }

    var body: some View {
        #if os(iOS)
        // Two lines on the phone: symbol and weight, then side and currency.
        VStack(spacing: 8) {
            HStack(spacing: 8) { symbol; weight; removeButton }
            HStack(spacing: 8) { side; Spacer(); currency }
        }
        .padding(.vertical, 2)
        #else
        HStack(spacing: 8) { symbol; weight; side.frame(width: 110); currency; removeButton }
        #endif
    }
}

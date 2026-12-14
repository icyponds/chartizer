import SwiftUI

/// A context menu item, built when the menu opens.
enum MenuEntry {
    case action(String, icon: String? = nil, enabled: Bool = true, destructive: Bool = false, () -> Void)
    case submenu(String, [MenuEntry])
    case divider
}

extension View {
    /// A right-click (long-press on iOS) menu whose items are built once, when it opens. On the Mac it's a plain
    /// AppKit menu: live price ticks and pointer moves re-render the chart many times a second, and a SwiftUI
    /// context menu whose view re-renders gets rebuilt while open (submenus close, items jump), so nothing can be
    /// picked. On iOS it's the SwiftUI context menu, built from the same items.
    func stableContextMenu(_ items: @escaping () -> [MenuEntry]) -> some View {
        #if os(macOS)
        overlay(RightClickCatcher(items: items))
        #else
        contextMenu { MenuEntryViews(entries: items(), depth: 0) }
        #endif
    }
}

#if os(iOS)
private struct MenuEntryViews: View {
    let entries: [MenuEntry]
    let depth: Int
    var body: some View {
        ForEach(Array(entries.enumerated()), id: \.offset) { _, e in
            switch e {
            case let .action(t, icon, enabled, destructive, f):
                Button(role: destructive ? .destructive : nil, action: f) {
                    if let icon { Label(t, systemImage: icon) } else { Text(t) }
                }
                .disabled(!enabled)
            case let .submenu(t, sub):
                // A flat group at the top reads best as a section; nested groups as submenus.
                if depth == 0, !sub.contains(where: { if case .submenu = $0 { return true }; return false }) {
                    Section(t) { MenuEntryViews(entries: sub, depth: depth + 1) }
                } else {
                    Menu(t) { MenuEntryViews(entries: sub, depth: depth + 1) }
                }
            case .divider: Divider()
            }
        }
    }
}
#else
private struct RightClickCatcher: NSViewRepresentable {
    let items: () -> [MenuEntry]
    func makeNSView(context: Context) -> CatcherView { let v = CatcherView(); v.items = items; return v }
    func updateNSView(_ v: CatcherView, context: Context) { v.items = items }

    final class CatcherView: NSView {
        var items: () -> [MenuEntry] = { [] }
        private var targets: [MenuTarget] = []
        /// Only right clicks (and control-clicks) land here; everything else goes through to the view underneath.
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let e = NSApp.currentEvent else { return nil }
            let right = e.type == .rightMouseDown || e.type == .rightMouseUp
                || (e.type == .leftMouseDown && e.modifierFlags.contains(.control))
            return right ? super.hitTest(point) : nil
        }
        override func menu(for event: NSEvent) -> NSMenu? {
            targets = []
            let entries = items()
            return entries.isEmpty ? nil : build(entries)
        }
        private func build(_ entries: [MenuEntry]) -> NSMenu {
            let m = NSMenu(); m.autoenablesItems = false
            for e in entries {
                switch e {
                case let .action(t, icon, enabled, _, f):
                    let t2 = MenuTarget(f); targets.append(t2)
                    let it = NSMenuItem(title: t, action: #selector(MenuTarget.run), keyEquivalent: "")
                    it.target = t2; it.isEnabled = enabled
                    if let icon { it.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil) }
                    m.addItem(it)
                case let .submenu(t, sub):
                    let it = NSMenuItem(title: t, action: nil, keyEquivalent: ""); it.submenu = build(sub); m.addItem(it)
                case .divider: m.addItem(.separator())
                }
            }
            return m
        }
    }

    final class MenuTarget: NSObject {
        let f: () -> Void
        init(_ f: @escaping () -> Void) { self.f = f }
        @objc func run() { f() }
    }
}
#endif

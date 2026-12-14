import AppKit
import Foundation

// The MCP tool that opens the Settings window (SettingsSections.swift) on a section. Registered in AppCommands.all.
// Reading and changing the settings is the core's (control/mac_settings.rs, CoreControl.settings): keys, sign-ins,
// the FRED key and the AI-control switch are never readable or settable.

@MainActor
enum SettingsCommands {
    private static func section(_ raw: String) throws -> SettingsSection {
        let r = raw.lowercased().replacingOccurrences(of: " ", with: "_")
        if let s = SettingsSection.allCases.first(where: { $0.rawValue == r || $0.title.lowercased().replacingOccurrences(of: " ", with: "_") == r }) { return s }
        if r == "data_sources" || r == "brokers" { return .data }
        throw ControlError("Unknown section \(raw): use \(SettingsSection.allCases.map(\.rawValue).joined(separator: ", "))")
    }

    static func add(_ c: inout [AppCommand]) {
        let names = SettingsSection.allCases.map(\.rawValue)
        c.append(AppCommand(name: "open_settings") { (s: Store, a: CommandArgs) async throws -> Any in
            let win = NSApp.windows.first { $0.identifier?.rawValue == "chartizer.settings" }
            if a.bool("close") == true { win?.performClose(nil); return "closed" }
            if let r = a.optString("section") { s.settingsSection = try section(r) }
            if let win, win.isVisible { win.makeKeyAndOrderFront(nil) } else { s.settingsOpenRequest += 1 }
            return ["section": s.settingsSection.rawValue, "sections": names]
        })
    }
}

import Foundation

/// Which devices the local API (test scripts) may drive.
///
/// Emulators and Simulators: always. Real phones: only after you switch "Scripts" on for
/// that phone in PhoneDeck's device list. It's set only in the app, never through the API,
/// so a script can't give itself a real phone (they hold real accounts and can't be reset).
enum ScriptAccess {
    static let defaultsKey = "scriptsAllowedRealDevices"   // comma-separated serials / UDIDs

    static func allowedRealDevices() -> Set<String> {
        Set((UserDefaults.standard.string(forKey: defaultsKey) ?? "").split(separator: ",").map(String.init))
    }

    static func isAllowed(_ d: Device) -> Bool {
        d.kind != .phone || allowedRealDevices().contains(d.id)
    }

    static func set(_ id: String, allowed: Bool) {
        var s = allowedRealDevices()
        if allowed { s.insert(id) } else { s.remove(id) }
        UserDefaults.standard.set(s.sorted().joined(separator: ","), forKey: defaultsKey)
        AppLog.write("api", "scripts \(allowed ? "allowed" : "not allowed") on real device \(id.prefix(8))")
    }
}

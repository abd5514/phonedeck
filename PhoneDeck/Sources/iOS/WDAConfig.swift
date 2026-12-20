import Foundation

/// Where WebDriverAgent lives and how to sign it.
///
/// Paths come from this source file's location (it's a personal tool built on this Mac),
/// the signing team from `local-config.json` next to PLAN.md (not committed; see
/// `local-config.example.json`).
struct WDAConfig {
    let root: URL            // …/phone-control
    let teamID: String
    let bundleID: String

    var project: URL { root.appendingPathComponent("vendor/WebDriverAgent/WebDriverAgent.xcodeproj") }
    var derivedData: URL { root.appendingPathComponent("build/wda-device") }
    /// Simulator builds: unsigned, separate from the phone build.
    var simulatorDerivedData: URL { root.appendingPathComponent("build/wda-sim") }

    // #filePath = …/phone-control/PhoneDeck/Sources/iOS/WDAConfig.swift
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    /// Simulators need no signing, so no local-config.json.
    static func forSimulator() throws -> WDAConfig {
        guard FileManager.default.fileExists(atPath: root.appendingPathComponent("vendor/WebDriverAgent").path) else {
            throw SessionError("WebDriverAgent is missing at \(root.path)/vendor/WebDriverAgent.")
        }
        return WDAConfig(root: root, teamID: "", bundleID: "")
    }

    static func load() throws -> WDAConfig {
        let configURL = root.appendingPathComponent("local-config.json")
        guard let data = try? Data(contentsOf: configURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: String],
              let team = json["wdaTeamID"], let bundle = json["wdaBundleID"] else {
            throw SessionError("Missing or invalid \(configURL.path). Copy local-config.example.json to local-config.json and fill in your signing team.")
        }
        guard FileManager.default.fileExists(atPath: root.appendingPathComponent("vendor/WebDriverAgent").path) else {
            throw SessionError("WebDriverAgent is missing at \(root.path)/vendor/WebDriverAgent.")
        }
        return WDAConfig(root: root, teamID: team, bundleID: bundle)
    }
}

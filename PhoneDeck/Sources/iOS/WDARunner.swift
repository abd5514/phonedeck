import AppKit
import Foundation

/// Starts WebDriverAgent on iPhones and keeps it running until PhoneDeck quits.
///
/// WDA lives inside an `xcodebuild` test run. Closing an iPhone window or a dropped
/// stream does NOT stop it, so reconnecting is instant and nothing gets reinstalled.
/// If a build already exists it uses `test-without-building` (no compile, faster);
/// otherwise `test` builds and signs first.
@MainActor
final class WDARunner {
    static let shared = WDARunner()

    private var runs: [String: Process] = [:]
    private var logs: [String: ServerLog] = [:]
    private var prebuilt: Set<String> = []

    private init() {
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                               object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { WDARunner.shared.stopAll() }
        }
    }

    func isRunning(_ udid: String) -> Bool { runs[udid]?.isRunning == true }

    /// True if the current/last run reused the existing build (so a failure may mean
    /// the free 7-day signing expired and a rebuild would fix it).
    func lastRunWasPrebuilt(_ udid: String) -> Bool { prebuilt.contains(udid) }

    /// Starts WDA for this iPhone unless it's already starting/running.
    /// `rebuild` builds and signs again (needed when the free 7-day profile expires).
    /// Mac ports for a Simulator's WDA (API, MJPEG); fixed while PhoneDeck runs so a
    /// reopened window finds the same WDA. Simulators share the Mac's network.
    private var simulatorPorts: [String: (api: UInt16, mjpeg: UInt16)] = [:]

    func ports(forSimulator udid: String) -> (api: UInt16, mjpeg: UInt16) {
        if let p = simulatorPorts[udid] { return p }
        let p = (TCPConnection.freePort(), TCPConnection.freePort())
        simulatorPorts[udid] = p
        return p
    }

    /// Runs WDA on an iOS Simulator: no signing, no Developer Mode, no 7-day limit.
    /// The first run builds it (~2 min); later runs reuse the build.
    func startSimulator(udid: String, config: WDAConfig) throws {
        if isRunning(udid) { return }
        let log = ServerLog()
        logs[udid] = log
        let ports = ports(forSimulator: udid)
        var args: [String]
        if let xctestrun = Self.existingTestRun(in: config.simulatorDerivedData, sdk: "iphonesimulator") {
            args = ["test-without-building", "-xctestrun", xctestrun.path]
        } else {
            args = ["test", "-project", config.project.path, "-scheme", "WebDriverAgentRunner",
                    "-derivedDataPath", config.simulatorDerivedData.path, "CODE_SIGNING_ALLOWED=NO"]
        }
        args += ["-destination", "platform=iOS Simulator,id=\(udid)"]
        AppLog.write("wda", "starting on Simulator: xcodebuild \(args.first ?? "") (ports \(ports.api), \(ports.mjpeg))")
        // TEST_RUNNER_ variables reach WDA inside the Simulator without the prefix.
        runs[udid] = try Shell.start("xcodebuild", args, environment: [
            "TEST_RUNNER_USE_PORT": "\(ports.api)",
            "TEST_RUNNER_MJPEG_SERVER_PORT": "\(ports.mjpeg)",
        ], onLine: { line in Self.keep(line, in: log) },
           onExit: { status in AppLog.write("wda", "xcodebuild (Simulator) exited with status \(status)") })
    }

    /// Keeps the useful xcodebuild lines (errors, test status) in the log.
    nonisolated private static func keep(_ line: String, in log: ServerLog) {
        let l = line.trimmingCharacters(in: .whitespaces)
        if l.contains("WebDriverAgentRunner-Runner[") && !l.contains("rror") { return }   // WDA chatter
        if l.contains("rror") || l.contains("Failure Reason") || l.contains("ServerURLHere")
            || l.contains("Testing failed") || l.contains("trusted") || l.contains("locked")
            || l.contains("Developer Mode") || l.contains("Test Suite") {
            log.append(l)
            AppLog.write("wda", l)
        }
    }

    func start(udid: String, config: WDAConfig, rebuild: Bool = false) throws {
        if isRunning(udid) { return }
        let log = ServerLog()
        logs[udid] = log

        var args: [String]
        if !rebuild, let xctestrun = Self.existingTestRun(in: config.derivedData, sdk: "iphoneos") {
            prebuilt.insert(udid)
            args = ["test-without-building", "-xctestrun", xctestrun.path]
        } else {
            prebuilt.remove(udid)
            args = ["test", "-project", config.project.path, "-scheme", "WebDriverAgentRunner",
                    "-derivedDataPath", config.derivedData.path, "-allowProvisioningUpdates",
                    "DEVELOPMENT_TEAM=\(config.teamID)", "CODE_SIGN_STYLE=Automatic",
                    "PRODUCT_BUNDLE_IDENTIFIER=\(config.bundleID)"]
        }
        args += ["-destination", "id=\(udid)"]
        AppLog.write("wda", "starting: xcodebuild \(args.first ?? "")")

        runs[udid] = try Shell.start("xcodebuild", args, onLine: { line in Self.keep(line, in: log) }, onExit: { status in
            AppLog.write("wda", "xcodebuild exited with status \(status)")
        })
    }

    /// The last useful xcodebuild lines for this iPhone (for error messages).
    func log(_ udid: String) -> ServerLog? { logs[udid] }

    /// Stops this iPhone's WDA and starts it again with a fresh build and signature.
    func resign(udid: String, config: WDAConfig) throws {
        if let run = runs[udid], run.isRunning {
            AppLog.write("wda", "re-signing: stopping the current run")
            run.terminate()
            run.waitUntilExit()
        }
        runs[udid] = nil
        try start(udid: udid, config: config, rebuild: true)
    }

    func stopAll() {
        for (udid, process) in runs where process.isRunning {
            AppLog.write("wda", "stopping WebDriverAgent for \(udid.prefix(8))…")
            process.terminate()
        }
        runs = [:]
    }

    /// A built WDA (`*.xctestrun`) for a real device, newest first.
    private static func existingTestRun(in derivedData: URL, sdk: String) -> URL? {
        let products = derivedData.appendingPathComponent("Build/Products")
        let files = (try? FileManager.default.contentsOfDirectory(
            at: products, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files
            .filter { $0.pathExtension == "xctestrun" && $0.lastPathComponent.contains(sdk) }
            .max { a, b in
                let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return da < db
            }
    }
}

import AppKit
import Foundation

/// Starts WebDriverAgent on iPhones and keeps it running until PhoneDeck quits.
///
/// WDA lives inside an `xcodebuild` test run. Closing an iPhone window or a dropped
/// stream does NOT stop it, so reconnecting is instant and nothing gets reinstalled.
/// If a build already exists it uses `test-without-building` (no compile, faster);
/// otherwise it runs `build-for-testing` first.
///
/// Before every start, `Tools/brand_wda.sh` gives the built app the PhoneDeck icon and
/// name (and signs it again), so the iPhone's home screen shows PhoneDeck instead of
/// "WebDriverAgentRunner-Runner". It's skipped quickly once applied; if it fails,
/// WDA still starts with Xcode's default icon.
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
        let destination = "platform=iOS Simulator,id=\(udid)"
        var build: [String] = []
        if Self.existingTestRun(in: config.simulatorDerivedData, sdk: "iphonesimulator") == nil {
            build = ["build-for-testing", "-project", config.project.path, "-scheme", "WebDriverAgentRunner",
                     "-derivedDataPath", config.simulatorDerivedData.path, "CODE_SIGNING_ALLOWED=NO",
                     "-destination", destination]
        }
        let args = try Self.launch(config: config, derivedData: config.simulatorDerivedData,
                                   sdk: "iphonesimulator", destination: destination, build: build)
        AppLog.write("wda", "starting on Simulator: \(build.isEmpty ? "test-without-building" : "build-for-testing, then test") (ports \(ports.api), \(ports.mjpeg))")
        // TEST_RUNNER_ variables reach WDA inside the Simulator without the prefix.
        runs[udid] = try Shell.start("zsh", args, environment: [
            "TEST_RUNNER_USE_PORT": "\(ports.api)",
            "TEST_RUNNER_MJPEG_SERVER_PORT": "\(ports.mjpeg)",
        ], onLine: { line in Self.keep(line, in: log) },
           onExit: { status in AppLog.write("wda", "xcodebuild (Simulator) exited with status \(status)") })
    }

    /// Keeps the useful xcodebuild lines (errors, test status) in the log.
    nonisolated private static func keep(_ line: String, in log: ServerLog) {
        let l = line.trimmingCharacters(in: .whitespaces)
        if l.contains("WebDriverAgentRunner-Runner[") && !l.contains("rror") { return }   // WDA chatter
        if l.contains("rror") || l.contains("Failure Reason") || l.hasPrefix("brand_wda") || l.contains("ServerURLHere")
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

        let destination = "id=\(udid)"
        var build: [String] = []
        if !rebuild, Self.existingTestRun(in: config.derivedData, sdk: "iphoneos") != nil {
            prebuilt.insert(udid)
        } else {
            prebuilt.remove(udid)
            build = ["build-for-testing", "-project", config.project.path, "-scheme", "WebDriverAgentRunner",
                     "-derivedDataPath", config.derivedData.path, "-allowProvisioningUpdates",
                     "DEVELOPMENT_TEAM=\(config.teamID)", "CODE_SIGN_STYLE=Automatic",
                     "PRODUCT_BUNDLE_IDENTIFIER=\(config.bundleID)", "-destination", destination]
        }
        let args = try Self.launch(config: config, derivedData: config.derivedData,
                                   sdk: "iphoneos", destination: destination, build: build)
        AppLog.write("wda", "starting: \(build.isEmpty ? "test-without-building" : "build-for-testing, then test")")

        runs[udid] = try Shell.start("zsh", args, onLine: { line in Self.keep(line, in: log) }, onExit: { status in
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

    /// One zsh process that (optionally) builds WDA, puts the PhoneDeck icon on it, then
    /// `exec`s `xcodebuild test-without-building`. Staying one process keeps `isRunning`
    /// true the whole way, and `terminate()` reaches the build or the test run.
    /// Paths go in as arguments (the folder name has a space), never into the script text.
    private static let launchScript = #"""
        brand=$1 app=$2 sdk=$3 products=$4 dest=$5; shift 5
        if (( $# )); then
            "$@" & pid=$!
            trap 'kill $pid 2>/dev/null; exit 143' TERM INT
            wait $pid || exit $?
            trap - TERM INT
        fi
        "$brand" "$app" "$sdk" || echo "brand_wda: failed, starting with Xcode's default icon"
        run=$(ls -t "$products"/*"$sdk"*.xctestrun 2>/dev/null | head -1)
        [[ -n $run ]] || { echo "error: no .xctestrun in $products"; exit 1; }
        exec xcodebuild test-without-building -xctestrun "$run" -destination "$dest"
        """#

    private static func launch(config: WDAConfig, derivedData: URL, sdk: String,
                               destination: String, build: [String]) throws -> [String] {
        guard let xcodebuild = Shell.which("xcodebuild") else { throw SessionError("xcodebuild not found. Is Xcode installed?") }
        let products = derivedData.appendingPathComponent("Build/Products")
        let app = products.appendingPathComponent("Debug-\(sdk)/WebDriverAgentRunner-Runner.app")
        let brand = config.root.appendingPathComponent("PhoneDeck/Tools/brand_wda.sh")
        return ["-c", launchScript, "start_wda", brand.path, app.path, sdk, products.path, destination]
            + (build.isEmpty ? [] : [xcodebuild] + build)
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

import Foundation

struct Device: Identifiable, Hashable {
    enum Platform: String { case android = "Android", ios = "iOS" }
    enum Kind: String { case phone = "Phone", emulator = "Emulator", simulator = "Simulator" }

    let id: String          // adb serial or iOS UDID
    let name: String
    let platform: Platform
    let kind: Kind
    let detail: String      // OS version or adb state

    /// An Android device reached over the network ("192.168.1.20:5555" or a wireless-debugging name).
    var isWiFi: Bool { platform == .android && kind == .phone && (id.contains(":") || id.contains("._adb-tls-connect")) }
}

/// Finds connected phones, Android emulators and booted iOS Simulators.
@MainActor
final class DeviceManager: ObservableObject {
    @Published private(set) var devices: [Device] = []
    @Published private(set) var problems: [String] = []
    @Published private(set) var isRefreshing = false
    /// False until the first scan finishes (the first one is slow: it locates adb/ios).
    @Published private(set) var hasLoaded = false

    /// One scan, for callers outside the UI (the local API).
    nonisolated static func scan() async -> [Device] {
        async let android = androidDevices()
        async let iPhones = realIOSDevices()
        async let sims = bootedSimulators()
        let (a, i, s) = await (android, iPhones, sims)
        return a.devices + i.devices + s.devices
    }

    func refresh() async {
        isRefreshing = true
        defer { isRefreshing = false; hasLoaded = true }
        async let android = Self.androidDevices()
        async let iPhones = Self.realIOSDevices()
        async let sims = Self.bootedSimulators()
        let (a, i, s) = await (android, iPhones, sims)
        devices = a.devices + i.devices + s.devices
        problems = [a.problem, i.problem, s.problem].compactMap { $0 }
    }

    // MARK: Android over Wi-Fi

    /// USB phone → also reachable over Wi-Fi: read its Wi-Fi address, switch adb to TCP
    /// port 5555 (`adb tcpip`), then `adb connect`. The phone then shows up a second time
    /// as "<ip>:5555", which keeps working after the cable is pulled. Returns a message.
    nonisolated static func connectOverWiFi(_ serial: String) async -> String {
        let addr = await Shell.run("adb", ["-s", serial, "shell", "ip", "-f", "inet", "addr", "show", "wlan0"])
        guard let range = addr.stdout.range(of: #"inet (\d+\.\d+\.\d+\.\d+)/"#, options: .regularExpression) else {
            return "The phone has no Wi-Fi address. Turn on its Wi-Fi first."
        }
        let ip = addr.stdout[range].dropFirst(5).dropLast()
        let target = "\(ip):5555"
        let tcp = await Shell.run("adb", ["-s", serial, "tcpip", "5555"])
        guard tcp.ok else { return "adb tcpip failed: \((tcp.stderr + tcp.stdout).trimmed)" }
        for _ in 0..<10 {   // adb restarts on the phone; give it a moment
            try? await Task.sleep(for: .seconds(1))
            let c = await Shell.run("adb", ["connect", target])
            if c.stdout.contains("connected to") {
                let state = await Shell.run("adb", ["-s", target, "get-state"]).stdout.trimmed
                if state == "device" {
                    AppLog.write("android \(serial)", "connected over Wi-Fi as \(target)")
                    return "Connected over Wi-Fi as \(target). You can unplug the cable."
                }
            }
        }
        return "Couldn't reach \(target). Are the phone and the Mac on the same Wi-Fi network?"
    }

    /// Drops a Wi-Fi device (`adb disconnect`). The phone keeps adb on TCP until it restarts.
    nonisolated static func disconnectWiFi(_ target: String) async -> String {
        let r = await Shell.run("adb", ["disconnect", target])
        AppLog.write("android \(target)", "Wi-Fi link removed")
        return r.ok ? "Disconnected \(target)." : "adb disconnect failed: \(r.stderr.trimmed)"
    }

    // MARK: Android (phones + emulators)

    nonisolated private static func androidDevices() async -> (devices: [Device], problem: String?) {
        let r = await Shell.run("adb", ["devices", "-l"])
        guard r.ok else { return ([], "adb: \(r.stderr.trimmed)") }
        let rows = r.stdout.split(separator: "\n").dropFirst()   // skip "List of devices attached"
        let devices: [Device] = rows.compactMap { line in
            let parts = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard parts.count >= 2 else { return nil }
            let serial = parts[0], state = parts[1]
            let fields = Dictionary(parts.dropFirst(2).compactMap { p -> (String, String)? in
                let kv = p.split(separator: ":", maxSplits: 1).map(String.init)
                return kv.count == 2 ? (kv[0], kv[1]) : nil
            }, uniquingKeysWith: { a, _ in a })
            let name = fields["model"]?.replacingOccurrences(of: "_", with: " ") ?? serial
            return Device(id: serial, name: name, platform: .android,
                          kind: serial.hasPrefix("emulator-") ? .emulator : .phone,
                          detail: state)   // "device", "unauthorized", "offline"
        }
        return (devices, nil)
    }

    // MARK: Real iPhones / iPads (go-ios)

    nonisolated private static func realIOSDevices() async -> (devices: [Device], problem: String?) {
        let r = await Shell.run("ios", ["list", "--details"])
        guard r.ok else { return ([], "go-ios: \(r.stderr.trimmed)") }
        // go-ios prints JSON log lines too; the device list is the line with "deviceList".
        guard let line = r.stdout.split(separator: "\n").last(where: { $0.contains("deviceList") }),
              let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let list = json["deviceList"] as? [[String: Any]] else { return ([], nil) }
        var devices: [Device] = []
        for d in list {
            guard let udid = d["Udid"] as? String else { continue }
            let name = await iPhoneName(udid) ?? d["ProductType"] as? String ?? udid
            let version = d["ProductVersion"] as? String ?? ""
            devices.append(Device(id: udid, name: name, platform: .ios, kind: .phone, detail: "iOS \(version)"))
        }
        return (devices, nil)
    }

    /// The name set on the phone (Settings → General → About → Name), looked up once.
    private static var nameCache: [String: String] = [:]

    private static func iPhoneName(_ udid: String) async -> String? {
        if let cached = nameCache[udid] { return cached }
        let r = await Shell.run("ios", ["info", "--udid=\(udid)"])
        guard let line = r.stdout.split(separator: "\n").last(where: { $0.contains("DeviceName") }),
              let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let name = json["DeviceName"] as? String else { return nil }
        nameCache[udid] = name
        return name
    }

    // MARK: iOS Simulators

    nonisolated private static func bootedSimulators() async -> (devices: [Device], problem: String?) {
        let r = await Shell.run("xcrun", ["simctl", "list", "devices", "booted", "-j"])
        guard r.ok else { return ([], "simctl: \(r.stderr.trimmed)") }
        guard let json = try? JSONSerialization.jsonObject(with: Data(r.stdout.utf8)) as? [String: Any],
              let byRuntime = json["devices"] as? [String: [[String: Any]]] else { return ([], nil) }
        var devices: [Device] = []
        for (runtime, sims) in byRuntime {
            // "com.apple.CoreSimulator.SimRuntime.iOS-27-0" -> "iOS 27.0"
            let os = runtime.split(separator: ".").last.map {
                $0.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: " (\\d+) (\\d+)$", with: " $1.$2", options: .regularExpression)
            } ?? runtime
            for s in sims {
                guard let udid = s["udid"] as? String, let name = s["name"] as? String else { continue }
                devices.append(Device(id: udid, name: name, platform: .ios, kind: .simulator, detail: os))
            }
        }
        return (devices, nil)
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

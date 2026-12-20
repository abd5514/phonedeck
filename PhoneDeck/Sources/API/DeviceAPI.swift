import AppKit
import Foundation

/// What the local API does on each kind of device.
///
/// - Android phones and emulators: `adb` (`input`, `screencap`, `uiautomator`), so it
///   works with or without a PhoneDeck window open.
/// - iPhones and Simulators: WebDriverAgent. If a PhoneDeck window already runs WDA, the
///   API joins its session instead of opening a new one (WDA keeps only one session, and
///   a new one would cut off the window). Otherwise it starts WDA itself.
actor DeviceAPI {
    private var known: [String: Device] = [:]
    private var wda: [String: WDAClient] = [:]
    private var forwards: [String: Process] = [:]

    init() {
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                               object: nil, queue: nil) { [weak self] _ in
            guard let self else { return }
            Task { await self.stopForwards() }
        }
    }

    private func stopForwards() { forwards.values.forEach { $0.terminate() }; forwards = [:] }

    // MARK: Devices

    func devices() async throws -> [[String: Any]] {
        let list = await DeviceManager.scan()
        known = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return list.map { d in
            ["id": d.id, "name": d.name, "platform": d.platform.rawValue.lowercased(),
             "kind": d.kind.rawValue.lowercased(), "status": d.detail,
             "scriptsAllowed": ScriptAccess.isAllowed(d)]
        }
    }

    private func device(_ id: String) async throws -> Device {
        var found = known[id]
        if found == nil {
            _ = try await devices()
            found = known[id]
        }
        guard let d = found else { throw APIError(404, "No device \(id). GET /devices lists them.") }
        // Checked on every call, so switching it off in PhoneDeck takes effect at once.
        guard ScriptAccess.isAllowed(d) else {
            throw APIError(403, "\(d.name) is a real phone; scripts may use it only after you switch on "
                                + "\"Scripts\" for it in PhoneDeck's device list")
        }
        if d.platform == .android, d.detail != "device" {
            throw APIError(400, "\(d.name) is \(d.detail); allow USB debugging on it first")
        }
        return d
    }

    func info(_ id: String) async throws -> [String: Any] {
        let d = try await device(id)
        var out: [String: Any] = ["id": d.id, "name": d.name, "platform": d.platform.rawValue.lowercased(),
                                  "kind": d.kind.rawValue.lowercased(), "status": d.detail]
        if d.platform == .android {
            let r = try await adb(id, ["shell", "wm", "size"])
            // "Physical size: 1080x2400" and maybe "Override size: …" (the one in use)
            let line = r.split(separator: "\n").last { $0.contains("size:") } ?? ""
            let wh = line.split(separator: ":").last?.trimmingCharacters(in: .whitespaces).split(separator: "x") ?? []
            if wh.count == 2, let w = Int(wh[0]), let h = Int(wh[1]) { out["width"] = w; out["height"] = h }
            out["units"] = "pixels"
        } else {
            let size = try await withWDA(id) { try await $0.screen() }.size
            out["width"] = Int(size.width); out["height"] = Int(size.height)
            out["units"] = "points"
        }
        return out
    }

    // MARK: Actions

    func tap(_ id: String, x: Double, y: Double) async throws {
        if try await device(id).platform == .android {
            _ = try await adb(id, ["shell", "input", "tap", "\(Int(x))", "\(Int(y))"])
        } else {
            try await withWDA(id) { try await $0.tap(CGPoint(x: x, y: y)) }
        }
    }

    func swipe(_ id: String, from a: CGPoint, to b: CGPoint, ms: Int) async throws {
        let ms = max(50, min(ms, 10_000))
        if try await device(id).platform == .android {
            _ = try await adb(id, ["shell", "input", "swipe", "\(Int(a.x))", "\(Int(a.y))",
                                   "\(Int(b.x))", "\(Int(b.y))", "\(ms)"])
        } else {
            try await withWDA(id) { try await $0.swipe([a, b], durations: [ms]) }
        }
    }

    func type(_ id: String, text: String) async throws {
        if try await device(id).platform == .android {
            guard text.unicodeScalars.allSatisfy({ $0.isASCII }) else {
                throw APIError(400, "Android `input text` only types ASCII; use the PhoneDeck window for other text")
            }
            // Lines are typed one by one with Enter between them.
            for (i, line) in text.components(separatedBy: "\n").enumerated() {
                if i > 0 { _ = try await adb(id, ["shell", "input", "keyevent", "66"]) }
                if !line.isEmpty { _ = try await adb(id, ["shell", "input", "text", Self.androidText(line)]) }
            }
        } else {
            try await withWDA(id) { try await $0.typeText(text) }
        }
    }

    func press(_ id: String, button: String) async throws {
        if try await device(id).platform == .android {
            let codes = ["home": 3, "back": 4, "recents": 187, "volumeup": 24, "volumedown": 25,
                         "power": 26, "lock": 223, "unlock": 224, "enter": 66]
            guard let code = codes[button.lowercased()] else {
                throw APIError(400, "Android buttons: \(codes.keys.sorted().joined(separator: ", "))")
            }
            _ = try await adb(id, ["shell", "input", "keyevent", "\(code)"])
        } else {
            try await withWDA(id) { client in
                switch button.lowercased() {
                case "home": _ = try await client.request("POST", "/wda/homescreen")
                case "volumeup": try await client.pressButton("volumeUp")
                case "volumedown": try await client.pressButton("volumeDown")
                case "lock": try await client.lock()
                case "unlock": try await client.unlock()
                case "enter": try await client.typeText("\n")
                default: throw APIError(400, "iOS buttons: home, volumeUp, volumeDown, lock, unlock, enter")
                }
            }
        }
    }

    func screenshot(_ id: String) async throws -> Data {
        if try await device(id).platform == .android {
            let r = await Shell.runData("adb", ["-s", id, "exec-out", "screencap", "-p"])
            guard r.status == 0, r.data.starts(with: [0x89, 0x50, 0x4E, 0x47]) else {
                throw APIError(502, "screencap failed: \(r.stderr.trimmed)")
            }
            return r.data
        }
        let value = try await withWDA(id) { try await $0.request("GET", "/screenshot", timeout: 20) }
        guard let b64 = value as? String, let png = Data(base64Encoded: b64) else {
            throw APIError(502, "WebDriverAgent returned no screenshot")
        }
        return png
    }

    func app(_ id: String, app: String, launch: Bool) async throws {
        if try await device(id).platform == .android {
            if launch {
                // The app's launcher screen, e.g. "com.android.settings/.Settings".
                let resolved = try await adb(id, ["shell", "cmd", "package", "resolve-activity", "--brief",
                                                  "-c", "android.intent.category.LAUNCHER", app])
                guard let component = resolved.split(separator: "\n").last.map({ String($0).trimmed }),
                      component.contains("/") else {
                    throw APIError(404, "\(app) has no launcher screen (is it installed?)")
                }
                _ = try await adb(id, ["shell", "am", "start", "-n", component])
            } else {
                _ = try await adb(id, ["shell", "am", "force-stop", app])
            }
        } else {
            try await withWDA(id) { client in
                _ = try await client.request("POST", try client.sessionPath(launch ? "/wda/apps/launch" : "/wda/apps/terminate"),
                                             body: ["bundleId": app], timeout: 30)
            }
        }
    }

    func install(_ id: String, path: String) async throws {
        guard FileManager.default.fileExists(atPath: path) else { throw APIError(400, "No file at \(path)") }
        let d = try await device(id)
        let r: Shell.Result
        switch (d.platform, d.kind) {
        case (.android, _): r = await Shell.run("adb", ["-s", id, "install", "-r", path])
        case (.ios, .simulator): r = await Shell.run("xcrun", ["simctl", "install", id, path])
        default: r = await Shell.run("ios", ["install", "--path=\(path)", "--udid=\(id)"])
        }
        guard r.ok, !r.stdout.contains("Failure") else {
            throw APIError(502, "Install failed: \((r.stderr + r.stdout).trimmed.suffix(400))")
        }
    }

    /// Elements whose text, label or description contains `text` (case-insensitive),
    /// with their centers in tap coordinates.
    func find(_ id: String, text: String) async throws -> [[String: Any]] {
        if try await device(id).platform == .android {
            let xml = try await adb(id, ["exec-out", "uiautomator", "dump", "/dev/tty"])
            return AndroidUITree.find(text, in: xml)
        }
        return try await withWDA(id) { client in
            let q = text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
            let predicate = "label CONTAINS[c] '\(q)' OR name CONTAINS[c] '\(q)' OR value CONTAINS[c] '\(q)'"
            let found = try await client.request("POST", try client.sessionPath("/elements"),
                                                 body: ["using": "predicate string", "value": predicate], timeout: 20)
            var out: [[String: Any]] = []
            for el in ((found as? [[String: Any]]) ?? []).prefix(15) {
                guard let eid = (el["ELEMENT"] ?? el["element-6066-11e4-a6c6-ec2d5dfae6a1"]) as? String else { continue }
                async let rectValue = client.request("GET", try client.sessionPath("/element/\(eid)/rect"))
                async let labelValue = client.request("GET", try client.sessionPath("/element/\(eid)/attribute/label"))
                guard let r = try await rectValue as? [String: Any],
                      let x = r["x"] as? Double, let y = r["y"] as? Double,
                      let w = r["width"] as? Double, let h = r["height"] as? Double, w > 0, h > 0 else { continue }
                out.append(["text": (try? await labelValue) as? String ?? "", "x": Int(x + w / 2), "y": Int(y + h / 2),
                            "left": Int(x), "top": Int(y), "width": Int(w), "height": Int(h)])
            }
            return out
        }
    }

    // MARK: Android helpers

    private func adb(_ id: String, _ args: [String]) async throws -> String {
        let r = await Shell.run("adb", ["-s", id] + args)
        guard r.ok else { throw APIError(502, "adb \(args.first ?? ""): \((r.stderr + r.stdout).trimmed)") }
        return r.stdout
    }

    /// `input text` runs in the phone's shell: spaces become %s and shell characters are escaped.
    static func androidText(_ s: String) -> String {
        var out = ""
        for c in s {
            switch c {
            case " ": out += "%s"
            case "\\", "'", "\"", "`", "$", "&", "|", ";", "<", ">", "(", ")", "*", "?", "~", "#", "!", "[", "]", "{", "}":
                out += "\\\(c)"
            default: out.append(c)
            }
        }
        return out
    }

    // MARK: WebDriverAgent

    /// Runs `work` with a WDA client for this iPhone/Simulator, starting WDA if needed.
    /// If the session was replaced (a window opened a new one), joins the new one and retries.
    private func withWDA<T: Sendable>(_ id: String, _ work: @Sendable (WDAClient) async throws -> T) async throws -> T {
        let client = try await wdaClient(id)
        do {
            return try await work(client)
        } catch WDAError.invalidSession {
            try await client.attachSession()
            return try await work(client)
        } catch let e as URLError where [.cannotConnectToHost, .networkConnectionLost, .timedOut].contains(e.code) {
            wda[id] = nil     // WDA or its forward went away; reconnect on the next call
            throw APIError(502, "Lost WebDriverAgent (\(e.localizedDescription)); try again")
        }
    }

    private func wdaClient(_ id: String) async throws -> WDAClient {
        if let c = wda[id], await c.isReady() { return c }
        let d = try await device(id)
        let client: WDAClient
        if d.kind == .simulator {
            let ports = await MainActor.run { WDARunner.shared.ports(forSimulator: id) }
            client = WDAClient(port: ports.api)
            if !(await client.isReady()) {
                let config = try WDAConfig.forSimulator()
                try await MainActor.run { try WDARunner.shared.startSimulator(udid: id, config: config) }
                try await waitReady(client, id: id, seconds: 300)
            }
        } else {
            // Real iPhone: our own USB forward to WDA's port 8100.
            forwards[id]?.terminate()
            let port = TCPConnection.freePort()
            let tag = "api"
            forwards[id] = try await Task.detached {
                try Shell.start("ios", ["forward", "\(port)", "8100", "--udid=\(id)"], onLine: { _ in },
                                onExit: { status in AppLog.write(tag, "USB forward for \(id.prefix(8)) exited (\(status))") })
            }.value
            client = WDAClient(port: port)
            if !(await poll(client, seconds: 3)) {
                let config = try WDAConfig.load()
                try await MainActor.run { try WDARunner.shared.start(udid: id, config: config) }
                try await waitReady(client, id: id, seconds: 180)
            }
        }
        try await client.attachSession()
        wda[id] = client
        return client
    }

    private func poll(_ client: WDAClient, seconds: Double) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if await client.isReady() { return true }
            try? await Task.sleep(for: .milliseconds(400))
        }
        return false
    }

    private func waitReady(_ client: WDAClient, id: String, seconds: Double) async throws {
        guard await poll(client, seconds: seconds) else {
            let tail = await MainActor.run { WDARunner.shared.log(id)?.tail ?? "" }
            throw APIError(502, "WebDriverAgent did not start on \(id).\(tail)")
        }
    }
}

/// Finds nodes in an `uiautomator dump` by text or content description.
enum AndroidUITree {
    static func find(_ text: String, in xml: String) -> [[String: Any]] {
        guard let start = xml.range(of: "<?xml"), let end = xml.range(of: "</hierarchy>") else { return [] }
        let doc = String(xml[start.lowerBound..<end.upperBound])
        let finder = Finder(query: text.lowercased())
        let parser = XMLParser(data: Data(doc.utf8))
        parser.delegate = finder
        parser.parse()
        return finder.matches
    }

    private final class Finder: NSObject, XMLParserDelegate {
        let query: String
        var matches: [[String: Any]] = []
        init(query: String) { self.query = query }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes a: [String: String] = [:]) {
            guard name == "node", matches.count < 15 else { return }
            let label = [a["text"], a["content-desc"]].compactMap { $0 }.first { !$0.isEmpty } ?? ""
            guard !label.isEmpty, label.lowercased().contains(query),
                  let b = a["bounds"] else { return }
            // bounds="[x1,y1][x2,y2]"
            let n = b.split(whereSeparator: { "[],".contains($0) }).compactMap { Int($0) }
            guard n.count == 4, n[2] > n[0], n[3] > n[1] else { return }
            matches.append(["text": label, "x": (n[0] + n[2]) / 2, "y": (n[1] + n[3]) / 2,
                            "left": n[0], "top": n[1], "width": n[2] - n[0], "height": n[3] - n[1]])
        }
    }
}

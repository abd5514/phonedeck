import Foundation

/// Minimal WebDriverAgent HTTP client (JSON over http://127.0.0.1:<port>).
/// Coordinates are in iOS **points** (e.g. 390×844 on an iPhone 12).
final class WDAClient: @unchecked Sendable {
    let base: URL
    private(set) var sessionID: String?
    private let http: URLSession

    init(host: String = "127.0.0.1", port: UInt16) {
        base = URL(string: "http://\(host):\(port)")!
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        http = URLSession(configuration: config)
    }

    // MARK: Status / session

    /// True when WDA answers /status (used to wait for it to start).
    func isReady() async -> Bool {
        (try? await request("GET", "/status", timeout: 2)) != nil
    }

    /// Uses the session WDA already has (e.g. a PhoneDeck window's), or makes one.
    /// WDA keeps a single session; making a new one would cut off whoever had it.
    /// The phone's Wi-Fi address as WDA reports it in /status (nil for a Simulator or no Wi-Fi).
    func wifiAddress() async -> String? {
        guard let value = try? await request("GET", "/status", timeout: 5) as? [String: Any],
              let ios = value["ios"] as? [String: Any], let ip = ios["ip"] as? String,
              ip.split(separator: ".").count == 4 else { return nil }
        return ip
    }

    func attachSession() async throws {
        lastSessionID = nil
        _ = try await request("GET", "/status", timeout: 5)
        if let id = lastSessionID, !id.isEmpty, id != "null" { sessionID = id } else { try await createSession() }
    }

    func createSession() async throws {
        // Don't wait for the app on the phone to go idle before each action.
        let value = try await request("POST", "/session", body: ["capabilities": ["alwaysMatch": [
            "shouldWaitForQuiescence": false, "waitForIdleTimeout": 0,
        ]]])
        guard let id = (value as? [String: Any])?["sessionId"] as? String ?? lastSessionID else {
            throw SessionError("WebDriverAgent did not return a session id")
        }
        sessionID = id
    }

    /// Screen size in points and the pixel scale, e.g. (390×844, 3).
    func screen() async throws -> (size: CGSize, scale: CGFloat) {
        let value = try await request("GET", "/wda/screen") as? [String: Any]
        let size = value?["screenSize"] as? [String: Double]
        guard let w = size?["width"], let h = size?["height"] else {
            throw SessionError("WebDriverAgent did not report the screen size")
        }
        return (CGSize(width: w, height: h), CGFloat(value?["scale"] as? Double ?? 1))
    }

    /// MJPEG stream tuning: frames per second, size (percent of full), JPEG quality.
    func setStreamSettings(fps: Int, scalePercent: Int, quality: Int) async throws {
        _ = try await request("POST", sessionPath("/appium/settings"), body: ["settings": [
            "mjpegServerFramerate": fps,
            "mjpegScalingFactor": scalePercent,
            "mjpegServerScreenshotQuality": quality,
            // Don't wait up to 2 s for animations after each gesture (home-screen page turns).
            "animationCoolOffTimeout": 0,
            "waitForIdleTimeout": 0,
        ]])
    }

    // MARK: Touch

    /// A tap as a touch action: ~0.47 s on an iPhone 12, vs ~0.74 s for /wda/tap.
    func tap(_ p: CGPoint) async throws {
        try await swipe([p], durations: [])
    }

    /// A finger path: down at the first point, through the rest, up at the last.
    /// `durations` are milliseconds spent reaching each next point.
    func swipe(_ points: [CGPoint], durations: [Int], holdFirstMs: Int = 0, holdLastMs: Int = 0) async throws {
        guard let first = points.first else { return }
        var steps: [[String: Any]] = [
            ["type": "pointerMove", "duration": 0, "x": first.x, "y": first.y],
            ["type": "pointerDown", "button": 0],
        ]
        if holdFirstMs > 0 { steps.append(["type": "pause", "duration": holdFirstMs]) }
        for (i, p) in points.dropFirst().enumerated() {
            steps.append(["type": "pointerMove", "duration": durations[safe: i] ?? 50, "x": p.x, "y": p.y])
        }
        if holdLastMs > 0 { steps.append(["type": "pause", "duration": holdLastMs]) }
        steps.append(["type": "pointerUp", "button": 0])
        let action: [String: Any] = ["type": "pointer", "id": "finger1",
                                     "parameters": ["pointerType": "touch"], "actions": steps]
        // Gestures fail after their own length + 4 s instead of hanging for 15 s.
        let gestureMs = durations.reduce(0, +) + holdFirstMs + holdLastMs
        _ = try await request("POST", sessionPath("/actions"), body: ["actions": [action]],
                              timeout: Double(gestureMs) / 1000 + 4)
    }

    // MARK: Keyboard

    /// Types text into the focused field (~0.3 s per call). "\u{8}" deletes, "\n" is Return.
    func typeText(_ text: String) async throws {
        _ = try await request("POST", sessionPath("/wda/keys"), body: ["value": [text]],
                              timeout: 4 + Double(text.count) / 20)
    }

    /// A hardware-keyboard shortcut, e.g. ⌘A: key "a", modifiers `.command`.
    /// Works for letters/digits with modifiers; arrows and Delete don't work this way on iPhone.
    func shortcut(_ key: String, modifiers: KeyModifiers) async throws {
        _ = try await request("POST", sessionPath("/wda/element/0/keyboardInput"),
                              body: ["keys": [["key": key, "modifierFlags": modifiers.rawValue]]], timeout: 5)
    }

    // MARK: Buttons / apps / clipboard

    func isLocked() async throws -> Bool {
        (try await request("GET", "/wda/locked") as? Bool) ?? false
    }

    func lock() async throws { _ = try await request("POST", "/wda/lock") }
    func unlock() async throws { _ = try await request("POST", "/wda/unlock") }

    /// Bundle id of the app in front.
    func activeApp() async throws -> String? {
        (try await request("GET", sessionPath("/wda/activeAppInfo")) as? [String: Any])?["bundleId"] as? String
    }

    /// iOS's own quick swipe ("left", "right", "up", "down") across the middle of the
    /// app in front: ~0.55 s, against ~1.1 s for a W3C swipe on the home screen.
    func quickSwipe(_ direction: String) async throws {
        _ = try await request("POST", sessionPath("/wda/swipe"),
                              body: ["direction": direction, "velocity": 3000], timeout: 5)
    }

    func activate(_ bundleID: String) async throws {
        _ = try await request("POST", sessionPath("/wda/apps/activate"), body: ["bundleId": bundleID])
    }

    /// Reads the iPhone clipboard as text (nil when it holds no text). Like
    /// `setPasteboard`, iOS only allows this while WDA's own app is in front; WDA
    /// accepts iOS's "Allow Paste" question itself.
    func getPasteboard() async throws -> String? {
        guard let b64 = try await request("POST", sessionPath("/wda/getPasteboard"),
                                          body: ["contentType": "plaintext"], timeout: 15) as? String,
              let data = Data(base64Encoded: b64) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Sets the iPhone clipboard. iOS ignores this unless WDA's own app is in front.
    func setPasteboard(_ text: String) async throws {
        _ = try await request("POST", sessionPath("/wda/setPasteboard"),
                              body: ["content": Data(text.utf8).base64EncodedString(), "contentType": "plaintext"])
    }

    // MARK: HTTP

    private var lastSessionID: String?

    func sessionPath(_ path: String) throws -> String {
        guard let sessionID else { throw SessionError("No WebDriverAgent session") }
        return "/session/\(sessionID)\(path)"
    }

    /// Sends a request and returns the response's `value`. Throws on HTTP or WDA errors.
    @discardableResult
    func request(_ method: String, _ path: String, body: [String: Any]? = nil,
                 timeout: TimeInterval? = nil) async throws -> Any? {
        var req = URLRequest(url: base.appendingPathComponent(path))
        req.httpMethod = method
        if let timeout { req.timeoutInterval = timeout }
        // A fresh connection per request: kept-alive ones through the USB forward go stale
        // after a few idle seconds and fail the next touch ("network connection was lost").
        req.setValue("close", forHTTPHeaderField: "Connection")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let data: Data, response: URLResponse
        do {
            (data, response) = try await http.data(for: req)
        } catch let error as URLError where error.code == .networkConnectionLost {
            // A kept-alive connection that went stale: one retry on a fresh one.
            (data, response) = try await http.data(for: req)
        }
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        if let id = json?["sessionId"] as? String { lastSessionID = id }
        let value = json?["value"]
        if let status = (response as? HTTPURLResponse)?.statusCode, status >= 400 {
            let error = (value as? [String: Any])?["error"] as? String ?? ""
            let message = (value as? [String: Any])?["message"] as? String ?? "HTTP \(status)"
            if error == "invalid session id" { throw WDAError.invalidSession }
            throw SessionError("WebDriverAgent: \(message)")
        }
        return value
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

enum WDAError: Error {
    /// Our session was replaced (WDA keeps one session; another client made a new one).
    case invalidSession
}

/// XCUIKeyModifierFlags.
struct KeyModifiers: OptionSet, Sendable {
    let rawValue: UInt
    static let shift = KeyModifiers(rawValue: 1 << 1)
    static let control = KeyModifiers(rawValue: 1 << 2)
    static let option = KeyModifiers(rawValue: 1 << 3)
    static let command = KeyModifiers(rawValue: 1 << 4)
}

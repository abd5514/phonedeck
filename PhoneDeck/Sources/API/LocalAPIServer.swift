import Foundation
import Network

/// PhoneDeck's local API for test scripts: plain HTTP/1.1 + JSON on 127.0.0.1:7777.
///
/// Only this Mac can reach it (bound to 127.0.0.1). Web pages can't use it either:
/// requests with an `Origin` header or a foreign `Host` (DNS rebinding) are refused,
/// and POSTs must say `Content-Type: application/json` (which a page can't send to
/// another site without a CORS preflight that this server never approves).
final class LocalAPIServer: @unchecked Sendable {
    static let shared = LocalAPIServer()
    static let port: UInt16 = 7777

    private let queue = DispatchQueue(label: "PhoneDeck.LocalAPI")
    private var listener: NWListener?
    private let api = DeviceAPI()

    struct Request {
        let method: String
        let path: [String]                // "/devices/abc/tap" -> ["devices", "abc", "tap"]
        let query: [String: String]
        let headers: [String: String]     // lower-cased names
        let body: Data
        func json() throws -> [String: Any] {
            if body.isEmpty { return [:] }
            guard let o = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
                throw APIError(400, "The body must be a JSON object")
            }
            return o
        }
    }

    struct Response {
        var status = 200
        var contentType = "application/json"
        var body = Data()
        static func json(_ object: Any, status: Int = 200) -> Response {
            let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
            return Response(status: status, body: data)
        }
    }

    func start() {
        guard listener == nil else { return }
        do {
            let params = NWParameters.tcp
            params.acceptLocalOnly = true
            params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Self.port)!)
            params.allowLocalEndpointReuse = true
            let listener = try NWListener(using: params)
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: AppLog.write("api", "listening on http://127.0.0.1:\(Self.port)")
                case .failed(let error): AppLog.write("api", "server failed: \(error) (is another PhoneDeck running?)")
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] conn in self?.accept(conn) }
            listener.start(queue: queue)
            self.listener = listener
        } catch {
            AppLog.write("api", "could not start the server: \(error)")
        }
    }

    // MARK: Connections

    private func accept(_ conn: NWConnection) {
        conn.start(queue: queue)
        receive(conn, buffer: Data())
    }

    private static let maxRequest = 10 << 20

    private func receive(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [weak self] data, _, done, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if error != nil || buffer.count > Self.maxRequest { conn.cancel(); return }
            switch Self.parse(buffer) {
            case .incomplete:
                if done { conn.cancel() } else { self.receive(conn, buffer: buffer) }
            case .bad(let why):
                self.send(.json(["error": why], status: 400), on: conn)
            case .request(let request):
                Task {
                    let response = await self.handle(request)
                    self.send(response, on: conn)
                }
            }
        }
    }

    private func send(_ r: Response, on conn: NWConnection) {
        let reason = [200: "OK", 400: "Bad Request", 403: "Forbidden", 404: "Not Found",
                      405: "Method Not Allowed", 500: "Internal Server Error", 502: "Bad Gateway"][r.status] ?? "Error"
        var head = "HTTP/1.1 \(r.status) \(reason)\r\n"
        head += "Content-Type: \(r.contentType)\r\nContent-Length: \(r.body.count)\r\nConnection: close\r\n\r\n"
        var out = Data(head.utf8)
        out.append(r.body)
        conn.send(content: out, completion: .contentProcessed { _ in conn.cancel() })
    }

    private enum Parsed { case incomplete, bad(String), request(Request) }

    private static func parse(_ buffer: Data) -> Parsed {
        guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else { return .incomplete }
        guard let head = String(data: buffer[..<end.lowerBound], encoding: .utf8) else { return .bad("Bad header") }
        var lines = head.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ")
        guard first.count >= 2 else { return .bad("Bad request line") }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        let bodyStart = end.upperBound
        guard buffer.count - bodyStart >= length else { return .incomplete }
        let target = String(first[1])
        let comps = URLComponents(string: target)
        let path = (comps?.percentEncodedPath ?? target).split(separator: "/")
            .map { String($0).removingPercentEncoding ?? String($0) }
        var query: [String: String] = [:]
        for item in comps?.queryItems ?? [] { query[item.name] = item.value ?? "" }
        return .request(Request(method: String(first[0]), path: path, query: query, headers: headers,
                                body: Data(buffer[bodyStart..<(bodyStart + length)])))
    }

    // MARK: Routing

    private func handle(_ r: Request) async -> Response {
        // Only scripts on this Mac: no browsers, no other host names pointing here.
        if r.headers["origin"] != nil {
            return .json(["error": "Requests from web pages are not allowed"], status: 403)
        }
        let host = (r.headers["host"] ?? "").lowercased()
        guard ["127.0.0.1:\(Self.port)", "localhost:\(Self.port)"].contains(host) else {
            return .json(["error": "Use http://127.0.0.1:\(Self.port)"], status: 403)
        }
        if r.method == "POST", !(r.headers["content-type"] ?? "").lowercased().hasPrefix("application/json") {
            return .json(["error": "POST bodies must be Content-Type: application/json"], status: 400)
        }

        let started = Date()
        do {
            let response = try await route(r)
            AppLog.write("api", String(format: "%@ /%@ → %d (%.2fs)", r.method, r.path.joined(separator: "/"),
                                       response.status, Date().timeIntervalSince(started)))
            return response
        } catch let e as APIError {
            AppLog.write("api", "\(r.method) /\(r.path.joined(separator: "/")) → \(e.status): \(e.message)")
            return .json(["error": e.message], status: e.status)
        } catch {
            AppLog.write("api", "\(r.method) /\(r.path.joined(separator: "/")) → 500: \(error.localizedDescription)")
            return .json(["error": error.localizedDescription], status: 500)
        }
    }

    private func route(_ r: Request) async throws -> Response {
        let p = r.path
        switch (r.method, p.count) {
        case ("GET", 0):
            return .json(["name": "PhoneDeck", "endpoints": Self.endpoints])
        case ("GET", 1) where p[0] == "devices":
            return .json(["devices": try await api.devices()])
        case ("GET", 2) where p[0] == "devices":
            return .json(try await api.info(p[1]))
        case (_, 3) where p[0] == "devices":
            return try await action(r, id: p[1], name: p[2])
        case (_, 4) where p[0] == "devices" && p[2] == "app":
            return try await action(r, id: p[1], name: "app/" + p[3])
        default:
            throw APIError(404, "Unknown endpoint. GET / lists them.")
        }
    }

    private func action(_ r: Request, id: String, name: String) async throws -> Response {
        let get = r.method == "GET", post = r.method == "POST"
        switch name {
        case "screenshot" where get:
            return Response(contentType: "image/png", body: try await api.screenshot(id))
        case "find" where get:
            guard let text = r.query["text"], !text.isEmpty else { throw APIError(400, "Add ?text=…") }
            return .json(["matches": try await api.find(id, text: text)])
        case "tap" where post:
            let b = try r.json()
            try await api.tap(id, x: try num(b, "x"), y: try num(b, "y"))
        case "swipe" where post:
            let b = try r.json()
            try await api.swipe(id, from: CGPoint(x: try num(b, "x1"), y: try num(b, "y1")),
                                to: CGPoint(x: try num(b, "x2"), y: try num(b, "y2")),
                                ms: Int((b["ms"] as? Double) ?? 300))
        case "type" where post:
            guard let text = try r.json()["text"] as? String else { throw APIError(400, "Need {\"text\": …}") }
            try await api.type(id, text: text)
        case "press" where post:
            guard let button = try r.json()["button"] as? String else { throw APIError(400, "Need {\"button\": …}") }
            try await api.press(id, button: button)
        case "app/launch" where post, "app/terminate" where post:
            let b = try r.json()
            guard let app = (b["bundleId"] ?? b["package"]) as? String else {
                throw APIError(400, "Need {\"bundleId\": …} (iOS) or {\"package\": …} (Android)")
            }
            try await api.app(id, app: app, launch: name == "app/launch")
        case "install" where post:
            guard let path = try r.json()["path"] as? String else { throw APIError(400, "Need {\"path\": …}") }
            try await api.install(id, path: path)
        case "screenshot", "find", "tap", "swipe", "type", "press", "app/launch", "app/terminate", "install":
            throw APIError(405, "Wrong method for \(name)")
        default:
            throw APIError(404, "Unknown action \(name). GET / lists them.")
        }
        return .json(["ok": true])
    }

    private func num(_ b: [String: Any], _ key: String) throws -> Double {
        guard let v = b[key] as? Double else { throw APIError(400, "Need a number \"\(key)\"") }
        return v
    }

    static let endpoints = [
        "GET  /devices",
        "GET  /devices/{id}                      name, platform, kind, screen size (Android: pixels, iOS: points)",
        "POST /devices/{id}/tap      {x, y}",
        "POST /devices/{id}/swipe    {x1, y1, x2, y2, ms}",
        "POST /devices/{id}/type     {text}      into the focused field",
        "POST /devices/{id}/press    {button}    home, back (Android), recents (Android), volumeUp, volumeDown, lock, unlock (iOS), enter",
        "GET  /devices/{id}/screenshot           PNG",
        "GET  /devices/{id}/find?text=Login      elements whose text/label contains it, with center x, y",
        "POST /devices/{id}/app/launch     {bundleId} or {package}",
        "POST /devices/{id}/app/terminate  {bundleId} or {package}",
        "POST /devices/{id}/install  {path}      .apk (Android), .app (Simulator), .ipa/.app (iPhone)",
    ]
}

struct APIError: Error {
    let status: Int
    let message: String
    init(_ status: Int, _ message: String) { self.status = status; self.message = message }
}

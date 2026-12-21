import AppKit
import Foundation

/// One live connection to a real iPhone through WebDriverAgent (WDA).
///
/// Start sequence:
/// 1. `ios forward <mac port> 8100` (WDA API) over USB with go-ios
/// 2. if WDA doesn't answer, start it with `WDARunner` (it stays running until quit)
/// 3. create a WDA session, read the screen size (points), tune the MJPEG stream
/// 4. show the screen: USB video (`USBScreenCapture`, ~60 fps) if macOS offers it,
///    else `ios forward <mac port> 9100` and the WDA MJPEG stream (~19 fps)
///
/// If the stream or a USB forward drops, it reconnects by itself (WDA keeps running,
/// so nothing is rebuilt or reinstalled). Everything is logged to `AppLog`.
@MainActor
final class IOSSession: ObservableObject {
    enum State: Equatable { case idle, connecting(String), streaming, failed(String), stopped }

    let udid: String
    let screenLayer = CALayer()

    @Published private(set) var state: State = .idle
    @Published private(set) var deviceName: String
    /// Screen size in points (what WDA taps use), e.g. 390×844.
    @Published private(set) var screenSize: CGSize = .zero
    /// A short message shown over the screen for a few seconds.
    @Published private(set) var notice: String?
    @Published private(set) var isRecording = false

    /// Settings key: play the iPhone's sound on the Mac (through the USB video source).
    static func soundKey(_ udid: String) -> String { "iphone.\(udid).sound" }
    var soundOnMac: Bool {
        UserDefaults.standard.object(forKey: Self.soundKey(udid)) as? Bool ?? true
    }

    func setSoundOnMac(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Self.soundKey(udid))
        capture.volume = on ? 1 : 0
        objectWillChange.send()
        if on, !usbVideo, !isSimulator { show("Sound comes with the USB video (allow Camera for PhoneDeck).", seconds: 4) }
    }
    /// `simctl io recordVideo`, while a Simulator is being recorded.
    private var simRecording: Process?

    private var client: WDAClient?
    private var stream: MJPEGStream?
    private let capture = USBScreenCapture()
    /// True while the screen comes from USB video instead of WDA's MJPEG stream.
    private var usbVideo = false
    private var forwards: [Process] = []
    private var stopping = false
    private var reconnecting = false

    /// Touches run one after another; at most this many wait, so clicks never pile up.
    private let maxPendingInput = 2
    private var pendingInput = 0
    private var inputChain: Task<Void, Never>?

    /// Simulator ids are UUIDs (8-4-4-4-12); real iPhones look like 00008101-0012345678901234 (8-16 hex).
    let isSimulator: Bool

    init(udid: String, name: String) {
        isSimulator = udid.count == 36 && udid.filter { $0 == "-" }.count == 4
        self.udid = udid
        self.deviceName = name
        screenLayer.contentsGravity = .resizeAspect
        screenLayer.backgroundColor = NSColor.black.cgColor
    }

    private func log(_ message: String) { AppLog.write("iphone \(udid.prefix(8))", message) }

    // MARK: Start / stop

    func start() async {
        switch state {
        case .connecting, .streaming: return
        default: break
        }
        stopping = false
        log("connecting")
        do {
            try await connect()
        } catch {
            if !stopping { fail(error.localizedDescription) }
        }
    }

    /// Closes the window's connection. WebDriverAgent keeps running on the phone.
    func stop() {
        stopping = true
        if isRecording { toggleRecording() }
        stopUSBVideo()
        tearDown()
        state = .stopped
        log("stopped")
    }

    private func tearDown() {
        usbWatch?.cancel()
        usbWatch = nil
        overWiFi = false
        stream?.stop()
        stream = nil
        forwards.forEach { $0.terminate() }
        forwards = []
        client = nil
        inputChain?.cancel()
        inputChain = nil
        pendingInput = 0
        pendingScroll = nil
        typeBuffer = ""
        typingQueued = false
    }

    /// Simulator: WDA runs on the Mac itself, on its own ports. No USB, no signing.
    private func connectSimulator() async throws {
        let config = try WDAConfig.forSimulator()
        let ports = WDARunner.shared.ports(forSimulator: udid)
        let client = WDAClient(port: ports.api)
        if !(await waitUntilReady(client, seconds: 1)) {
            state = .connecting(WDARunner.shared.isRunning(udid)
                ? "Waiting for WebDriverAgent…"
                : "Starting WebDriverAgent in the Simulator…\n(about 15 s; the first time ~2 min)")
            try WDARunner.shared.startSimulator(udid: udid, config: config)
            guard await waitUntilReady(client, seconds: 300) else {
                let tail = WDARunner.shared.log(udid)?.tail ?? ""
                throw SessionError("WebDriverAgent did not start in the Simulator.\(tail)")
            }
        }
        if stopping { return }
        state = .connecting("Opening session…")
        try await client.createSession()
        let screen = try await client.screen()
        screenSize = screen.size
        try? await client.setStreamSettings(fps: 30, scalePercent: 50, quality: 60)
        self.client = client
        try await startStream(port: ports.mjpeg)
        log("streaming Simulator (\(Int(screen.size.width))×\(Int(screen.size.height)) pt)")
    }

    private func connect() async throws {
        if isSimulator { return try await connectSimulator() }
        let config = try WDAConfig.load()

        state = .connecting("Connecting over USB…")
        let apiPort = TCPConnection.freePort()
        try await forward(apiPort, to: 8100)
        let client = WDAClient(port: apiPort)

        if !(await waitUntilReady(client, seconds: 3)) {
            let firstRun = !WDARunner.shared.isRunning(udid)
            state = .connecting(firstRun
                ? "Starting WebDriverAgent on the iPhone…\n(about 20 s; keep the phone unlocked)"
                : "Waiting for WebDriverAgent…")
            try WDARunner.shared.start(udid: udid, config: config)
            var ready = await waitUntilReady(client, seconds: 180)
            // The quick start reuses the old build; if that failed (often the free 7-day
            // signing ran out), build and sign again once.
            if !ready, !stopping, WDARunner.shared.lastRunWasPrebuilt(udid), runnerProblem() == nil {
                log("quick start failed; re-signing WebDriverAgent")
                state = .connecting("Re-signing WebDriverAgent…\n(about 1 minute; keep the phone unlocked)")
                try WDARunner.shared.resign(udid: udid, config: config)
                ready = await waitUntilReady(client, seconds: 300)
            }
            guard ready else {
                let tail = WDARunner.shared.log(udid)?.tail ?? ""
                throw SessionError(runnerProblem() ?? "WebDriverAgent did not start.\(tail)")
            }
        }
        if stopping { return }

        state = .connecting("Opening session…")
        try await client.createSession()
        let screen = try await client.screen()
        screenSize = screen.size
        // ~19 fps is the phone's ceiling at any size; smaller frames arrive sooner.
        try? await client.setStreamSettings(fps: 30, scalePercent: 40, quality: 50)
        self.client = client
        if !usbVideo { await startUSBVideo() }
        if usbVideo { state = .streaming } else { try await startStream() }
        log("streaming (\(Int(screen.size.width))×\(Int(screen.size.height)) pt)")
        // Remember the phone's Wi-Fi address, to carry on over Wi-Fi if the cable is pulled.
        if let ip = await client.wifiAddress() {
            wifiIP = ip
            log("phone's Wi-Fi address noted (for unplugged use)")
        }
    }

    // MARK: Wi-Fi

    /// The phone's Wi-Fi address from WDA, noted while on USB.
    private var wifiIP: String?
    /// True while the session runs over Wi-Fi (no USB video, MJPEG picture).
    @Published private(set) var overWiFi = false
    private var usbWatch: Task<Void, Never>?

    /// Cable gone: talk to WDA on the phone's own address (ports 8100 and 9100), if the
    /// phone and the Mac share a network and WDA is still running. Keeps the WDA session.
    private func connectOverWiFi() async -> Bool {
        guard !isSimulator, let ip = wifiIP else { return false }
        let client = WDAClient(host: ip, port: 8100)
        guard await client.isReady() else { return false }
        do {
            try await client.attachSession()
            let screen = try await client.screen()
            screenSize = screen.size
            try? await client.setStreamSettings(fps: 30, scalePercent: 40, quality: 50)
            self.client = client
            let layer = LayerBox(screenLayer)
            let stream = MJPEGStream(host: ip, port: 9100, onFrame: { image in
                DispatchQueue.main.async {
                    CATransaction.begin(); CATransaction.setDisableActions(true)
                    layer.layer.contents = image
                    CATransaction.commit()
                }
            }, onEnd: { [weak self] message in
                Task { @MainActor in
                    guard let self, !self.stopping, message != nil else { return }
                    self.log("Wi-Fi stream ended: \(message ?? "")")
                    await self.reconnect()
                }
            })
            self.stream = stream
            stream.start()
            overWiFi = true
            state = .streaming
            log("streaming over Wi-Fi")
            show("Cable unplugged: carrying on over Wi-Fi.", seconds: 4)
            watchForUSB()
            return true
        } catch {
            log("Wi-Fi connect failed: \(error.localizedDescription)")
            return false
        }
    }

    /// While on Wi-Fi, switch back to USB (smooth video) as soon as the cable is back.
    private func watchForUSB() {
        usbWatch?.cancel()
        usbWatch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                guard let self, self.overWiFi, !self.stopping else { return }
                if await Shell.run("ios", ["list"]).stdout.contains(self.udid) {
                    self.log("cable is back; switching to USB")
                    try? await Task.sleep(for: .seconds(2))
                    // A new task: reconnect() tears this watcher (and its task) down.
                    Task { @MainActor [weak self] in await self?.reconnect() }
                    return
                }
            }
        }
    }

    /// Shows WDA's MJPEG stream. A phone's goes through a USB forward to its port 9100;
    /// a Simulator's is already on the Mac (`port`).
    private func startStream(port: UInt16? = nil) async throws {
        let mjpegPort: UInt16
        if let port { mjpegPort = port } else {
            mjpegPort = TCPConnection.freePort()
            try await forward(mjpegPort, to: 9100)
        }

        let layer = LayerBox(screenLayer)
        let onEnd: @Sendable (String?) -> Void = { [weak self] message in
            Task { @MainActor in
                guard let self, !self.stopping, message != nil else { return }
                self.log("stream ended: \(message ?? "")")
                await self.reconnect()
            }
        }
        let stream = MJPEGStream(port: mjpegPort, onFrame: { image in
            DispatchQueue.main.async {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                layer.layer.contents = image
                CATransaction.commit()
            }
        }, onEnd: onEnd)
        self.stream = stream
        stream.start()
        state = .streaming
    }

    /// After a drop: reconnect (WDA is normally still running, so this takes a moment;
    /// if it stopped, it's restarted without rebuilding). Up to 5 tries.
    private func reconnect() async {
        guard !reconnecting, !stopping else { return }
        reconnecting = true
        defer { reconnecting = false }

        if !isSimulator, wifiIP != nil, !(await Shell.run("ios", ["list"]).stdout.contains(udid)) {
            state = .connecting("Cable unplugged.\nTrying Wi-Fi…")
            tearDown()
            if await connectOverWiFi() { return }
            log("Wi-Fi not reachable; waiting for USB")
        }
        for attempt in 1...5 {
            if stopping { return }
            state = .connecting("Reconnecting… (\(attempt)/5)")
            log("reconnect attempt \(attempt)")
            tearDown()
            do {
                try await connect()
                log("reconnected")
                return
            } catch {
                log("reconnect failed: \(error.localizedDescription)")
                try? await Task.sleep(for: .seconds(Double(attempt)))
            }
        }
        guard !stopping else { return }
        // Unplugged: wait for the phone to come back, then try again from the start.
        if !isSimulator, await waitForPhone(minutes: 10) {
            reconnecting = false
            await reconnect()
            return
        }
        if !stopping { fail("Lost the iPhone and couldn't reconnect. Is it plugged in and unlocked?") }
    }

    /// Polls go-ios until the phone is on USB again (true), or time runs out / the window closes.
    private func waitForPhone(minutes: Double) async -> Bool {
        state = .connecting("iPhone disconnected.\nWaiting for it to be plugged in again…")
        log("waiting for the phone to come back")
        let deadline = Date().addingTimeInterval(minutes * 60)
        // Still on USB at the first look: the phone never left, so waiting won't help.
        if await Shell.run("ios", ["list"]).stdout.contains(udid) { return false }
        while Date() < deadline, !stopping {
            if await Shell.run("ios", ["list"]).stdout.contains(udid) {
                log("phone is back")
                try? await Task.sleep(for: .seconds(2))   // let usbmuxd settle
                return !stopping
            }
            try? await Task.sleep(for: .seconds(1))
        }
        return false
    }

    /// Polls WDA /status until it answers or time runs out.
    private func waitUntilReady(_ client: WDAClient, seconds: Double) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        var sawRunner = false
        while Date() < deadline, !stopping {
            if await client.isReady() { return true }
            // If our xcodebuild run started and then ended, WDA won't come up.
            if WDARunner.shared.isRunning(udid) { sawRunner = true }
            else if sawRunner { return false }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return false
    }

    /// `xcrun simctl pbpaste <udid>`: the Simulator's clipboard text.
    nonisolated private static func simulatorPaste(udid: String) throws -> String {
        let r = Shell.runSync("/usr/bin/xcrun", ["simctl", "pbpaste", udid])
        guard r.ok else { throw SessionError("simctl pbpaste failed") }
        return r.stdout
    }

    /// `xcrun simctl pbcopy <udid>` with the text on stdin.
    nonisolated private static func simulatorCopy(_ text: String, udid: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["simctl", "pbcopy", udid]
        let input = Pipe()
        process.standardInput = input
        try process.run()
        input.fileHandleForWriting.write(Data(text.utf8))
        try input.fileHandleForWriting.close()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw SessionError("simctl pbcopy failed") }
    }

    // MARK: Recording

    /// Starts or stops saving the screen to a .mov on the Desktop.
    /// iPhone: from the USB video (with the phone's sound). Simulator: `simctl io recordVideo`.
    func toggleRecording() {
        if isRecording { stopRecording(); return }
        let url = MediaFile.desktopURL(deviceName, ext: "mov")
        if isSimulator {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
            process.arguments = ["simctl", "io", udid, "recordVideo", "--codec=h264", "--force", url.path]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { [weak self] p in
                let ok = p.terminationStatus == 0 && FileManager.default.fileExists(atPath: url.path)
                Task { @MainActor in self?.recordingEnded(ok ? url : nil, ok ? nil : "simctl stopped (\(p.terminationStatus))") }
            }
            do { try process.run() } catch { show("Couldn't record: \(error.localizedDescription)"); return }
            simRecording = process
        } else {
            guard usbVideo else {
                show("Recording needs the USB video (allow Camera for PhoneDeck, then reconnect).", seconds: 5)
                return
            }
            do {
                try capture.startRecording(to: url) { [weak self] url, problem in self?.recordingEnded(url, problem) }
            } catch {
                show("Couldn't record: \(error.localizedDescription)"); return
            }
        }
        isRecording = true
        log("recording to \(url.lastPathComponent)")
        show("Recording…")
    }

    private func stopRecording() {
        if let simRecording { simRecording.interrupt() }   // Ctrl-C makes simctl finish the file
        else { capture.stopRecording() }
    }

    private func recordingEnded(_ url: URL?, _ problem: String?) {
        guard isRecording else { return }
        isRecording = false
        simRecording = nil
        log(url != nil ? "recording saved" : "recording failed: \(problem ?? "")")
        show(url != nil ? "Recording saved to Desktop" : "Recording failed: \(problem ?? "")")
    }

    // MARK: USB video

    private func startUSBVideo() async {
        capture.volume = soundOnMac ? 1 : 0
        do {
            try await capture.start(name: deviceName)
        } catch {
            log("USB video not available, using WDA picture: \(error.localizedDescription)")
            if case USBScreenCapture.Failure.noPermission = error {
                show("Allow Camera for PhoneDeck in System Settings for smooth video.", seconds: 6)
            }
            return
        }
        let preview = capture.previewLayer
        preview.frame = screenLayer.bounds
        preview.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        screenLayer.addSublayer(preview)
        screenLayer.contents = nil
        usbVideo = true
        capture.onStop = { [weak self] why in
            guard let self else { return }
            self.log("USB video stopped (\(why)); using WDA picture")
            self.removeUSBVideo()
            if self.state == .streaming, !self.stopping {
                Task { try? await self.startStream() }
            }
        }
        log("USB video on")
    }

    private func removeUSBVideo() {
        usbVideo = false
        capture.previewLayer.removeFromSuperlayer()
    }

    private func stopUSBVideo() {
        capture.onStop = nil
        capture.stop()
        removeUSBVideo()
    }

    // MARK: Processes

    /// `ios forward <macPort> <devicePort>`: a USB tunnel that runs until terminated.
    private func forward(_ macPort: UInt16, to devicePort: Int) async throws {
        let args = ["forward", "\(macPort)", "\(devicePort)", "--udid=\(udid)"]
        let tag = "iphone \(udid.prefix(8))"
        let process = try await Task.detached {
            try Shell.start("ios", args, onLine: { _ in }, onExit: { status in
                AppLog.write(tag, "USB forward \(macPort)→\(devicePort) exited (\(status))")
            })
        }.value
        forwards.append(process)
        try? await Task.sleep(for: .milliseconds(400))   // let it start listening
        guard process.isRunning else {
            throw SessionError("Could not reach the iPhone over USB (go-ios forward exited). Is it plugged in and trusted?")
        }
    }

    /// Turns known xcodebuild failures into plain instructions.
    private func runnerProblem() -> String? {
        guard let log = WDARunner.shared.log(udid) else { return nil }
        let text = log.all
        if text.contains("explicitly trusted") || text.contains("not trusted") {
            return "Trust the developer certificate on the iPhone: Settings → General → VPN & Device Management → your Apple ID → Trust. Then click Try Again."
        }
        if text.contains("locked") { return "Unlock the iPhone and keep it unlocked, then click Try Again." }
        if text.contains("Developer Mode") {
            return "Turn on Developer Mode: iPhone Settings → Privacy & Security → Developer Mode. Then click Try Again."
        }
        if text.contains("provisioning profile") || text.contains("No Account") || text.contains("signing") {
            return "Signing WebDriverAgent failed. Open Xcode → Settings → Accounts and make sure the account is signed in.\(log.tail)"
        }
        return nil
    }

    private func fail(_ message: String) {
        log("failed: \(message)")
        tearDown()
        state = .failed(message)
    }

    // MARK: Notices

    private var noticeTask: Task<Void, Never>?

    func show(_ message: String, seconds: Double = 3) {
        notice = message
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.notice = nil }
        }
    }

    // MARK: Input (points)

    /// Runs WDA calls one after another so taps and swipes keep their order. If WDA
    /// replaced our session (another client connected), makes a new one and retries once.
    private func enqueue(_ name: String, limit: Bool = true,
                         _ work: @escaping @Sendable (WDAClient) async throws -> Void) {
        guard state == .streaming, let client else { return }
        guard !limit || pendingInput < maxPendingInput else {
            log("dropped \(name): \(pendingInput) touches still waiting")
            return
        }
        pendingInput += 1
        let previous = inputChain
        let queued = Date()
        inputChain = Task { [weak self] in
            await previous?.value
            let started = Date()
            defer {
                let wait = started.timeIntervalSince(queued), took = Date().timeIntervalSince(started)
                self?.log(String(format: "%@ took %.2fs%@", name, took,
                                 wait > 0.3 ? String(format: " (waited %.2fs in line)", wait) : ""))
            }
            do {
                try await work(client)
            } catch WDAError.invalidSession {
                self?.log("session was replaced; opening a new one")
                do {
                    try await client.createSession()
                    try await work(client)
                } catch {
                    self?.log("\(name) failed after new session: \(error.localizedDescription)")
                }
            } catch {
                self?.log("\(name) failed: \(error.localizedDescription)")
                // With USB video there's no MJPEG stream to notice WDA dropping; a lost
                // connection here means WDA or its USB forward went away.
                if let code = (error as? URLError)?.code,
                   [.networkConnectionLost, .cannotConnectToHost].contains(code),
                   let self, self.usbVideo {
                    Task { await self.reconnect() }
                }
            }
            if let self, self.pendingInput > 0 { self.pendingInput -= 1 }
        }
    }

    func tap(at p: CGPoint) { enqueue("tap") { try await $0.tap(p) } }

    func longPress(at p: CGPoint, ms: Int) {
        enqueue("long press") { try await $0.swipe([p, p], durations: [0], holdFirstMs: ms) }
    }

    func swipe(_ points: [CGPoint], durations: [Int]) {
        enqueue("swipe") { try await $0.swipe(points, durations: durations) }
    }

    /// The app in front, asked when a drag starts so it's known by the time a flick is sent.
    private var dragApp: Task<String?, Never>?

    /// Mouse went down: start finding out which app is in front (~0.2 s, runs while you drag).
    func dragBegan() {
        guard state == .streaming, let client else { return }
        dragApp = Task { try? await client.activeApp() }
    }

    /// A sideways flick, sent while the mouse is still moving. On the home screen it
    /// uses iOS's quick swipe (pages turn in ~0.55 s); elsewhere a short swipe from
    /// where the drag started, so things like swipe-to-delete on a row still work.
    func flick(from start: CGPoint, toLeft: Bool) {
        let app = dragApp
        let w = screenSize.width
        let end = CGPoint(x: toLeft ? max(4, start.x - w * 0.6) : min(w - 4, start.x + w * 0.6), y: start.y)
        enqueue("flick") { client in
            if await app?.value == "com.apple.springboard" {
                try await client.quickSwipe(toLeft ? "left" : "right")
            } else {
                try await client.swipe([start, end], durations: [120])
            }
        }
    }

    func home() { enqueue("home") { try await $0.request("POST", "/wda/homescreen") } }

    // MARK: Gestures

    /// Slow swipe up from the bottom edge and hold: opens the app switcher.
    func appSwitcher() {
        let w = screenSize.width, h = screenSize.height
        guard w > 0 else { return }
        // iOS only takes this from the very bottom edge, moved up in steps, then held.
        enqueue("app switcher") {
            try await $0.swipe([CGPoint(x: w / 2, y: h - 1), CGPoint(x: w / 2, y: h - 64),
                                CGPoint(x: w / 2, y: h * 0.8), CGPoint(x: w / 2, y: h * 0.66)],
                               durations: [100, 150, 150], holdLastMs: 800)
        }
    }

    /// Swipe down from the top-left (Notification Center) or top-right (Control Center).
    func pullDown(controlCenter: Bool) {
        let w = screenSize.width, h = screenSize.height
        guard w > 0 else { return }
        let x = controlCenter ? w - 30 : 60
        enqueue(controlCenter ? "control center" : "notifications") {
            try await $0.swipe([CGPoint(x: x, y: 1), CGPoint(x: x, y: 60), CGPoint(x: x, y: h * 0.25),
                                CGPoint(x: x, y: h * 0.5)], durations: [100, 150, 150])
        }
    }

    /// A scroll waiting to be sent; more scrolling adds to it instead of queueing another.
    private var pendingScroll: (start: CGPoint, delta: CGVector)?

    /// Scroll wheel / trackpad: one short swipe by (dx, dy) points starting near `at`.
    func scroll(at p: CGPoint, by d: CGVector) {
        guard abs(d.dx) + abs(d.dy) >= 4 else { return }
        if let pending = pendingScroll {
            pendingScroll = (pending.start, CGVector(dx: pending.delta.dx + d.dx, dy: pending.delta.dy + d.dy))
            return
        }
        pendingScroll = (p, d)
        enqueue("scroll", limit: false) { [weak self] client in
            guard let (start, end) = await self?.takeScroll() else { return }
            try await client.swipe([start, end], durations: [300])
        }
    }

    /// Turns the waiting scroll into a swipe that stays on screen and away from the edges.
    private func takeScroll() -> (CGPoint, CGPoint)? {
        guard let (p, d) = pendingScroll else { return nil }
        pendingScroll = nil
        let w = screenSize.width, h = screenSize.height
        guard w > 0 else { return nil }
        // Keep the whole swipe on screen (and away from the system edges).
        let dx = max(-w * 0.8, min(w * 0.8, d.dx)), dy = max(-h * 0.7, min(h * 0.7, d.dy))
        let start = CGPoint(x: min(max(p.x, w * 0.1 + max(0, -dx)), w * 0.9 - max(0, dx)),
                            y: min(max(p.y, h * 0.1 + max(0, -dy)), h * 0.9 - max(0, dy)))
        return (start, CGPoint(x: start.x + dx, y: start.y + dy))
    }

    // MARK: Buttons


    /// Lock if unlocked; wake if locked (a passcode still has to be entered on the screen).
    func toggleLock() {
        enqueue("lock") { client in
            if try await client.isLocked() { try await client.unlock() } else { try await client.lock() }
        }
    }

    /// Builds and signs WebDriverAgent again (the free signature lasts 7 days).
    func resign() {
        if isSimulator { show("Simulators don't need signing."); return }
        guard let config = try? WDAConfig.load() else { return }
        log("re-sign requested")
        show("Re-signing WebDriverAgent… about a minute", seconds: 6)
        do { try WDARunner.shared.resign(udid: udid, config: config) }   // the stream drops and reconnects
        catch { show("Re-sign failed: \(error.localizedDescription)") }
    }

    // MARK: Keyboard

    private var typeBuffer = ""
    private var typingQueued = false

    /// Types into the focused field. Keys typed while a send is in flight are batched
    /// into the next one, so fast typing doesn't fall behind. "\u{8}" = Delete, "\n" = Return.
    func type(_ text: String) {
        guard state == .streaming else { return }
        typeBuffer += text
        guard !typingQueued else { return }
        typingQueued = true
        enqueue("typing", limit: false) { [weak self] client in
            let text = await self?.takeTypeBuffer() ?? ""
            guard !text.isEmpty else { return }
            do { try await client.typeText(text) } catch {
                await self?.show("Tap a text field on the iPhone first")
                throw error
            }
        }
    }

    private func takeTypeBuffer() -> String {
        let t = typeBuffer
        typeBuffer = ""
        typingQueued = false
        return t
    }

    /// An iPhone keyboard shortcut such as ⌘A, ⌘Z or ⌘B.
    func shortcut(_ key: String, _ modifiers: KeyModifiers) {
        enqueue("shortcut") { try await $0.shortcut(key, modifiers: modifiers) }
    }

    /// ⌘C / ⌘X: copies (or cuts) on the iPhone, then reads the iPhone clipboard and puts
    /// the text on the Mac clipboard. Doesn't depend on Universal Clipboard (Handoff).
    /// iPhone: WDA's app comes to the front for a moment (iOS only lets the app in front
    /// read the clipboard), then the app you were in comes back. Simulator: `simctl pbpaste`.
    func copy(cut: Bool) {
        shortcut(cut ? "x" : "c", .command)
        copyPhoneClipboardToMac()
    }

    /// Reads the phone's clipboard and puts its text on the Mac clipboard. For text copied
    /// on the phone itself (long-press → Copy), where ⌘C wasn't used.
    func copyPhoneClipboardToMac() {
        show("Copying from the iPhone…", seconds: 4)
        readPhoneClipboard("copy to Mac", afterCopy: true) { [weak self] text, ok in
            if ok { self?.copiedToMac(text) } else { self?.show("Couldn't read the iPhone clipboard") }
        }
    }

    // MARK: Automatic copy to the Mac

    /// The phone clipboard text as last seen; nil until the first look after connecting.
    private var lastPhoneClipboard: String?
    private var clipboardCheckRunning = false

    /// First look at the phone clipboard after connecting, so leaving the window later
    /// only sends text copied on the phone *since then* (an old clipboard never replaces
    /// what you copied on the Mac).
    func notePhoneClipboard() {
        // The Mac side starts from here too: only what's copied on the Mac from now on
        // goes to the phone.
        if lastMacChangeCount == nil { lastMacChangeCount = NSPasteboard.general.changeCount }
        guard lastPhoneClipboard == nil, !clipboardCheckRunning else { return }
        clipboardCheckRunning = true
        readPhoneClipboard("clipboard first look", afterCopy: false) { [weak self] text, ok in
            guard let self else { return }
            clipboardCheckRunning = false
            // A failed look records nothing, so a later check can't mistake old text for new.
            if ok { lastPhoneClipboard = text ?? "" }
        }
    }

    /// Called when the iPhone window stops being the front window: if the phone clipboard
    /// has new text, it goes to the Mac clipboard. The phone shows WDA's app for about a
    /// second while it's read (iOS only lets the app in front read the clipboard).
    func syncPhoneClipboardOnLeave() {
        guard state == .streaming, !clipboardCheckRunning else { return }
        guard lastPhoneClipboard != nil else { notePhoneClipboard(); return }
        clipboardCheckRunning = true
        readPhoneClipboard("clipboard check", afterCopy: false) { [weak self] text, ok in
            guard let self else { return }
            clipboardCheckRunning = false
            guard ok, let text, !text.isEmpty, text != lastPhoneClipboard else { return }
            if NSPasteboard.general.string(forType: .string) == text {   // already there
                lastPhoneClipboard = text
                return
            }
            copiedToMac(text)
        }
    }

    /// The Mac clipboard's change counter as last seen; nil until the stream starts.
    private var lastMacChangeCount: Int?

    /// Called when the iPhone window becomes the front window: text copied on the Mac
    /// since the last look goes onto the iPhone clipboard, ready for long-press → Paste.
    /// The phone shows WDA's app for about a second (iOS only lets the app in front set
    /// the clipboard). Images and files stay on the Mac.
    func syncMacClipboardOnEnter() {
        guard state == .streaming, client != nil, let last = lastMacChangeCount else { return }
        let pasteboard = NSPasteboard.general
        guard pasteboard.changeCount != last else { return }
        lastMacChangeCount = pasteboard.changeCount
        guard let text = pasteboard.string(forType: .string), !text.isEmpty,
              text != lastPhoneClipboard else { return }
        let simulator = isSimulator, udid = self.udid
        let wda = (try? WDAConfig.load())?.bundleID ?? "com.abd5514.WebDriverAgentRunner"
        enqueue("copy to iPhone", limit: false) { [weak self] client in
            if simulator {
                try await Task.detached { try Self.simulatorCopy(text, udid: udid) }.value
            } else {
                let previous = try await client.activeApp()
                try await client.activate(wda + ".xctrunner")
                do { try await client.setPasteboard(text) } catch {
                    if let previous { try? await client.activate(previous) }
                    throw error
                }
                if let previous { try await client.activate(previous) }
            }
            await self?.copiedToPhone(text)
        }
    }

    private func copiedToPhone(_ text: String) {
        lastPhoneClipboard = text   // so leaving the window doesn't send it back
        log("copied \(text.count) characters to the phone")
        show("Mac clipboard copied to the iPhone (\(text.count) characters)", seconds: 2)
    }

    /// Reads the phone clipboard text in the input queue and hands it to `done` on the main
    /// actor, with `ok` false when the read failed (text is nil then too). `afterCopy` waits a moment so
    /// a ⌘C just sent has finished.
    private func readPhoneClipboard(_ name: String, afterCopy: Bool,
                                    then done: @escaping @MainActor (String?, Bool) -> Void) {
        let simulator = isSimulator, udid = self.udid
        let wda = (try? WDAConfig.load())?.bundleID ?? "com.abd5514.WebDriverAgentRunner"
        // enqueue drops the job when not streaming; answer now so the caller isn't left waiting.
        guard state == .streaming, client != nil else { done(nil, false); return }
        enqueue(name, limit: false) { client in
            var text: String?
            do {
                if afterCopy { try await Task.sleep(for: .milliseconds(300)) }
                if simulator {
                    text = try await Task.detached { try Self.simulatorPaste(udid: udid) }.value
                } else {
                    let previous = try await client.activeApp()
                    try await client.activate(wda + ".xctrunner")
                    do { text = try await client.getPasteboard() } catch {
                        if let previous { try? await client.activate(previous) }
                        throw error
                    }
                    if let previous { try await client.activate(previous) }
                }
            } catch {
                await done(nil, false)
                throw error
            }
            await done(text, true)
        }
    }

    /// Puts text copied on the phone onto the Mac clipboard.
    private func copiedToMac(_ text: String?) {
        guard let text, !text.isEmpty else {
            log("copy to Mac: the phone clipboard has no text")
            show("Nothing to copy: the iPhone clipboard has no text")
            return
        }
        lastPhoneClipboard = text
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        lastMacChangeCount = NSPasteboard.general.changeCount   // don't send it back to the phone
        log("copied \(text.count) characters to the Mac")
        show("Copied to the Mac (\(text.count) characters)", seconds: 2)
    }

    /// ⌘V: pastes the Mac clipboard text. Short text is typed; longer text goes through the
    /// iPhone clipboard, which needs WebDriverAgent in front for a moment (~3 s).
    func pasteMacClipboard() {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else {
            show("The Mac clipboard has no text")
            return
        }
        if text.count <= 200 {
            type(text)
            return
        }
        show("Pasting \(text.count) characters…", seconds: 4)
        if isSimulator {
            // The Simulator's clipboard can be set directly from the Mac.
            let udid = self.udid
            enqueue("paste", limit: false) { client in
                try await Task.detached { try Self.simulatorCopy(text, udid: udid) }.value
                try await client.shortcut("v", modifiers: .command)
            }
            return
        }
        let wda = (try? WDAConfig.load())?.bundleID ?? "com.abd5514.WebDriverAgentRunner"
        enqueue("paste", limit: false) { client in
            let previous = try await client.activeApp()
            try await client.activate(wda + ".xctrunner")
            try await client.setPasteboard(text)
            if let previous { try await client.activate(previous) }
            try await Task.sleep(for: .milliseconds(400))
            try await client.shortcut("v", modifiers: .command)
        }
    }
}

/// Carries a CALayer into a background closure; it is only touched on the main queue.
private struct LayerBox: @unchecked Sendable {
    let layer: CALayer
    init(_ layer: CALayer) { self.layer = layer }
}

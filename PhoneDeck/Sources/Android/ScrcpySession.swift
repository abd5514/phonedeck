import AppKit
import AVFoundation
import Foundation

/// One live connection to an Android device through the scrcpy server (v5.1).
///
/// Start sequence (forward tunnel, see scrcpy doc/develop.md "Protocol"):
/// 1. push the server jar, `adb forward tcp:<port> localabstract:scrcpy_<scid>`
/// 2. start `app_process … com.genymobile.scrcpy.Server 5.1 key=value…`
/// 3. connect the video socket and read the dummy byte (retry until the server listens)
/// 4. connect the control socket (the server accepts it before sending anything else)
/// 5. on the video socket: 64-byte device name, u32 codec id, then packets
///    (12-byte session header = new size, or 12-byte frame header + payload)
@MainActor
final class ScrcpySession: ObservableObject {
    enum State: Equatable {
        case idle, connecting(String), streaming, failed(String), stopped
    }

    static let serverVersion = "5.1"
    static let serverResource = "scrcpy-server-v5.1"
    static let remotePath = "/data/local/tmp/phonedeck-server.jar"
    nonisolated static let codecH264: UInt32 = 0x6832_3634   // "h264"
    nonisolated static let codecRaw: UInt32 = 0x0072_6177    // "raw" (PCM s16le 48 kHz stereo)

    /// Settings key: play the phone's sound on the Mac (Android 11+). On by default.
    static func soundKey(_ serial: String) -> String { "android.\(serial).sound" }
    var soundOnMac: Bool {
        UserDefaults.standard.object(forKey: Self.soundKey(serial)) as? Bool ?? true
    }

    let serial: String
    let displayLayer = AVSampleBufferDisplayLayer()

    @Published private(set) var state: State = .idle
    @Published private(set) var deviceName: String
    @Published private(set) var videoSize: CGSize = .zero
    @Published private(set) var isRecording = false
    private var decoder: H264Decoder?
    private var recorder: VideoFileRecorder?

    private var serverProcess: Process?
    private var videoConnection: TCPConnection?
    private var controlConnection: TCPConnection?
    private var audioConnection: TCPConnection?
    private var audioPlayer: AudioPlayer?
    private var port: UInt16 = 0
    private var stopping = false
    private let serverLog = ServerLog()

    init(serial: String, name: String) {
        self.serial = serial
        self.deviceName = name
        displayLayer.videoGravity = .resizeAspect
        displayLayer.backgroundColor = NSColor.black.cgColor
        // ⌘Q doesn't close windows first, so stop the server and remove the forward here too.
        quitObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopForQuit() }
        }
    }

    private var quitObserver: NSObjectProtocol?

    /// Like `stop()`, but removes the adb forward synchronously, because the app is exiting.
    private func stopForQuit() {
        let port = port
        self.port = 0
        stop()
        if port != 0, let adb = Shell.which("adb") {
            _ = Shell.runSync(adb, ["-s", serial, "forward", "--remove", "tcp:\(port)"])
        }
    }

    // MARK: Start / stop

    func start() async {
        guard state == .idle || state == .stopped || isFailed else { return }
        stopping = false
        do {
            try await connect()
        } catch {
            if !stopping { fail(error.localizedDescription) }
        }
    }

    func stop() {
        stopping = true
        finishRecording(reason: nil)
        waitForReturn?.cancel()
        waitForReturn = nil
        videoConnection?.close()
        controlConnection?.close()
        audioConnection?.close()
        audioConnection = nil
        audioPlayer?.stop()
        audioPlayer = nil
        serverProcess?.terminate()
        videoConnection = nil
        controlConnection = nil
        serverProcess = nil
        if port != 0 {
            let serial = serial, port = port
            Task.detached { _ = await Shell.run("adb", ["-s", serial, "forward", "--remove", "tcp:\(port)"]) }
            self.port = 0
        }
        state = .stopped
    }

    private var isFailed: Bool { if case .failed = state { return true } else { return false } }

    /// Counts connections, so events from an earlier one (after a reconnect) are ignored.
    private var generation = 0

    private func connect() async throws {
        generation += 1
        let gen = generation
        guard let jar = Bundle.main.path(forResource: Self.serverResource, ofType: nil) else {
            throw SessionError("scrcpy server is missing from the app bundle")
        }

        state = .connecting("Copying server to the phone…")
        try await adb(["push", jar, Self.remotePath])

        port = TCPConnection.freePort()
        let scid = UInt32.random(in: 1..<0x7FFF_FFFF)
        let scidHex = String(format: "%08x", scid)
        try await adb(["forward", "tcp:\(port)", "localabstract:scrcpy_\(scidHex)"])

        // Sound needs Android 11 (API 30). The phone then plays it on the Mac instead of its speaker.
        var audio = false
        if soundOnMac {
            let sdk = await Shell.run("adb", ["-s", serial, "shell", "getprop", "ro.build.version.sdk"])
            audio = (Int(sdk.stdout.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0) >= 30
        }

        state = .connecting("Starting server…")
        let args = ["-s", serial, "shell",
                    "CLASSPATH=\(Self.remotePath)", "app_process", "/",
                    "com.genymobile.scrcpy.Server", Self.serverVersion,
                    "scid=\(scidHex)", "log_level=info",
                    "tunnel_forward=true", "audio=\(audio)", "audio_codec=raw", "control=true",
                    "video_codec=h264", "max_size=1920", "video_bit_rate=8000000"]
        let log = serverLog
        let onExit: @Sendable (Int32) -> Void = { [weak self] status in
            Task { @MainActor in self?.serverExited(status, gen: gen) }
        }
        serverProcess = try await Task.detached {
            try Shell.start("adb", args, onLine: { log.append($0) }, onExit: onExit)
        }.value

        state = .connecting("Connecting…")
        let port = port
        let (video, audioSocket, control, name) = try await Task.detached {
            try Self.openSockets(port: port, audio: audio)
        }.value
        videoConnection = video
        controlConnection = control
        audioConnection = audioSocket
        if let audioSocket {
            let player = AudioPlayer()
            do {
                try player.start()
                audioPlayer = player
                let tag = "android \(serial)"
                Thread.detachNewThread { Self.readAudio(from: audioSocket, player: player, tag: tag) }
            } catch {
                AppLog.write("android \(serial)", "sound on the Mac failed to start: \(error.localizedDescription)")
            }
        }
        if !name.isEmpty { deviceName = name }

        let decoder = H264Decoder(layer: displayLayer)
        self.decoder = decoder
        Thread.detachNewThread { [weak self] in
            Self.readVideo(from: video, decoder: decoder) { event in
                Task { @MainActor [weak self] in self?.handle(event, gen: gen) }
            }
        }
        Thread.detachNewThread {
            Self.readDeviceMessages(from: control) { text in
                Task { @MainActor in
                    // Phone → Mac clipboard (sent whenever the phone's clipboard changes).
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
            }
        }
    }

    // MARK: Control (Mac → phone)

    /// Control messages are written in order on one background queue.
    private let controlQueue = DispatchQueue(label: "PhoneDeck.scrcpy.control")

    func send(_ message: Data) {
        guard state == .streaming, let control = controlConnection else { return }
        controlQueue.async { try? control.write(message) }
    }

    /// A position on the phone screen, in the current video size, from a 0…1 point.
    func position(normalized p: CGPoint) -> ControlMessage.Position? {
        guard videoSize.width > 0, videoSize.height > 0 else { return nil }
        let x = min(max(p.x, 0), 1) * (videoSize.width - 1)
        let y = min(max(p.y, 0), 1) * (videoSize.height - 1)
        return .init(x: Int32(x.rounded()), y: Int32(y.rounded()),
                     width: UInt16(videoSize.width), height: UInt16(videoSize.height))
    }

    func pressKey(_ keycode: Int32, metaState: Int32 = 0) {
        send(ControlMessage.key(.down, keycode: keycode, metaState: metaState))
        send(ControlMessage.key(.up, keycode: keycode, metaState: metaState))
    }

    /// Screen on/off. KEYCODE_POWER is unreliable here: the Honor NIC-LX2 ignores it from
    /// the scrcpy server and toggles it inconsistently even via adb. So read the screen
    /// state and send SLEEP (223) or WAKEUP (224), which each do one thing only.
    func pressPower() {
        let serial = serial
        Task.detached {
            let state = await Shell.run("adb", ["-s", serial, "shell", "dumpsys", "power"]).stdout
            let awake = state.contains("mWakefulness=Awake")
            _ = await Shell.run("adb", ["-s", serial, "shell", "input", "keyevent", awake ? "223" : "224"])
        }
    }

    func pressBack() {
        send(ControlMessage.backOrScreenOn(.down))
        send(ControlMessage.backOrScreenOn(.up))
    }

    /// Types text into the focused field. ASCII goes as key text; other scripts
    /// (e.g. Arabic) go through the clipboard and are pasted.
    func type(_ text: String) {
        guard !text.isEmpty else { return }
        if text.allSatisfy({ $0.isASCII }) {
            send(ControlMessage.text(text))
        } else {
            send(ControlMessage.setClipboard(text, paste: true))
        }
    }

    /// Mac clipboard → phone, pasted into the focused field.
    func pasteMacClipboard() {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else { return }
        send(ControlMessage.setClipboard(text, paste: true))
    }

    // MARK: Sound

    /// Turns the phone's sound on the Mac on or off; reconnects so the server picks it up.
    /// Off: the phone plays sound on its own speaker again.
    func setSoundOnMac(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Self.soundKey(serial))
        objectWillChange.send()
        guard state == .streaming else { return }
        stop()
        Task { await start() }
    }

    // MARK: Recording

    /// Starts or stops saving the screen to a .mov on the Desktop.
    func toggleRecording() {
        if isRecording { finishRecording(reason: nil); return }
        guard state == .streaming, let decoder else { return }
        let recorder = VideoFileRecorder(url: MediaFile.desktopURL(deviceName, ext: "mov"))
        self.recorder = recorder
        decoder.recorder = recorder
        isRecording = true
        send(ControlMessage.resetVideo())   // a keyframe now, so the file starts at once
        AppLog.write("android \(serial)", "recording to \(recorder.url.lastPathComponent)")
        show("Recording…")
    }

    /// Closes the file; `reason` says why it ended by itself (e.g. rotation).
    private func finishRecording(reason: String?) {
        guard let recorder else { return }
        self.recorder = nil
        decoder?.recorder = nil
        isRecording = false
        let serial = serial
        recorder.finish { [weak self] url, problem in
            Task { @MainActor [weak self] in
                AppLog.write("android \(serial)", url != nil ? "recording saved" : "recording failed: \(problem ?? "")")
                let why = reason.map { " (\($0))" } ?? ""
                self?.show(url != nil ? "Recording saved to Desktop\(why)" : "Recording failed: \(problem ?? "")")
            }
        }
    }

    // MARK: adb extras

    @Published private(set) var notice: String?

    /// Saves a PNG screenshot of the phone to the Desktop.
    func saveScreenshot() async {
        let stamp = Self.fileStamp()
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Desktop/\(deviceName) \(stamp).png")
        // Shell.run decodes output as text, so capture to a file on the phone and pull it.
        let remote = "/data/local/tmp/phonedeck-shot.png"
        let shot = await Shell.run("adb", ["-s", serial, "shell", "screencap", "-p", remote])
        let pull = shot.ok ? await Shell.run("adb", ["-s", serial, "pull", remote, url.path]) : shot
        _ = await Shell.run("adb", ["-s", serial, "shell", "rm", "-f", remote])
        show(shot.ok && pull.ok ? "Screenshot saved to Desktop" : "Screenshot failed")
    }

    /// Dropped files: .apk → install, anything else → the phone's Download folder.
    func handleDrop(_ urls: [URL]) async {
        for url in urls {
            if url.pathExtension.lowercased() == "apk" {
                show("Installing \(url.lastPathComponent)…")
                let r = await Shell.run("adb", ["-s", serial, "install", "-r", url.path])
                show(r.ok && r.stdout.contains("Success") ? "Installed \(url.lastPathComponent)"
                                                         : "Install failed: \(Self.lastLine(r.stderr + r.stdout))")
            } else {
                show("Copying \(url.lastPathComponent)…")
                let remote = "/sdcard/Download/\(url.lastPathComponent)"
                let r = await Shell.run("adb", ["-s", serial, "push", url.path, remote])
                show(r.ok ? "Copied to Download/\(url.lastPathComponent)"
                          : "Copy failed: \(Self.lastLine(r.stderr + r.stdout))")
                if r.ok {   // make it show up in the phone's Files / Gallery apps
                    _ = await Shell.run("adb", ["-s", serial, "shell", "am", "broadcast",
                                                "-a", "android.intent.action.MEDIA_SCANNER_SCAN_FILE",
                                                "-d", "file://\(remote)"])
                }
            }
        }
    }

    private func show(_ message: String) {
        notice = message
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3))
            if self?.notice == message { self?.notice = nil }
        }
    }

    private static func lastLine(_ s: String) -> String {
        s.split(separator: "\n").last.map(String.init) ?? s
    }

    private static func fileStamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return f.string(from: Date())
    }

    // MARK: Device messages (phone → Mac, background thread)

    /// Reads device messages until the connection closes. Only clipboard text is used.
    nonisolated private static func readDeviceMessages(from conn: TCPConnection,
                                                        onClipboard: @escaping @Sendable (String) -> Void) {
        do {
            while true {
                let type = try conn.readExactly(1)[0]
                switch type {
                case 0:   // TYPE_CLIPBOARD: u32 length + UTF-8 text
                    let len = Int(try conn.readExactly(4).bigEndianUInt32(at: 0))
                    let text = String(decoding: try conn.readExactly(len), as: UTF8.self)
                    onClipboard(text)
                case 1:   // TYPE_ACK_CLIPBOARD: u64 sequence
                    _ = try conn.readExactly(8)
                case 2:   // TYPE_UHID_OUTPUT: u16 id, u16 size, data
                    _ = try conn.readExactly(2)
                    let size = Int(try conn.readExactly(2).withUnsafeBytes { UInt16(bigEndian: $0.loadUnaligned(as: UInt16.self)) })
                    _ = try conn.readExactly(size)
                default:
                    return   // unknown message: stop reading rather than misparse
                }
            }
        } catch {
            return
        }
    }

    /// Connects the video and control sockets. Runs on a background thread.
    nonisolated private static func openSockets(port: UInt16, audio: Bool) throws -> (TCPConnection, TCPConnection?, TCPConnection, String) {
        // The adb forward accepts the TCP connection even before the server listens,
        // so a connection only counts once the server's dummy byte arrives.
        var video: TCPConnection?
        for _ in 0..<100 {
            if let c = try? TCPConnection.connect(port: port) {
                if (try? c.readExactly(1)) != nil { video = c; break }
                c.close()
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        guard let video else { throw SessionError("The server did not start on the phone (timed out after 10 s).") }
        // The server accepts the sockets in this order: video, audio, control.
        let audioSocket = audio ? try TCPConnection.connect(port: port) : nil
        let control = try TCPConnection.connect(port: port)

        let meta = try video.readExactly(64)
        let name = String(decoding: meta.prefix { $0 != 0 }, as: UTF8.self)
        return (video, audioSocket, control, name)
    }

    // MARK: Audio loop (background thread)

    /// Reads the audio socket: u32 codec id, then packets with the same 12-byte header
    /// as video. Raw PCM goes straight to the player. Ends quietly when the socket closes.
    nonisolated private static func readAudio(from conn: TCPConnection, player: AudioPlayer, tag: String) {
        do {
            let codec = try conn.readExactly(4).bigEndianUInt32(at: 0)
            guard codec == codecRaw else {
                // 0: the phone can't capture sound (e.g. Android 10); 1: it failed to start.
                AppLog.write(tag, codec == 0 ? "no sound: the phone doesn't allow sound capture"
                                             : String(format: "no sound (audio codec 0x%08x)", codec))
                player.stop()
                return
            }
            AppLog.write(tag, "sound on the Mac")
            var heard = false
            while true {
                let header = try conn.readExactly(12)
                let flags = header.bigEndianUInt64(at: 0)
                let payload = try conn.readExactly(Int(header.bigEndianUInt32(at: 8)))
                if flags & (0b11 << 62) != 0 { continue }   // session / config packets: nothing to play
                player.play(payload)
                if !heard, payload.withUnsafeBytes({ $0.bindMemory(to: Int16.self).contains { abs(Int(Int16(littleEndian: $0))) > 200 } }) {
                    heard = true
                    AppLog.write(tag, "first sound arrived")
                }
            }
        } catch {
            return
        }
    }

    // MARK: Video loop (background thread)

    private enum VideoEvent {
        case size(CGSize)
        case streaming
        case ended(String?)
    }

    nonisolated private static func readVideo(from conn: TCPConnection, decoder: H264Decoder,
                                               emit: @escaping (VideoEvent) -> Void) {
        do {
            let codec = try conn.readExactly(4).bigEndianUInt32(at: 0)
            guard codec == codecH264 else {
                emit(.ended(codec <= 1 ? "The phone could not start screen capture."
                                       : String(format: "Unexpected video codec 0x%08x", codec)))
                return
            }
            var announcedStreaming = false
            while true {
                let header = try conn.readExactly(12)
                if header[header.startIndex] & 0x80 != 0 {
                    // Session packet: a new capture size (start or rotation).
                    let w = header.bigEndianUInt32(at: 4), h = header.bigEndianUInt32(at: 8)
                    emit(.size(CGSize(width: Int(w), height: Int(h))))
                    continue
                }
                let ptsAndFlags = header.bigEndianUInt64(at: 0)
                let size = Int(header.bigEndianUInt32(at: 8))
                let payload = try conn.readExactly(size)
                if ptsAndFlags & (1 << 62) != 0 {
                    decoder.setConfig(payload)
                } else {
                    let pts = Int64(ptsAndFlags & ((1 << 61) - 1))
                    decoder.decode(payload, pts: pts)
                    if !announcedStreaming { announcedStreaming = true; emit(.streaming) }
                }
            }
        } catch {
            emit(.ended((error as? SocketError).map { _ in nil } ?? error.localizedDescription))
        }
    }

    private func handle(_ event: VideoEvent, gen: Int) {
        guard !stopping, gen == generation, waitForReturn == nil else { return }
        switch event {
        case .size(let s):
            if isRecording, videoSize != .zero, s != videoSize {
                finishRecording(reason: "the screen rotated")
            }
            videoSize = s
        case .streaming: state = .streaming
        case .ended(let message):
            let text = message ?? "The connection to the phone ended.\(serverLog.tail)"
            if state == .streaming { lostWhileStreaming(text) } else { fail(text) }
        }
    }

    // MARK: Auto-reconnect

    private var waitForReturn: Task<Void, Never>?

    /// The phone went away mid-stream (cable pulled, Wi-Fi dropped, phone rebooted):
    /// wait up to 10 minutes for adb to see it again, then connect again by itself.
    private func lostWhileStreaming(_ message: String) {
        stop()
        stopping = false
        state = .connecting("Phone disconnected.\nWaiting for it to come back…")
        AppLog.write("android \(serial)", "lost the phone; waiting for it")
        let serial = serial
        waitForReturn = Task { [weak self] in
            let deadline = Date().addingTimeInterval(600)
            while Date() < deadline, !Task.isCancelled {
                if serial.contains(":") {   // a Wi-Fi device has to be dialled again
                    _ = await Shell.run("adb", ["connect", serial])
                }
                let r = await Shell.run("adb", ["-s", serial, "get-state"])
                if r.ok, r.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "device" {
                    guard let self, !Task.isCancelled else { return }
                    AppLog.write("android \(serial)", "phone is back; reconnecting")
                    self.waitForReturn = nil
                    self.state = .stopped
                    await self.start()
                    return
                }
                try? await Task.sleep(for: .seconds(1))
            }
            guard let self, !Task.isCancelled else { return }
            self.waitForReturn = nil
            self.fail(message + "\n\nIt did not come back within 10 minutes.")
        }
    }

    private func serverExited(_ status: Int32, gen: Int) {
        guard gen == generation, waitForReturn == nil else { return }
        guard !stopping, state != .stopped else { return }
        if case .streaming = state { return }   // the video loop reports the end
        fail("The server stopped (exit \(status)).\(serverLog.tail)")
    }

    private func fail(_ message: String) {
        let wasStopping = stopping
        stop()
        stopping = wasStopping
        state = .failed(message)
    }

    private func adb(_ args: [String]) async throws {
        let r = await Shell.run("adb", ["-s", serial] + args)
        guard r.ok else {
            throw SessionError("adb \(args.first ?? "") failed: \((r.stderr + r.stdout).trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }
}

struct SessionError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Keeps the last lines the scrcpy server printed, to show with errors.
final class ServerLog: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    func append(_ line: String) {
        lock.lock(); defer { lock.unlock() }
        lines.append(line)
        if lines.count > 20 { lines.removeFirst(lines.count - 20) }
    }

    /// All kept lines (the last 20), for matching known errors.
    var all: String {
        lock.lock(); defer { lock.unlock() }
        return lines.joined(separator: "\n")
    }

    /// The last few lines, formatted to append to an error message (empty if none).
    var tail: String {
        lock.lock(); defer { lock.unlock() }
        let last = lines.suffix(4).joined(separator: "\n")
        return last.isEmpty ? "" : "\n\n" + last
    }
}

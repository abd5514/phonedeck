import AppKit
import AVFoundation
import CoreMediaIO

/// The iPhone's screen as live video over USB (the same source QuickTime's
/// "New Movie Recording" uses): ~60 fps, a fraction of a second behind the phone,
/// and no load on WebDriverAgent. Needs Camera permission for PhoneDeck (asked once).
///
/// macOS hides iPhone screens from capture until `kCMIOHardwarePropertyAllowScreenCaptureDevices`
/// is set; then the phone shows up a second or two later as a muxed "iOS Device".
@MainActor
final class USBScreenCapture {
    enum Failure: LocalizedError {
        case noPermission, notFound, cannotStart(String)
        var errorDescription: String? {
            switch self {
            case .noPermission: "PhoneDeck isn't allowed to use the camera (System Settings → Privacy & Security → Camera)."
            case .notFound: "The iPhone's screen didn't show up as a USB video source."
            case .cannotStart(let why): "Couldn't start the USB video: \(why)"
            }
        }
    }

    /// Shows the video; add it to the screen view's layer.
    let previewLayer: AVCaptureVideoPreviewLayer
    private let session = AVCaptureSession()
    /// Plays the phone's sound (part of the same USB source) on the Mac's output.
    private let audioOut = AVCaptureAudioPreviewOutput()
    /// Measures the phone's sound so the log can say whether real sound arrives.
    private let meterOut = AVCaptureAudioDataOutput()
    private let meter = SoundMeter()
    /// One movie recorder, attached for the whole session (adding one per recording failed the second time).
    private let movieOut = AVCaptureMovieFileOutput()

    /// Phone sound on the Mac: 1 on, 0 muted. Takes effect at once.
    var volume: Float {
        get { audioOut.volume }
        set { audioOut.volume = newValue }
    }
    private var observers: [NSObjectProtocol] = []
    /// Called on the main thread when the video stops by itself (unplugged, error).
    var onStop: ((String) -> Void)?

    init() {
        previewLayer = AVCaptureVideoPreviewLayer(session: session)
        previewLayer.videoGravity = .resizeAspect
        previewLayer.backgroundColor = NSColor.black.cgColor
    }

    private static var enabled = false

    /// Lets iPhone screens appear as capture devices (once per run of PhoneDeck).
    static func enableScreenDevices() {
        guard !enabled else { return }
        enabled = true
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyAllowScreenCaptureDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        var allow: UInt32 = 1
        CMIOObjectSetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &address, 0, nil,
                                  UInt32(MemoryLayout<UInt32>.size), &allow)
    }

    /// iPhone screens currently visible as capture devices.
    static func screenDevices() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: .muxed, position: .unspecified)
            .devices.filter { $0.modelID == "iOS Device" }
    }

    /// Finds the phone's screen (waiting up to `seconds` for it to appear) and starts the video.
    /// With several iPhones plugged in, the one named `name` is used.
    func start(name: String, seconds: Double = 6) async throws {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: break
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .video) else { throw Failure.noPermission }
        default: throw Failure.noPermission
        }

        // The phone's sound arrives like a microphone: without this permission macOS
        // delivers silence instead of failing.
        var mic = AVCaptureDevice.authorizationStatus(for: .audio)
        if mic == .notDetermined {
            mic = await AVCaptureDevice.requestAccess(for: .audio) ? .authorized : .denied
        }
        AppLog.write("usb-video", "microphone permission: \(mic == .authorized ? "allowed" : "not allowed (the phone's sound will be silent)")")
        meter.reset()

        Self.enableScreenDevices()
        let deadline = Date().addingTimeInterval(seconds)
        var device: AVCaptureDevice?
        while device == nil, Date() < deadline {
            let all = Self.screenDevices()
            device = all.count == 1 ? all[0] : all.first { $0.localizedName == name }
            if device == nil { try? await Task.sleep(for: .milliseconds(300)) }
        }
        guard let device else { throw Failure.notFound }

        session.beginConfiguration()
        session.inputs.forEach(session.removeInput)
        do {
            let input = try AVCaptureDeviceInput(device: device)
            guard session.canAddInput(input) else { throw Failure.cannotStart("input refused") }
            session.addInput(input)
            for output in [audioOut, meterOut, movieOut] as [AVCaptureOutput]
                where !session.outputs.contains(output) && session.canAddOutput(output) {
                session.addOutput(output)
            }
            meterOut.setSampleBufferDelegate(meter, queue: meter.queue)
        } catch let failure as Failure {
            session.commitConfiguration(); throw failure
        } catch {
            session.commitConfiguration(); throw Failure.cannotStart(error.localizedDescription)
        }
        session.commitConfiguration()

        let center = NotificationCenter.default
        observers.forEach(center.removeObserver)
        observers = [
            center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: .main) { [weak self] note in
                let error = note.userInfo?[AVCaptureSessionErrorKey] as? Error
                MainActor.assumeIsolated { self?.stopped("video error: \(error?.localizedDescription ?? "unknown")") }
            },
            center.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: device, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.stopped("iPhone video source disconnected") }
            },
        ]

        let session = self.session
        await Task.detached { session.startRunning() }.value
        guard session.isRunning else { throw Failure.cannotStart("the capture session didn't start") }
    }

    private func stopped(_ why: String) {
        guard !observers.isEmpty else { return }
        stop()
        onStop?(why)
    }

    // MARK: Recording (picture and the phone's sound, as QuickTime records it)

    private var recordingDelegate: RecordingDelegate?

    var isRunning: Bool { session.isRunning }

    /// Starts writing the video (and the phone's audio) to `url`.
    func startRecording(to url: URL, done: @escaping @MainActor (URL?, String?) -> Void) throws {
        guard session.isRunning else { throw Failure.cannotStart("the USB video isn't running") }
        guard !movieOut.isRecording else { throw Failure.cannotStart("already recording") }
        let delegate = RecordingDelegate { [weak self] url, problem in
            MainActor.assumeIsolated {
                self?.recordingDelegate = nil
                done(url, problem)
            }
        }
        recordingDelegate = delegate
        movieOut.startRecording(to: url, recordingDelegate: delegate)
    }

    /// Finishes the file; the `done` given to `startRecording` is called when it is written.
    func stopRecording() {
        if movieOut.isRecording { movieOut.stopRecording() }
    }

    func stop() {
        stopRecording()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        let session = self.session
        if session.isRunning { Task.detached { session.stopRunning() } }
    }
}

/// Gets the "file finished" call from AVCaptureMovieFileOutput (on the main queue).
private final class RecordingDelegate: NSObject, AVCaptureFileOutputRecordingDelegate, @unchecked Sendable {
    let done: (URL?, String?) -> Void
    init(done: @escaping (URL?, String?) -> Void) { self.done = done }

    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo url: URL,
                    from connections: [AVCaptureConnection], error: Error?) {
        // An error with "finished successfully" set still produced a usable file (e.g. the cable was pulled).
        let ok = error == nil
            || ((error as NSError?)?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool ?? false)
        DispatchQueue.main.async { self.done(ok ? url : nil, ok ? nil : error?.localizedDescription) }
    }
}

/// Logs, once per USB video run, the first sound buffer and the first one that isn't silent.
private final class SoundMeter: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "PhoneDeck.sound-meter")
    private var sawBuffer = false
    private var sawSound = false
    private var silentBuffers = 0

    func reset() { queue.async { self.sawBuffer = false; self.sawSound = false; self.silentBuffers = 0 } }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard !sawSound, let format = sample.formatDescription,
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee else { return }
        if !sawBuffer {
            sawBuffer = true
            AppLog.write("usb-video", "sound buffers arriving: \(Int(asbd.mSampleRate)) Hz, \(asbd.mChannelsPerFrame) ch, "
                         + "\(asbd.mBitsPerChannel)-bit \(asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0 ? "float" : "int")")
        }
        var peak: Float = 0
        try? sample.withAudioBufferList { list, _ in
            for buffer in list {
                guard let data = buffer.mData else { continue }
                if asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0 {
                    let p = data.assumingMemoryBound(to: Float.self)
                    for i in 0..<Int(buffer.mDataByteSize) / 4 { peak = max(peak, abs(p[i])) }
                } else if asbd.mBitsPerChannel == 16 {
                    let p = data.assumingMemoryBound(to: Int16.self)
                    for i in 0..<Int(buffer.mDataByteSize) / 2 { peak = max(peak, abs(Float(p[i])) / 32768) }
                } else if asbd.mBitsPerChannel == 32 {
                    let p = data.assumingMemoryBound(to: Int32.self)
                    for i in 0..<Int(buffer.mDataByteSize) / 4 { peak = max(peak, abs(Float(p[i])) / 2_147_483_648) }
                }
            }
        }
        if peak > 0.001 {
            sawSound = true
            AppLog.write("usb-video", String(format: "first sound from the phone (peak %.3f) after %d silent buffers", peak, silentBuffers))
        } else {
            silentBuffers += 1
            if silentBuffers == 2000 { AppLog.write("usb-video", "2000 sound buffers so far, all silent") }
        }
    }
}

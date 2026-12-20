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
            if !session.outputs.contains(audioOut), session.canAddOutput(audioOut) {
                session.addOutput(audioOut)
            }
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

    private var movieOutput: AVCaptureMovieFileOutput?
    private var recordingDelegate: RecordingDelegate?

    var isRunning: Bool { session.isRunning }

    /// Starts writing the video (and the phone's audio) to `url`.
    func startRecording(to url: URL, done: @escaping @MainActor (URL?, String?) -> Void) throws {
        guard session.isRunning else { throw Failure.cannotStart("the USB video isn't running") }
        let output = AVCaptureMovieFileOutput()
        session.beginConfiguration()
        guard session.canAddOutput(output) else {
            session.commitConfiguration()
            throw Failure.cannotStart("the capture session can't record")
        }
        session.addOutput(output)
        session.commitConfiguration()
        let delegate = RecordingDelegate { [weak self] url, problem in
            MainActor.assumeIsolated {
                if let self, let output = self.movieOutput {
                    self.session.beginConfiguration()
                    self.session.removeOutput(output)
                    self.session.commitConfiguration()
                    self.movieOutput = nil
                    self.recordingDelegate = nil
                }
                done(url, problem)
            }
        }
        movieOutput = output
        recordingDelegate = delegate
        output.startRecording(to: url, recordingDelegate: delegate)
    }

    /// Finishes the file; the `done` given to `startRecording` is called when it is written.
    func stopRecording() {
        movieOutput?.stopRecording()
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

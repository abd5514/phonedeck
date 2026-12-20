import AVFoundation
import CoreMedia

/// Writes already-encoded H.264 samples to a .mov file as they arrive (no re-encoding,
/// so it costs almost nothing). Used for Android: the scrcpy stream is saved as is.
///
/// `append` runs on the video thread; `finish` on any thread. The file starts at the
/// first keyframe (earlier frames could not be decoded on their own).
final class VideoFileRecorder: @unchecked Sendable {
    let url: URL
    private let lock = NSLock()
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var finished = false
    private(set) var failure: String?

    init(url: URL) { self.url = url }

    func append(_ sample: CMSampleBuffer, isKeyframe: Bool) {
        lock.lock(); defer { lock.unlock() }
        guard !finished, failure == nil else { return }
        if writer == nil {
            guard isKeyframe, let format = CMSampleBufferGetFormatDescription(sample) else { return }
            do {
                let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
                let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: format)
                input.expectsMediaDataInRealTime = true
                guard writer.canAdd(input) else { failure = "the file writer refused the video"; return }
                writer.add(input)
                guard writer.startWriting() else {
                    failure = writer.error?.localizedDescription ?? "could not start writing"; return
                }
                writer.startSession(atSourceTime: CMSampleBufferGetPresentationTimeStamp(sample))
                self.writer = writer
                self.input = input
            } catch {
                failure = error.localizedDescription
                return
            }
        }
        guard let input, input.isReadyForMoreMediaData else { return }   // drop a frame rather than wait
        if !input.append(sample) {
            failure = writer?.error?.localizedDescription ?? "a frame could not be written"
        }
    }

    /// Closes the file. Calls back with the file's URL, or nil and a reason.
    func finish(_ done: @escaping @Sendable (URL?, String?) -> Void) {
        lock.lock()
        finished = true
        let writer = writer, input = input, failure = failure
        lock.unlock()
        guard let writer, let input else {
            done(nil, failure ?? "no picture arrived to record"); return
        }
        input.markAsFinished()
        writer.finishWriting { [url] in
            if writer.status == .completed { done(url, nil) }
            else { done(nil, writer.error?.localizedDescription ?? failure ?? "the file could not be finished") }
        }
    }
}

/// Where recordings and screenshots go: the Desktop, named after the phone and the time.
enum MediaFile {
    static func desktopURL(_ deviceName: String, ext: String) -> URL {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let safe = deviceName.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Desktop/\(safe) \(f.string(from: Date())).\(ext)")
    }
}

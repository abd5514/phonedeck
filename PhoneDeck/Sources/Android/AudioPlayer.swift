import AVFoundation

/// Plays the phone's sound: raw PCM from the scrcpy server (16-bit little-endian,
/// 48 kHz, stereo, interleaved), converted to float and queued on an AVAudioPlayerNode.
///
/// `play` is called from the audio socket's thread. To stay close to real time, a packet
/// is dropped while more than `maxQueued` seconds are already waiting (the Mac's and the
/// phone's clocks drift apart slowly, and a hiccup must not leave the sound lagging).
final class AudioPlayer: @unchecked Sendable {
    static let sampleRate = 48_000.0
    static let channels: AVAudioChannelCount = 2
    private let maxQueued = 0.25

    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: channels)!
    private let lock = NSLock()
    private var queuedFrames = 0
    private var started = false

    func start() throws {
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        try engine.start()
        node.play()
        started = true
    }

    func stop() {
        guard started else { return }
        started = false
        node.stop()
        engine.stop()
    }

    func play(_ pcm: Data) {
        let frames = pcm.count / 4   // 2 channels × 2 bytes
        guard started, frames > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { return }
        lock.lock()
        let tooMuch = Double(queuedFrames) / Self.sampleRate > maxQueued
        if !tooMuch { queuedFrames += frames }
        lock.unlock()
        if tooMuch { return }

        buffer.frameLength = AVAudioFrameCount(frames)
        let left = buffer.floatChannelData![0], right = buffer.floatChannelData![1]
        pcm.withUnsafeBytes { raw in
            let s = raw.bindMemory(to: Int16.self)
            for i in 0..<frames {
                left[i] = Float(Int16(littleEndian: s[2 * i])) / 32768
                right[i] = Float(Int16(littleEndian: s[2 * i + 1])) / 32768
            }
        }
        node.scheduleBuffer(buffer) { [weak self] in
            guard let self else { return }
            self.lock.lock(); self.queuedFrames -= frames; self.lock.unlock()
        }
    }
}

import AVFoundation
import CoreMedia

/// Turns the H.264 packets from the scrcpy server (Annex B: NAL units separated by
/// 00 00 01 start codes) into CMSampleBuffers and hands them to an
/// AVSampleBufferDisplayLayer, which decodes them in hardware and draws them.
///
/// Called only from the video thread; enqueueing hops to the main queue.
final class H264Decoder: @unchecked Sendable {
    private let layer: AVSampleBufferDisplayLayer
    private var format: CMVideoFormatDescription?
    private var sps: Data?
    private var pps: Data?
    private let recorderLock = NSLock()
    private var _recorder: VideoFileRecorder?

    /// While set, every frame is also written to this file. Set from any thread.
    var recorder: VideoFileRecorder? {
        get { recorderLock.lock(); defer { recorderLock.unlock() }; return _recorder }
        set { recorderLock.lock(); _recorder = newValue; recorderLock.unlock() }
    }

    init(layer: AVSampleBufferDisplayLayer) {
        self.layer = layer
    }

    /// Config packet: contains the SPS and PPS (sent at start and after rotation).
    func setConfig(_ packet: Data) {
        for nal in Self.nalUnits(in: packet) { takeParameterSet(nal) }
        rebuildFormat()
    }

    func decode(_ packet: Data, pts: Int64) {
        var frameNALs: [Data] = []
        var newParams = false
        for nal in Self.nalUnits(in: packet) {
            if takeParameterSet(nal) { newParams = true } else { frameNALs.append(nal) }
        }
        if newParams { rebuildFormat() }
        guard let format, !frameNALs.isEmpty,
              let sample = Self.sampleBuffer(nals: frameNALs, format: format, pts: pts) else { return }
        if let recorder {
            recorder.append(sample, isKeyframe: frameNALs.contains { ($0.first ?? 0) & 0x1F == 5 })
        }

        let layer = layer
        DispatchQueue.main.async {
            let renderer = layer.sampleBufferRenderer
            if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
                renderer.flush()
            }
            renderer.enqueue(sample)
        }
    }

    // MARK: Parameter sets

    /// Stores the NAL if it is an SPS (7) or PPS (8). Returns true if it was one.
    @discardableResult
    private func takeParameterSet(_ nal: Data) -> Bool {
        guard let first = nal.first else { return false }
        switch first & 0x1F {
        case 7: sps = nal; return true
        case 8: pps = nal; return true
        default: return false
        }
    }

    private func rebuildFormat() {
        guard let sps, let pps else { return }
        var desc: CMVideoFormatDescription?
        let status = sps.withUnsafeBytes { spsBuf in
            pps.withUnsafeBytes { ppsBuf in
                let pointers = [spsBuf.bindMemory(to: UInt8.self).baseAddress!,
                                ppsBuf.bindMemory(to: UInt8.self).baseAddress!]
                let sizes = [sps.count, pps.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault, parameterSetCount: 2,
                    parameterSetPointers: pointers, parameterSetSizes: sizes,
                    nalUnitHeaderLength: 4, formatDescriptionOut: &desc)
            }
        }
        if status == noErr, let desc { format = desc }
    }

    // MARK: Helpers

    /// Splits an Annex B byte stream into NAL units (without start codes).
    static func nalUnits(in data: Data) -> [Data] {
        let bytes = [UInt8](data)
        var starts: [(code: Int, nal: Int)] = []
        var i = 0
        while i + 2 < bytes.count {
            if bytes[i] == 0, bytes[i + 1] == 0, bytes[i + 2] == 1 {
                starts.append((i, i + 3))
                i += 3
            } else {
                i += 1
            }
        }
        var nals: [Data] = []
        for (k, s) in starts.enumerated() {
            var end = k + 1 < starts.count ? starts[k + 1].code : bytes.count
            // A 4-byte start code leaves its extra leading zero at the end of the previous NAL.
            while end > s.nal, bytes[end - 1] == 0 { end -= 1 }
            if end > s.nal { nals.append(Data(bytes[s.nal..<end])) }
        }
        return nals
    }

    /// Builds one sample in AVCC layout (each NAL prefixed by its 4-byte big-endian length).
    static func sampleBuffer(nals: [Data], format: CMVideoFormatDescription, pts: Int64) -> CMSampleBuffer? {
        var avcc = Data(capacity: nals.reduce(0) { $0 + $1.count + 4 })
        for nal in nals {
            var len = UInt32(nal.count).bigEndian
            avcc.append(Data(bytes: &len, count: 4))
            avcc.append(nal)
        }

        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: avcc.count,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
            dataLength: avcc.count, flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &block) == noErr, let block else { return nil }
        let copied = avcc.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block,
                                          offsetIntoDestination: 0, dataLength: avcc.count)
        }
        guard copied == noErr else { return nil }

        var timing = CMSampleTimingInfo(duration: .invalid,
                                        presentationTimeStamp: CMTime(value: pts, timescale: 1_000_000),
                                        decodeTimeStamp: .invalid)
        var size = avcc.count
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
            sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample) == noErr,
              let sample else { return nil }

        // Show each frame as soon as it is decoded: lowest latency, no clock sync.
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict,
                                 Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sample
    }
}

import AVFoundation

// Each independent Apple IMA4 block is 64 mono samples in 34 bytes. At
// 16 kHz this is 8.5 KB/s. No preview files, second microphone, or replay.
enum WatchDayAudio {
    static let wire = AVAudioFormat(settings: [AVFormatIDKey: kAudioFormatAppleIMA4,
                                              AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1])
    static let pcm = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!

    static func decode(_ data: Data) -> AVAudioPCMBuffer? {
        guard !data.isEmpty, data.count.isMultiple(of: 34), data.count <= 34 * 768,
              let wire, let decoder = AVAudioConverter(from: wire, to: pcm) else { return nil }
        let count = AVAudioPacketCount(data.count / 34)
        let input = AVAudioCompressedBuffer(format: wire, packetCapacity: count, maximumPacketSize: 34)
        data.copyBytes(to: input.data.assumingMemoryBound(to: UInt8.self), count: data.count)
        input.packetCount = count
        input.byteLength = UInt32(data.count)
        guard let output = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: count * 64) else { return nil }
        return convert(decoder, input, output) && output.frameLength == count * 64 ? output : nil
    }

    private static func convert(_ converter: AVAudioConverter, _ input: AVAudioBuffer, _ output: AVAudioBuffer) -> Bool {
        var pending: AVAudioBuffer? = input
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, state in
            guard let next = pending else { state.pointee = .noDataNow; return nil }
            pending = nil
            state.pointee = .haveData
            return next
        }
        return status != .error && error == nil && pending == nil
    }

    // Confined to the writer queue. Never propagate preview failure into the
    // archival writer. A new clip gets a fresh resampler and codec history.
    final class Encoder {
        private let converter: AVAudioConverter
        private let output: AVAudioCompressedBuffer
        private var data = Data()
        init?(_ format: AVAudioFormat) {
            guard let wire, let encoder = AVAudioConverter(from: format, to: wire),
                  encoder.maximumOutputPacketSize == 34 else { return nil }
            converter = encoder
            output = AVAudioCompressedBuffer(format: wire, packetCapacity: 512, maximumPacketSize: 34)
        }

        func append(_ buffer: AVAudioPCMBuffer) -> Data? {
            guard convert(converter, buffer, output) else { return nil }
            data.append(output.data.assumingMemoryBound(to: UInt8.self), count: Int(output.byteLength))
            // ~1.4 seconds, well below the interactive message size limit.
            guard data.count >= 350 * 34 else { return nil }
            defer { data.removeAll(keepingCapacity: true) }
            return data
        }
    }
}

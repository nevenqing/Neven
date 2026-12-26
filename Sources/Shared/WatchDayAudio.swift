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
        // watchOS may decode IMA4 but reject a microphone -> IMA4 converter.
        // Only resample PCM with Core Audio. Pack QuickTime IMA blocks here
        // so older phones can still decode the same independent messages.
        private let converter: AVAudioConverter
        private let output: AVAudioPCMBuffer
        // A shorter packet feeds progressive dictation promptly. Bitrate and
        // the archival stream are unchanged. No encoder exists outside a lease.
        private let packetBytes = 200 * 34  // 0.8 seconds
        private var data = Data()
        private var predictor = 0
        private var index = 0
        private var position = 0
        private var low = 0
        private(set) var failed = false

        init?(_ format: AVAudioFormat) {
            guard format.channelCount == 1, format.sampleRate >= 8000,
                  let converter = AVAudioConverter(from: format, to: pcm),
                  let output = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: 16384) else { return nil }
            converter.primeMethod = .none
            converter.sampleRateConverterQuality = AVAudioQuality.medium.rawValue
            self.converter = converter
            self.output = output
            data.reserveCapacity(packetBytes)
        }

        private static let steps = [
            7,8,9,10,11,12,13,14,16,17,19,21,23,25,28,31,34,37,41,45,50,55,60,66,73,80,88,
            97,107,118,130,143,157,173,190,209,230,253,279,307,337,371,408,449,494,544,598,
            658,724,796,876,963,1060,1166,1282,1411,1552,1707,1878,2066,2272,2499,2749,3024,
            3327,3660,4026,4428,4871,5358,5894,6484,7132,7845,8630,9493,10442,11487,12635,
            13899,15289,16818,18500,20350,22385,24623,27086,29794,32767
        ]
        private static let offsets = [-1,-1,-1,-1,2,4,6,8]

        private func encode(_ sample: Float) {
            if position == 0 {
                predictor &= ~127
                data.append(UInt8(truncatingIfNeeded: predictor >> 8))
                data.append(UInt8(truncatingIfNeeded: predictor | index))
            }
            let target = Int(min(1, max(-1, sample)) * 32767)
            var delta = abs(target - predictor)
            var step = Self.steps[index]
            var difference = step >> 3
            var bits = target < predictor ? 8 : 0
            if delta >= step { bits |= 4; difference += step; delta -= step }
            step >>= 1
            if delta >= step { bits |= 2; difference += step; delta -= step }
            step >>= 1
            if delta >= step { bits |= 1; difference += step }
            predictor = min(32767, max(-32768, predictor + (bits < 8 ? difference : -difference)))
            index = min(88, max(0, index + Self.offsets[bits & 7]))
            if position & 1 == 0 { low = bits }
            else { data.append(UInt8(low | (bits << 4))) }
            position = (position + 1) & 63
        }

        func append(_ buffer: AVAudioPCMBuffer) -> Data? {
            guard !failed, buffer.format == converter.inputFormat, convert(converter, buffer, output),
                  let samples = output.floatChannelData?[0] else { failed = true; return nil }
            var packet: Data?
            for i in 0..<Int(output.frameLength) {
                encode(samples[i])
                if position == 0 && data.count == packetBytes {
                    packet = data
                    data = Data()
                    data.reserveCapacity(packetBytes)
                }
            }
            return packet
        }
    }
}

import AVFoundation
import Foundation

// Exercise the production writer and real AAC codec without opening a microphone.
@main enum DayStreamCases {
    static func main() throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("segments")
        let spool = WatchVoiceSpool(root: root)
        var writer = DaySegmentWriter(spool: spool, ready: { _ in }, failed: { preconditionFailure("AAC write") })
        let format = AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1)!
        let source = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2400)!
        source.frameLength = 2400
        let base = Date(timeIntervalSince1970: 1720000000)
        var index = 0
        func add(_ count: Int, _ tone: Double) {
            for _ in 0..<count {
                for i in 0..<2400 {
                    source.floatChannelData![0][i] = Float(sin(2 * .pi * tone * Double(i) / 24000) * 0.35)
                }
                writer.append(source, at: base.addingTimeInterval(Double(index) / 10))
                index += 1
            }
        }
        add(25, 300)
        let task = WatchVoiceRecording(startedAt: base.addingTimeInterval(2.5))
        writer.mark(task)
        add(30, 600)
        _ = writer.stats
        precondition(spool.pending().count == 1, "partial mark exposed")
        writer.mark(nil)
        add(15, 900)
        let note = WatchVoiceRecording(startedAt: base.addingTimeInterval(7))
        writer.mark(note)
        add(20, 1200)
        writer.mark(nil)
        add(460, 1500)
        add(10, 0)
        add(20, 1800)
        writer.seal()
        // Simulate a late engine callback after pause, plus a crash after AAC finalization.
        add(1, 120)
        let final = spool.audio(for: note.id)
        try FileManager.default.moveItem(at: final, to: final.deletingLastPathComponent().appendingPathComponent("writing.m4a"))
        DaySegmentWriter.recover(in: spool)
        let clips = spool.pending()
        precondition(clips.count == 6 && clips.filter { !$0.isAmbient }.map(\.id) == [task.id, note.id])
        var total: Int64 = 0
        for (i, clip) in clips.enumerated() {
            precondition(WatchVoiceRecording(metadata: clip.metadata)?.isAmbient == clip.isAmbient)
            let file = try AVAudioFile(forReading: spool.audio(for: clip.id))
            total += file.length
            let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 24000)!
            file.framePosition = (file.length - 24000) / 2
            try file.read(into: buf)
            let values = buf.floatChannelData![0]
            let crossings = (1..<Int(buf.frameLength)).filter { values[$0-1] < 0 && values[$0] >= 0 }.count
            precondition(abs(crossings - 300 * (i + 1)) < 10, "wrong tone in segment \(i) \(crossings)")
        }
        precondition(abs(writer.stats.seconds - 58) < 0.001 && total == 58 * 24000, "lost or duplicated frames \(total)")
        print("PASS single tap: 58s, \(total) frames, 2 marks, ambient rotation, no gaps or duplicated frames")

        let switched = WatchVoiceSpool(root: root.appendingPathComponent("switching"))
        writer = DaySegmentWriter(spool: switched, ready: { _ in }, failed: { preconditionFailure("switch write") })
        index = 0
        let first = WatchVoiceRecording(startedAt: base)
        writer.mark(first)
        add(13, 330)
        writer.pause()
        add(4, 600) // A late callback during pause must not be written.
        writer.reopen()
        add(7, 330)
        precondition(switched.pending().isEmpty && abs(writer.stats.seconds - 2) < 0.001)
        try writer.promoteToDay(first)
        add(21, 660)
        precondition(abs(writer.stats.seconds - 4.1) < 0.001 && switched.pending().isEmpty)
        let temporary = WatchVoiceRecording(startedAt: base.addingTimeInterval(Double(index) / 10))
        writer.mark(temporary)
        add(15, 990)
        writer.mark(nil)
        add(23, 1320)
        writer.seal()
        let output = switched.pending()
        precondition(output.map(\.isAmbient) == [true, false, true])
        precondition(output[0].id == first.id && output[0].startedAt == first.startedAt)
        precondition(output[1].id == temporary.id)
        precondition(abs(writer.stats.seconds - 7.9) < 0.001)
        for (i, recording) in output.enumerated() {
            let file = try AVAudioFile(forReading: switched.audio(for: recording.id))
            precondition(file.length == Int64([41,15,23][i] * 2400))
            func verifyTone(_ hz: Int, from offset: Int64) throws {
                let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 24000)!
                file.framePosition = offset
                try file.read(into: buf)
                let wave = buf.floatChannelData![0]
                let crossings = (1..<Int(buf.frameLength)).filter { wave[$0-1] < 0 && wave[$0] >= 0 }.count
                precondition(abs(crossings - hz) < 10)
            }
            if i == 0 {
                try verifyTone(330, from: 12000)
                try verifyTone(660, from: 60000)
            } else { try verifyTone(i == 1 ? 990 : 1320, from: 2400) }
        }
        print("PASS original + new tone in one continuous ambient file, 189600 frames, only deliberate mark is a note")

        let early = WatchVoiceRecording(startedAt: base.addingTimeInterval(80))
        writer = DaySegmentWriter(spool: switched, ready: { _ in }, failed: { preconditionFailure("early switch") })
        writer.mark(early)
        try writer.promoteToDay(early)
        add(15, 500)
        writer.seal()
        let saved = switched.pending().first { $0.id == early.id }
        precondition(saved?.isAmbient == true && saved?.startedAt == early.startedAt)
        print("PASS promotion before first microphone buffer keeps original metadata")

        for rate in [48000.0, 44100, 16000] {
            let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
            let encoder = WatchDayAudio.Encoder(format)!
            let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096)!
            input.frameLength = 4096
            var packetCount = 0
            for block in 0..<Int(rate * 3 / 4096) + 1 {
                for i in 0..<4096 {
                    input.floatChannelData![0][i] = Float(sin(2 * .pi * 523 * Double(block * 4096 + i) / rate) * 0.2)
                }
                if let bytes = encoder.append(input) {
                    precondition(bytes.count == 6800)
                    let decoded = WatchDayAudio.decode(bytes)!
                    let samples = decoded.floatChannelData![0]
                    let crossings = (1..<12800).filter { samples[$0-1] < 0 && samples[$0] >= 0 }.count
                    precondition(abs(Double(crossings) / 0.8 - 523) < 3)
                    packetCount += 1
                }
            }
            precondition(packetCount == 3 && !encoder.failed)
            print("PASS \(rate) Hz microphone → independent IMA4 packets → 523 Hz")
        }

        final class Packets: @unchecked Sendable {
            var values: [WatchDayPacket] = []
        }
        let packets = Packets()
        let session = UUID()
        let live = WatchVoiceSpool(root: root.appendingPathComponent("live"))
        writer = DaySegmentWriter(spool: live, ready: { _ in }, failed: { preconditionFailure("preview affected archive") })
        index = 0
        add(20, 200)
        writer.preview(until: base.addingTimeInterval(10)) { clip, offset, data in
            precondition(clip.isAmbient)
            packets.values.append(.init(session: session, clip: clip.id, start: clip.startedAt, offset: offset, bytes: data))
        }
        add(32, 440)
        let mark = WatchVoiceRecording(startedAt: base.addingTimeInterval(5.2))
        writer.mark(mark)
        add(22, 900)
        writer.mark(nil)
        add(60, 440)
        writer.seal()
        let full = live.pending()
        precondition(full.count == 3 && full[1].id == mark.id)
        let lengths = try full.map { try AVAudioFile(forReading: live.audio(for: $0.id)).length }
        precondition(lengths == [52 * 2400, 22 * 2400, 60 * 2400])
        let initial = packets.values.prefix { $0.clip == full[0].id }
        let resumed = packets.values.dropFirst(initial.count)
        precondition((3...4).contains(initial.count) && initial.map(\.offset) == Array(1...initial.count))
        precondition(resumed.map(\.offset) == [1, 2, 3] && resumed.allSatisfy { $0.clip == full[2].id })
        for packet in packets.values {
            let copy = WatchDayPacket.decode(packet.metadata)!
            precondition(copy.session == session && copy.clip == packet.clip && copy.offset == packet.offset)
            let decoded = WatchDayAudio.decode(copy.bytes)!
            let frames = Int(decoded.frameLength)
            precondition(frames == 12800)
            let waves = decoded.floatChannelData![0]
            let rises = (1..<frames).filter { waves[$0-1] < 0 && waves[$0] >= 0 }.count
            precondition(abs(Double(rises) * 16000 / Double(frames) - 440) < 5)
        }
        print("PASS 0.8s IMA4 preview only while subscribed, 321600 original frames intact, no marked audio, expired without leave")
    }
}

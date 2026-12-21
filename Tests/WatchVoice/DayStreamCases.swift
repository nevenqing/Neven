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
        writer.mark(first, resetClock: true)
        add(13, 330)
        writer.pause()
        add(4, 600) // A late callback during pause must not be written.
        writer.reopen()
        add(7, 330)
        precondition(switched.pending().isEmpty && abs(writer.stats.seconds - 2) < 0.001)
        writer.mark(nil, resetClock: true)
        add(21, 660)
        let temporary = WatchVoiceRecording(startedAt: base.addingTimeInterval(Double(index) / 10))
        writer.mark(temporary)
        add(15, 990)
        writer.mark(nil)
        add(23, 1320)
        precondition(abs(writer.stats.seconds - 5.9) < 0.001)
        let last = WatchVoiceRecording(startedAt: base.addingTimeInterval(Double(index) / 10))
        writer.mark(last, resetClock: true)
        add(19, 1650)
        writer.seal()
        let output = switched.pending()
        precondition(output.map(\.isAmbient) == [false, true, false, true, false])
        precondition(output.filter { !$0.isAmbient }.map(\.id) == [first.id, temporary.id, last.id])
        for (i, recording) in output.enumerated() {
            let file = try AVAudioFile(forReading: switched.audio(for: recording.id))
            precondition(file.length == Int64([20,21,15,23,19][i] * 2400))
            let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 24000)!
            file.framePosition = (file.length - 24000) / 2
            try file.read(into: buf)
            let wave = buf.floatChannelData![0]
            let crossings = (1..<Int(buf.frameLength)).filter { wave[$0-1] < 0 && wave[$0] >= 0 }.count
            precondition(abs(crossings - 330 * (i + 1)) < 10)
        }
        precondition(abs(writer.stats.seconds - 1.9) < 0.001)
        print("PASS mode boundaries: 235200 frames, 5 distinct AAC files, same-ID pause/resume, independent clocks")
    }
}

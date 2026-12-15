import AppKit

@MainActor
enum ClipboardPasteFeedback {
    private static let sound = NSSound(data: makeWave())

    static func play() {
        guard let sound, !sound.isPlaying else { return }
        sound.play()
    }

    private static func makeWave() -> Data {
        let sampleRate: UInt32 = 22_050
        let notes: [(start: Double, duration: Double, frequency: Double, volume: Double)] = [
            (0, 0.063, 740, 0.13),
            (0.044, 0.106, 988, 0.17)
        ]
        let sampleCount = Int(Double(sampleRate) * 0.16)
        let byteCount = UInt32(sampleCount * MemoryLayout<Int16>.size)

        var wave = Data("RIFF".utf8)
        appendLittleEndian(36 + byteCount, to: &wave)
        wave.append(contentsOf: "WAVEfmt ".utf8)
        appendLittleEndian(UInt32(16), to: &wave) // PCM format chunk size
        appendLittleEndian(UInt16(1), to: &wave) // PCM format
        appendLittleEndian(UInt16(1), to: &wave) // One channel
        appendLittleEndian(sampleRate, to: &wave)
        appendLittleEndian(sampleRate * 2, to: &wave)
        appendLittleEndian(UInt16(2), to: &wave) // Bytes per frame
        appendLittleEndian(UInt16(16), to: &wave) // Bits per sample
        wave.append(contentsOf: "data".utf8)
        appendLittleEndian(byteCount, to: &wave)

        for index in 0..<sampleCount {
            let time = Double(index) / Double(sampleRate)
            var value = 0.0
            for note in notes {
                let age = time - note.start
                guard age >= 0, age < note.duration else { continue }
                let phase = age * note.frequency * 2 * Double.pi
                let attack = min(age / 0.005, 1)
                let release = min((note.duration - age) / 0.012, 1)
                let envelope = attack * release * exp(-4.5 * age / note.duration)
                value += (sin(phase) + 0.14 * sin(2 * phase)) * note.volume * envelope
            }
            appendLittleEndian(Int16(value * Double(Int16.max)), to: &wave)
        }
        return wave
    }

    private static func appendLittleEndian<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var encoded = value.littleEndian
        withUnsafeBytes(of: &encoded) { data.append(contentsOf: $0) }
    }
}

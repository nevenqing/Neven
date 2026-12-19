#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
work=$(mktemp -d "${TMPDIR:-/tmp}/suishou-phone-audio.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT
# Exercise the actual AVFoundation probe on generated audio, without a microphone.
{
    echo 'import AVFoundation'
    echo 'struct PhoneVoiceDraft { let url: URL }'
    sed -n '/^private final class PhoneAudioSink:/,/^}/p' Sources/iOS/PhoneVoiceCapture.swift
    cat <<'SWIFT'
let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let index = folder.appendingPathComponent("index.plist")
let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
extension PhoneAudioSink {
    func writeFixture(_ buffer: AVAudioPCMBuffer) throws { try file!.write(from: buffer) }
}
func write(_ url: URL, signal: Float = 0) throws {
    let audio = try PhoneAudioSink(url, format: format)
    defer { audio.finish() }
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800)!
    buffer.frameLength = buffer.frameCapacity
    for channel in 0..<2 {
        buffer.floatChannelData![channel].update(repeating: 0, count: Int(buffer.frameLength))
    }
    buffer.floatChannelData![1][4700] = signal
    try audio.writeFixture(buffer)
}
let drafts = (0...23).map { PhoneVoiceDraft(url: folder.appendingPathComponent("\($0).caf")) }
for item in drafts.dropLast() { try write(item.url) }
try write(drafts.last!.url, signal: 0.000001)
var probes = 0
func recover() -> URL? {
    probes = 0
    return PhoneAudioSink.firstRecoverable(drafts, index: index) { url in
        probes += 1
        return PhoneAudioSink.silent(url)
    }?.url
}
precondition(recover() == drafts.last!.url && probes == 24)
precondition(recover() == drafts.last!.url && probes == 1)
print("PASS 23 unchanged silent drafts skipped, quiet audio in second channel recovered")
let alternate = folder.appendingPathComponent("new.caf")
try write(alternate, signal: -0.000001)
let first = drafts[0].url
try Data(contentsOf: alternate).write(to: first, options: .atomic)
precondition(recover() == first && probes == 1)
try Data("bad".utf8).write(to: index)
try Data("unreadable".utf8).write(to: first)
precondition(recover() == first && probes == 1)
precondition(drafts.allSatisfy { FileManager.default.fileExists(atPath: $0.url.path) })
print("PASS replacement invalidates silence, broken index and unreadable audio keep all originals")
SWIFT
} > "$work/main.swift"
xcrun --sdk macosx swiftc -target "$(uname -m)-apple-macosx14.0" -module-cache-path "$work/ModuleCache" \
    "$work/main.swift" -o "$work/test"
"$work/test" "$work"

#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
work=$(mktemp -d "${TMPDIR:-/tmp}/suishou-phone-audio.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT
# Exercise the actual AVFoundation probe on generated audio, without a microphone.
{
    echo 'import AVFoundation'
    echo 'enum CaptureCategory: String, Codable, Sendable { case idea, task }'
    sed -n '/^struct PhoneVoiceDraft {/,/^    @MainActor static func pending/{ /^    @MainActor static func pending/!p; }' Sources/iOS/PhoneVoiceCapture.swift
    echo '}'
    sed -n '/^private final class PhoneAudioSink:/,/^}/p' Sources/iOS/PhoneVoiceCapture.swift
    cat <<'SWIFT'
let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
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
let task = PhoneVoiceDraft.Target(category: .task, topicID: nil, fallbackDay: nil, inferDate: true)
func context(_ draft: PhoneVoiceDraft) -> URL { draft.url.deletingPathExtension().appendingPathExtension("json") }
func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
let drafts = try (0...23).map { _ in try PhoneVoiceDraft.make(in: folder, target: task) }
for item in drafts.dropLast() { try write(item.url) }
let quiet = drafts.last!
try write(quiet.url, signal: 0.000001)
precondition(PhoneAudioSink.firstRecoverable(drafts)?.id == quiet.id)
precondition(drafts.dropLast().allSatisfy { !exists($0.url) && !exists(context($0)) })
precondition(exists(quiet.url) && exists(context(quiet)))
print("PASS 23 silent takes and metadata removed, quiet audio in second channel recovered")
let alternate = folder.appendingPathComponent("new.caf")
try write(alternate, signal: -0.000001)
let replaced = try PhoneVoiceDraft.make(in: folder)
try write(replaced.url)
let recovered = PhoneAudioSink.firstRecoverable([replaced]) { url in
    let result = PhoneAudioSink.silent(url)
    try! Data(contentsOf: alternate).write(to: url, options: .atomic)
    return result
}
precondition(recovered?.id == replaced.id && exists(replaced.url) && !PhoneAudioSink.silent(replaced.url))
try Data("unreadable".utf8).write(to: replaced.url)
precondition(PhoneAudioSink.firstRecoverable([replaced])?.id == replaced.id && exists(replaced.url))
print("PASS changed and unreadable audio remain recoverable")
let reviewed = try PhoneVoiceDraft.make(in: folder, target: task)
try write(reviewed.url)
try Data("edited".utf8).write(to: reviewed.reviewURL)
precondition(PhoneAudioSink.firstRecoverable([reviewed])?.id == reviewed.id)
do { try reviewed.discardUnrecognized(); fatalError("discarded review") } catch {}
precondition(exists(reviewed.url) && exists(reviewed.reviewURL) && exists(context(reviewed)))
try quiet.discardUnrecognized()
precondition(!exists(quiet.url) && !exists(context(quiet)))
print("PASS empty transcription removed, unconfirmed task edits preserved")
SWIFT
} > "$work/main.swift"
xcrun --sdk macosx swiftc -target "$(uname -m)-apple-macosx14.0" -module-cache-path "$work/ModuleCache" \
    "$work/main.swift" -o "$work/test"
"$work/test" "$work"

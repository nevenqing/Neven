#!/bin/zsh
set -euo pipefail
project=${0:A:h:h}
work=$(mktemp -d "${TMPDIR:-/tmp}/suishou-voice.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT
mkdir -p "$project/build/ModuleCache"
cd "$work"

# Compile the real queue and receipt code with isolated data directories,
# fake hardware, speech results, and controllable test failures.
python3 - "$project/Sources" <<'PY'
from pathlib import Path
import sys
root = Path(sys.argv[1])
s = (root / 'watchOS/WatchVoiceRecorder.swift').read_text()
for name in ['AVFoundation', 'WatchConnectivity', 'SwiftUI', 'WatchKit']:
    s=s.replace('import '+name+'\n', '')
s='import Combine\n'+s
s=s.replace('URL.cachesDirectory','Fixture.root').replace('URL.applicationSupportDirectory','Fixture.root')
# Shorten only the UI progress timeout so its expiry and cancellation can be tested.
s=s.replace('Task.sleep(for: .seconds(90))', 'Task.sleep(for: .milliseconds(250))')
# Count per-receipt file probes and allow one protected recording to be inaccessible.
s=s.replace('access(spool.audio(for: id).path, F_OK)', 'Fixture.probe(spool.audio(for: id), id: id)')
assert 'Fixture.probe' in s
Path('Recorder.swift').write_text(s)
# Exercise the complication checkpoint without the watch-only keychain or WidgetKit.
face = (root / 'Shared/WatchFaceControls.swift').read_text()
start = face.index('struct WatchFaceStatus:')
Path('Face.swift').write_text('import Foundation\n' + face[start:face.index('\n}', start) + 2])
p=(root / 'Shared/WatchVoiceExchange.swift').read_text()
assert 'URL.applicationSupportDirectory' in p
# Count full queue walks independently of targeted ID lookups.
p=p.replace('func pending() -> [WatchVoiceRecording] {', 'func pending() -> [WatchVoiceRecording] {\n        Fixture.queueScans += 1')
assert "Fixture.queueScans" in p
# Inject a deterministic file-manager failure at the mock I/O boundary.
p=p.replace('try files.removeItem(at: directory(for: id))', '''if id == Fixture.refuseDelete { throw CocoaError(.fileWriteNoPermission) }
             try files.removeItem(at: directory(for: id))''')
assert 'Fixture.refuseDelete' in p
Path('Spool.swift').write_text(p.replace('URL.applicationSupportDirectory','Fixture.root'))
s=(root/'iOS/PhoneWatchVoiceInbox.swift').read_text()
s='import Foundation\nimport Combine\n'+s[s.index('@MainActor'):]
policy=s[s.index('    private static func recognize('):s.index('    @available(iOS 26.0, *)\n    private static func transcribe<')]
s=s[:s.index('    private static func transcribe')] + '''    private static func transcribe(_ url:URL) async throws -> String {
      let id=UUID(uuidString:url.deletingLastPathComponent().lastPathComponent)!
      Fixture.attempts.append(id)
      Fixture.whileRecognizing?(id)
      return try await recognize(primaryLimit: 0.1, fallbackLimit: 0.1, primary: {
          if Fixture.failing.contains(id){throw TranscriptionError.timeout}
          if Fixture.blank.contains(id){return "   "}
          return Fixture.transcripts[id] ?? "新速记"
      }, fallback: {
          Fixture.fallbacks.append(id)
          if Fixture.failing.contains(id) || Fixture.blank.contains(id){return "。？！"}
          return "备用听写"
      })
    }
''' +policy.replace('private static func recognize(', 'static func recognize(')+s[s.index('    nonisolated func session('):]
s=s.replace('UserDefaults.standard','Fixture.prefs').replace('URL.cachesDirectory','Fixture.base').replace('ProcessInfo.processInfo.isLowPowerModeEnabled','false')
s=s.replace('CaptureFolderSync','FixtureSync')
s=s.replace('CaptureModelPreferences.daySpeechConfig(startedAt: recording.startedAt)',
            'CaptureModelPreferences.daySpeechConfig(startedAt: recording.startedAt, in: Fixture.prefs)')
s=s.replace('CaptureModelService.transcribeSegment(', 'Fixture.transcribeSegment(')
Path('Inbox.swift').write_text(s)
Path('Shared.swift').write_text(p.replace('URL.applicationSupportDirectory','Fixture.base'))
PY
tests="$project/Tests/WatchVoice"
compiler=(xcrun --sdk macosx swiftc -swift-version 5 -module-cache-path "$project/build/ModuleCache" -parse-as-library -j 2)
"${compiler[@]}" "$project"/Sources/Shared/{WatchDayAudio,WatchVoiceExchange}.swift "$project"/Sources/watchOS/WatchDayStream.swift "$tests"/DayStreamCases.swift -o segments-test
./segments-test
"${compiler[@]}" Spool.swift Recorder.swift Face.swift "$tests"/Watch{Cases,Stubs}.swift -o watch
./watch
# The phone's DayRecordingDigest lives in DiaryBrowser, which uses the shared
# diary reader and its native icons. Compile that same dependency set here.
"${compiler[@]}" Shared.swift Inbox.swift "$tests"/Phone{Cases,Stubs}.swift \
    "$project"/Sources/Shared/{WatchDayAudio,CaptureModelPreferences,CaptureModelService}.swift "$project"/Sources/iOS/{PhoneLiveSpeech,PhoneDayLive}.swift \
    "$project"/Sources/Shared/{CaptureStore,CaptureMarkdown,CaptureFolderSync,CaptureBrowseCatalog,Classifier,CaptureDeadline,TaskRecurrence,MainlandChinaHolidays,RecordAttachmentPicker}.swift \
    "$project"/Sources/Shared/Diary*.swift "$project"/Sources/Shared/{BrandMark,AIEyes,NevenActionIcon,NevenIcons,RecordTimeColor,TaskCompletionMotion}.swift \
    "$project"/Sources/macOS/{IdeaSortPlan,SuishouTheme}.swift -o phone
./phone

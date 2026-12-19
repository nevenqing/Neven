#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
work=$(mktemp -d "${TMPDIR:-/tmp}/neven-voice-tasks.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT
mkdir -p build/ModuleCache
# The same draft/commit and parser as the phone, without AVAudioSession or credentials.
{
    echo 'import Foundation'
    sed -n '/^struct PhoneVoiceDraft {/,/^}/p' Sources/iOS/PhoneVoiceCapture.swift
} > "$work/Draft.swift"
xcrun --sdk macosx swiftc -parse-as-library -swift-version 5 -j 2 -target "$(uname -m)-apple-macosx14.0" \
    -module-cache-path build/ModuleCache \
    Sources/Shared/{CaptureStore,CaptureMarkdown,CaptureFolderSync,CaptureBrowseCatalog,Classifier,CaptureDeadline,TaskRecurrence,MainlandChinaHolidays,RecordAttachmentPicker,CaptureModelService,CaptureModelPreferences}.swift \
    Sources/macOS/IdeaSortPlan.swift "$work/Draft.swift" Sources/iOS/VoiceTask{Planner,Analysis}.swift \
    Tests/VoiceTask{PlannerTests,StoreTests,Flow}.swift -o "$work/tasks"
"$work/tasks"

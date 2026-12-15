#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
work=$(mktemp -d "${TMPDIR:-/tmp}/suishou-entry.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT
# Use the real data adapters without installing a system shortcut or accessing a microphone.
{
    sed '/^struct NativeShortcutSettingsView:/,$d' Sources/macOS/NativeShortcutSettings.swift
    sed -n '/^final class GlobalShortcut {/,/^}/p' Sources/macOS/QuickCapture.swift
    sed '/^    private func notify(/,$d' Sources/macOS/SelectionCapture.swift
    echo '    private func notify(_ message: String, success: Bool = true) {}'
    echo '}'
} > "$work/SelectedPassage.swift"
sed -n -e '1i\
import Foundation
' -e '/^struct PhoneVoiceDraft/,/^}/p' Sources/iOS/PhoneVoiceCapture.swift > "$work/PhoneVoiceDraft.swift"
xcrun --sdk macosx swiftc -parse-as-library -j 2 -target "$(uname -m)-apple-macosx14.0" \
    -module-cache-path build/ModuleCache \
    Sources/Shared/{CaptureStore,CaptureMarkdown,CaptureFolderSync,CaptureBrowseCatalog,Classifier,CaptureDeadline,TaskRecurrence,MainlandChinaHolidays,RecordAttachmentPicker}.swift \
    Sources/macOS/IdeaSortPlan.swift Sources/Share/SharedCapture.swift Sources/iOS/PhoneShareReceiver.swift \
    "$work/SelectedPassage.swift" "$work/PhoneVoiceDraft.swift" Tests/CaptureEntryFlow.swift -o "$work/entry"
"$work/entry"

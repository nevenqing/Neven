#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
work=$(mktemp -d "${TMPDIR:-/tmp}/suishou-backtap.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT
sources=(
    Sources/Shared/{CaptureStore,CaptureMarkdown,CaptureFolderSync,CaptureBrowseCatalog,Classifier,CaptureDeadline,TaskRecurrence,MainlandChinaHolidays,RecordAttachmentPicker}.swift
    Sources/macOS/IdeaSortPlan.swift Sources/iOS/PhoneCaptureSelection.swift
)
# Verify real App Intents without invoking a user shortcut or accessing photos.
xcrun --sdk iphoneos swiftc -parse-as-library -j 2 -target arm64-apple-ios17.0 \
    -module-cache-path build/ModuleCache -typecheck "${sources[@]}" \
    Sources/iOS/{PhoneCaptureSource,PhoneCaptureShortcut,PhoneEntryCommands}.swift Sources/Today/TodayAttributes.swift
xcrun --sdk macosx swiftc -parse-as-library -j 2 -target "$(uname -m)-apple-macosx14.0" \
    -module-cache-path build/ModuleCache "${sources[@]}" Tests/BackTapCapture.swift -o "$work/capture"
"$work/capture"

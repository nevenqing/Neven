#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
work=$(mktemp -d "${TMPDIR:-/tmp}/bracket-cloud.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT
xcrun --sdk macosx swiftc -D BRACKET_CLOUD -D DOT_CLOUD -parse-as-library -swift-version 5 -j 3 \
    -target "$(uname -m)-apple-macosx14.0" -module-cache-path "$work/cache" \
    Sources/Shared/{CaptureStore,CaptureMarkdown,CaptureFolderSync,CaptureBrowseCatalog,ContextInsight,LocalInsights,Classifier,CaptureDeadline,TaskRecurrence,MainlandChinaHolidays,RecordAttachmentPicker}.swift \
    Sources/macOS/IdeaSortPlan.swift Sources/Cloud/*.swift \
    Tests/CloudReplicaTests.swift -o "$work/check"
"$work/check"

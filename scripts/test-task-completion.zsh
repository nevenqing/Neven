#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
mkdir -p build/ModuleCache
work=$(mktemp -d "${TMPDIR:-/tmp}/suishou-completion.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT
xcrun --sdk macosx swiftc -parse-as-library -j 2 -target "$(uname -m)-apple-macosx14.0" \
    -module-cache-path build/ModuleCache \
    Sources/Shared/{CaptureStore,CaptureMarkdown,CaptureFolderSync,CaptureBrowseCatalog,Classifier,CaptureDeadline,TaskRecurrence,MainlandChinaHolidays,RecordAttachmentPicker,NevenActionIcon,TaskCompletionMotion}.swift \
    Sources/macOS/IdeaSortPlan.swift Tests/TaskCompletionFlow.swift -o "$work/check"
"$work/check"

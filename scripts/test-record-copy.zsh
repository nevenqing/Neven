#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
work=$(mktemp -d "${TMPDIR:-/tmp}/neven-copy-test.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT
mkdir -p "$work/ModuleCache"
flags=()
if [[ "${1:-}" == --standalone ]]; then flags=(-D NEVEN_STANDALONE); fi
xcrun --sdk macosx swiftc "${flags[@]}" -swift-version 5 -parse-as-library -j 2 \
    -target "$(uname -m)-apple-macosx14.0" -module-cache-path "$work/ModuleCache" \
    Sources/Shared/{CaptureStore,CaptureMarkdown,CaptureFolderSync,CaptureBrowseCatalog,Classifier,CaptureDeadline,TaskRecurrence,MainlandChinaHolidays,RecordAttachmentPicker,NevenActionIcon}.swift \
    Sources/macOS/{IdeaSortPlan,TaskClipboard}.swift Tests/RecordCopyTests.swift \
    -o "$work/check"
"$work/check" "${work:A}"

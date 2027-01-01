#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
work=$(mktemp -d "${TMPDIR:-/tmp}/bracket-recall-sources.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT
# Compile the production preparation path without starting a UI, connector or model.
sed '/^enum RecallResponder {/,$d' Sources/Shared/RecallConversation.swift > "$work/RecallCorpus.swift"
xcrun --sdk macosx swiftc -parse-as-library -j 2 -swift-version 5 -target "$(uname -m)-apple-macosx14.0" \
    -module-cache-path "$work/ModuleCache" \
    Sources/Shared/{CaptureStore,CaptureMarkdown,CaptureFolderSync,CaptureBrowseCatalog,Classifier,CaptureDeadline,TaskRecurrence,MainlandChinaHolidays,RecordAttachmentPicker,RecallSearch}.swift \
    Sources/macOS/IdeaSortPlan.swift "$work/RecallCorpus.swift" Tests/RecallSourceCacheTests.swift -o "$work/check"
"$work/check"

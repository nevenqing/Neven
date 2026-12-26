#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
work=$(mktemp -d "${TMPDIR:-/tmp}/suishou-flow.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT
# Exercise saved journal pages without initializing their network or scheduler clients.
sed '/^enum JournalInput {/,$d' Sources/macOS/JournalDocument.swift > "$work/JournalTypes.swift"
mkdir -p "$work/Brand" "$work/ContextFlow"
cp macOS/ContextFlow/*.icns "$work/ContextFlow/"
cp macOS/Brand/*.png "$work/Brand/"
xcrun --sdk macosx swiftc -parse-as-library -swift-version 5 -j 2 -target "$(uname -m)-apple-macosx14.0" \
    -module-cache-path build/ModuleCache \
    Sources/Shared/{CaptureStore,CaptureMarkdown,CaptureFolderSync,CaptureBrowseCatalog,Classifier,CaptureDeadline,TaskRecurrence,MainlandChinaHolidays,RecordAttachmentPicker,BrandMark,AIEyes,NevenIcons,NevenActionIcon,RecordTimeColor,WorkspaceModuleOrder,TaskCompletionMotion}.swift \
    Sources/macOS/{IdeaSortPlan,SuishouTheme,JournalDigest}.swift "$work/JournalTypes.swift" \
    Sources/ContextFlow/{Flow,Canvas,Branches,Paint,Models,Window,Statistics}.swift Tests/ContextFlow.swift \
    -o "$work/check"
"$work/check"

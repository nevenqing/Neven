#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
work=$(mktemp -d "${TMPDIR:-/tmp}/suishou-editor-switch.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT
mkdir -p build/EditorSwitchModuleCache
# Exercise the same navigation guard as the inspector without starting sync or
# the installed app. The test executable, WebKit resources and store are private.
sed '/^struct InboxDetailPane:/,$d' Sources/macOS/InboxDetailPane.swift > "$work/InboxDetailSession.swift"
cp ThirdParty/markdown-it/markdown-it.min.js macOS/MarkdownDocument.js "$work/"
xcrun --sdk macosx swiftc -swift-version 5 -parse-as-library -j 3 \
    -target "$(uname -m)-apple-macosx14.0" -module-cache-path "$PWD/build/EditorSwitchModuleCache" \
    Sources/Shared/{CaptureStore,CaptureMarkdown,CaptureFolderSync,CaptureBrowseCatalog,Classifier,CaptureDeadline,TaskRecurrence,MainlandChinaHolidays,RecordAttachmentPicker,BrandMark,NevenIcons,NevenActionIcon,RecordTimeColor,MarkdownEditorPage,TaskCompletionMotion}.swift \
    Sources/macOS/{AIConnections,WorkspaceConfiguration,IdeaSortPlan,SuishouTheme,TaskMarkdownEditor,RecordEditorToolbar,MacMemoEditor}.swift \
    "$work/InboxDetailSession.swift" Tests/MacEditorSwitch.swift -o "$work/editor-switch"
"$work/editor-switch"

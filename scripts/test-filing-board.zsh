#!/bin/zsh
# Render the real macOS sheet offscreen. Set SNAPSHOT_OUT to keep the two PNGs.
set -euo pipefail
cd "${0:A:h:h}"
work=$(mktemp -d "${TMPDIR:-/tmp}/bracket-filing.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT
mkdir -p "$work/Brand" "$work/Home" "$work/data"
cp macOS/Brand/*.png "$work/Brand/"
xcrun --sdk macosx swiftc -parse-as-library -swift-version 5 -module-cache-path "$work/ModuleCache" \
    Sources/Shared/FilingBoardLayout.swift Tests/FilingBoardLayoutTests.swift -o "$work/layout"
"$work/layout"
xcrun --sdk macosx swiftc -parse-as-library -swift-version 5 -j 4 -target "$(uname -m)-apple-macosx14.0" \
    -module-cache-path "$work/ModuleCache" \
    Sources/Shared/{CaptureStore,CaptureMarkdown,CaptureFolderSync,CaptureBrowseCatalog,Classifier,CaptureDeadline,TaskRecurrence,MainlandChinaHolidays,RecordAttachmentPicker}.swift \
    Sources/Shared/{BrandMark,AIEyes,NevenActionIcon,NevenIcons,RecordTimeColor,BrowseViews,TopicAppearancePicker,WorkspaceModuleOrder,TaskCompletionMotion}.swift \
    Sources/Shared/{CaptureModelService,CaptureModelPreferences,ContextInsight,ContextInsightView,AIResponseMarkdown,LocalInsights,ModelOrganization}.swift \
    Sources/Shared/Filing*.swift Sources/macOS/{IdeaSortPlan,SuishouTheme}.swift \
    Tests/InsightSnapshots.swift -o "$work/check"
# Override the provider in the argument domain without touching the user's defaults.
CFFIXED_USER_HOME="$work/Home" "$work/check" "$work/data" -neven.captureModel.provider disabled
if [[ -n "${SNAPSHOT_OUT:-}" ]]; then
    mkdir -p "$SNAPSHOT_OUT"
    cp "$work"/data/filing-{light,dark}.png "$SNAPSHOT_OUT/"
    print -r -- "Snapshots: $SNAPSHOT_OUT"
fi

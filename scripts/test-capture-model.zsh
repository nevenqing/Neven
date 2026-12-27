#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
work=$(mktemp -d "${TMPDIR:-/tmp}/neven-model.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT
compiler=(xcrun --sdk macosx swiftc -parse-as-library -swift-version 5 -j 3 -target "$(uname -m)-apple-macosx14.0" -module-cache-path "$work/ModuleCache")
base=(Sources/Shared/{CaptureStore,CaptureMarkdown,CaptureFolderSync,CaptureBrowseCatalog,Classifier,CaptureDeadline,TaskRecurrence,MainlandChinaHolidays,RecordAttachmentPicker}.swift Sources/macOS/IdeaSortPlan.swift)
"$compiler[@]" Sources/Shared/{CaptureModelService,CaptureModelPreferences}.swift Tests/CaptureModelServiceTests.swift -o "$work/service"
"$work/service"
"$compiler[@]" "$base[@]" Sources/Shared/{CaptureModelService,CaptureModelPreferences,NoteEnrichment}.swift Tests/NoteEnrichmentTests.swift -o "$work/notes"
"$work/notes"
"$compiler[@]" "$base[@]" Sources/Shared/{ContextInsight,LocalInsights,ModelOrganization,FilingBoardPlan}.swift Tests/ModelOrganizationTests.swift -o "$work/filing"
"$work/filing"

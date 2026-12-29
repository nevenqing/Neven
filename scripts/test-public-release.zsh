#!/bin/zsh
# All fixtures use disposable local stores and an in-memory wire, never an Apple account.
set -euo pipefail
cd "${0:A:h:h}"
work=$(mktemp -d "${TMPDIR:-/tmp}/bracket-boundary.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT
base=(xcrun --sdk macosx swiftc -D BRACKET_PUBLIC_CN -D NEVEN_STANDALONE -D BRACKET_CLOUD -D DOT_CLOUD
      -parse-as-library -swift-version 5 -j 3 -target "$(uname -m)-apple-macosx14.0" -module-cache-path "$work/cache"
      Sources/Shared/{PublicEdition,CaptureStore,CaptureMarkdown,CaptureFolderSync,CaptureBrowseCatalog,ContextInsight,LocalInsights,Classifier,CaptureDeadline,TaskRecurrence,MainlandChinaHolidays,RecordAttachmentPicker}.swift
      Sources/macOS/IdeaSortPlan.swift Sources/Cloud/{CloudReplica,PrivateCloud}.swift)
"$base[@]" Sources/Shared/{NevenActionIcon,CollectionLinkPreview,CaptureModelService,CaptureModelPreferences}.swift Sources/macOS/WorkspaceSetup.swift \
    Tests/PublicEditionTests.swift -o "$work/boundary"
"$work/boundary"
"$base[@]" Tests/CloudReplicaTests.swift -o "$work/replica"
"$work/replica"
python3 -B -m unittest discover -s Tests -p 'test_public_release.py'

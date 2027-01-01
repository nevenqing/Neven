#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "/tmp/nowdot-check.XXXXXXXX")
trap 'if [[ -n "$server" ]]; then touch "$work/stop"; wait "$server" || true; fi; rm -rf -- "$work"' EXIT
server=""
flags=(-swift-version 5 -j 3 -parse-as-library -target "$(uname -m)-apple-macosx14.0" -module-cache-path "$work/cache")
xcrun swiftc "$flags[@]" Sources/macOS/NowDotProtocol.swift Sources/NowDotMCP/main.swift -o "$work/nowdot-mcp"
xcrun swiftc "$flags[@]" \
    Sources/Shared/{SettingStatus,CaptureStore,CaptureMarkdown,CaptureFolderSync,CaptureBrowseCatalog,Classifier,CaptureDeadline,TaskRecurrence,MainlandChinaHolidays,RecordAttachmentPicker,NevenActionIcon}.swift \
    Sources/macOS/{IdeaSortPlan,InboxClassificationStore,InboxRecordDrag,RecordContextMenu,TaskClipboard,AIConnections,WorkspaceConfiguration,NowDot*}.swift \
    Tests/NowDotBridgeTests.swift -o "$work/server"
"$work/server" "$work" &
server=$!
python3 -B Tests/NowDotStdio.py "$work"
touch "$work/stop"
wait "$server"
server=""

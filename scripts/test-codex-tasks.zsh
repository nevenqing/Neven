#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
work=$(mktemp -d "${TMPDIR:-/tmp}/neven-codex-test.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT
mkdir -p "$work/ModuleCache"
cp Tests/CodexTaskProtocol.py "$work/"
cat > "$work/offline-cli" <<'SH'
#!/bin/zsh -f
exec /usr/bin/python3 -B "${0:A:h}/CodexTaskProtocol.py" "$@"
SH
chmod 700 "$work/offline-cli"
flags=()
if [[ "${1:-}" == --standalone ]]; then flags=(-D NEVEN_STANDALONE); fi
# Exercise the actual handoff without the SwiftUI presentation or AI generation providers.
sed '/^struct CodexTaskStatusLine:/,$d' Sources/macOS/CodexTaskHandoff.swift > "$work/CodexTaskHandoff.swift"
xcrun --sdk macosx swiftc "${flags[@]}" -swift-version 5 -parse-as-library -j 2 \
    -target "$(uname -m)-apple-macosx14.0" -module-cache-path "$work/ModuleCache" \
    Sources/Shared/{CaptureStore,CaptureMarkdown,CaptureFolderSync,CaptureBrowseCatalog,Classifier,CaptureDeadline,TaskRecurrence,MainlandChinaHolidays,RecordAttachmentPicker,NevenActionIcon}.swift \
    Sources/macOS/{IdeaSortPlan,InboxClassificationStore,InboxRecordDrag,RecordContextMenu,TaskClipboard}.swift \
    Sources/macOS/{NowDotAccess,NowDotProtocol,BuddyDesktop,AIConnections,WorkspaceConfiguration,WorkspaceTaskExecutor,WorkBuddyClient,WorkBuddySetup,CodexCLI,CodexTaskClient}.swift \
    "$work/CodexTaskHandoff.swift" Tests/CodexTaskClientTests.swift \
    -o "$work/check"
"$work/check" "${work:A}"

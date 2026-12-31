#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
out="${SNAPSHOT_OUT:-$PWD/build/inbox-snapshots}"
mkdir -p "$out" build/ModuleCache
work=$(mktemp -d "${TMPDIR:-/tmp}/suishou-snapshots.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT
# Exercise the real SwiftUI views without starting the app, sync, global shortcuts, or services.
sed '/^@main$/d' Sources/macOS/SuishouMacApp.swift > "$work/SuishouMacApp.swift"
sed -e 's/WeChatJournalStore.shared/WeChatJournalStore(directory: InboxSnapshots.temp)/g' \
    -e 's/JournalDocumentStore.shared/JournalDocumentStore(directory: InboxSnapshots.temp)/g' \
    -e 's/@SceneStorage("inbox.workspace.module") private var module =/@State var module =/' \
    -e 's/@StateObject private var codexTasks = CodexTaskHandoff()/@StateObject private var codexTasks = InboxSnapshots.dragClient!/' \
    -e 's/@State private var selections: /@State var selections: /' \
    -e '/^        \.onChange(of: module) /i\
        .onChange(of: searchAll ? "search" : (showingCalendar ? "calendar" : (showingBoard ? "board" : module)), initial: true) { _, state in InboxSnapshots.state = state }
' \
    Sources/macOS/InboxView.swift > "$work/InboxView.swift"
grep -q 'codexTasks = InboxSnapshots.dragClient!' "$work/InboxView.swift"
sources=(Sources/macOS/*.swift)
sources=("${(@)sources:#*/SuishouMacApp.swift}")
sources=("${(@)sources:#*/InboxView.swift}")
cp "${sources[@]}" "$work/"
sed -i '' -e 's/WeChatJournalSchedule.shared/InboxSnapshots.settingsSchedule/g' \
    -e 's/JournalDocumentStore.shared/InboxSnapshots.settingsDocuments/g' \
    "$work/JournalScheduleSettings.swift" "$work/JournalConnectionSettings.swift" "$work/WorkspaceSettingsSidebar.swift"
sed -i '' 's/let tools = AIInstallations.scan()/let tools = AIInstallations()/' "$work/WorkspaceSettings.swift"
cat Tests/WorkspaceActionFlow.swift Tests/AIResponseFixture.swift >> "$work/WorkspaceAIChat.swift"
sed -i '' 's/@SceneStorage("journal.filtersVisible") private var showFilters = false/@State private var showFilters = UserDefaults.standard.bool(forKey: "snapshot.diarySidebar")/' "$work/WeChatJournalView.swift"
mkdir -p "$work/Brand"
cp macOS/Brand/*.png "$work/Brand/"
xcrun --sdk macosx swiftc -swift-version 5 -parse-as-library -j 5 -target "$(uname -m)-apple-macosx14.0" \
    -module-cache-path build/ModuleCache -I Sources/FlomoArchive \
    Sources/Shared/*.swift Sources/iOS/PhoneLiveSpeech.swift Sources/ContextFlow/*.swift "$work"/*.swift Tests/InboxSnapshots.swift -o "$work/check"
cp macOS/MarkdownDocument.js ThirdParty/markdown-it/markdown-it.min.js "$work/"
"$work/check" "$out"

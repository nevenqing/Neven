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
    -e 's/@State private var selections: /@State var selections: /' \
    -e '/^        \.onChange(of: module) /i\
        .onChange(of: searchAll ? "search" : (showingCalendar ? "calendar" : (showingBoard ? "board" : module)), initial: true) { _, state in InboxSnapshots.state = state }
' \
    Sources/macOS/InboxView.swift > "$work/InboxView.swift"
sources=(Sources/macOS/*.swift)
sources=("${(@)sources:#*/SuishouMacApp.swift}")
sources=("${(@)sources:#*/InboxView.swift}")
cp "${sources[@]}" "$work/"
sed -i '' -e 's/WeChatJournalSchedule.shared/InboxSnapshots.settingsSchedule/g' \
    -e 's/JournalDocumentStore.shared/InboxSnapshots.settingsDocuments/g' \
    "$work/JournalScheduleSettings.swift" "$work/JournalConnectionSettings.swift" "$work/WorkspaceSettingsSidebar.swift"
sed -i '' 's/detected = AIInstallations.scan()/detected = AIInstallations()/' "$work/WorkspaceConnectionSettings.swift"
cp Tests/AIResponseFixture.swift "$work/"
sed -i '' 's/@SceneStorage("journal.filtersVisible") private var showFilters = false/@State private var showFilters = UserDefaults.standard.bool(forKey: "snapshot.diarySidebar")/' "$work/WeChatJournalView.swift"
mkdir -p "$work/Brand" "$work/ContextFlow"
cp macOS/ContextFlow/*.icns "$work/ContextFlow/"
cp macOS/Brand/*.png "$work/Brand/"
for mark in ProviderDeepSeek ProviderQwen ProviderGLM; do
    cp "iOS/Assets.xcassets/$mark.imageset/mark.png" "$work/Brand/$mark.png"
done
xcrun --sdk macosx swiftc -D DIARY_WEATHER_FIXTURE -swift-version 5 -parse-as-library -j 5 -target "$(uname -m)-apple-macosx14.0" \
    -module-cache-path build/ModuleCache -I Sources/FlomoArchive \
    Sources/Shared/*.swift Sources/iOS/PhoneLiveSpeech.swift Sources/ContextFlow/*.swift "$work"/*.swift Tests/InboxSnapshots.swift -o "$work/check"
cp macOS/MarkdownDocument.js ThirdParty/markdown-it/markdown-it.min.js "$work/"
"$work/check" "$out"

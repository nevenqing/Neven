#!/bin/zsh
# Run the standalone journal fixtures together. They supply temporary directories,
# a mock launcher, synthetic message exports and a deterministic summarizer.
set -euo pipefail
cd "${0:A:h:h}"
work=$(mktemp -d "${TMPDIR:-/tmp}/suishou-diary.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT
mkdir -p build/ModuleCache
sources=(Sources/macOS/*.swift)
sources=("${(@)sources:#*/SuishouMacApp.swift}")
sed '/^@main$/d' Sources/macOS/SuishouMacApp.swift > "$work/SuishouMacApp.swift"
for f in Tests/{JournalDocumentFlow,JournalPortableFlow,JournalDailyLaunch,JournalPublishedSnapshot,WeChatDailyExport}.swift; do
    sed '/^@main$/d' "$f" > "$work/${f:t}"
done
cat > "$work/Run.swift" <<'SWIFT'
@main @MainActor enum DiaryFixtures {
    static func main() async throws {
        try JournalDocumentFlowTest.main()
        try WeChatDailyExportTest.main()
        try JournalPublishedSnapshotTests.main()
        try await JournalPortableFlowTest.main()
        try await JournalDailyLaunchTest.main()
    }
}
SWIFT
xcrun --sdk macosx swiftc -swift-version 5 -parse-as-library -j 3 -target "$(uname -m)-apple-macosx14.0" \
    -module-cache-path build/ModuleCache -I Sources/FlomoArchive \
    Sources/Shared/*.swift Sources/ContextFlow/*.swift "${sources[@]}" "$work"/*.swift -o "$work/check"
"$work/check"

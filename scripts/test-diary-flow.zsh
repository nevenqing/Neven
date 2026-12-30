#!/bin/zsh
# Run the standalone journal fixtures together. They supply temporary directories,
# a mock launcher, synthetic message exports and a deterministic summarizer.
set -euo pipefail
cd "${0:A:h:h}"
work=$(mktemp -d "${TMPDIR:-/tmp}/suishou-diary.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT
mkdir -p build/ModuleCache
flags=()
if [[ "${1:-}" == --standalone ]]; then flags=(-D NEVEN_STANDALONE); fi
sources=(Sources/macOS/*.swift)
sources=("${(@)sources:#*/SuishouMacApp.swift}")
sed '/^@main$/d' Sources/macOS/SuishouMacApp.swift > "$work/SuishouMacApp.swift"
for f in Tests/{WeChatPublishedFlow,WeChatLocalText,WeChatSubscriptionFlow,FeishuHTTP,FeishuConnectionFlow,FeishuNativeDaily,FeishuNativeDocument,JournalDocumentFlow,FeishuEventPlan,JournalIdentityFlow,JournalEventFlow,JournalDigestFlow,JournalPortableFlow,JournalDailyLaunch,JournalMorningFlow,JournalPublishedSnapshot,JournalPipelineFlow,JournalLocalTimeline,WeChatDailyExport}.swift; do
    sed 's/^@main[[:space:]]*//' "$f" > "$work/Test${f:t}"
done
cat > "$work/Run.swift" <<'SWIFT'
import Foundation
@main @MainActor enum DiaryFixtures {
    static func main() async throws {
        #if !NEVEN_STANDALONE
        let args = CommandLine.arguments
        if args.count == 5, args[1] == "--fresh-user" {
            try await WeChatPublishedFlowTests.runIsolated(phase: args[2],
                home: URL(fileURLWithPath: args[3], isDirectory: true), suite: args[4])
            return
        }
        #endif
        try await FeishuHTTPTests.run()
        try await FeishuConnectionTests.run()
        try await FeishuNativeDailyTests.run()
        try await FeishuNativeDocumentTests.run()
        try JournalDocumentFlowTest.main()
        try await FeishuEventPlanTest.main()
        try await JournalIdentityFlowTest.main()
        try await JournalEventFlowTest.main()
        try await JournalDigestFlowTest.main()
        try WeChatDailyExportTest.main()
        try JournalPublishedSnapshotTests.main()
        #if !NEVEN_STANDALONE
        try await WeChatPublishedFlowTests.run()
        try await WeChatLocalTextTests.run()
        try await WeChatSubscriptionFlowTests.run()
        try await JournalPortableFlowTest.main()
        #endif
        try await JournalPipelineFlowTest.main()
        try await JournalLocalTimelineTest.main()
        try await JournalDailyLaunchTest.main()
    }
}
SWIFT
xcrun --sdk macosx swiftc "${flags[@]}" -swift-version 5 -parse-as-library -j 3 -target "$(uname -m)-apple-macosx14.0" \
    -module-cache-path build/ModuleCache -I Sources/FlomoArchive \
    Sources/Shared/*.swift Sources/iOS/PhoneLiveSpeech.swift Sources/ContextFlow/*.swift "${sources[@]}" "$work"/*.swift -o "$work/check"
if [[ "${1:-}" = --synthetic-root ]]; then
    "$work/check" --synthetic-root "${2:?Provide the temporary synthetic export directory}"
else
    "$work/check"
fi
if [[ "${1:-}" != --standalone ]]; then
    profile=$(mktemp -d /private/tmp/neven-published-check.XXXXXXXX)
    trap 'rm -r -- "$work" "$profile"' EXIT
    mkdir -p "$profile/tmp" "$profile/Library/Preferences"
    suite="NevenPublishedTest.$(uuidgen)"
    for phase in install wait publish verify disconnect; do
        env -i HOME="$profile" CFFIXED_USER_HOME="$profile" TMPDIR="$profile/tmp/" PATH=/usr/bin:/bin \
            TZ=Asia/Shanghai "$work/check" --fresh-user "$phase" "$profile" "$suite"
    done
fi

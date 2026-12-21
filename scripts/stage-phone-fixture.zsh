# Sourced by the simulator appearance and interaction tests. Both use the
# same fixture shell and unmodified production views with synthetic data.
: "${out:?Set an output folder for the simulator fixture}"
app="$out/InboxSnapshots.app"
bundle="org.suishouji.tests.inbox-$(uuidgen)"
mkdir -p "$app" "$out/ModuleCache"
sources="$out/sources"
mkdir -p "$sources"
# Compile just these files, ignoring stale copies of the real recorder from previous runs.
inputs=(Sources/Shared/*.swift Sources/Share/*.swift Sources/ContextFlow/{Flow,Models,Statistics}.swift
        Sources/iOS/{WatchRecordingGuide,PhoneCaptureSelection,BackTapGuide}.swift
        Sources/iOS/VoiceTask{Planner,Analysis,Review}.swift
        Sources/iOS/Phone{AttachmentEditor,ContextFlow,DiaryVisits,EntryCommands,Island,MarkdownEditor,QuickEntryEditor,MediaPreview,MemoView,RecordEditor,Profile,TodayActivity}.swift
        Sources/Today/TodayAttributes.swift)
cp "${inputs[@]}" "$sources/"
# Exercise the extension's actual composer without receiving or publishing a real share.
cat >> "$sources/ShareViewController.swift" <<'SWIFT'
extension ShareSession {
    static func shareFixture(_ draft: SharedCapture) -> some View {
        let session = ShareSession()
        session.draft = draft
        session.busy = false
        session.ready = true
        return ShareCompose(session: session)
    }
}
SWIFT
copied=()
for input in "${inputs[@]}"; do copied+=("$sources/${input:t}"); done
cat > "$app/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
    <key>CFBundleIdentifier</key><string>$bundle</string>
    <key>CFBundleName</key><string>InboxSnapshots</string>
    <key>CFBundleExecutable</key><string>InboxSnapshots</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>MinimumOSVersion</key><string>17.0</string>
    <key>UILaunchScreen</key><dict/>
</dict></plist>
PLIST
for asset in iOS/NevenSymbols.xcassets/Neven*.imageset; do
    [[ -f "$asset/glyph.png" ]] || continue
    cp "$asset/glyph.png" "$app/${asset:t:r}.png"
done
cp ThirdParty/markdown-it/markdown-it.min.js macOS/MarkdownDocument.js "$app/"
# Compile the real production SwiftUI views, substituting only launch state and data.
{
    sed '/^            guard !didRestoreWorkspace else { return }/a\
            Task { await showSnapshot() }
/^            month = DiaryBrowser.date(keys.contains(lastDay)/a\
            showDiarySnapshot(keys)
' Sources/iOS/PhoneInboxView.swift
    sed -n '/^extension Capture {/,/^}/p' Sources/iOS/SuishouPhoneApp.swift
    sed -n '/^struct PhoneVoiceDraft {/,/^}/p' Sources/iOS/PhoneVoiceCapture.swift
    cat Tests/PhoneInboxSnapshots.swift
} > "$out/PhoneInboxView.swift"
sed '/^        BGTaskScheduler.shared.register/,/^    }$/c\
    }
' Sources/iOS/PhoneWatchVoiceInbox.swift > "$out/PhoneWatchVoiceInbox.swift"
if [[ -n "${FIXTURE_SOURCES_LIST:-}" ]]; then
    print -rl -- "${copied[@]}" > "$FIXTURE_SOURCES_LIST"
fi

#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
device=${1:?Pass a dedicated iPhone simulator UDID}
shift
scenes=("$@")
if (( ! ${#scenes} )); then
    scenes=(today tasks notes collection drawer profile new detail memo schedule large hold tip)
fi
styles=(${=${SNAPSHOT_STYLES:-light dark}})
out=${SNAPSHOT_OUT:-build/phone-ui}
source scripts/stage-phone-fixture.zsh
xcrun --sdk iphonesimulator swiftc -parse-as-library -swift-version 5 -j 6 -D PHONE_INBOX_SNAPSHOTS \
    -target "$(uname -m)-apple-ios17.0-simulator" -module-cache-path "$out/ModuleCache" \
    "${copied[@]}" \
    "$out/PhoneInboxView.swift" "$out/PhoneWatchVoiceInbox.swift" -o "$app/InboxSnapshots"
# SwiftUI resolves named module glyphs from the compiled catalog on recent iOS.
xcrun --sdk iphonesimulator actool --platform iphonesimulator --minimum-deployment-target 17.0 \
    --target-device iphone --compile "${app:A}" "$PWD/iOS/NevenSymbols.xcassets" "$PWD/iOS/Assets.xcassets"
[[ -s "$app/Assets.car" ]] || { print -u2 "FAIL missing compiled icon catalog"; exit 1; }
xcrun simctl bootstatus "$device" -b
xcrun simctl install "$device" "$app"
original_appearance=""
cleanup_phone_fixture() {
    if [[ -n "$original_appearance" ]]; then
        xcrun simctl ui "$device" appearance "$original_appearance"
    fi
    xcrun simctl uninstall "$device" "$bundle"
}
trap cleanup_phone_fixture EXIT
reports="$(xcrun simctl get_app_container "$device" "$bundle" data)/Documents"

if [[ -n "${DIARY_PREVIEW_FILE:-}" ]]; then
    cp "$DIARY_PREVIEW_FILE" "$reports/../Library/DotDiaryPreview.json"
fi

# For hold, completion and module switching demos. Stop with SIGINT so simctl finishes the movie before uninstall.
record_ui_demo() {
    python3 - "$device" "$reports" "$out/$scene-$style.mov" <<'PY'
from pathlib import Path
import signal, subprocess, sys, time

device, reports, output = sys.argv[1:]
folder = Path(reports)
recorder = subprocess.Popen(["xcrun", "simctl", "io", device, "recordVideo",
                             "--codec=h264", "--force", output])
try:
    time.sleep(1)
    if recorder.poll() is not None:
        raise SystemExit("Could not start simulator recording")
    (folder / "demo.play").touch()
    deadline = time.monotonic() + 35
    while not (folder / "demo.done").exists():
        if recorder.poll() is not None or time.monotonic() >= deadline:
            raise SystemExit("FAIL UI demo did not finish")
        time.sleep(0.05)
    time.sleep(0.5)
finally:
    recorder.send_signal(signal.SIGINT)
    try:
        recorder.wait(timeout=15)
    except subprocess.TimeoutExpired:
        recorder.kill()
        recorder.wait()
        raise
if recorder.returncode or not Path(output).stat().st_size:
    raise SystemExit("FAIL simulator did not write the demo movie")
PY
}

for style in "${styles[@]}"; do
    for scene in "${scenes[@]}"; do
        case "$scene" in
            (categoryNotes|categoryTasks|categoryCollections|backTapDemo|backTapTested) ;;
            (journalDaylight) ;;
            (journal|journalClock|journalSingle|journalLarge|journalPhotos|journalExample|journalCalendar|journalDetail|journalChat|journalRecords|journalDrawer|journalFilter|journalComposer|chat|filing|recap|priority|knowledge|today|tasks|notes|collection|drawer|profile|profileLarge|new|quickNote|quickTask|quickCollection|detail|memo|bookmarkDetail|schedule|large|search|contextSearch|hold|holdLarge|holdDemo|tabDemo|completeDemo|emptyTask|emptyNote|emptyCollection|tip) ;;
            (*) echo "Unknown scene $scene"; exit 1;;
        esac
        if [[ "$scene" == backTapDemo || "$scene" == holdDemo || "$scene" == tabDemo || "$scene" == completeDemo ]]; then
            rm -f "$reports/demo.play" "$reports/demo.done"
        fi
        # A sheet can receive its size category directly from UIKit.
        size_args=()
        if [[ "$scene" == profileLarge ]]; then
            size_args=(-UIPreferredContentSizeCategoryName UICTContentSizeCategoryAccessibilityM)
        fi
        if [[ "$scene" == journal* ]]; then
            if [[ -z "$original_appearance" ]]; then
                original_appearance=$(xcrun simctl ui "$device" appearance)
            fi
            xcrun simctl ui "$device" appearance "$style"
        fi
        SIMCTL_CHILD_SNAPSHOT_SCENE="$scene" SIMCTL_CHILD_SNAPSHOT_STYLE="$style" \
            xcrun simctl launch --terminate-running-process "$device" "$bundle" -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN "${size_args[@]}"
        repeat 400; do
            [[ -f "$reports/$scene.ready" ]] && break
            sleep 0.1
        done
        [[ -f "$reports/$scene.ready" ]] || { print -u2 "FAIL $scene timed out"; exit 1; }
        xcrun simctl io "$device" screenshot "$out/$scene-$style.png"
        rm -f "$reports/$scene.ready"
        if [[ "$scene" == backTapDemo || "$scene" == holdDemo || "$scene" == tabDemo || "$scene" == completeDemo ]]; then
            record_ui_demo
        fi
        if [[ -n "${SNAPSHOT_INTERACT_SECONDS:-}" ]]; then
            print -r -- "Interactive voice test marker: $reports/voice-triggers.txt"
            sleep "$SNAPSHOT_INTERACT_SECONDS"
        fi
        if [[ -f "$reports/voice-triggers.txt" ]]; then
            cp "$reports/voice-triggers.txt" "$out/$scene-$style-voice-triggers.txt"
            rm -f "$reports/voice-triggers.txt"
        elif [[ -n "${SNAPSHOT_INTERACT_SECONDS:-}" ]]; then
            : > "$out/$scene-$style-voice-triggers.txt"
        fi
    done
done
print -r -- "PASS isolated iPhone snapshots in $out"

#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
device=${1:?Pass the UDID of a test iPhone simulator}
out="${SNAPSHOT_OUT:-build/phone-md/qa}"
app="$out/PhoneMarkdownTest.app"
bundle="org.suishouji.tests.markdown-$(uuidgen)"
mkdir -p "$app" "$out/ModuleCache"
cp ThirdParty/markdown-it/markdown-it.min.js macOS/MarkdownDocument.js "$app/"
cat > "$app/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$bundle</string>
  <key>CFBundleName</key><string>PhoneMarkdownTest</string>
  <key>CFBundleExecutable</key><string>PhoneMarkdownTest</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>MinimumOSVersion</key><string>17.0</string>
  <key>UILaunchScreen</key><dict/>
</dict></plist>
PLIST

# Compile the same Apple Watch/iPhone table example and DOM checks as the Mac test.
{
    cat Tests/PhoneMarkdownEditor.swift
    echo 'enum MarkdownExample {'
    sed -n -E '/^    private static let (fixture|verify) = #"""/,/^    """#$/p' Tests/MarkdownEditor.swift |
        sed 's/^    private static let/    static let/'
    echo '}'
} > "$out/PhoneMarkdownTest.swift"
xcrun --sdk iphonesimulator swiftc -swift-version 5 -parse-as-library \
    -target "$(uname -m)-apple-ios17.0-simulator" -module-cache-path "$out/ModuleCache" \
    Sources/Shared/{NevenActionIcon,RecordTimeColor,MarkdownEditorPage}.swift Sources/iOS/PhoneMarkdownEditor.swift \
    "$out/PhoneMarkdownTest.swift" -o "$app/PhoneMarkdownTest"
xcrun simctl bootstatus "$device" -b
xcrun simctl install "$device" "$app"
trap 'xcrun simctl uninstall "$device" "$bundle"' EXIT
reports="$(xcrun simctl get_app_container "$device" "$bundle" data)/Documents"
for mode in blank compact memo task; do
    xcrun simctl launch --terminate-running-process "$device" "$bundle" "$mode"
    repeat 400; do
        if [[ -f "$reports/$mode.ready" ]]; then
            xcrun simctl io "$device" screenshot "$out/$mode.png"
            rm "$reports/$mode.ready"
        fi
        [[ -f "$reports/$mode.txt" ]] && break
        sleep 0.1
    done
    [[ -f "$reports/$mode.txt" ]] || { echo "FAIL $mode timed out"; exit 1; }
    cp "$reports/$mode.txt" "$out/"
    cat "$out/$mode.txt"
    grep -q '^PASS ' "$out/$mode.txt"
done

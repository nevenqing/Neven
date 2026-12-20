#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
work=$(mktemp -d "${TMPDIR:-/tmp}/neven-snip-test.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT
{
    sed '/^struct NativeShortcutSettingsView:/,$d' Sources/macOS/NativeShortcutSettings.swift
    sed -n '/^final class GlobalShortcut {/,/^}/p' Sources/macOS/QuickCapture.swift
} > "$work/Hotkeys.swift"
xcrun --sdk macosx swiftc -swift-version 5 -parse-as-library \
    -target "$(uname -m)-apple-macosx14.0" -module-cache-path "$work/ModuleCache" \
    Sources/macOS/ScreenSnipImage.swift Sources/ScreenSnipOCR/main.swift -o "$work/snip-ocr"
xcrun --sdk macosx swiftc -swift-version 5 -parse-as-library -j 3 \
    -target "$(uname -m)-apple-macosx14.0" -module-cache-path "$work/ModuleCache" \
    Sources/macOS/ScreenSnip*.swift "$work/Hotkeys.swift" Tests/ScreenSnipFlow.swift -o "$work/check"
"$work/check" "$work/snip-ocr"

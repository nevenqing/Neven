#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
work=$(mktemp -d "${TMPDIR:-/tmp}/bracket-recall-tests.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT
cat Sources/Shared/RecallVoice.swift Tests/RecallFlow.swift > "$work/RecallVoice.swift"
xcrun swiftc -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macosx14.0" \
    Sources/Shared/{OmiSpeechPolicy,RecallSearch}.swift "$work/RecallVoice.swift" -o "$work/test"
"$work/test"

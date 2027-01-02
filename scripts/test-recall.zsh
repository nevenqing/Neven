#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
work=$(mktemp -d "${TMPDIR:-/tmp}/bracket-recall-tests.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT
xcrun swiftc -O -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macosx14.0" \
    Sources/Shared/RecallSearch.swift Tests/RecallParaphraseTests.swift -o "$work/paraphrases"
"$work/paraphrases"
xcrun swiftc -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macosx14.0" \
    Sources/Shared/RecallSearch.swift Tests/RecallFlow.swift -o "$work/test"
"$work/test"

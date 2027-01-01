#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
work=$(mktemp -d "${TMPDIR:-/tmp}/bracket-recall-tests.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT
xcrun swiftc -O -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macosx14.0" \
    Sources/Shared/RecallSearch.swift Tests/RecallParaphraseTests.swift -o "$work/paraphrases"
"$work/paraphrases"
cat Sources/Shared/RecallVoice.swift Tests/RecallFlow.swift > "$work/RecallVoice.swift"
xcrun swiftc -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macosx14.0" \
    Sources/Shared/RecallSearch.swift Sources/macOS/{WorkspaceConfiguration,AIConnections,CodexCLI,RecallChatGPT}.swift \
    Tests/RecallChatGPTTests.swift -o "$work/chatgpt-test"
"$work/chatgpt-test"
xcrun swiftc -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macosx14.0" \
    Sources/Shared/{OmiSpeechPolicy,RecallSearch}.swift Sources/iOS/PhoneLiveSpeech.swift "$work/RecallVoice.swift" -o "$work/test"
if [[ "${1:-}" == --mandarin ]]; then
    # Explicit opt-in. Use only synthetic audio and an already installed
    # Mandarin model, never a microphone, personal records, or the network.
    for phrase in '还有几项任务没完成' '其中有几项没有日期' '停一下，明天有几项任务'; do
        say -v Tingting -o "$work/$phrase.aiff" "$phrase"
        afconvert -f caff -d LEF32@44100 -c 1 "$work/$phrase.aiff" "$work/$phrase.caf"
    done
    "$work/test" "$work/还有几项任务没完成.caf" "$work/其中有几项没有日期.caf" "$work/停一下，明天有几项任务.caf"
else
    "$work/test"
fi

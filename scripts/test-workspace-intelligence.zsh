#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
work=$(mktemp -d "${TMPDIR:-/tmp}/neven-analysis.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT
for profile in personal standalone; do
    flags=()
    if [[ $profile == standalone ]]; then flags=(-D NEVEN_STANDALONE); fi
    print -r -- "Checking $profile"
    xcrun --sdk macosx swiftc "${flags[@]}" -swift-version 5 -parse-as-library -j 2 \
        -target "$(uname -m)-apple-macosx14.0" -module-cache-path "$work/ModuleCache" \
        Sources/Shared/Classifier.swift \
        Sources/macOS/{WorkspaceConfiguration,WorkspaceSetup,WorkspaceIntelligence,WorkspaceAI,CodexCLI,WorkspaceCodex}.swift \
        Tests/WorkspaceIntelligenceFlow.swift -o "$work/check"
    "$work/check"
    xcrun --sdk macosx swiftc "${flags[@]}" -swift-version 5 -parse-as-library -j 2 \
        -target "$(uname -m)-apple-macosx14.0" -module-cache-path "$work/ModuleCache" \
        Sources/macOS/{WorkspaceConfiguration,ClipboardStore}.swift Tests/ClipboardPrivacy.swift \
        -o "$work/clipboard"
    "$work/clipboard"
done

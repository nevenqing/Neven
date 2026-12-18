#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
output=build/markdown-tests
mkdir -p "$output" build/ModuleCache
cp ThirdParty/markdown-it/markdown-it.min.js macOS/MarkdownDocument.js "$output/"
xcrun --sdk macosx swiftc -swift-version 5 -parse-as-library \
    -target "$(uname -m)-apple-macosx14.0" -module-cache-path build/ModuleCache \
    Sources/Shared/{NevenActionIcon,MarkdownEditorPage}.swift Sources/macOS/TaskMarkdownEditor.swift Tests/MarkdownEditor.swift -o "$output/test-markdown-editor"
"$output/test-markdown-editor"

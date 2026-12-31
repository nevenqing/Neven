#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
work=$(mktemp -d "${TMPDIR:-/tmp}/suishou-sync.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT
mkdir -p build/ModuleCache
test_source=Tests/CaptureSyncFlow.swift
benchmark_flags=()
if [[ "${1:-}" = --benchmark || "${1:-}" = --large-library ]]; then
    test_source=Tests/CaptureSyncBenchmark.swift
    benchmark_flags=(-O)
elif [[ "${1:-}" = --search ]]; then
    test_source=Tests/CaptureSearchTests.swift
    benchmark_flags=(-O)
fi
xcrun --sdk macosx swiftc "${benchmark_flags[@]}" -parse-as-library -j 2 -target "$(uname -m)-apple-macosx14.0" \
    -module-cache-path build/ModuleCache \
    Sources/Shared/{CaptureStore,CaptureMarkdown,CaptureFolderSync,CaptureBrowseCatalog,ContextInsight,LocalInsights,Classifier,CaptureDeadline,TaskRecurrence,MainlandChinaHolidays,RecordAttachmentPicker}.swift \
    Sources/macOS/IdeaSortPlan.swift "$test_source" -o "$work/test-capture-sync"
"$work/test-capture-sync" "$@"

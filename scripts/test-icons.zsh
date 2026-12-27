#!/bin/zsh
# Local, deterministic render smoke test. Optional ICON_PREVIEW is a PNG path.
set -euo pipefail
cd "${0:A:h:h}"
work=$(mktemp -d "${TMPDIR:-/tmp}/bracket-icons.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT
mkdir -p build/ModuleCache
xcrun --sdk macosx swiftc -parse-as-library -swift-version 5 -module-cache-path build/ModuleCache \
    Sources/Shared/{BrandMark,AIEyes,NevenActionIcon,WatchFaceControls}.swift scripts/BrandTemplates.swift -o "$work/icons"
"$work/icons" "$@"
python3 -B scripts/check_icons.py

#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
work=$(mktemp -d "${TMPDIR:-/tmp}/neven-codex-test.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT
mkdir -p "$work/ModuleCache"
cp Tests/CodexTaskProtocol.py "$work/"
cat > "$work/offline-cli" <<'SH'
#!/bin/zsh -f
exec /usr/bin/python3 -B "${0:A:h}/CodexTaskProtocol.py" "$@"
SH
chmod 700 "$work/offline-cli"
xcrun --sdk macosx swiftc -swift-version 5 -parse-as-library -j 2 \
    -target "$(uname -m)-apple-macosx14.0" -module-cache-path "$work/ModuleCache" \
    Sources/macOS/{WorkspaceCodex,CodexTaskClient}.swift Tests/CodexTaskClientTests.swift \
    -o "$work/check"
"$work/check" "${work:A}"

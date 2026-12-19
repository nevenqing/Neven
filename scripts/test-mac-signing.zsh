#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
source scripts/mac-signing.zsh
work=$(mktemp -d "${TMPDIR:-/tmp}/neven-sign-test.XXXXXXXX")
token=$(uuidgen)
identifier="org.neven.tests.signature.$token"
created=0
cleanup() {
    if (( created )); then "$work/old" clean "$token"; fi
    rm -r -- "$work"
}
trap cleanup EXIT
compiler=(xcrun --sdk macosx swiftc -swift-version 5 -parse-as-library -module-cache-path "$work/Modules"
          Sources/Shared/{CaptureModelService,CaptureModelPreferences}.swift Tests/MacKeychainUpgrade.swift)
"$compiler[@]" -o "$work/old"
"$compiler[@]" -D SECOND_BUILD -o "$work/new"
neven_sign_mac_code "$work/old" "$identifier"
neven_sign_mac_code "$work/new" "$identifier"
neven_verify_mac_upgrade "$work/old" "$work/new" "$identifier"
if cmp -s "$work/old" "$work/new"; then exit 1; fi
cp "$work/new" "$work/adhoc"
/usr/bin/codesign --force --sign - --identifier "$identifier" "$work/adhoc"
if neven_verify_mac_upgrade "$work/old" "$work/adhoc" "$identifier" 2>/dev/null; then
    print -u2 "An ad-hoc regression was not blocked"
    exit 1
fi
"$work/old" create "$token"
created=1
if "$work/adhoc" check "$token"; then
    print -u2 "Unexpected access by an unrelated ad-hoc identity"
    exit 1
fi
"$work/new" check "$token"
# Deletion has a separate ACL. The creator owns fixture cleanup.
"$work/old" clean "$token"
created=0
print "PASS two independent builds, silent login Keychain access, ad-hoc regression rejected"

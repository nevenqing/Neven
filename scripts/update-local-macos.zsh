#!/bin/zsh
set -euo pipefail

if [[ $# != 2 ]]; then
    print -u2 'Usage: update-local-macos.zsh <built-app> <installed-app>'
    exit 2
fi

script_dir=${0:A:h}
if [[ -z "${NEVEN_RELEASE_ACTIVE:-}" && "$(git -C "$script_dir/.." config --local --bool --get neven.autoPublish 2>/dev/null || true)" == true ]]; then
    exec python3 "$script_dir/release.py" from-mac "$@"
fi
built_app=${1:A}
installed_app=${2:A}
bundle_id=com.neven.suishouinbox

for app in "$built_app" "$installed_app"; do
    if [[ ! -d "$app" || "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" != "$bundle_id" ]]; then
        print -u2 -- "Expected a Neven bundle at $app"
        exit 1
    fi
done
codesign --verify --strict "$built_app"

stage=$(mktemp -d "${installed_app:h}/.suishou-update.XXXXXX")
launched=0
cleanup() {
    if [[ -e "$stage/previous.app" && "$launched" != 1 ]]; then
        if [[ -e "$installed_app" ]]; then
            "$helper" quit || { print -u2 "Previous app retained in $stage"; return 1; }
            mv "$installed_app" "$stage/failed.app" || return 1
        fi
        mv "$stage/previous.app" "$installed_app" || return 1
        "$helper" open "$installed_app" || print -u2 'Previous app restored but could not be opened'
    fi
    rm -rf -- "$stage"
}
trap cleanup EXIT

helper="$stage/local-app-control"
mkdir "$stage/cache"
xcrun --sdk macosx swiftc -parse-as-library -module-cache-path "$stage/cache" \
    "$script_dir/LocalAppControl.swift" -o "$helper"

if [[ "$built_app" != "$installed_app" ]]; then
    ditto "$built_app" "$stage/new.app"
    codesign --verify --strict "$stage/new.app"
fi

"$helper" quit

if [[ "$built_app" != "$installed_app" ]]; then
    mv "$installed_app" "$stage/previous.app"
    mv "$stage/new.app" "$installed_app"
fi

/usr/bin/defaults write "$bundle_id" suishou.installedApplicationPath -string "$installed_app"
"$helper" open "$installed_app"
launched=1

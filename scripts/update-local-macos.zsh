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

# Upgrade the old installation in place, keeping old helper paths usable.
previous_app=$installed_app
legacy="${installed_app:h}/Neven.app"
if [[ ${installed_app:t} == Dot清单.app && ! -e "$installed_app" && ! -L "$installed_app" && -d "$legacy" && ! -L "$legacy" ]]; then
    previous_app=$legacy
fi
for app in "$built_app" "$previous_app"; do
    if [[ ! -d "$app" || "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" != "$bundle_id" ]]; then
        print -u2 -- "Expected a Dot清单 bundle at $app"
        exit 1
    fi
done
codesign --verify --deep --strict "$built_app"
source "$script_dir/mac-signing.zsh"
neven_verify_mac_upgrade "$previous_app" "$built_app" "$bundle_id"
for component in journal-daily-open journal-sqlcipher snip-ocr; do
    neven_verify_mac_upgrade "$previous_app/Contents/Helpers/$component" \
        "$built_app/Contents/Helpers/$component" "$bundle_id.$component"
done

stage=$(mktemp -d "${installed_app:h}/.suishou-update.XXXXXX")
launched=0
cleanup() {
    if [[ -e "$stage/previous.app" && "$launched" != 1 ]]; then
        if [[ -e "$installed_app" ]]; then
            "$helper" quit || { print -u2 "Previous app retained in $stage"; return 1; }
            mv "$installed_app" "$stage/failed.app" || return 1
        fi
        if [[ "$previous_app" != "$installed_app" && -L "$previous_app" && "$(readlink "$previous_app")" == "${installed_app:t}" ]]; then
            unlink "$previous_app" || return 1
        fi
        mv "$stage/previous.app" "$previous_app" || return 1
        /usr/bin/defaults write "$bundle_id" suishou.installedApplicationPath -string "$previous_app"
        "$helper" open "$previous_app" || print -u2 'Previous app restored but could not be opened'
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
    mv "$previous_app" "$stage/previous.app"
    mv "$stage/new.app" "$installed_app"
    if [[ "$previous_app" != "$installed_app" ]]; then
        ln -s "${installed_app:t}" "$previous_app"
        chflags -h hidden "$previous_app"
    fi
fi

/usr/bin/defaults write "$bundle_id" suishou.installedApplicationPath -string "$installed_app"
"$helper" open "$installed_app"
launched=1

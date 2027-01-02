#!/bin/zsh
set -euo pipefail

project_dir=${0:A:h:h}
output_dir=${1:-"$project_dir/build"}
# Separate development profile for exercising the app without personal services.
# Its output is never promoted over the installed personal application.
profile=${2:-personal}
cloud_sources=()
case "$profile" in
    personal)
        profile_flags=(-D BRACKET_CLOUD -D DOT_CLOUD)
        cloud_sources=("$project_dir"/Sources/Cloud/{CloudReplica,MacRelayClient}.swift)
        ;;
    --standalone) profile_flags=(-D NEVEN_STANDALONE) ;;
    --public-cn)
        # Only a staged tree prepared by public_release.py may use this profile.
        [[ "$(plutil -extract CFBundleIdentifier raw "$project_dir/macOS/Info.plist")" == com.neven.bracketlist.mac ]] || {
            print -u2 "请使用 public_release.py 在独立目录构建公开版"; exit 2
        }
        profile_flags=(-j 2 -D BRACKET_PUBLIC_CN -D NEVEN_STANDALONE -D BRACKET_CLOUD -D DOT_CLOUD)
        cloud_sources=("$project_dir"/Sources/Cloud/{CloudReplica,PrivateCloud}.swift)
        ;;
    *) print -u2 "Unknown build profile"; exit 2 ;;
esac
if [[ "$profile" == personal && -z "${NEVEN_RELEASE_ACTIVE:-}" && "$(git -C "$project_dir" config --local --bool --get neven.autoPublish 2>/dev/null || true)" == true ]]; then
    exec python3 "$project_dir/scripts/release.py" prepare-mac "$output_dir"
fi
mkdir -p "$output_dir"
output_dir=${output_dir:A}

info_plist="$project_dir/macOS/Info.plist"
bundle_name="括号清单"
if [[ "$profile" == --standalone ]]; then
    bundle_name="括号清单 Standalone"
    [[ ! -e "$output_dir/$bundle_name.app" ]] || { print -u2 "Standalone build requires a fresh output path"; exit 2; }
elif [[ "$profile" == --public-cn ]]; then
    bundle_name="括号清单 公开版"
    [[ ! -e "$output_dir/$bundle_name.app" ]] || { print -u2 "Public build requires a fresh output path"; exit 2; }
fi
app="$output_dir/$bundle_name.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$output_dir/ModuleCache"
cp "$info_plist" "$app/Contents/Info.plist"
cp "$project_dir/ThirdParty/Omi/Omi-LICENSE.txt" "$app/Contents/Resources/"
if [[ "$profile" == --standalone ]]; then
    plutil -replace CFBundleIdentifier -string "com.neven.suishouinbox.standalone" "$app/Contents/Info.plist"
    plutil -replace CFBundleDisplayName -string "括号清单 Standalone" "$app/Contents/Info.plist"
    plutil -replace CFBundleName -string "括号清单 Standalone" "$app/Contents/Info.plist"
elif [[ "$profile" == --public-cn ]]; then
    cp "$project_dir/macOS/PrivacyInfo.xcprivacy" "$app/Contents/Resources/"
elif [[ -n "${SUISHOU_FEISHU_PRESET_CHAT_ID:-}" ]]; then
    preset_start=${SUISHOU_FEISHU_PRESET_ENABLED_AT:-$(date +%s)}
    plutil -insert SuishouFeishuInboxChatID -string "$SUISHOU_FEISHU_PRESET_CHAT_ID" "$app/Contents/Info.plist"
    plutil -insert SuishouFeishuInboxEnabledAt -string "$preset_start" "$app/Contents/Info.plist"
fi

icon="$project_dir/macOS/AppIcon.icns"
if [[ -f "$icon" ]]; then
    # A replacement at the same bundle path can retain an old Dock icon.
    # Change its resource name only when the artwork changes.
    icon_id=$(shasum -a 256 "$icon" | cut -c1-12)
    plutil -replace CFBundleIconFile -string "AppIcon-$icon_id" "$app/Contents/Info.plist"
    cp "$icon" "$app/Contents/Resources/AppIcon-$icon_id.icns"
else
    plutil -remove CFBundleIconFile "$app/Contents/Info.plist"
fi
mkdir -p "$app/Contents/Resources/Brand"
cp "$project_dir"/macOS/Brand/*.png "$app/Contents/Resources/Brand/"
cp "$project_dir/ThirdParty/markdown-it/markdown-it.min.js" "$project_dir/macOS/MarkdownDocument.js" "$app/Contents/Resources/"
cp "$project_dir/ThirdParty/markdown-it/LICENSE" "$app/Contents/Resources/markdown-it-LICENSE.txt"

if [[ "$profile" != --public-cn ]]; then
    cp "$project_dir/ThirdParty/LobeIcons/LobeIcons-LICENSE.txt" "$app/Contents/Resources/"
    for mark in ProviderDeepSeek ProviderQwen ProviderGLM; do
        cp "$project_dir/iOS/Assets.xcassets/$mark.imageset/mark.png" "$app/Contents/Resources/Brand/$mark.png"
    done
    mkdir -p "$app/Contents/Resources/ContextFlow"
    cp "$project_dir"/macOS/ContextFlow/*.icns "$app/Contents/Resources/ContextFlow/"
fi

sdk_path=$(xcrun --sdk macosx --show-sdk-path)
zstd_flags=()
for library in /opt/homebrew/lib/libzstd.a /usr/local/lib/libzstd.a; do
    if [[ "$profile" == personal && -f "$library" ]] && lipo "$library" -verify_arch "$(uname -m)" 2>/dev/null; then
        zstd_flags=(-D WECHAT_ZSTD "$library")
        break
    fi
done
xcrun --sdk macosx swiftc \
    "${profile_flags[@]}" "${zstd_flags[@]}" \
    -I "$project_dir/Sources/FlomoArchive" \
    -swift-version 5 \
    -parse-as-library \
    -O \
    -target "$(uname -m)-apple-macosx14.0" \
    -sdk "$sdk_path" \
    -module-cache-path "$output_dir/ModuleCache" \
    "$project_dir"/Sources/Shared/*.swift \
    "$project_dir"/Sources/iOS/PhoneLiveSpeech.swift \
    "${cloud_sources[@]}" \
    "$project_dir"/Sources/ContextFlow/*.swift \
    "$project_dir"/Sources/macOS/*.swift \
    -o "$app/Contents/MacOS/SuishouInbox"

mkdir -p "$app/Contents/Helpers"
xcrun --sdk macosx swiftc -swift-version 5 -parse-as-library -O -target "$(uname -m)-apple-macosx14.0" \
    -sdk "$sdk_path" -module-cache-path "$output_dir/ModuleCache" \
    "$project_dir/Sources/macOS/ScreenSnipImage.swift" "$project_dir/Sources/ScreenSnipOCR/main.swift" \
    -o "$app/Contents/Helpers/snip-ocr"

if [[ "$profile" == personal ]]; then
    zsh "$project_dir/scripts/build-journal-sqlcipher.zsh" "$app" "$output_dir"
    xcrun --sdk macosx swiftc -parse-as-library -O -target "$(uname -m)-apple-macosx14.0" \
        -sdk "$sdk_path" -module-cache-path "$output_dir/ModuleCache" \
        "$project_dir/Sources/JournalDailyOpen/main.swift" -o "$app/Contents/Helpers/journal-daily-open"
    source "$project_dir/scripts/mac-signing.zsh"
    xcrun --sdk macosx swiftc -parse-as-library -O -target "$(uname -m)-apple-macosx14.0" \
        -sdk "$sdk_path" -module-cache-path "$output_dir/ModuleCache" \
        "$project_dir/Sources/macOS/NowDotProtocol.swift" "$project_dir/Sources/NowDotMCP/main.swift" \
        -o "$app/Contents/Helpers/nowdot-mcp"
    python3 -B "$project_dir/scripts/cloud_project.py" "$output_dir/cloud" "$app/Contents/Helpers/CloudRelay.app"
    neven_match_installed_identity "$project_dir/../括号清单.app"
    for helper in journal-daily-open journal-sqlcipher nowdot-mcp snip-ocr; do
        neven_sign_mac_code "$app/Contents/Helpers/$helper" "com.neven.suishouinbox.$helper"
    done
    neven_sign_mac_code "$app" "com.neven.suishouinbox"
else
    codesign --force --sign - "$app/Contents/Helpers/snip-ocr"
    codesign --force --sign - "$app"
fi
codesign --verify --strict "$app"
print -r -- "$app"

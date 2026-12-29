# Sourced by the personal build and installer. The first certificate-backed
# release replaces the ad-hoc build. Thereafter refuse a different identity
# before quitting the installed app or replacing any files.
# Xcode can install a second development identity when adding a paid
# team. Reuse the installed leaf while it is valid, never weaken the
# designated requirement checked again before replacing the app.
neven_match_installed_identity() {
    local app="$1" authority fingerprint
    [[ -z "${NEVEN_MAC_SIGN_IDENTITY:-}" && -d "$app" ]] || return 0
    authority=$(/usr/bin/codesign -dvv "$app" 2>&1 | sed -n 's/^Authority=//p' | sed -n '1p') || return 1
    [[ "$authority" == 'Apple Development: '* ]] || return 0
    fingerprint=$(/usr/bin/security find-identity -v -p codesigning |
        /usr/bin/awk -F '"' -v wanted="$authority" '$2 == wanted { split($1, parts, " "); print parts[2] }')
    if [[ "${#fingerprint}" == 40 && "$fingerprint" != *[^[:xdigit:]]* ]]; then
        NEVEN_MAC_SIGN_IDENTITY="$fingerprint"
    fi
    return 0
}

neven_sign_mac_code() {
    local target="$1" identifier="$2"
    local identity="${NEVEN_MAC_SIGN_IDENTITY:-Apple Development}"
    if [[ -z "$identity" || "$identity" == "-" ]]; then
        print -u2 "正式更新需要有效的 Apple 签名证书。"
        return 1
    fi
    /usr/bin/codesign --force --sign "$identity" --identifier "$identifier" "$target" || {
        print -u2 "请在 Xcode 中检查 Apple Development 证书。有多张证书时可用 NEVEN_MAC_SIGN_IDENTITY 指定原来的身份。"
        return 1
    }
    /usr/bin/codesign --verify --strict -R="anchor apple generic and identifier \"$identifier\"" "$target"
}

neven_verify_mac_upgrade() {
    local old="$1" candidate="$2" identifier="$3"
    local req prior team next info
    /usr/bin/codesign --verify --strict -R="anchor apple generic and identifier \"$identifier\"" "$candidate" || return 1
    next=$(/usr/bin/codesign -dv "$candidate" 2>&1 | sed -n 's/^TeamIdentifier=//p')
    [[ -n "$next" && "$next" != 'not set' ]] || return 1
    [[ -e "$old" ]] || return 0
    info=$(/usr/bin/codesign -dv "$old" 2>&1) || return 1
    if print -r -- "$info" | grep -qx 'Signature=adhoc'; then
        print "首次升级临时签名，已有钥匙串项目可能需要确认一次。"
        return 0
    fi
    team=$(print -r -- "$info" | sed -n 's/^TeamIdentifier=//p')
    prior=$(/usr/bin/codesign -d -r- "$old" 2>&1 | sed -n 's/^designated => //p')
    req=$(/usr/bin/codesign -d -r- "$candidate" 2>&1 | sed -n 's/^designated => //p')
    if [[ -z "$prior" || "$team" != "$next" || "$prior" != "$req" || "$req" == *cdhash* ]] ||
       ! /usr/bin/codesign --verify --strict -R="$prior" "$candidate"; then
        print -u2 "新版签名与已安装应用的身份不一致。为保留钥匙串授权，已停止更新。"
        return 1
    fi
}

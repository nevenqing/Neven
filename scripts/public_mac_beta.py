"""Prepare an isolated Mac beta. Only notarize submits the signed disk image to Apple."""
import argparse
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import platform
import plistlib
import re
import shutil
import subprocess
import tempfile
from uuid import UUID

from cloud_project import paid_team
import public_release as pub
from public_release import MAC, ROOT, require

APP = "括号清单 公开版.app"
HELPER = MAC + ".snip-ocr"
IMAGE = MAC + ".installer"
PROFILE = "Contents/embedded.provisionprofile"
APPLICATION_ID = "com.apple.application-identifier"
TEAM_ID = "com.apple.developer.team-identifier"


def profile_entitlements(profile, team, identity):
    """The profile authorizes the exact public app. Never copy its wildcards into the app."""
    ent = profile.get("Entitlements", {})
    expiry = profile.get("ExpirationDate")
    require(isinstance(expiry, datetime) and expiry.replace(tzinfo=timezone.utc) > datetime.now(timezone.utc),
            "Mac 描述文件无效或已过期")
    require(profile.get("TeamIdentifier") == [team] and "OSX" in profile.get("Platform", [])
            and profile.get("ProvisionsAllDevices") is True and not profile.get("ProvisionedDevices")
            and not ent.get("com.apple.security.get-task-allow") and not ent.get("get-task-allow")
            and ent.get(TEAM_ID) == team, "需要对应团队的 Developer ID 发行描述文件")
    prefixes = profile.get("ApplicationIdentifierPrefix", [])
    require(len(prefixes) == 1 and ent.get(APPLICATION_ID) == prefixes[0] + "." + MAC,
            "Mac 描述文件与公开版不匹配")
    # The fingerprint is the local selector used by codesign, never a signing credential.
    require(re.fullmatch("[0-9A-F]{40}", identity) and
            any(hashlib.sha1(cert).hexdigest().upper() == identity for cert in profile.get("DeveloperCertificates", [])),
            "指定的 Developer ID Application 签名身份不在描述文件中")
    requested = pub.read(ROOT / "macOS/Public.entitlements")
    pub.validate_entitlements(requested, "Mac", MAC, prefixes[0] + ".")
    for key, value in requested.items():
        grant = ent.get(key, [])
        grant = grant if isinstance(grant, list) else [grant]
        require("*" in grant or all(v in grant for v in (value if isinstance(value, list) else [value])),
                f"描述文件未授权公开版 {key}")
    # Hardened Runtime requires explicit access in addition to the normal user permission prompts.
    return {**requested, APPLICATION_ID: ent[APPLICATION_ID], TEAM_ID: team,
            "com.apple.security.device.audio-input": True,
            "com.apple.security.personal-information.calendars": True,
            "com.apple.security.personal-information.photos-library": True}


def read_profile(path, team, identity):
    profile = plistlib.loads(subprocess.check_output(["security", "cms", "-D", "-i", path]))
    return profile_entitlements(profile, team, identity)


def check_signature(path, ident, team, identity):
    # Apple's Developer ID Application leaf, not a development or App Store certificate.
    rule = (f'anchor apple generic and identifier "{ident}" and certificate leaf[subject.OU] = "{team}" '
            f'and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf = H"{identity}"')
    subprocess.run(["codesign", "--verify", "--strict", "-R=" + rule, path], check=True)
    details = subprocess.check_output(["codesign", "-dvvv", path], stderr=subprocess.STDOUT, text=True)
    require("Timestamp=" in details and (ident == IMAGE or "(runtime)" in details),
            f"{ident} 缺少可信时间戳或强化运行时")


def sign(path, ident, identity, entitlements=None):
    options = [] if ident == IMAGE else ["--options", "runtime"]
    if entitlements:
        options += ["--entitlements", entitlements, "--generate-entitlement-der"]
    subprocess.run(["codesign", "--force", "--sign", identity, "--identifier", ident, "--timestamp",
                    *options, path], check=True)


def verify_app(app, config, contact, identity):
    team = contact["teamID"]
    require(app.is_dir() and not app.is_symlink() and not any(p.is_symlink() for p in app.rglob("*")),
            "Mac 应用缺失或存在意外链接")
    contents = app / "Contents"
    helper = contents / "Helpers/snip-ocr"
    check_signature(app, MAC, team, identity)
    check_signature(helper, HELPER, team, identity)
    expected = read_profile(app / PROFILE, team, identity)
    actual = plistlib.loads(subprocess.check_output(["codesign", "-d", "--entitlements", "-", "--xml", app],
                                                   stderr=subprocess.DEVNULL))
    require(actual == expected, "Mac 发布包的签名权限与公开版配置不一致")
    info = pub.read(contents / "Info.plist")
    require(info.get("CFBundleIdentifier") == MAC and info.get("CFBundleExecutable") == "SuishouInbox"
            and {p.name for p in helper.parent.iterdir()} == {helper.name}, "Mac 公开版组件错误")
    pub.validate_info(info, "Mac", config, contact)
    pub.validate_privacy(contents / "Resources/PrivacyInfo.xcprivacy", "Mac")
    pub.verify_mac_icon(contents / "Resources", info)
    for binary in (contents / "MacOS/SuishouInbox", helper):
        subprocess.run(["lipo", binary, "-verify_arch", platform.machine()], check=True)


def verify_image(image, config, contact, identity, notarized=False):
    check_signature(image, IMAGE, contact["teamID"], identity)
    if notarized:
        subprocess.run(["xcrun", "stapler", "validate", image], check=True)
        subprocess.run(["spctl", "--assess", "--type", "open", "--context", "context:primary-signature",
                        "--verbose=2", image], check=True)
    with tempfile.TemporaryDirectory(prefix="bracket-volume-") as mount:
        subprocess.run(["hdiutil", "attach", "-quiet", "-readonly", "-nobrowse", "-noautoopen",
                        "-mountpoint", mount, image], check=True)
        try:
            volume = Path(mount)
            link = volume / "Applications"
            require(link.is_symlink() and os.readlink(link) == "/Applications" and
                    {p.name for p in volume.iterdir() if not p.name.startswith(".")} == {APP, link.name},
                    "安装盘中的应用或安装位置不符")
            verify_app(volume / APP, config, contact, identity)
            if notarized:
                subprocess.run(["spctl", "--assess", "--type", "execute", "--verbose=2", volume / APP], check=True)
        finally:
            subprocess.run(["hdiutil", "detach", "-quiet", mount], check=True)


def build(root, config, contact):
    pub.stage(root)
    pub.prepare_plists(root, config, contact)
    pub.prepare_project(root, config)
    pub.validate_project(root)
    output = root / "out"
    pub.run_build(["zsh", root / "scripts/build-macos.zsh", output, "--public-cn"], root)
    pub.verify_mac(output, config, contact)
    return output / APP


def package(root, folder, config, contact, profile, identity):
    require(not folder.exists(), "请选择新的安装包目录，不覆盖任何已有文件")
    require(not subprocess.check_output(["git", "status", "--porcelain"], cwd=ROOT), "请先验收并提交公开版代码")
    data = root / "public.provisionprofile"
    shutil.copyfile(profile, data)
    entitlements = root / "signing.plist"
    pub.write(entitlements, read_profile(data, contact["teamID"], identity))
    built = build(root, config, contact)
    volume = root / "volume"
    volume.mkdir()
    app = volume / APP
    built.rename(app)
    data.rename(app / PROFILE)
    sign(app / "Contents/Helpers/snip-ocr", HELPER, identity)
    sign(app, MAC, identity, entitlements)
    verify_app(app, config, contact, identity)
    (volume / "Applications").symlink_to("/Applications")
    image = root / "pending.dmg"
    subprocess.run(["hdiutil", "create", "-quiet", "-volname", "括号清单 内测", "-srcfolder", volume,
                    "-fs", "HFS+", "-format", "UDZO", image], check=True)
    sign(image, IMAGE, identity)
    verify_image(image, config, contact, identity)
    folder.mkdir(mode=0o700)
    shutil.copyfile(image, folder / image.name)
    pub.write(folder / "Pending.plist", {"identity": identity, "digest": digest(image)})
    print("Developer ID 签名已验证。pending.dmg 尚未公证，请勿分发。")


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def notarize(folder, final, config, contact, profile):
    """Store the submission ID before waiting so a timeout never requires a second upload."""
    pending = folder / "pending.dmg"
    receipt = folder / "Pending.plist"
    accepted = folder / "Notarized.plist"
    require(not final.exists() and not final.is_symlink() and receipt.is_file() and not receipt.is_symlink()
            and not accepted.exists() and not accepted.is_symlink() and receipt.stat().st_nlink == 1
            and pending.is_file() and not pending.is_symlink(), "需要尚未完成公证的原始安装包")
    state = pub.read(receipt)
    identity = state["identity"]
    require(re.fullmatch("[0-9A-F]{40}", identity) and digest(pending) == state["digest"], "候选安装包已改变")
    verify_image(pending, config, contact, identity)
    auth = ["--keychain-profile", profile, "--output-format", "json"]
    if "submission" not in state:
        result = json.loads(subprocess.check_output(["xcrun", "notarytool", "submit", pending, "--no-wait", *auth]))
        state["submission"] = str(UUID(result["id"]))
        pub.write(receipt, state)
    submission = str(UUID(state["submission"]))
    print("苹果公证编号", submission, flush=True)
    result = json.loads(subprocess.check_output(["xcrun", "notarytool", "wait", submission, "--timeout", "20m", *auth]))
    require(result.get("status") == "Accepted", "苹果未接受本次公证，请检查对应的公证日志")
    with tempfile.TemporaryDirectory(dir=folder) as tmp:
        candidate = Path(tmp) / final.name
        shutil.copyfile(pending, candidate)
        subprocess.run(["xcrun", "stapler", "staple", candidate], check=True)
        verify_image(candidate, config, contact, identity, notarized=True)
        os.link(candidate, final)
    with accepted.open("xb") as stream:
        plistlib.dump({"identity": identity, "submission": submission, "digest": digest(final)}, stream)
    pending.unlink()
    receipt.unlink()
    print("公证与安装盘验收通过，可供内测", final)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("check", "package", "notarize", "verify"))
    parser.add_argument("--metadata", type=Path)
    parser.add_argument("--profile", type=Path, help="公开版 Mac Developer ID 描述文件")
    parser.add_argument("--identity", help="Developer ID Application 的 40 位身份指纹")
    parser.add_argument("--package", type=Path, help="仓库外的独立目录")
    parser.add_argument("--keychain-profile", help="本机已配置的公证凭据名称")
    args = parser.parse_args()
    if args.action in ("package", "notarize"):
        pub.require_line("beta/testflight")
    config = pub.settings()
    contact = pub.beta_metadata(args.metadata) if args.metadata else None
    if args.action == "check":
        require(not any((args.package, args.identity, args.profile, args.keychain_profile)), "临时检查不接收签名或输出参数")
        with tempfile.TemporaryDirectory(prefix="bracket-mac-check-") as tmp:
            build(Path(tmp), config, contact)
        return
    require(contact and args.package and contact["teamID"] == paid_team(), "需指定本机付费团队的内测资料和安装包目录")
    folder = args.package.expanduser().resolve()
    require(not folder.is_relative_to(ROOT) and not args.package.expanduser().is_symlink(), "请选择仓库外独立目录")
    final = folder / f"BracketList-{config['MarketingVersion']}-{config['Build']}-{platform.machine()}.dmg"
    if args.action == "package":
        require(args.identity and args.profile and not args.keychain_profile, "请提供 --identity 和 --profile")
        profile = args.profile.expanduser().resolve()
        require(profile.is_file() and not profile.is_relative_to(ROOT), "请从仓库外选择 Mac 描述文件")
        with tempfile.TemporaryDirectory(prefix="bracket-mac-sign-") as tmp:
            package(Path(tmp), folder, config, contact, profile, args.identity.upper())
    elif args.action == "notarize":
        require(args.keychain_profile, "请指定 --keychain-profile，无需提供口令")
        notarize(folder, final, config, contact, args.keychain_profile)
    else:
        receipt = folder / "Notarized.plist"
        require(receipt.is_file() and not receipt.is_symlink() and final.is_file() and not final.is_symlink(),
                "未找到公证通过的安装包")
        state = pub.read(receipt)
        require(re.fullmatch("[0-9A-F]{40}", state["identity"]) and digest(final) == state["digest"],
                "公证后安装包发生变化")
        verify_image(final, config, contact, state["identity"], notarized=True)
        print("内测安装包复核通过", final)


if __name__ == "__main__":
    main()

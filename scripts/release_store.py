"""One sealed build per platform. Never sweep the surrounding build directory."""
import hashlib
import json
from pathlib import Path
import plistlib
import shutil
import subprocess

from release_devices import TARGETS

APPS = {"mac": "括号清单.app", "iphone": "SuishouJi.app", "watch": "SuishouWatch.app"}
BUNDLES = {"mac": "com.neven.suishouinbox", **{k: v[2] for k, v in TARGETS.items()}}
BUILD = Path("build")
LATEST = BUILD / "latest"
PENDING = BUILD / ".neven-pending"
MARKER = ".neven-release.json"


def directory(path):
    if path.resolve() != path.absolute() or (path.exists() and not path.is_dir()):
        raise RuntimeError(f"拒绝使用链接或未知目录：{path}")


def digest(path):
    """Include companion dSYMs, nested extensions and any unexpected extra files."""
    directory(path)
    result = hashlib.sha256()
    for item in sorted(path.rglob("*")):
        if item.is_symlink() or not (item.is_file() or item.is_dir()):
            raise RuntimeError(f"构建目录含链接或特殊文件：{item}")
        if item == path / MARKER:
            continue
        result.update(str(item.relative_to(path)).encode() + b"\0")
        if item.is_file():
            result.update(hashlib.sha256(item.read_bytes()).digest())
    return result.hexdigest()


def inspect(platform, app, *, retained=False):
    directory(app)
    plist = app / ("Contents/Info.plist" if platform == "mac" else "Info.plist")
    info = plistlib.loads(plist.read_bytes())
    version, build = info["CFBundleShortVersionString"], str(info["CFBundleVersion"])
    sdk = {"iphone": "iphoneos", "watch": "watchos"}.get(platform)
    # Only inspect an already sealed pre-migration slot. Never accept these
    # identities for a new build, installation, or release receipt.
    allowed = {BUNDLES[platform]}
    if retained and app == LATEST / platform / APPS[platform] and sdk:
        allowed.add("com.neven.suishouinbox.ios" + (".watchkitapp" if platform == "watch" else ""))
    if (info["CFBundleIdentifier"] not in allowed or (sdk and info.get("DTPlatformName") != sdk)
            or not build.isdigit() or not all(n.isdigit() for n in version.split("."))):
        raise RuntimeError(f"构建的标识、版本或平台不符：{app}")
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app)], check=True)
    return {"platform": platform, "version": version, "build": build}


def receipt(slot, platform):
    directory(slot)
    marker = slot / MARKER
    if marker.is_symlink() or not marker.is_file():
        raise RuntimeError(f"未接管的目录，请保留并检查：{slot}")
    data = json.loads(marker.read_text())
    if data["platform"] != platform or data["sha256"] != digest(slot):
        raise RuntimeError(f"检测到额外文件或构建变化，未删除：{slot}")
    return data


def validate(platform, slot):
    data = inspect(platform, slot / APPS[platform])
    old = LATEST / platform
    directory(old)
    if old.exists():
        previous = receipt(old, platform)
        def order(d):
            return (tuple(map(int, d["version"].split("."))), int(d["build"]))
        if order(data) < order(previous):
            raise RuntimeError(f"{platform} 版本低于已保留构建")
    return dict(data, sha256=digest(slot))


def seal(slot, data, commit):
    with (slot / MARKER).open("x") as f:
        json.dump(dict(data, commit=commit), f, indent=2)


def promote(platform, revision):
    """May be retried after a failed copy or a crash between the two renames."""
    if platform not in APPS:
        raise RuntimeError("未知平台")
    src, dst, prior = PENDING / platform, LATEST / platform, PENDING / ("previous-" + platform)
    for path in [src, dst, prior]:
        directory(path)
    if receipt(src if src.exists() else dst, platform)["commit"] != revision:
        raise RuntimeError(f"{platform} 待保留构建与提交不匹配")
    if src.exists():
        if dst.exists():
            receipt(dst, platform)
            if prior.exists():
                raise RuntimeError(f"旧构建仍在 {prior}，未覆盖")
            dst.rename(prior)
        try:
            src.rename(dst)
        except OSError:
            if prior.exists() and not dst.exists():
                prior.rename(dst)
            raise
    if prior.exists():
        receipt(prior, platform)
        shutil.rmtree(prior)
    print(f"已保留 {dst / APPS[platform]}")

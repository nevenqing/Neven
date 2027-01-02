"""Install signed Neven builds on paired physical devices without launching them."""
from __future__ import annotations

import json
import plistlib
import subprocess
import time
from pathlib import Path


TARGETS = {
    "iphone": ("iOS", "iPhone", "com.neven.dotlist.mobile"),
    "watch": ("watchOS", "appleWatch", "com.neven.dotlist.mobile.watchkitapp"),
}


def _ctl(*args: str, timeout: int = 30) -> dict:
    command = ["xcrun", "devicectl", *args, "--timeout", str(timeout), "--json-output", "-"]
    action = " ".join(args[:3])
    try:
        p = subprocess.run(command, capture_output=True, text=True, timeout=timeout + 10)
        if p.returncode:
            error = next((s for s in p.stderr.splitlines() if "ERROR:" in s), "")
            raise RuntimeError(f"devicectl {action} 失败。{error or '请检查设备是否已连接并解锁。'}")
        data = json.loads(p.stdout)
        if data["info"]["outcome"] != "success" or not isinstance(data["result"], dict):
            raise RuntimeError(f"devicectl {action} 未返回成功结果。")
        return data["result"]
    except (OSError, ValueError, KeyError, TypeError, subprocess.TimeoutExpired) as exc:
        raise RuntimeError(f"无法完成 devicectl {action} 或读取其结果。") from exc


def _candidates(platform: str, device: str | None, entries: list[dict], *, offline=False):
    system, model, _ = TARGETS[platform]
    for entry in entries:
        # Xcode 27 moved device and connection details under properties.
        props = entry.get("properties", {})
        hw = props.get("hardware") or entry.get("hardwareProperties", {})
        link = props.get("connection") or entry.get("connectionProperties", {})
        if (hw.get("platform"), hw.get("deviceType"), hw.get("reality")) != (system, model, "physical"):
            continue
        if link.get("pairingState") != "paired":
            continue
        # A paired Watch can be disconnected until devicectl opens its tunnel.
        if not offline and link.get("state", link.get("tunnelState")) == "unavailable":
            continue
        identifier = entry.get("identifier")
        ids = [v.casefold() for v in (identifier, hw.get("udid")) if v]
        if identifier and (device is None or device.casefold() in ids):
            yield identifier, hw.get("udid")


def _target(platform: str, device: str | None, entries: list[dict]) -> tuple[str, str]:
    system = TARGETS[platform][0]
    candidates = list(_candidates(platform, device, entries))
    if not candidates:
        raise RuntimeError(f"没有找到匹配的 {system} 已配对真机。请检查连接、解锁状态和设备 ID。")
    if len(candidates) > 1:
        raise RuntimeError(f"有多台 {system} 真机，请指定 UDID 或 CoreDevice identifier。")
    if not candidates[0][1]:
        raise RuntimeError(f"无法确认 {system} 的设备标识，未安装。")
    return candidates[0]


def _select_device(platform: str, device: str | None) -> str:
    return _target(platform, device, _ctl("list", "devices").get("devices", []))[0]


def _read_profile(bundle: Path) -> dict:
    try:
        result = subprocess.run(
            ["security", "cms", "-D", "-i", str(bundle / "embedded.mobileprovision")],
            capture_output=True, check=True, timeout=15)
        return plistlib.loads(result.stdout)
    except (OSError, subprocess.SubprocessError, plistlib.InvalidFileException) as exc:
        raise RuntimeError(f"无法读取 {bundle.name} 的设备签名，未安装。") from exc


def _check_profiles(platform: str, app: Path, udid: str) -> None:
    # A generic build may sign the Watch with a valid wildcard profile that
    # only lists the Mac and the phone. Check the embedded file of each target,
    # using its actual hardware UDID, never the Mac's CoreDevice identifier.
    for unit in [app, *sorted((app / "PlugIns").glob("*.appex"))]:
        profile = _read_profile(unit)
        if profile.get("ProvisionsAllDevices") is True:
            continue
        ids = profile.get("ProvisionedDevices") or []
        if not udid or udid.casefold() not in {s.casefold() for s in ids if isinstance(s, str)}:
            raise RuntimeError(f"{unit.name} 的签名没有包含这台 {TARGETS[platform][0]} 设备。"
                               "请在当前开发团队登记设备并刷新描述文件后重试。")


def install_device(platform: str, app: Path, device: str | None = None, *,
                   check_companion: bool = False, watch_id: str | None = None) -> None:
    """Return only after the selected device reports the expected app and build."""
    if platform not in TARGETS:
        raise RuntimeError(f"不支持的平台 {platform}")
    system, _, bundle = TARGETS[platform]
    try:
        info = plistlib.loads((app / "Info.plist").read_bytes())
        version, build = info["CFBundleShortVersionString"], info["CFBundleVersion"]
        if info["CFBundleIdentifier"] != bundle or not version or not build:
            raise RuntimeError(f"{system} 安装包的应用标识或版本不正确。")
        entries = _ctl("list", "devices").get("devices", [])
        target, udid = _target(platform, device, entries)
        _check_profiles(platform, app, udid)
        if platform == "iphone" and check_companion:
            # iOS can deliver the bundled companion even when the watch is
            # offline from the Mac. Do not guess between multiple watches.
            watches = list(_candidates("watch", watch_id, entries, offline=True))
            if len(watches) == 1:
                _check_profiles("watch", app / "Watch/SuishouWatch.app", watches[0][1])
        _ctl("device", "install", "app", "--device", target, str(app.resolve()), timeout=150)
        expected = (bundle, str(version), str(build))
        # A paired phone can send its companion shortly after direct installation.
        for delay in ((0, 30) if platform == "watch" else (0,)):
            if delay:
                print(f"手表首次核验通过，{delay} 秒后复查版本和构建号。", flush=True)
                time.sleep(delay)
            result = _ctl("device", "info", "apps", "--device", target, "--bundle-id", bundle)
            matches = [(a["bundleIdentifier"], str(a["version"]), str(a["bundleVersion"]))
                       for a in result["apps"] if a["bundleIdentifier"] == bundle]
            if result["deviceIdentifier"] != target or matches != [expected]:
                if delay:
                    raise RuntimeError(f"手表复查未匹配 {version}（{build}），请检查配对手机及手表版本。")
                raise RuntimeError(f"{system} 未能核实本次安装的 Neven {version}（{build}）。")
    except (OSError, ValueError, KeyError, TypeError, AttributeError, plistlib.InvalidFileException) as exc:
        raise RuntimeError(f"无法核验 {system} 的安装包或设备信息。") from exc
    print(f"{system} 已安装并核实 Neven {version}（{build}）")

"""Install signed Neven builds on paired physical devices without launching them."""
from __future__ import annotations

import json
import plistlib
import subprocess
from pathlib import Path


TARGETS = {
    "iphone": ("iOS", "iPhone", "com.neven.suishouinbox.ios"),
    "watch": ("watchOS", "appleWatch", "com.neven.suishouinbox.ios.watchkitapp"),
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


def _select_device(platform: str, device: str | None) -> str:
    system, model, _ = TARGETS[platform]
    candidates = []
    for entry in _ctl("list", "devices").get("devices", []):
        # Xcode 27 moved device and connection details under properties.
        props = entry.get("properties", {})
        hw = props.get("hardware") or entry.get("hardwareProperties", {})
        link = props.get("connection") or entry.get("connectionProperties", {})
        if (hw.get("platform"), hw.get("deviceType"), hw.get("reality")) != (system, model, "physical"):
            continue
        if link.get("pairingState") != "paired":
            continue
        # A paired Watch can be disconnected until devicectl opens its tunnel.
        if link.get("state", link.get("tunnelState")) == "unavailable":
            continue
        identifier = entry.get("identifier")
        ids = [v.casefold() for v in (identifier, hw.get("udid")) if v]
        if identifier and (device is None or device.casefold() in ids):
            candidates.append(identifier)
    if not candidates:
        raise RuntimeError(f"没有找到匹配的 {system} 已配对真机。请检查连接、解锁状态和设备 ID。")
    if len(candidates) > 1:
        raise RuntimeError(f"有多台 {system} 真机，请指定 UDID 或 CoreDevice identifier。")
    return candidates[0]


def install_device(platform: str, app: Path, device: str | None = None) -> None:
    """Return only after the selected device reports the expected app and build."""
    if platform not in TARGETS:
        raise RuntimeError(f"不支持的平台 {platform}")
    system, _, bundle = TARGETS[platform]
    try:
        info = plistlib.loads((app / "Info.plist").read_bytes())
        version, build = info["CFBundleShortVersionString"], info["CFBundleVersion"]
        if info["CFBundleIdentifier"] != bundle or not version or not build:
            raise RuntimeError(f"{system} 安装包的应用标识或版本不正确。")
        target = _select_device(platform, device)
        _ctl("device", "install", "app", "--device", target, str(app.resolve()), timeout=150)
        result = _ctl("device", "info", "apps", "--device", target, "--bundle-id", bundle)
        expected = (bundle, str(version), str(build))
        matches = [(a["bundleIdentifier"], str(a["version"]), str(a["bundleVersion"]))
                   for a in result["apps"] if a["bundleIdentifier"] == bundle]
        if result["deviceIdentifier"] != target or matches != [expected]:
            raise RuntimeError(f"{system} 未能核实本次安装的 Neven {version}（{build}）。")
    except (OSError, ValueError, KeyError, TypeError, AttributeError, plistlib.InvalidFileException) as exc:
        raise RuntimeError(f"无法核验 {system} 的安装包或设备信息。") from exc
    print(f"{system} 已安装并核实 Neven {version}（{build}）")

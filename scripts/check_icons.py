"""Fast source/asset checks for every 括号清单 release. No simulator required."""
import json
import re
import subprocess
import plistlib
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
# Only bridges to the system may instantiate SF symbols. Match the argument as
# well as its source, so a new hardcoded symbol in one of these files also fails.
BRIDGES = {
    "Shared/NevenIcons.swift": {"fallback", "name"},  # missing template, custom category
    "Shared/NevenActionIcon.swift": {"rawValue", "name"},  # fallback for system states
    "ContextFlow/Paint.swift": {"icon", "name"},  # unavailable third-party app art
    "macOS/RecordContextMenu.swift": {"name"},  # native menu, dynamic user category
    "Today/TodayWidget.swift": {"symbol"},  # Control Center requires a symbol
}
SYSTEM = re.compile(r'\b(?:systemImage|systemName|systemSymbolName)\s*:\s*(?:(\w+)(?=\s*[,)]))?')
LITERAL = re.compile(r'\b(?:NevenActionIcon\.named|SidebarIcon\.symbol)\s*\(\s*"')
RETIRED = re.compile(r'\b(?:NevenMonogram|NevenSignature|MenuMark|WordLight|WordDark|Nav[0-3]|Art[0-3])\b|BrandMarkArt\.dotRatio')
MODULES = {f"Neven{module}{state}" for module in ("Note", "Task", "Bookmark", "Diary")
           for state in ("", "Selected")}
WATCH = {"BracketSignature", "BracketMonogram", "BracketDayWave", "BracketDayPause", "BracketQuickMic"}
RENDER_SOURCES = {"Sources/Shared/" + filename for filename in
                  ("BrandMark.swift", "NevenActionIcon.swift", "NevenIcons.swift", "AIEyes.swift", "WatchFaceControls.swift")}


def needs_render(files):
    return any(name in RENDER_SOURCES or name.startswith(("macOS/Brand/", "iOS/NevenSymbols.xcassets/"))
               for name in files)


def check_mobile_build(app):
    """Verify the catalogs Xcode actually embedded, including each extension."""
    watch = app / "Watch/SuishouWatch.app"
    with zipfile.ZipFile(app / "BracketModular.watchface") as archive:
        face = json.loads(archive.read("face.json"))["complications"]
        metadata = json.loads(archive.read("metadata.json"))["complications_bundle_ids"]
    watch_id = plistlib.loads((watch / "Info.plist").read_bytes())["CFBundleIdentifier"]
    for position, action in (("left", "day"), ("center", "quick"), ("right", "review")):
        slot = face["bottom " + position]
        info = slot["descriptor"]
        if (metadata["bottom-" + position] != watch_id or slot["app"] != watch_id or
                slot["extension"] != watch_id or info["containerBundleIdentifier"] != watch_id or
                info["extensionBundleIdentifier"] != watch_id + ".widgets" or info["kind"] != "suishou.watch." + action):
            raise RuntimeError("随附表盘没有连接到本次安装的手表应用")

    shortcuts = plistlib.loads((app / "GestureShortcuts.plist").read_bytes())
    for key, title, target, action in (("double", "轻点两下", app, "DoubleBackTapIntent"),
                                        ("triple", "轻点三下", app, "TripleBackTapIntent"),
                                        ("watch", "双指录音", watch, "ToggleWatchRecording")):
        ident = plistlib.loads((target / "Info.plist").read_bytes())["CFBundleIdentifier"]
        intents = json.loads((target / "Metadata.appintents/extract.actionsdata").read_bytes())["actions"]
        template = shortcuts[key]
        if (template["name"] != "括号清单 " + title or template["bundle"] != ident or
                template["action"] != action or action not in intents or intents[action]["parameters"] or
                not template["signedShortcut"].startswith(b"AEA1")):
            raise RuntimeError(f"{title}模板与本次应用的快捷指令不匹配")

    check_mobile_assets(app, personal=True)


def check_mobile_assets(app, *, personal=False):
    """Both channels share artwork, but signed automation templates are channel-specific."""
    watch = app / "Watch/SuishouWatch.app"
    brand_icons = {"ProviderDeepSeek", "ProviderQwen", "ProviderGLM", "FlowLark", "FlowWeChat"} if personal else set()
    targets = [(app, MODULES | brand_icons), (app / "PlugIns/SuishouShare.appex", MODULES),
               (app / "PlugIns/SuishouToday.appex", {"NevenTaskSelected"}),
               (watch, MODULES), (watch / "PlugIns/SuishouWatchWidget.appex", WATCH)]
    for target, required in targets:
        rows = json.loads(subprocess.check_output(["xcrun", "assetutil", "--info", target / "Assets.car"]))
        missing = required - {row.get("Name") for row in rows}
        if missing:
            raise RuntimeError(f"{target.name} 缺少已编译图标 {sorted(missing)}")
    print("PASS iPhone、分享、今日、手表和表盘的已编译图标")


def source_errors(path, text):
    errors = []
    text = re.sub(r"(?m)^[ \t]*//[^\n]*", "", text)
    for match in [*SYSTEM.finditer(text), *LITERAL.finditer(text)]:
        line = text.count("\n", 0, match.start()) + 1
        if match.re is LITERAL or match.group(1) not in BRIDGES.get(path, ()):
            errors.append(f"{path}:{line} 请通过 NevenModule、SidebarIcon 或 NevenActionIcon 使用图标")
    if RETIRED.search(text):
        errors.append(f"{path} 仍引用旧品牌资源，请使用 BrandMark")
    return errors


def check(root=ROOT):
    errors = []
    sources = root / "Sources"
    for source in sources.rglob("*.swift"):
        errors.extend(source_errors(source.relative_to(sources).as_posix(), source.read_text()))
    mac = root / "macOS/Brand"
    ios = root / "iOS/NevenSymbols.xcassets"
    for folder in (mac, ios):
        for path in folder.iterdir():
            if RETIRED.fullmatch(path.stem):
                errors.append(f"{path.name} 为退役资源")
    for name in sorted(MODULES | WATCH):
        folder = ios / (name + ".imageset")
        metadata = json.loads((folder / "Contents.json").read_text())
        mode = "original" if name == "BracketSignature" else "template"
        expected = {"1x": "glyph.png"} if name in MODULES else {f"{n}x": f"mark{n}.png" for n in (1, 2, 3)}
        if metadata.get("properties", {}).get("template-rendering-intent") != mode:
            errors.append(f"{name} 渲染方式应为 {mode}")
        if {row["scale"]: row.get("filename") for row in metadata["images"]} != expected:
            errors.append(f"{name} 资源目录引用有误")
        for filename in expected.values():
            data = (folder / filename).read_bytes()
            if not data.startswith(b"\x89PNG\r\n\x1a\n"):
                errors.append(f"{name}/{filename} 不是有效 PNG")
            if name in MODULES and (mac / (name + ".png")).read_bytes() != data:
                errors.append(f"{name} 的 Mac 和 iPhone 图形不同")
    phone = root / "iOS/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
    watch = root / "iOS/WatchAssets.xcassets/NevenWatchIcon.appiconset/NevenWatchIcon.png"
    if phone.read_bytes() != watch.read_bytes():
        errors.append("iPhone 与手表的应用图标不一致")
    if errors:
        raise RuntimeError("图标检查失败，请参照 docs/release.md\n" + "\n".join(errors))
    print("PASS 图标入口、品牌资源、四模块常态与选中态、手表表盘")


if __name__ == "__main__":
    check()

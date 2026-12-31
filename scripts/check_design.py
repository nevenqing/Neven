"""Deterministic checks for shared visual defaults. See docs/release.md."""
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[1]


def luminance(rgb):
    components = (int(rgb[i:i + 2], 16) / 255 for i in (0, 2, 4))
    linear = (v / 12.92 if v <= .04045 else ((v + .055) / 1.055) ** 2.4 for v in components)
    return sum(k * v for k, v in zip((.2126, .7152, .0722), linear))


def contrast(a, b):
    low, high = sorted((luminance(a), luminance(b)))
    return (high + .05) / (low + .05)


def check(root=ROOT):
    sources = root / "Sources"
    palette = sources / "Shared/RecordTimeColor.swift"
    colors = palette.read_text()
    errors = []
    tones = re.findall(r"Tone\(light: 0x([\da-f]{6}), dark: 0x([\da-f]{6}), increasedContrast: 0x([\da-f]{6})\)", colors, re.I)
    if len(tones) < 3:
        errors.append("无法验证日期、逾期和辅助文字的明暗色板")
    else:
        reserved = set(value.lower() for triple in tones for value in triple[:2])
        for file in sources.rglob("*.swift"):
            if file == palette:
                continue
            for match in re.finditer(r"0x([a-f0-9]{6})\b", file.read_text(), re.I):
                if match[1].lower() in reserved:
                    errors.append(f"{file.relative_to(root)} 请复用 RecordTimeColor 中的颜色")
    theme = (sources / "macOS/SuishouTheme.swift").read_text()
    metadata = re.search(r"let metadata = Color\(Tone\(light: 0x(\w{6}), dark: 0x(\w{6})", colors)
    paper = re.search(r"let paper = adaptive\(0x(\w{6}), 0x(\w{6})", theme)
    if not metadata or not paper or any(contrast(metadata[i], paper[i]) < 4.5 for i in (1, 2)):
        errors.append("请核对辅助文字在明暗纸面上的对比度，应至少为 4.5:1")
    icons = (sources / "Shared/NevenActionIcon.swift").read_text()
    targets = [float(x) for x in re.findall(r"static let target: CGFloat = ([0-9.]+)", icons)]
    if len(targets) != 2 or targets[0] < 28 or targets[1] < 44:
        errors.append("共享图标按钮的默认点击区域过小，Mac 至少 28 pt，iPhone 至少 44 pt")
    if errors:
        raise RuntimeError("设计检查失败，请参照 docs/release.md\n" + "\n".join(errors))
    print("PASS 日期色复用、明暗纸面文字对比度、共享按钮默认点击区域")


if __name__ == "__main__":
    check()

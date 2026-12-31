"""Offline checks for icon policy failures and compiled extension resources."""
import json
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import check_icons as icons


class IconRules(unittest.TestCase):
    def test_bypasses(self):
        for body in ['Image(systemName: "plus")', 'Label("笔记",\n systemImage: name)',
                     'NSImage(systemSymbolName: "paperclip", accessibilityDescription: nil)',
                     'Image(systemName: selected ? "square" : "circle")',
                     'NevenActionIcon.named("new.icon")', 'SidebarIcon.symbol("mic")',
                     'Image("NevenMonogram")', 'asset("MenuMark")', 'BrandMarkArt.dotRatio']:
            with self.subTest(body=body):
                self.assertTrue(icons.source_errors("iOS/NewScreen.swift", body))

    def test_system_bridges_are_scoped(self):
        bridge = "Shared/NevenIcons.swift"
        self.assertFalse(icons.source_errors(bridge, "Image(systemName: name)"))
        self.assertTrue(icons.source_errors(bridge, 'Image(systemName: "plus")'))
        self.assertTrue(icons.source_errors(bridge, 'Image(systemName: name + ".fill")'))
        self.assertFalse(icons.source_errors("iOS/PhoneCaptureShortcut.swift",
                                             'AppShortcut(intent: intent, systemImageName: "mic.fill")'))
        self.assertFalse(icons.source_errors("iOS/View.swift",
                                             '// Image(systemName: "plus")\nNevenActionIcon.add.image()'))

    def test_render_trigger(self):
        self.assertTrue(icons.needs_render(["Sources/Shared/BrandMark.swift"]))
        self.assertTrue(icons.needs_render(["Sources/Shared/WatchFaceControls.swift"]))
        self.assertTrue(icons.needs_render(["iOS/NevenSymbols.xcassets/BracketMonogram.imageset/mark2.png"]))
        self.assertFalse(icons.needs_render(["Sources/Shared/CaptureStore.swift"]))

    def test_missing_watch_asset(self):
        for missing in ["BracketSignature", "BracketMonogram", "BracketDayWave", "BracketDayPause", "BracketQuickMic"]:
            rows = [{"Name": name} for name in icons.MODULES | icons.WATCH if name != missing]
            with self.subTest(missing=missing), patch.object(icons.subprocess, "check_output", return_value=json.dumps(rows)):
                with self.assertRaisesRegex(RuntimeError, missing):
                    icons.check_mobile_assets(Path("Fixture.app"))


if __name__ == "__main__":
    unittest.main()

"""No hardware required. Run with python3 -B Tests/test_release_devices.py."""
import plistlib
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import release_devices as devices


def device(key, platform="iphone", reality="physical", pairing="paired", state="connected"):
    system, model, _ = devices.TARGETS[platform]
    hardware = dict(platform=system, deviceType=model, reality=reality, udid=f"id-{key}")
    link = dict(pairingState=pairing, state=state)
    return dict(identifier=key, properties=dict(hardware=hardware, connection=link))


class DeviceReleaseTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.app = Path(directory.name)
        self.bundle = devices.TARGETS["iphone"][2]
        (self.app / "Info.plist").write_bytes(plistlib.dumps(dict(
            CFBundleIdentifier=self.bundle, CFBundleShortVersionString="1.2", CFBundleVersion="8")))
        mock = patch.object(devices, "_ctl")
        self.addCleanup(mock.stop)
        self.ctl = mock.start()

    def test_selects_only_paired_physical_device_and_verifies_build(self):
        rows = [device("sim", reality="simulated"), device("unpaired", pairing="unpaired"),
                device("offline", state="unavailable"), device("watch", platform="watch"), device("phone")]
        installed = dict(bundleIdentifier=self.bundle, version="1.2", bundleVersion="8")
        self.ctl.side_effect = [dict(devices=rows), {}, dict(deviceIdentifier="phone", apps=[installed])]
        with patch("builtins.print"):
            devices.install_device("iphone", self.app)
        calls = self.ctl.call_args_list
        self.assertEqual([c.args[:3] for c in calls],
                         [("list", "devices"), ("device", "install", "app"), ("device", "info", "apps")])
        self.assertEqual(calls[1].args[4], "phone")
        self.assertEqual(calls[2].args[4:], ("phone", "--bundle-id", self.bundle))

    def test_explicit_choice_and_paired_watch(self):
        self.ctl.return_value = dict(devices=[device("one"), device("two"),
                                             device("watch", "watch", state="disconnected")])
        with self.assertRaises(RuntimeError):
            devices.install_device("iphone", self.app)
        self.assertEqual(self.ctl.call_count, 1)
        self.assertEqual(devices._select_device("iphone", "id-one"), "one")
        self.assertEqual(devices._select_device("iphone", "two"), "two")
        self.assertEqual(devices._select_device("watch", None), "watch")
        with self.assertRaises(RuntimeError):
            devices._select_device("iphone", "watch")

    def test_mismatch_blocks_publication(self):
        for identifier, bundle, version, build in [
            ("wrong", self.bundle, "1.2", "8"), ("phone", "wrong", "1.2", "8"),
            ("phone", self.bundle, "1.1", "8"), ("phone", self.bundle, "1.2", "7"),
        ]:
            item = dict(bundleIdentifier=bundle, version=version, bundleVersion=build)
            self.ctl.side_effect = [dict(devices=[device("phone")]), {}, dict(deviceIdentifier=identifier, apps=[item])]
            with self.assertRaises(RuntimeError):
                devices.install_device("iphone", self.app)

    def test_wrong_platform_rejected_before_contacting_device(self):
        with self.assertRaises(RuntimeError):
            devices.install_device("watch", self.app)
        self.ctl.assert_not_called()


if __name__ == "__main__":
    unittest.main()

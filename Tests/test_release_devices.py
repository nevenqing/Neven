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
        read = patch.object(devices, "_read_profile", return_value={"ProvisionedDevices": ["ID-PHONE"]})
        self.addCleanup(read.stop)
        self.profile = read.start()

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

    def test_watch_readback_catches_later_rollback_without_reinstalling(self):
        bundle = devices.TARGETS["watch"][2]
        (self.app / "Info.plist").write_bytes(plistlib.dumps(dict(
            CFBundleIdentifier=bundle, CFBundleShortVersionString="1.2", CFBundleVersion="8")))
        self.profile.return_value = {"ProvisionedDevices": ["id-wrist"]}
        def readback(build):
            item = dict(bundleIdentifier=bundle, version="1.2", bundleVersion=build)
            return dict(deviceIdentifier="wrist", apps=[item])
        for build in ("8", "7"):
            with self.subTest(build=build), patch("release_devices.time.sleep") as wait:
                self.ctl.reset_mock()
                self.ctl.side_effect = [dict(devices=[device("wrist", "watch")]), {}, readback("8"), readback(build)]
                if build == "7":
                    with self.assertRaisesRegex(RuntimeError, "复查"):
                        devices.install_device("watch", self.app)
                else:
                    devices.install_device("watch", self.app)
                wait.assert_called_once_with(30)
                self.assertEqual(self.ctl.call_count, 4)
                self.assertEqual(self.ctl.call_args_list[2], self.ctl.call_args_list[3])

    def test_phone_and_embedded_watch_use_different_hardware_ids(self):
        rows = [device("phone"), device("wrist", "watch", state="disconnected")]
        watch = self.app / "Watch/SuishouWatch.app"
        widget = watch / "PlugIns/Widget.appex"
        widget.mkdir(parents=True)
        installed = dict(bundleIdentifier=self.bundle, version="1.2", bundleVersion="8")
        for stale in (self.app, watch, widget):
            with self.subTest(stale=stale.name):
                self.ctl.reset_mock()
                self.ctl.return_value = dict(devices=rows)
                # The Mac-local CoreDevice identifier is not a hardware UDID.
                def sign(unit):
                    ids = ["phone", "wrist"] if unit == stale else ["id-phone" if unit == self.app else "id-wrist"]
                    return {"ProvisionedDevices": ids}
                self.profile.side_effect = sign
                with self.assertRaisesRegex(RuntimeError, "签名没有包含"):
                    devices.install_device("iphone", self.app, check_companion=True)
                self.ctl.assert_called_once_with("list", "devices")
        self.profile.side_effect = lambda unit: {"ProvisionedDevices": ["ID-PHONE" if unit == self.app else "id-wrist"]}
        self.ctl.side_effect = [dict(devices=rows), {}, dict(deviceIdentifier="phone", apps=[installed])]
        with patch("builtins.print"):
            devices.install_device("iphone", self.app, check_companion=True)

    def test_explicit_watch_and_legacy_device_inventory(self):
        row = device("first", "watch", state="unavailable")
        old = dict(identifier="second", hardwareProperties=dict(
            platform="watchOS", deviceType="appleWatch", reality="physical", udid="real-id"),
            connectionProperties=dict(pairingState="paired", tunnelState="disconnected"))
        self.ctl.return_value = dict(devices=[row, old, device("phone")])
        with self.assertRaisesRegex(RuntimeError, "watchOS"):
            devices.install_device("iphone", self.app, check_companion=True, watch_id="real-id")
        self.ctl.assert_called_once_with("list", "devices")
        self.ctl.reset_mock()
        (self.app / "Info.plist").write_bytes(plistlib.dumps(dict(
            CFBundleIdentifier=devices.TARGETS["watch"][2], CFBundleShortVersionString="1.2", CFBundleVersion="8")))
        with self.assertRaisesRegex(RuntimeError, "watchOS"):
            devices.install_device("watch", self.app, "second")
        self.ctl.assert_called_once_with("list", "devices")

    def test_rejects_unsigned_extension_and_missing_device_info(self):
        (self.app / "PlugIns/Share.appex").mkdir(parents=True)
        self.ctl.return_value = dict(devices=[device("phone")])
        self.profile.side_effect = [{"ProvisionedDevices": ["id-phone"]}, {}]
        with self.assertRaisesRegex(RuntimeError, "Share.appex"):
            devices.install_device("iphone", self.app)
        self.ctl.assert_called_once_with("list", "devices")
        self.ctl.reset_mock()
        row = device("phone")
        del row["properties"]["hardware"]["udid"]
        self.ctl.return_value = dict(devices=[row])
        with self.assertRaisesRegex(RuntimeError, "设备标识"):
            devices.install_device("iphone", self.app)
        self.ctl.assert_called_once_with("list", "devices")


if __name__ == "__main__":
    unittest.main()

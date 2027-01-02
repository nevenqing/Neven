"""End-to-end publication with fixture bundles and a private, offline Git remote."""
import argparse
import sys
import plistlib
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import release
import release_store as store
import test_release_git as fixture


class CloudUpgradeIdentity(unittest.TestCase):
    def test_previous_signed_identifiers_are_for_inspection_only(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(store, "LATEST", Path(tmp).resolve()), \
                patch("release_store.subprocess.run") as verify:
            for key, suffix, sdk in [("iphone", "", "iphoneos"), ("watch", ".watchkitapp", "watchos")]:
                bundle = store.LATEST / key / store.APPS[key]
                bundle.mkdir(parents=True)
                info = dict(CFBundleIdentifier="com.neven.suishouinbox.ios" + suffix,
                            CFBundleVersion="1", CFBundleShortVersionString="1.0", DTPlatformName=sdk)
                (bundle / "Info.plist").write_bytes(plistlib.dumps(info))
                with self.assertRaises(RuntimeError):
                    store.inspect(key, bundle)
                self.assertEqual(store.inspect(key, bundle, retained=True)["build"], "1")
                verify.assert_called_with(["codesign", "--verify", "--deep", "--strict", str(bundle)], check=True)
                info["CFBundleIdentifier"] = store.BUNDLES[key]
                (bundle / "Info.plist").write_bytes(plistlib.dumps(info))
                self.assertEqual(store.inspect(key, bundle)["build"], "1")


class PublishBuilds(unittest.TestCase):
    def setUp(self):
        # Reuse only setup, not the Git tests themselves.
        box = fixture.ReleaseGitTests()
        self.addCleanup(box.doCleanups)
        box.setUp()
        self.box = box
        self.beta = self.mock("release.upload_beta")
        self.number = 1
        store.LATEST.mkdir(parents=True)
        self.unrelated = Path("build/archive/keep.txt")
        self.unrelated.parent.mkdir()
        self.unrelated.write_text("original")
        self.addCleanup(lambda: self.assertEqual(self.unrelated.read_text(), "original"))
        self.mock("release_store.inspect", side_effect=self.inspect)
        self.mock("release.build", side_effect=self.build)
        self.install = self.mock("release.install_device")
        self.mac = self.mock("release.mac_script")

    def mock(self, *args, **kwargs):
        p = patch(*args, **kwargs)
        self.addCleanup(p.stop)
        return p.start()

    def build(self, work, platforms):
        (work / "cache").write_text("scratch")
        for key in platforms:
            app = work / "new" / key / store.APPS[key]
            app.mkdir(parents=True)
            (app / "binary").write_text(str(self.number))
            if key == "iphone":
                watch = app / "Watch" / store.APPS["watch"]
                watch.mkdir(parents=True)
                (watch / "binary").write_text(str(self.number))

    @staticmethod
    def inspect(key, app):
        return {"platform": key, "version": "1.0", "build": (app / "binary").read_text()}

    @staticmethod
    def run_update(*platforms, build_only=False):
        release.release(argparse.Namespace(command="update", message="Update",
                        platforms=platforms, build_only=build_only, iphone_id=None, watch_id=None))

    def test_internal_beta_after_verified_mobile_install_only(self):
        with patch.dict("os.environ", DOT_TESTFLIGHT_TEAM="TESTTEAM01"):
            self.run_update("iphone", build_only=True)
            self.beta.assert_not_called()
            self.box.source.write_text("let version = 2\n")
            self.number = 2
            self.run_update("iphone", "watch")
            self.beta.assert_called_once_with("TESTTEAM01")

    def version(self, key):
        return store.receipt(store.LATEST / key, key)["build"]

    def test_watch_includes_verified_phone_first_even_on_retry(self):
        for requested in [("watch",), ("watch", "iphone", "watch")]:
            with self.subTest(requested=requested):
                self.install.reset_mock()
                self.run_update(*requested)
                self.assertEqual([c.args[0] for c in self.install.call_args_list], ["iphone", "watch"])
                self.assertTrue(self.install.call_args_list[0].kwargs["check_companion"])
                self.assertEqual(self.version("iphone"), self.version("watch"))
        self.mac.assert_not_called()

    def test_watch_build_only_keeps_pair_without_installing(self):
        self.run_update("watch", build_only=True)
        self.install.assert_not_called()
        self.assertEqual([self.version(k) for k in ("iphone", "watch")], ["1", "1"])

    def test_watch_pair_rejects_stale_extension_or_version_before_install(self):
        def stale_build(work, platforms):
            self.build(work, platforms)
            watch = work / "new/iphone" / store.APPS["iphone"] / "Watch" / store.APPS["watch"]
            widget = watch / "PlugIns/Widget.appex"
            widget.mkdir(parents=True)
            (widget / "Assets.car").write_text("old")
        with patch("release.build", side_effect=stale_build), self.assertRaisesRegex(RuntimeError, "内嵌"):
            self.run_update("watch")
        def stale_version(key, app):
            data = self.inspect(key, app)
            if key == "watch":
                data["build"] = "2"
            return data
        with patch("release_store.inspect", side_effect=stale_version), self.assertRaisesRegex(RuntimeError, "构建号"):
            self.run_update("watch")
        self.install.assert_not_called()

    def test_failed_phone_blocks_watch_even_if_mac_succeeds(self):
        self.install.side_effect = RuntimeError("offline")
        with self.assertRaisesRegex(RuntimeError, "跳过手表安装"):
            self.run_update("watch", "mac")
        self.install.assert_called_once()
        self.assertEqual(self.install.call_args.args[0], "iphone")
        self.assertEqual(self.version("mac"), "1")
        self.assertFalse((store.LATEST / "watch").exists())

    def test_failed_watch_keeps_verified_phone_without_claiming_pair_success(self):
        self.install.side_effect = [None, RuntimeError("offline")]
        with patch.dict("os.environ", DOT_TESTFLIGHT_TEAM="TESTTEAM01"), self.assertRaisesRegex(RuntimeError, "watch"):
            self.run_update("watch")
        self.assertEqual(self.version("iphone"), "1")
        self.assertFalse((store.LATEST / "watch").exists())
        self.beta.assert_not_called()

    def test_exact_reviewed_files_required_before_build(self):
        self.box.source.write_text("let version = 2\n")
        other = self.box.source.with_name("Other.swift")
        other.write_text("let pending = 1\n")
        args = argparse.Namespace(command="update", platforms=["mac"], only=[str(self.box.source)],
                                  message="Reviewed", build_only=True)
        with self.assertRaisesRegex(RuntimeError, "发布清单"):
            release.release(args)
        self.assertEqual(self.box.remote_head(), self.box.base)
        self.assertEqual(fixture.git("diff", "--cached", "--name-only"), "")
        self.assertFalse((store.LATEST / "mac").exists())
        args.only.append(str(other))
        release.release(args)
        self.assertEqual(self.box.remote_head(), fixture.git("rev-parse", "HEAD"))
        self.assertEqual(self.version("mac"), "1")
        self.mac.assert_not_called()

    def test_mac_upgrade_replaces_sealed_legacy_name(self):
        with patch.dict(store.APPS, mac="Neven.app"):
            self.run_update("mac", build_only=True)
        slot = store.LATEST / "mac"
        self.assertTrue((slot / "Neven.app").is_dir())
        self.box.source.write_text("let version = 2\n")
        self.number = 2
        self.run_update("mac")
        self.assertEqual(release.INSTALLED.name, "括号清单.app")
        self.assertTrue((slot / release.INSTALLED.name).is_dir())
        self.assertFalse((slot / "Neven.app").exists())
        self.assertEqual(self.version("mac"), "2")

    def test_replace_one_leave_other_two_untouched(self):
        self.run_update("mac", "iphone", "watch")
        self.assertEqual(self.install.call_count, 2)
        self.mac.assert_called_once()
        self.box.source.write_text("let version = 2\n")
        self.number = 2
        self.run_update("iphone", build_only=True)
        self.assertEqual([self.version(k) for k in store.APPS], ["1", "2", "1"])
        self.assertEqual(self.install.call_count, 2)
        self.assertEqual(self.box.remote_head(), fixture.git("rev-parse", "HEAD"))
        self.assertTrue((store.LATEST / "iphone/SuishouJi.app/Watch" / store.APPS["watch"]).is_dir())
        self.assertEqual(sorted(p.name for p in store.BUILD.iterdir()), ["archive", "latest"])

    def test_failed_push_never_discards_previous_and_retry_does_not_install(self):
        self.run_update("iphone")
        self.box.source.write_text("let version = 2\n")
        self.number = 2
        with patch.object(release.pub, "push", side_effect=RuntimeError("offline")):
            with self.assertRaises(RuntimeError):
                self.run_update("iphone")
        self.assertEqual(self.version("iphone"), "1")
        self.assertEqual(store.receipt(store.PENDING / "iphone", "iphone")["build"], "2")
        self.assertEqual(self.box.remote_head(), self.box.base)
        release.finish()
        self.assertEqual(self.version("iphone"), "2")
        self.assertEqual(self.install.call_count, 2)
        self.assertFalse(store.PENDING.exists())

    def test_failed_install_and_partial_success(self):
        self.run_update("watch")
        self.number = 2
        self.box.source.write_text("let version = 2\n")
        self.install.side_effect = RuntimeError("offline")
        with self.assertRaises(RuntimeError):
            self.run_update("watch")
        self.assertEqual(self.version("watch"), "1")
        self.assertEqual(self.box.remote_head(), self.box.base)
        with self.assertRaises(RuntimeError):
            self.run_update("mac", "watch")
        self.assertEqual(self.version("mac"), "2")
        self.assertEqual(self.version("watch"), "1")
        self.assertEqual(self.box.remote_head(), fixture.git("rev-parse", "HEAD"))

    def test_next_publication_finishes_pending_job_first(self):
        self.box.source.write_text("let version = 2\n")
        with patch.object(release.pub, "push", side_effect=RuntimeError("offline")):
            with self.assertRaises(RuntimeError):
                self.run_update("watch")
        self.box.source.write_text("let version = 3\n")
        self.run_update("mac")
        self.assertEqual([c.args[0] for c in self.install.call_args_list], ["iphone", "watch"])
        self.assertEqual(self.version("watch"), "1")
        self.assertEqual(fixture.git("rev-list", "--count", "HEAD"), "3")
        self.assertEqual(self.box.remote_head(), fixture.git("rev-parse", "HEAD"))

    def test_unmanaged_files_or_downgrade_do_not_touch_current_build(self):
        self.number = 2
        self.run_update("mac")
        self.number = 1
        with self.assertRaises(RuntimeError):
            self.run_update("mac")
        self.number = 3
        extra = store.LATEST / "mac/keep.txt"
        extra.write_text("important")
        with self.assertRaises(RuntimeError):
            self.run_update("mac")
        self.assertEqual(extra.read_text(), "important")
        self.mac.assert_called_once()

    def test_symlink_cannot_redirect_cleanup(self):
        (store.LATEST / "mac").symlink_to(self.unrelated.parent.resolve())
        with self.assertRaises(RuntimeError):
            self.run_update("mac")
        self.mac.assert_not_called()

    def test_old_mac_entry_point_verifies_build_and_publishes_once(self):
        output = store.BUILD.resolve() / "mac-out"
        app = output / store.APPS["mac"]
        def mac_script(script, *paths):
            if script == "build-macos":
                app.mkdir(parents=True)
                (app / "binary").write_text("1")
        self.mac.side_effect = mac_script
        self.mock("release.inspect", side_effect=self.inspect)
        self.box.source.write_text("let version = 2\n")
        release.prepare_mac(output)
        self.assertEqual(self.box.base, self.box.remote_head())
        args = argparse.Namespace(command="from-mac", installed=release.INSTALLED,
                                  app=app, message=None, build_only=False)
        self.box.source.write_text("let version = 3\n")
        with self.assertRaises(RuntimeError):
            release.release(args)
        self.box.source.write_text("let version = 2\n")
        with patch.object(release, "ROOT", Path.cwd()):
            release.release(args)
        self.assertEqual(self.mac.call_count, 2)
        self.assertEqual(self.version("mac"), "1")
        self.assertFalse(app.exists())
        self.assertEqual(fixture.git("rev-list", "--count", "HEAD"), "2")
        self.assertEqual(self.box.remote_head(), fixture.git("rev-parse", "HEAD"))

    def test_interrupted_replacement_can_resume_after_rename(self):
        self.run_update("watch")
        self.number = 2
        with patch.object(release, "promote", side_effect=OSError("interrupted")):
            with self.assertRaises(OSError):
                self.run_update("watch")
        (store.LATEST / "watch").rename(store.PENDING / "previous-watch")
        release.finish()
        self.assertEqual(self.version("watch"), "2")
        self.assertFalse(store.PENDING.exists())


if __name__ == "__main__":
    unittest.main()

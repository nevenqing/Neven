"""Offline public TestFlight checks. No Xcode builds, credentials or network calls."""
from contextlib import ExitStack
from email.message import Message
import io
import json
from pathlib import Path
import shutil
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import public_testflight as beta
import public_release as pub


class PublicTestFlightTests(unittest.TestCase):
    def setUp(self):
        self.stack = ExitStack()
        self.guard = self.stack.enter_context(patch.object(pub, "require_line"))
        self.addCleanup(self.stack.close)
        self.root = Path(self.stack.enter_context(tempfile.TemporaryDirectory())).resolve()
        self.folder = self.root / "beta"
        self.team = "TEST123456"
        self.contact = dict(operator="示例团队", teamID=self.team, supportEmail="inbox@demo.cn")
        self.metadata = self.root / "metadata.json"
        self.metadata.write_text(json.dumps(self.contact))
        self.stack.enter_context(patch("cloud_project.paid_team", return_value=self.team))
        self.build = self.stack.enter_context(patch.object(pub, "run_build"))
        self.remote = self.stack.enter_context(patch.object(beta, "build_opener"))

    def run_step(self, action):
        opts = [action, "--metadata", str(self.metadata)]
        if action != "check":
            opts += ["--package", str(self.folder)]
        with patch("builtins.print"):
            beta.main(opts)

    def test_separate_tracks_and_new_output_only(self):
        with patch("sys.stderr", io.StringIO()), self.assertRaises(SystemExit):
            beta.main(["check"])
        with self.assertRaises(SystemExit):
            pub.validate_contact(self.contact, pub.settings())
        for invalid in ({"teamID": "OTHER12345"}, {"filingNotApplicableConfirmed": True}):
            self.metadata.write_text(json.dumps({**self.contact, **invalid}))
            with self.assertRaises(SystemExit):
                self.run_step("archive")
        self.metadata.write_text(json.dumps(self.contact))
        for path in (pub.ROOT / "tmp-unauthorized", self.root):
            self.folder = path
            with self.assertRaises(SystemExit):
                self.run_step("archive")
        self.build.assert_not_called()
        self.remote.assert_not_called()

    def test_cross_branch_protection(self):
        self.guard.side_effect = SystemExit("wrong branch")
        for action in ("archive", "export", "upload"):
            with self.subTest(action=action), self.assertRaises(SystemExit):
                self.run_step(action)
            self.guard.assert_called_with("beta/testflight")
        self.build.assert_not_called()
        self.remote.assert_not_called()

    def test_check_is_temporary_and_unsigned(self):
        with patch.object(pub, "verify_mobile") as verified:
            self.run_step("check")
            self.assertEqual(verified.call_args.args[2], self.contact)
        command, work = self.build.call_args.args
        self.assertIn("CODE_SIGNING_ALLOWED=NO", command)
        self.assertNotIn("-allowProvisioningUpdates", command)
        self.assertEqual(self.build.call_count, 1)
        self.assertFalse(work.exists())
        self.assertFalse(self.folder.exists())
        self.remote.assert_not_called()

    def test_embedded_layout_and_certificate_team(self):
        apps = self.root / "Applications"
        phone = apps / "Phone.app"
        watch = phone / "Watch/Watch.app"
        bundles = {"": phone, ".watchkitapp": watch, ".watchkitapp.widgets": watch / "PlugIns/Watch.appex",
                   ".today": phone / "PlugIns/Today.appex", ".share": phone / "PlugIns/Share.appex"}
        for suffix, path in bundles.items():
            path.mkdir(parents=True)
            pub.write(path / "Info.plist", dict(CFBundleIdentifier=pub.PHONE + suffix, CFBundleExecutable="Product"))
        with patch.object(beta.subprocess, "run") as sign, patch.object(
                beta.subprocess, "check_output", return_value="UUID: 0E996738-2A35-4ACE-8D56-B64E162281DF (arm64) Product"):
            self.assertEqual(len(beta.products(apps, self.team)), 5)
            self.assertTrue(all(self.team in cmd.args[0][3] for cmd in sign.call_args_list))
            shutil.move(watch / "PlugIns/Watch.appex", phone / "PlugIns/Watch.appex")
            with self.assertRaises(SystemExit):
                beta.products(apps, self.team)

    def prepare(self):
        self.archive = self.stack.enter_context(patch.object(beta, "validate_archive", return_value={"uuid": 1}))
        self.verify = self.stack.enter_context(patch.object(pub, "verify_export"))
        self.products = self.stack.enter_context(patch.object(beta, "products", return_value={"uuid": 1}))
        self.pages = self.stack.enter_context(patch.object(beta, "check_pages"))
        self.calls = []

        def xcode(cmd, work):
            self.assertIn("-allowProvisioningUpdates", cmd)
            archive = cmd[cmd.index("-archivePath") + 1]
            if cmd[-1] == "archive":
                self.assertIn("BRACKET_PUBLIC_TEAM=" + self.team, cmd)
                archive.mkdir()
                (archive / "sample").write_text("archive")
                self.calls.append("archive")
            else:
                self.assertEqual((archive / "sample").read_text(), "archive")
                opts = pub.read(cmd[cmd.index("-exportOptionsPlist") + 1])
                self.assertEqual(opts, {**pub.distribution_options(self.team), "destination": opts["destination"]})
                self.assertFalse(opts["testFlightInternalTestingOnly"])
                self.calls.append(opts["destination"])
                if opts["destination"] == "export":
                    output = cmd[cmd.index("-exportPath") + 1]
                    output.mkdir()
                    (output / "sample.ipa").write_bytes(b"export")

        self.build.side_effect = xcode
        self.run_step("archive")
        self.run_step("export")
        self.assertEqual(self.calls, ["archive", "export"])
        self.pages.assert_not_called()

    def test_only_explicit_upload_uses_verified_export(self):
        self.prepare()
        self.run_step("upload")
        self.assertEqual(self.calls, ["archive", "export", "upload"])
        self.assertEqual(self.verify.call_count, 2)
        self.pages.assert_called_once_with(self.contact)
        self.assertEqual(self.archive.call_count, 3)
        with self.assertRaises(SystemExit):
            self.run_step("export")

    def test_no_upload_after_tamper(self):
        self.prepare()
        for item in ["Release.xcarchive/sample", "Export/sample.ipa", "ExportReceipt.plist"]:
            path = self.folder / item
            before = path.read_bytes()
            if item.endswith(".plist"):
                pub.write(path, {**pub.read(path), "archive": "wrong"})
            else:
                path.write_bytes(b"changed")
            with self.subTest(item=item), self.assertRaises(SystemExit):
                self.run_step("upload")
            path.write_bytes(before)
        (self.folder / "Export/link").symlink_to(self.metadata)
        with self.assertRaises(SystemExit):
            self.run_step("upload")
        self.pages.assert_not_called()
        self.assertEqual(self.calls, ["archive", "export"])

    def test_no_upload_after_failed_validation_or_wrong_uuid(self):
        self.prepare()
        self.products.return_value = {"uuid": 2}
        with self.assertRaises(SystemExit):
            self.run_step("upload")
        self.pages.assert_not_called()
        self.verify.side_effect = SystemExit("invalid distribution profile")
        with self.assertRaises(SystemExit):
            self.run_step("upload")
        self.assertEqual(self.calls, ["archive", "export"])

    def test_upload_needs_public_pages(self):
        with self.assertRaises(SystemExit):
            beta.check_pages(self.contact)
        self.remote.assert_not_called()
        contact = {**self.contact, "privacyURL": "https://demo.cn/privacy", "supportURL": "https://demo.cn/help"}

        def page(html):
            response = io.BytesIO(html.encode())
            response.status = 200
            response.headers = Message()
            response.headers["Content-Type"] = "text/html"
            return response
        site = self.remote.return_value
        site.open.side_effect = [page("登录"), OSError("offline")]
        for _ in range(2):
            with self.assertRaises(SystemExit):
                beta.check_pages(contact)
        site.open.side_effect = [page("括号清单 隐私说明"), page("括号清单 支持 inbox@demo.cn")]
        beta.check_pages(contact)


if __name__ == "__main__":
    unittest.main()

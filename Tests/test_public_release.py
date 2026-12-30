"""No Apple account or internet access. Exercise the release checks against staged files."""
from datetime import datetime, timedelta, timezone
import hashlib
import json
from pathlib import Path
import stat
import zipfile
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import public_release as pub
import release_git
import testflight


class PublicReleaseTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        tmp = tempfile.TemporaryDirectory(prefix="bracket-public-tests-")
        cls.addClassCleanup(tmp.cleanup)
        cls.root = Path(tmp.name)
        cls.ios = cls.root / "iOS"
        cls.config = pub.settings()
        originals = {p: p.read_bytes() for p in (pub.ROOT / pub.PROJECT / "project.pbxproj",
                      pub.ROOT / "macOS/Info.plist", pub.ROOT / "iOS/AppVersion.xcconfig",
                      pub.ROOT / "iOS/Phone.entitlements", pub.ROOT / "iOS/GestureShortcuts.plist",
                      pub.ROOT / "iOS/BracketModular.watchface")}
        pub.stage(cls.root)
        pub.prepare_plists(cls.root, cls.config, None)
        pub.prepare_project(cls.root, cls.config)
        pub.validate_project(cls.root)
        for path, data in originals.items():
            if path.read_bytes() != data:
                raise AssertionError("staging touched the original project")

    def test_refuse_other_release_lines(self):
        for branch in ("main", "beta/testflight", ""):
            with patch.object(pub.subprocess, "check_output", return_value=branch), self.assertRaises(SystemExit):
                pub.require_line("release/1.0")
        with patch.object(pub.subprocess, "check_output", return_value="release/1.0"):
            pub.require_line("release/1.0")
            with self.assertRaises(SystemExit):
                pub.require_line("beta/testflight")

    def test_channel(self):
        self.assertEqual(self.config["Territories"], ["USA"])
        self.assertEqual(self.config["Price"], "Free")
        self.assertEqual(self.config["DeveloperType"], "Individual")
        self.assertIs(self.config["ExternalAI"], True)
        self.assertNotEqual(pub.PHONE, testflight.APP)
        self.assertEqual({suffix for suffix, _ in pub.TARGETS.values()}, testflight.SUFFIXES)
        self.assertFalse(any((self.ios / name).exists() for name in pub.EXCLUDED))
        self.assertEqual(pub.read(self.ios / "Watch-Info.plist")["WatchFaceAccessGroup"],
                         "$(AppIdentifierPrefix)" + pub.FACE)
        watch_info = pub.read(self.ios / "Watch-Info.plist")
        self.assertNotIn("WKBackgroundModes", watch_info)
        self.assertEqual(watch_info["UIBackgroundModes"], ["audio"])
        info = pub.read(self.root / "macOS/Info.plist")
        self.assertEqual(info["CFBundleIdentifier"], pub.MAC)
        self.assertNotIn("SuishouFeishuPresetChatID", info)

    def test_separate_beta_and_store_metadata(self):
        beta = dict(teamID="T" * 10, operator="示例", supportEmail="review@demo.cn",
                    privacyURL="https://demo.cn/privacy", supportURL="https://demo.cn/support")
        with tempfile.TemporaryDirectory() as tmp, patch("cloud_project.paid_team", return_value=beta["teamID"]):
            path = Path(tmp) / "test.json"
            path.write_text(json.dumps(beta))
            self.assertEqual(pub.beta_metadata(path), beta)
            with self.assertRaises(SystemExit):
                pub.validate_contact(beta, self.config)
            for change in ({"filingNotApplicableConfirmed": True}, {"apiKey": "test"}, {"teamID": "B"*10},
                           {"supportEmail": "invalid"}, {"privacyURL": "http://demo.cn/"},
                           {"supportURL": "https://demo.cn/?token=secret"}):
                path.write_text(json.dumps({**beta, **change}))
                with self.subTest(change=change), self.assertRaises(SystemExit):
                    pub.beta_metadata(path)
        info = pub.read(self.root / "macOS/Info.plist")
        pub.public_info(info, self.config, beta)
        pub.validate_info(info, "Mac", self.config, beta)
        self.assertNotIn("BracketFiling", info)
        with self.assertRaises(SystemExit):
            pub.validate_info(info, "Mac", self.config, None)

    def test_public_config_rejects_credentials_and_unplanned_storefronts(self):
        for change in ({"apiKey": "unused"}, {"Territories": []}, {"Territories": ["CHN"]},
                       {"Territories": ["CHN", "USA"]}, {"ExternalAI": "true"}):
            with self.subTest(change=change), patch.object(pub, "read", return_value={**self.config, **change}), \
                 self.assertRaises(SystemExit):
                pub.settings()

    def test_byok_only_in_public_phone_and_mac(self):
        for label, path in [("Phone", "iOS/Phone-Info.plist"), ("Mac", "macOS/Info.plist")]:
            with self.subTest(label=label):
                self.assertNotIn("BracketExternalAI", pub.read(pub.ROOT / path))
                info = pub.read(self.root / path)
                self.assertIs(info["BracketExternalAI"], True)
                with self.assertRaises(SystemExit):
                    pub.validate_ai_scope({**info, "BracketExternalAI": False}, label, self.config)
        for label in ("Watch", "WatchWidget", "Today", "Share"):
            with self.subTest(label=label):
                info = pub.read(self.ios / (label + "-Info.plist"))
                self.assertNotIn("BracketExternalAI", info)
                with self.assertRaises(SystemExit):
                    pub.validate_ai_scope({**info, "BracketExternalAI": True}, label, self.config)

    def test_personal_entitlements_are_refused(self):
        private = pub.read(pub.ROOT / "iOS/Phone.entitlements")
        staged = pub.read(self.ios / "Phone.entitlements")
        for key in ["com.apple.security.application-groups", "com.apple.developer.icloud-container-identifiers",
                    "aps-environment", "com.apple.developer.icloud-container-environment"]:
            with self.subTest(key=key), self.assertRaises(SystemExit):
                pub.validate_entitlements({**staged, key: private[key]}, "Phone", pub.PHONE, "")
        with self.assertRaises(SystemExit):
            pub.validate_entitlements({"keychain-access-groups": ["personal"]}, "Watch", pub.PHONE, "")
        with self.assertRaises(SystemExit):
            pub.validate_entitlements({"com.apple.security.application-groups": [pub.CAPTURE]}, "Today", pub.PHONE, "")

    def test_signed_entitlements(self):
        prefix, team = "UNIT.", "UNIT"
        ent = {**pub.read(self.ios / "Phone.entitlements"), "application-identifier": prefix + pub.PHONE,
               "com.apple.developer.team-identifier": team}
        pub.validate_entitlements(ent, "Phone", pub.PHONE, prefix, team)
        for field, value in {"get-task-allow": True, "application-identifier": prefix + testflight.APP,
                             "com.apple.developer.team-identifier": "OTHER"}.items():
            with self.subTest(field=field), self.assertRaises(SystemExit):
                pub.validate_entitlements({**ent, field: value}, "Phone", pub.PHONE, prefix, team)

    def test_no_wrong_version_or_personal_url(self):
        info = pub.read(self.root / "macOS/Info.plist")
        pub.validate_info(info, "Mac", self.config, None)
        for change in [{"CFBundleShortVersionString": "0.3.0"}, {"CFBundleURLTypes": [{"CFBundleURLSchemes": ["nowdot"]}]},
                       {"NSMicrophoneUsageDescription": ""}, {"BracketExternalAI": False}]:
            with self.subTest(change=change), self.assertRaises(SystemExit):
                pub.validate_info({**info, **change}, "Mac", self.config, None)

    def test_mac_icon_with_implicit_extension(self):
        with tempfile.TemporaryDirectory() as tmp:
            resources = Path(tmp)
            artwork = (pub.ROOT / "macOS/AppIcon.icns").read_bytes()
            icon = resources / ("AppIcon-" + hashlib.sha256(artwork).hexdigest()[:12] + ".icns")
            info = {"CFBundleIconFile": icon.stem}
            with self.assertRaises(SystemExit):
                pub.verify_mac_icon(resources, info)
            icon.write_bytes(artwork)
            pub.verify_mac_icon(resources, info)
            pub.verify_mac_icon(resources, {"CFBundleIconFile": icon.name})
            with self.assertRaises(SystemExit):
                pub.verify_mac_icon(resources, {"CFBundleIconFile": "AppIcon-old"})
            icon.write_bytes(b"wrong")
            with self.assertRaises(SystemExit):
                pub.verify_mac_icon(resources, info)

    def test_extensions_have_individual_manifests(self):
        for label in ("Watch", "WatchWidget", "Today", "Share"):
            with self.subTest(label=label), self.assertRaises(SystemExit):
                pub.validate_privacy(self.ios / "Privacy/Phone/PrivacyInfo.xcprivacy", label)

    def test_internal_options_never_used(self):
        opts = pub.distribution_options("UNIT")
        self.assertEqual(opts["destination"], "export")
        self.assertFalse(opts["testFlightInternalTestingOnly"])
        self.assertFalse(opts["manageAppVersionAndBuildNumber"])
        self.assertEqual(opts["method"], "app-store-connect")
        with patch.object(pub.subprocess, "run") as call, patch.dict(pub.os.environ, {}, clear=True):
            with self.assertRaises(SystemExit):
                pub.deliver("local.ipa", upload=True)
            call.assert_not_called()

    def test_archive_requires_real_metadata(self):
        for args in (["export"], ["validate"], ["upload"]):
            with self.subTest(mode=args), patch.object(sys, "argv", ["pub"] + args), \
                 patch("builtins.print"), patch.object(pub.subprocess, "run") as run:
                with self.assertRaises(SystemExit):
                    pub.main()
                run.assert_not_called()

    def metadata(self):
        return dict(operator="测试主体", teamID="T" * 10,
                    privacyURL="https://policy.demo.cn/policy", supportURL="https://support.demo.cn/help",
                    externalAIReviewed=True)

    def test_privacy_link_and_external_ai_gates(self):
        contact = self.metadata()
        self.assertEqual(pub.validate_contact(contact, self.config), contact)
        for url in ("", "http://localhost/", "https://example.org/policy", "https://user@somehost.cn/page",
                    "https://127.0.0.1/", "https://example.com./help", "https://demo.cn/?access=private"):
            with self.subTest(url=url), self.assertRaises(SystemExit):
                pub.validate_contact({**contact, "privacyURL": url}, self.config)
        del contact["externalAIReviewed"]
        for change in ({}, {"externalAIReviewed": False}, {"externalAIReviewed": "true"}):
            with self.subTest(change=change), self.assertRaises(SystemExit):
                pub.validate_contact({**contact, **change}, self.config)
        pub.validate_contact(contact, {**self.config, "ExternalAI": False})

    def test_filing_decision_and_disclosure(self):
        contact = self.metadata()
        for change in [{"teamID": "test"}, {"filing": "待确认"}, {"filing": ""}, {"filingNotApplicableConfirmed": True},
                       {"extra": "private"}]:
            with self.subTest(change=change), self.assertRaises(SystemExit):
                pub.validate_contact({**contact, **change}, self.config)
        info = {}
        pub.public_info(info, self.config, contact)
        self.assertNotIn("BracketFiling", info)
        self.assertNotIn("BracketBeta", info)
        self.assertNotIn(contact["teamID"], str(info))
        for change in [{"filing": "测ICP备00000000号-1A"}, {"supportURL": contact["privacyURL"]},
                       {"privacyURL": "https://service.org/beta-privacy.md"}]:
            with self.subTest(change=change), self.assertRaises(SystemExit):
                pub.validate_contact({**contact, **change}, self.config)
        with self.assertRaises(SystemExit):
            pub.validate_contact(contact, {**self.config, "Territories": ["CHN"]})

    def test_valid_distribution_profile_required(self):
        team = "TEST"
        ent = {"application-identifier": team + "." + pub.PHONE, "beta-reports-active": True}
        now = datetime.now(timezone.utc)
        profile = {"Entitlements": ent, "TeamIdentifier": [team], "ExpirationDate": now + timedelta(days=1),
                   "ApplicationIdentifierPrefix": [team]}
        self.assertEqual(pub.profile_prefix(profile, pub.PHONE, team, "Phone"), team + ".")
        for override in [{"TeamIdentifier": ["OTHER"]}, {"Entitlements": {**ent, "get-task-allow": True}},
                         {"ExpirationDate": now - timedelta(seconds=10)}, {"ProvisionedDevices": ["Test"]},
                         {"ProvisionsAllDevices": True}, {"Entitlements": {**ent, "beta-reports-active": False}}]:
            with self.subTest(fields=list(override)), self.assertRaises(SystemExit):
                pub.profile_prefix({**profile, **override}, pub.PHONE, team, "Phone")
        with self.assertRaises(SystemExit):
            pub.profile_prefix(profile, testflight.APP, team, "Phone")

    def test_ipa_before_extraction(self):
        with tempfile.TemporaryDirectory() as tmp:
            file = Path(tmp) / "fixture.ipa"
            for path in ["/unexpected", "../outside", "Payload/symlink", "Payload/Product.app/Info.plist"]:
                with zipfile.ZipFile(file, "w") as z:
                    entry = zipfile.ZipInfo(path)
                    if path.endswith("symlink"):
                        entry.external_attr = stat.S_IFLNK << 16
                    z.writestr(entry, "fixture")
                if path.endswith("plist"):
                    pub.check_ipa_paths(file)
                else:
                    with self.subTest(path=path), self.assertRaises(SystemExit):
                        pub.check_ipa_paths(file)

    def test_no_upload_after_failed_validation(self):
        auth = {"BRACKET_ASC_KEY_ID": "A" * 10, "BRACKET_ASC_ISSUER_ID": "00000000-0000-0000-0000-000000000000"}
        with patch.dict(pub.os.environ, auth), patch.object(pub.subprocess, "run") as run:
            pub.deliver("fixture.ipa", upload=False)
            self.assertEqual(run.call_count, 1)
            self.assertIn("--validate-app", run.call_args.args[0])
            run.reset_mock()
            run.side_effect = pub.subprocess.CalledProcessError(1, "mock")
            with self.assertRaises(pub.subprocess.CalledProcessError):
                pub.deliver("fixture.ipa", upload=True)
            self.assertEqual(run.call_count, 1)
            self.assertNotIn("--upload-package", run.call_args.args[0])

    def test_release_allowlist(self):
        for path in pub.EXTRA:
            self.assertTrue(release_git.allowed(str(path)), str(path))
        for path in ("macOS/local.xcprivacy", "iOS/Privacy/Test/PrivacyInfo.xcprivacy", "iOS/Contact.json",
                     "iOS/Other/PrivacyInfo.xcprivacy", "macOS/Public.app/PrivacyInfo.xcprivacy"):
            self.assertFalse(release_git.allowed(path), path)


if __name__ == "__main__":
    unittest.main()

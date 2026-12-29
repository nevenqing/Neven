"""Public Mac beta checks without credentials, disk mounts, network or installed apps."""
from datetime import datetime, timedelta
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
from uuid import uuid4

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import public_mac_beta as beta


TEAM = "T" * 10
CERT = b"synthetic certificate"
IDENTITY = hashlib.sha1(CERT).hexdigest().upper()


class MacBetaTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="bracket-mac-beta-test-")
        self.addCleanup(temp.cleanup)
        self.directory = Path(temp.name)
        self.profile = dict(
            Platform=["OSX"], TeamIdentifier=[TEAM], ApplicationIdentifierPrefix=[TEAM],
            ExpirationDate=datetime.now() + timedelta(days=1), ProvisionsAllDevices=True,
            DeveloperCertificates=[CERT],
            Entitlements={beta.APPLICATION_ID: TEAM + "." + beta.MAC, beta.TEAM_ID: TEAM,
                          "com.apple.developer.icloud-container-identifiers": [beta.pub.CLOUD],
                          "com.apple.developer.icloud-services": ["*"],
                          "com.apple.developer.icloud-container-environment": ["Production"]})

    def test_requested_cloudkit_access_stays_scoped_even_for_wildcard_grant(self):
        ent = beta.profile_entitlements(self.profile, TEAM, IDENTITY)
        self.assertEqual(ent["com.apple.developer.icloud-services"], ["CloudKit"])
        self.assertEqual(ent["com.apple.developer.icloud-container-environment"], "Production")
        self.assertEqual(ent["com.apple.developer.icloud-container-identifiers"], [beta.pub.CLOUD])
        self.assertNotIn("com.apple.security.get-task-allow", ent)

    def test_invalid_profiles_never_reach_signing(self):
        for change in (dict(TeamIdentifier=["X" * 10]), dict(DeveloperCertificates=[b"other"]),
                       dict(ProvisionedDevices=["fake"]), dict(Platform=["iOS"]),
                       dict(ProvisionsAllDevices=False), dict(ExpirationDate=datetime(2000, 1, 1))):
            with self.subTest(change=change), self.assertRaises(SystemExit):
                beta.profile_entitlements({**self.profile, **change}, TEAM, IDENTITY)
        for key, value in ((beta.APPLICATION_ID, TEAM + ".com.neven.suishouinbox"),
                           ("com.apple.developer.icloud-container-identifiers", ["iCloud.com.neven.dotlist"]),
                           ("com.apple.developer.icloud-container-environment", ["Development"]),
                           ("com.apple.developer.icloud-services", ["CloudDocuments"]),
                           ("com.apple.security.get-task-allow", True)):
            with self.subTest(key=key), self.assertRaises(SystemExit):
                beta.profile_entitlements({**self.profile, "Entitlements": {**self.profile["Entitlements"], key: value}},
                                          TEAM, IDENTITY)

    def pending(self):
        dmg = self.directory / "pending.dmg"
        dmg.write_bytes(b"synthetic mac beta")
        beta.pub.write(self.directory / "Pending.plist", {"identity": IDENTITY, "digest": beta.digest(dmg)})
        return dmg

    def run_notary(self):
        with patch("builtins.print"):
            beta.notarize(self.directory, self.directory / "release.dmg", {}, {}, "fixture")

    def test_beta_contact_and_app_info_do_not_claim_a_filing(self):
        metadata = self.directory / "beta.json"
        metadata.write_text(json.dumps(dict(teamID=TEAM, operator="内测", supportEmail="beta@example.net")))
        with patch("cloud_project.paid_team", return_value=TEAM):
            contact = beta.pub.beta_metadata(metadata)
        config = beta.pub.settings()
        # Copy only the Info and entitlement files consumed by the staging helper.
        for path in [*beta.ROOT.glob("iOS/*-Info.plist"), *beta.ROOT.glob("iOS/*.entitlements"),
                     beta.ROOT / "macOS/Info.plist"]:
            copy = self.directory / path.relative_to(beta.ROOT)
            copy.parent.mkdir(exist_ok=True)
            copy.write_bytes(path.read_bytes())
        beta.pub.prepare_plists(self.directory, config, contact)
        info = beta.pub.read(self.directory / "macOS/Info.plist")
        beta.pub.validate_info(info, "Mac", config, contact)
        self.assertEqual(info["CFBundleIdentifier"], beta.MAC)
        self.assertTrue(info["BracketBeta"])
        self.assertNotIn("BracketFiling", info)

    @patch.object(beta.subprocess, "check_output")
    @patch.object(beta, "verify_image")
    def test_untrusted_candidate_never_uploaded(self, verify, tool):
        pending = self.pending()
        pending.write_bytes(b"different")
        with self.assertRaises(SystemExit):
            self.run_notary()
        verify.assert_not_called()
        self.pending()
        verify.side_effect = SystemExit("wrong signature")
        with self.assertRaises(SystemExit):
            self.run_notary()
        tool.assert_not_called()

    @patch.object(beta.subprocess, "run")
    @patch.object(beta.subprocess, "check_output")
    @patch.object(beta, "verify_image")
    def test_timeout_resumes_and_only_validated_image_can_be_shared(self, verify, tool, staple):
        pending = self.pending()
        final = self.directory / "release.dmg"
        submission = str(uuid4())
        tool.side_effect = [json.dumps({"id": submission}), subprocess.CalledProcessError(1, "wait"),
                            json.dumps({"status": "Invalid"}), json.dumps({"status": "Accepted"}),
                            json.dumps({"status": "Accepted"})]
        with self.assertRaises(subprocess.CalledProcessError):
            self.run_notary()
        with self.assertRaises(SystemExit):
            self.run_notary()
        staple.assert_not_called()
        verify.side_effect = [None, SystemExit("Gatekeeper failed")]
        with self.assertRaises(SystemExit):
            self.run_notary()
        self.assertTrue(pending.exists())
        self.assertFalse(final.exists())
        self.assertFalse((self.directory / "Notarized.plist").exists())
        verify.side_effect = None
        self.run_notary()
        self.assertTrue(final.exists())
        self.assertFalse(pending.exists())
        self.assertEqual([c.args[0][2] for c in tool.call_args_list], ["submit", "wait", "wait", "wait", "wait"])
        self.assertTrue(verify.call_args.kwargs["notarized"])
        state = beta.pub.read(self.directory / "Notarized.plist")
        self.assertEqual(state["submission"], submission)
        self.assertEqual(state["digest"], beta.digest(final))

    @patch.object(beta, "build")
    def test_check_uses_temporary_directory_only(self, build):
        with patch.object(sys, "argv", ["public_mac_beta.py", "check"]):
            beta.main()
        self.assertFalse(build.call_args.args[0].exists())
        for flags in (["check", "--package", str(self.directory)], ["package"], ["notarize"], ["verify"]):
            with self.subTest(flags=flags), patch.object(sys, "argv", ["public_mac_beta.py", *flags]), \
                    self.assertRaises(SystemExit):
                beta.main()
        build.assert_called_once()


if __name__ == "__main__":
    unittest.main()

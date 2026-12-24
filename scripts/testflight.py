"""Build an isolated internal beta from committed sources, never install over personal builds."""
import argparse
import os
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
OLD = "com.neven.suishouinbox.ios"
APP = "com.neven.dotlist.mobile"
SUFFIXES = {"", ".share", ".today", ".watchkitapp", ".watchkitapp.widgets"}


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def stage(tmp):
    # Only tracked project files; no local data, private settings or build products.
    paths = subprocess.check_output(["git", "ls-files", "-z", "Sources", "iOS", "ThirdParty", "macOS/MarkdownDocument.js"]).decode()
    for name in paths.split("\0"):
        if not name:
            continue
        src = ROOT / name
        require(not src.is_symlink(), "Unexpected symlink: " + name)
        dst = tmp / name
        dst.parent.mkdir(parents=True, exist_ok=True)
        data = src.read_bytes()
        if src.suffix in (".swift", ".plist", ".pbxproj", ".xcconfig", ".entitlements"):
            data = data.replace(OLD.encode(), APP.encode())
            data = data.replace(b"suishouji", b"dotlist-beta").replace(b"suishou-watch", b"dotlist-beta-watch")
        dst.write_bytes(data)


def verify(archive, team):
    apps = list((archive / "Products/Applications").glob("*.app"))
    require(len(apps) == 1, "Unexpected archive layout")
    phone = apps[0]
    versions, found = set(), set()
    for bundle in [phone, *phone.rglob("*.app"), *phone.rglob("*.appex")]:
        info = plistlib.loads((bundle / "Info.plist").read_bytes())
        ident = info["CFBundleIdentifier"]
        require(ident not in found, "Duplicate extension")
        found.add(ident)
        versions.add((info["CFBundleShortVersionString"], info["CFBundleVersion"]))
        if ident.endswith(".watchkitapp"):
            require(info["WKCompanionAppBundleIdentifier"] == APP, "Invalid Watch companion")
        if team:
            subprocess.run(["codesign", "--verify", "--strict", bundle], check=True)
            ent = plistlib.loads(subprocess.check_output(["codesign", "-d", "--entitlements", ":-", bundle]))
            require(ent.get("com.apple.developer.team-identifier") == team and
                    ent.get("application-identifier") == team + "." + ident, "Unexpected signing identity")
            groups = ["group." + APP + ".capture"] if ident in (APP, APP + ".share") else []
            require(ent.get("com.apple.security.application-groups", []) == groups, "Invalid App Group")
        print(ident)
    require(found == {APP + s for s in SUFFIXES} and len(versions) == 1, "Incomplete beta")
    print(versions)


def main():
    os.chdir(ROOT)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["check", "archive", "upload"])
    parser.add_argument("--team", default=os.getenv("DOT_TEAM_ID"))
    args = parser.parse_args()
    team = None if args.action == "check" else args.team
    if args.action != "check":
        require(re.fullmatch("[A-Z0-9]{10}", team or "") and team != "W8Y334TX5G", "Specify paid DOT_TEAM_ID")
        require(not subprocess.check_output(["git", "status", "--porcelain"]), "Commit or isolate pending changes first")
    with tempfile.TemporaryDirectory(prefix="dot-beta-") as directory:
        tmp = Path(directory)
        stage(tmp)
        archive = tmp / "Dot.xcarchive"
        signing = ["-allowProvisioningUpdates", "DEVELOPMENT_TEAM=" + team] if team else ["CODE_SIGNING_ALLOWED=NO"]
        subprocess.run(["xcodebuild", "-project", tmp / "iOS/SuishouJi.xcodeproj", "-scheme", "SuishouJi",
                        "-configuration", "Release", "-destination", "generic/platform=iOS",
                        "-derivedDataPath", tmp / "Derived", "-archivePath", archive, *signing, "archive"], check=True)
        verify(archive, team)
        if args.action == "upload":
            options = tmp / "ExportOptions.plist"
            options.write_bytes(plistlib.dumps(dict(method="app-store-connect", destination="upload",
                signingStyle="automatic", teamID=team, manageAppVersionAndBuildNumber=True,
                testFlightInternalTestingOnly=True, uploadSymbols=True)))
            subprocess.run(["xcodebuild", "-exportArchive", "-archivePath", archive,
                            "-exportPath", tmp / "export", "-exportOptionsPlist", options,
                            "-allowProvisioningUpdates"], check=True)


if __name__ == "__main__":
    main()

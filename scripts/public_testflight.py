"""Build and submit the public iPhone + Watch beta with the signed-in Xcode account.

Run from the project root. META and the new BETA directory must be outside the repo.
If the signed app lacks published URLs, re-archive with both URLs before uploading.

  python3 -B scripts/public_testflight.py check   --metadata "$META"
  python3 -B scripts/public_testflight.py archive --metadata "$META" --package "$BETA"
  python3 -B scripts/public_testflight.py export  --metadata "$META" --package "$BETA"
  python3 -B scripts/public_testflight.py upload  --metadata "$META" --package "$BETA"

Only upload delivers a build. No review submission, tester invitations or store release.
"""
import argparse
import hashlib
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
from urllib.request import HTTPRedirectHandler, build_opener

import public_release as pub
from public_release import require


ARCHIVE = "Release.xcarchive"
EXPORT = "Export"


def digest(directory):
    """Bind file names and contents, including the archive's symbols and nested apps."""
    require(directory.is_dir() and not directory.is_symlink(), "缺少内测文件夹或路径为链接")
    result = hashlib.sha256()
    for path in sorted(directory.rglob("*")):
        require(not path.is_symlink(), "内测产物不可包含符号链接")
        if path.is_dir():
            continue
        require(path.is_file(), "内测产物只允许普通文件")
        result.update(path.relative_to(directory).as_posix().encode() + b"\0")
        item = hashlib.sha256()
        with path.open("rb") as stream:
            for block in iter(lambda: stream.read(1024 * 1024), b""):
                item.update(block)
        result.update(item.digest())
    return result.hexdigest()


def products(applications, team):
    """Check the actual signing certificate, component layout and per-slice build UUIDs.

    Archive signing can be Apple Development. Xcode re-signs during export, so full
    distribution profile and production entitlement checks run on the exported IPA.
    """
    apps = list(applications.glob("*.app"))
    require(len(apps) == 1, "内测主程序不唯一")
    app = apps[0]
    expected = {pub.PHONE + suffix: label for suffix, label in pub.TARGETS.values()}
    result = {}
    for bundle in [app, *app.rglob("*.app"), *app.rglob("*.appex")]:
        info = pub.read(bundle / "Info.plist")
        ident = info["CFBundleIdentifier"]
        label = expected.get(ident)
        require(label and ident not in result, "内测组件身份异常")
        path = bundle.relative_to(app).parts
        layout = {"Phone": (), "Watch": ("Watch",), "WatchWidget": ("Watch", "PlugIns"),
                  "Share": ("PlugIns",), "Today": ("PlugIns",)}
        require(path[::2] == layout[label] and len(path) == 2 * len(layout[label]), f"{label} 嵌入位置错误")
        rule = f'anchor apple generic and identifier "{ident}" and certificate leaf[subject.OU] = "{team}"'
        subprocess.run(["codesign", "--verify", "--strict", "-R=" + rule, bundle], check=True)
        executable = info["CFBundleExecutable"]
        require(Path(executable).name == executable, "内测组件可执行文件路径异常")
        listing = subprocess.check_output(["xcrun", "dwarfdump", "--uuid", bundle / executable], text=True)
        ids = re.findall(r"^UUID: ([0-9A-Fa-f-]{36}) \(([^)]+)\)", listing, re.MULTILINE)
        require(ids, f"{label} 无法确认构建标识")
        result[ident] = sorted(ids)
    require(result.keys() == expected.keys(), "请确认归档包含手机、手表、表盘、分享和今日组件")
    return result


def validate_archive(archive, config, contact):
    properties = pub.read(archive / "Info.plist")["ApplicationProperties"]
    apps = archive / "Products/Applications"
    team = contact["teamID"]
    pub.verify_mobile(apps, config, contact)
    require(properties["CFBundleIdentifier"] == pub.PHONE and properties["Team"] == team and
            properties["CFBundleVersion"] == config["Build"] and
            properties["CFBundleShortVersionString"] == config["MarketingVersion"] and
            properties["ApplicationPath"] == "Applications/" + next(apps.glob("*.app")).name,
            "请核对内测归档的应用、团队和版本")
    return products(apps, team)


def create_archive(work, folder, config, contact):
    pub.stage(work)
    pub.prepare_plists(work, config, contact)
    pub.prepare_project(work, config)
    pub.validate_project(work)
    if folder is None:
        pub.build_mobile(work, config, contact)
        print("iPhone、Apple Watch 和扩展离线验收通过，未签名、安装或上传。")
        return
    archive = work / ARCHIVE
    pub.run_build(["xcodebuild", "-project", work / pub.PROJECT, "-scheme", pub.PHONE_NAME,
                   "-configuration", "Release", "-destination", "generic/platform=iOS", "-jobs", "2",
                   "-derivedDataPath", work / "Derived", "-archivePath", archive, "-allowProvisioningUpdates",
                   "BRACKET_PUBLIC_TEAM=" + contact["teamID"], "archive"], work)
    validate_archive(archive, config, contact)
    receipt = {"archive": digest(archive)}
    folder.mkdir(parents=True, mode=0o700)
    shutil.copytree(archive, folder / ARCHIVE, symlinks=True)
    pub.write(folder / "ArchiveReceipt.plist", receipt)
    print("已保留公开版签名归档，尚未导出或上传。", folder / ARCHIVE)


def xcode_export(work, archive, team, upload=False):
    options = pub.distribution_options(team)
    if upload:
        options["destination"] = "upload"
    plist = work / "Options.plist"
    pub.write(plist, options)
    output = work / ("Upload" if upload else EXPORT)
    pub.run_build(["xcodebuild", "-exportArchive", "-archivePath", archive, "-exportPath", output,
                   "-exportOptionsPlist", plist, "-allowProvisioningUpdates"], work)
    if not upload:
        shutil.copyfile(plist, output / "PublicExport.plist")
    return output


class DirectPage(HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


def check_pages(contact):
    """Only at upload, require both canonical, public HTTPS pages without a login."""
    require(contact.get("privacyURL") and contact.get("supportURL"),
            "上传前请发布隐私政策和支持页，并使用含两条网址的资料重新归档、导出。")
    pub.validate_urls(contact)
    opener = build_opener(DirectPage)
    for field, label in (("privacyURL", "隐私政策"), ("supportURL", "技术支持")):
        try:
            with opener.open(contact[field], timeout=15) as response:
                require(response.status == 200 and response.headers.get_content_type() == "text/html",
                        f"请核对{label}页是否可公开访问")
                page = response.read(2 * 1024 * 1024).decode("utf-8")
        except (OSError, UnicodeError) as exc:
            raise SystemExit(f"无法直接访问{label}页，请核对 HTTPS 网址和网页编码。") from exc
        require("括号清单" in page and ("隐私" in page if field == "privacyURL" else contact["supportEmail"] in page),
                f"{label}页未找到括号清单的相应说明或支持邮箱")


def snapshot(folder, name, work, receipt):
    """Use a private copy so the source directory cannot change during validation/upload."""
    source = folder / name
    target = work / name
    require(not source.is_symlink() and source.is_dir(), f"找不到 {name}，请先完成上一阶段")
    shutil.copytree(source, target, symlinks=True)
    require(digest(target) == receipt, f"{name} 已更改，请重新核查内测包")
    return target


def distribute(work, folder, config, contact, upload):
    team = contact["teamID"]
    receipt = pub.read(folder / "ArchiveReceipt.plist")
    archive = snapshot(folder, ARCHIVE, work, receipt["archive"])
    original = validate_archive(archive, config, contact)
    if upload:
        proof = pub.read(folder / "ExportReceipt.plist")
        require(proof["archive"] == receipt["archive"], "本地导出包与当前归档不匹配")
        output = snapshot(folder, EXPORT, work, proof["export"])
    else:
        require(not (folder / EXPORT).exists() and not (folder / "ExportReceipt.plist").exists(),
                "不会覆盖已有导出，请使用新的内测目录")
        output = xcode_export(work, archive, team)
    pub.verify_export(output, work, config, contact, team)
    require(products(work / "unpacked/Payload", team) == original, "组件构建标识与原归档不匹配")
    if upload:
        check_pages(contact)
        # Upload the same verified archive. Xcode handles the credentials and re-signs.
        xcode_export(work, archive, team, upload=True)
        print("已上传，仍需在 App Store Connect 确认处理结果。未提交审核或邀请测试员。")
    else:
        proof = {"archive": receipt["archive"], "export": digest(output)}
        shutil.copytree(output, folder / EXPORT, symlinks=True)
        pub.write(folder / "ExportReceipt.plist", proof)
        print("内测导出和签名验证通过，尚未上传。", folder / EXPORT)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("action", choices=("check", "archive", "export", "upload"))
    parser.add_argument("--metadata", type=Path, required=True, help="仓库外的内测资料 JSON")
    parser.add_argument("--package", type=Path, help="首次归档指定新目录，导出和上传沿用该目录")
    args = parser.parse_args(argv)
    require((args.package is None) == (args.action == "check"), "仅 check 不使用 --package")
    if args.action != "check":
        pub.require_line("beta/testflight")
    config, contact = pub.settings(), pub.beta_metadata(args.metadata)
    folder = None
    if args.package is not None:
        path = args.package.expanduser()
        folder = path.resolve()
        require(not path.is_symlink() and not folder.is_relative_to(pub.ROOT), "内测目录必须在仓库外，不能用链接")
        if args.action == "archive":
            require(not folder.exists(), "请使用全新内测目录")
        else:
            require(folder.is_dir(), "请先归档到内测目录")
    with tempfile.TemporaryDirectory(prefix="bracket-testflight-") as temp:
        if args.action in ("check", "archive"):
            create_archive(Path(temp), folder, config, contact)
        else:
            distribute(Path(temp), folder, config, contact, args.action == "upload")


if __name__ == "__main__":
    main()

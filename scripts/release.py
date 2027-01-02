#!/usr/bin/env python3
"""Neven release entry point. See docs/release.md."""
import argparse
import fcntl
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

import check_design
import check_icons
import release_git as pub
from release_devices import install_device
from release_store import (APPS, BUILD, LATEST, PENDING, digest, directory, inspect,
                           promote, receipt, seal, validate)

ROOT = Path(__file__).resolve().parents[1]
INSTALLED = ROOT.parent / "括号清单.app"
JOB = "publish.json"
STAMP = ".neven-mac-build.json"


def mac_script(script, *paths):
    subprocess.run(["zsh", f"scripts/{script}.zsh", *map(str, paths)], check=True,
                   env=dict(os.environ, NEVEN_RELEASE_ACTIVE="1"))


def prepare_mac(output):
    # Bind the historical two-command workflow to the exact tree it built.
    if any(output.is_relative_to(p.resolve()) for p in (LATEST, PENDING)) or output == ROOT.parent:
        raise RuntimeError("请在独立构建目录编译，不可直接覆盖已发布的应用")
    app = output / APPS["mac"]
    directory(app)
    tree = pub.snapshot()
    mac_script("build-macos", output)
    if pub.snapshot() != tree:
        raise RuntimeError("编译期间代码发生变化，请重新构建")
    stamp = output / STAMP
    if stamp.is_symlink():
        raise RuntimeError("签名记录不可为链接")
    stamp.write_text(json.dumps({"tree": tree, "digest": digest(app)}))


def build(work, platforms):
    if "mac" in platforms:
        mac_script("build-macos", work / "Mac")
    if set(platforms) & {"iphone", "watch"}:
        from cloud_project import paid_team, verify_mobile
        team = paid_team()
        # One phone build also generates the matching watch companion and both dSYMs.
        subprocess.run([
            "xcodebuild", "-project", "iOS/SuishouJi.xcodeproj", "-scheme", "SuishouJi",
            "-configuration", "Release", "-destination", "generic/platform=iOS",
            "-derivedDataPath", str(work / "Device"), "-jobs", "2",
            "COMPILER_INDEX_STORE_ENABLE=NO", "-allowProvisioningUpdates",
            "DEVELOPMENT_TEAM=" + team, "build"
        ], check=True)
    products = work / "Device/Build/Products"
    if set(platforms) & {"iphone", "watch"}:
        verify_mobile(products / "Release-iphoneos" / APPS["iphone"], team)
        check_icons.check_mobile_build(products / "Release-iphoneos" / APPS["iphone"])
    paths = {"mac": work / "Mac", "iphone": products / "Release-iphoneos",
             "watch": products / "Release-watchos"}
    for key in platforms:
        slot = work / "new" / key
        if key == "mac":
            slot.mkdir()
            (paths[key] / APPS[key]).rename(slot / APPS[key])
        else:
            paths[key].rename(slot)


def upload_beta(team):
    subprocess.run([sys.executable, "scripts/testflight.py", "upload", "--team", team], check=True)


def update_platforms(requested):
    platforms = list(dict.fromkeys(requested))
    if "watch" in platforms:
        # Keep the phone's bundled companion current even on a Watch retry.
        platforms = [p for p in platforms if p not in ("iphone", "watch")]
        platforms.extend(["iphone", "watch"])
    return platforms


def verify_watch_pair(new, verified):
    phone, watch = verified["iphone"], verified["watch"]
    if any(phone[k] != watch[k] for k in ("version", "build")):
        raise RuntimeError("iPhone 和 Apple Watch 的版本或构建号不一致，已停止更新")
    embedded = new / "iphone" / APPS["iphone"] / "Watch" / APPS["watch"]
    standalone = new / "watch" / APPS["watch"]
    # Include the watch face extension and assets, even for same-version rebuilds.
    if not embedded.is_dir() or digest(embedded) != digest(standalone):
        raise RuntimeError("iPhone 内嵌的手表包与独立手表包不一致，已停止更新")


def finish():
    directory(PENDING)
    file = PENDING / JOB
    if file.is_symlink() or not file.is_file():
        raise RuntimeError("没有可识别的待推送任务")
    job = json.loads(file.read_text())
    if not all(key in APPS for key in job["platforms"]):
        raise RuntimeError("待处理平台不正确")
    pub.push(job["base"], job["head"])
    for platform in job["platforms"]:
        promote(platform, job["head"])
    file.unlink()
    PENDING.rmdir()
    team = os.environ.get("DOT_TESTFLIGHT_TEAM")
    if team and job.get("internal_beta"):
        if pub.git("rev-parse", "HEAD") != job["head"]:
            raise RuntimeError("源码已变更，未上传内测包")
        try:
            upload_beta(team)
        except subprocess.CalledProcessError as exc:
            raise RuntimeError("GitHub 和本地发布已完成，TestFlight 未确认。先检查后台，避免重复上传。") from exc


def release(args):
    if args.command == "prepare-mac":
        prepare_mac(args.output)
        return
    if args.command == "retry":
        finish()
        return
    if PENDING.exists():
        if args.command == "check":
            raise RuntimeError("上次发布尚未完成，可执行 python3 scripts/release.py retry")
        print("先完成上次推送，不重复安装")
        finish()
    base = pub.git("rev-parse", "HEAD")
    if base != pub.git("rev-parse", "origin/main"):
        raise RuntimeError("本地已有其他提交或远端跟踪分支发生变化，请先核对")
    check_icons.check()
    check_design.check()
    tree = pub.snapshot()
    actual = set(pub.git("diff", "--name-only", "--no-renames", "-z", base, tree).split("\0")) - {""}
    # Pin the entire reviewed delta before building. Subsequent snapshots
    # must still match this exact tree, including all files and contents.
    if getattr(args, "only", None) is not None:
        if not actual or actual != set(args.only):
            raise RuntimeError("发布清单与实际改动不一致，未构建或推送，请重新核对")
    if args.command == "check":
        for key in APPS:
            slot = LATEST / key
            if slot.exists():
                data = receipt(slot, key)
                inspect(key, slot / APPS[key], retained=True)
                print(f"{key}: {data['version']} ({data['build']}) · {data['commit'][:12]}")
        print(f"待发布源码树 {tree[:12]}")
        return

    if check_icons.needs_render(actual):
        subprocess.run(["zsh", "scripts/test-icons.zsh"], check=True)

    try:
        remote = pub.remote_head()
    except subprocess.CalledProcessError:
        # A transient outage must not prevent a local update. finish() still
        # requires an exact match before replacing any retained build.
        print("暂时无法连接 GitHub，将在本地验证完成后重试。", file=sys.stderr)
        remote = None
    if remote and remote != base:
        raise RuntimeError("远端 main 已更新，请先核对远端改动再发布")
    mac_only = args.command == "from-mac"
    platforms = ["mac"] if mac_only else update_platforms(args.platforms)
    if "watch" in platforms:
        print("Apple Watch 与 iPhone 同批构建。" + ("" if args.build_only else "先安装并核实 iPhone，再更新手表。"))
    failures = []
    with tempfile.TemporaryDirectory(prefix=".neven-work-", dir=BUILD) as temp:
        work = Path(temp)
        new = work / "new"
        new.mkdir()
        if mac_only:
            if args.installed.resolve() != INSTALLED.resolve():
                raise RuntimeError("Mac 安装目标与本地项目配置不符")
            stamp = args.app.parent / STAMP
            if (not stamp.is_file() or stamp.is_symlink() or
                    json.loads(stamp.read_text()) != {"tree": tree, "digest": digest(args.app)}):
                raise RuntimeError("安装包与当前代码不匹配，请用 release.py update mac 重新构建")
            inspect("mac", args.app)
            shutil.copytree(args.app, new / "mac" / APPS["mac"], symlinks=True)
        else:
            build(work, platforms)
        verified = {key: validate(key, new / key) for key in platforms}
        if "watch" in platforms:
            verify_watch_pair(new, verified)
        if pub.snapshot() != tree or pub.git("rev-parse", "HEAD") != base:
            raise RuntimeError("构建时出现新的代码改动，已暂停安装")
        if not args.build_only:
            for key in list(platforms):
                app = new / key / APPS[key]
                try:
                    if key == "mac":
                        mac_script("update-local-macos", app, INSTALLED)
                    elif key == "watch" and "iphone" not in verified:
                        raise RuntimeError("iPhone 更新未核实，已跳过手表安装，请重新执行 update watch")
                    else:
                        install_device(key, app, getattr(args, key + "_id"),
                                       check_companion="watch" in platforms, watch_id=args.watch_id)
                except (OSError, RuntimeError, subprocess.SubprocessError) as exc:
                    failures.append(f"{key} 安装未核实：{exc}")
                    print(failures[-1], file=sys.stderr)
                    platforms.remove(key)
                    del verified[key]
                    (new / key).rename(work / ("unverified-" + key))
            if failures and not platforms:
                raise RuntimeError("无已核实的更新，未提交或替换构建")
        if pub.git("rev-parse", "HEAD") != base:
            raise RuntimeError("发布期间 HEAD 已改变，未推送")
        versions = "、".join(f"{p} {v['version']} ({v['build']})" for p, v in verified.items())
        head = pub.commit(tree, args.message or "更新 Neven " + (versions or "项目代码"))
        for key, data in verified.items():
            seal(new / key, data, head)
        beta = not args.build_only and not failures and bool({"iphone", "watch"} & set(platforms))
        (new / JOB).write_text(json.dumps({"base": base, "head": head, "platforms": platforms,
                                           "internal_beta": beta}))
        new.rename(PENDING)
    finish()
    if mac_only:
        # Only consume a stamped project-local copy after confirmed publication.
        original = args.app
        if (original.name == APPS["mac"] and original.is_relative_to((ROOT / BUILD).resolve())
                and not original.is_relative_to((ROOT / LATEST).resolve())
                and original != INSTALLED.resolve() and original.exists()):
            if digest(original) == digest(LATEST / "mac" / APPS["mac"]):
                shutil.rmtree(original)
                stamp.unlink()
    if failures:
        raise RuntimeError("已完成其余平台并推送。未更新的平台保留原构建：" + "；".join(failures))


def main():
    cli = argparse.ArgumentParser(description="Neven 三端更新和 GitHub 发布")
    cli.set_defaults(platforms=[], build_only=False, message=None)
    commands = cli.add_subparsers(dest="command", required=True)
    update = commands.add_parser("update", help="构建、安装、核验、提交和保留最新构建")
    update.add_argument("platforms", choices=list(APPS), nargs="+", help="指定 watch 时自动包含 iPhone，先核实手机再安装手表")
    update.add_argument("--build-only", action="store_true", help="只编译签名并发布源码，不操作设备")
    update.add_argument("--iphone-id")
    update.add_argument("--watch-id")
    prepare = commands.add_parser("prepare-mac", help="兼容现有 Mac 编译脚本")
    prepare.add_argument("output", type=lambda s: Path(s).resolve())
    legacy = commands.add_parser("from-mac", help="兼容现有 Mac 安装脚本")
    legacy.add_argument("app", type=lambda s: Path(s).resolve())
    legacy.add_argument("installed", type=lambda s: Path(s).resolve())
    publish = commands.add_parser("publish", help="仅提交和推送本次代码更新")
    for cmd in [update, publish]:
        cmd.add_argument("-m", "--message")
        cmd.add_argument("--only", nargs="+", help="仅当全部改动与指定文件清单完全一致时发布")
    commands.add_parser("retry", help="重试上一次推送及构建保留，不再安装")
    commands.add_parser("check", help="核对发布范围及现有构建，不安装、不提交")
    args = cli.parse_args()
    os.chdir(ROOT)
    for d in [BUILD, LATEST, PENDING]:
        directory(d)
    LATEST.mkdir(parents=True, exist_ok=True)
    lock_path = Path(pub.git("rev-parse", "--git-path", "neven-release.lock"))
    with lock_path.open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise RuntimeError("另一个发布正在执行")
        release(args)


if __name__ == "__main__":
    try:
        main()
    except (RuntimeError, OSError, ValueError, KeyError, subprocess.SubprocessError) as exc:
        print(f"发布未完成：{exc}", file=sys.stderr)
        if PENDING.is_dir():
            print("已保留本地提交与构建。修复后运行 python3 scripts/release.py retry", file=sys.stderr)
        sys.exit(1)

"""Publish only reviewed project paths to the designated public repository."""
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

REMOTE = "https://github.com/nevenqing/Neven.git"
ROOT_FILES = {".gitignore", "README.md", "docs/release.md", "docs/wechat-diary.md", "docs/public-release.md",
              "docs/privacy.md", "docs/support.md", "docs/beta-privacy.md", "docs/beta-support.md"}
SUFFIXES = {
    "Sources": ".swift .h .c .m .mm .modulemap .js .strings .xcstrings",
    "Tests": ".swift .py .js .zsh .sh .h .c",
    "scripts": ".swift .py .js .zsh .sh",
    "iOS": ".xcconfig .pbxproj .xcscheme .entitlements .plist .swift .xcstrings .strings",
    "macOS": ".plist .icns .png .js .entitlements .xcstrings .strings",
}
PRIVATE = re.compile(
    rb"-----BEGIN (?:[\w ]+ )?PRIVATE KEY-----|github_pat_[\w]{20,}|gh[pousr]_\w{20,}|"
    rb"sk-(?:proj-)?[\w-]{24,}|AKIA[A-Z0-9]{16}|(?:oc_|ou_|cli_)[a-f0-9]{16,}|"
    rb"\b[0-9a-f]{8}-[0-9a-f]{16}\b|/Users/" rb"[^/\s]+/|"
    rb"""(?:api[_-]?key|access[_-]?token|client[_-]?secret|password|bearer)\s*[:=]\s*["'][^"'\s]{8,}["']""",
    re.I,
)


def git(*args, index=None):
    env = dict(os.environ, GIT_TERMINAL_PROMPT="0", GIT_LITERAL_PATHSPECS="1")
    if index:
        env["GIT_INDEX_FILE"] = str(index)
    return subprocess.check_output(["git", *args], env=env, text=True).rstrip("\n")


def branch():
    name = git("branch", "--show-current")
    if name not in {"main", "beta/testflight", "release/1.0"}:
        raise RuntimeError("请在已配置的开发、内测或正式分支发布")
    return name


def check_repo():
    branch()
    if git("rev-parse", "--show-toplevel") != str(Path.cwd()):
        raise RuntimeError("请在项目根目录发布")
    for opts in [[], ["--push"]]:
        if git("remote", "get-url", *opts, "--all", "origin") != REMOTE:
            raise RuntimeError("origin 地址与指定仓库不一致，已停止发布")
    for key in ("GIT_AUTHOR_IDENT", "GIT_COMMITTER_IDENT"):
        if "@users.noreply.github.com>" not in git("var", key):
            raise RuntimeError("请为此公开仓库使用 GitHub noreply 提交邮箱")
    if git("diff", "--cached", "--name-only") or git("ls-files", "-u"):
        raise RuntimeError("暂存区有改动或冲突，已原样保留")
    for ref in ("MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "rebase-apply", "rebase-merge", "sequencer"):
        if Path(git("rev-parse", "--git-path", ref)).exists():
            raise RuntimeError("有未结束的 Git 操作，请先处理")


def allowed(name):
    path = Path(name)
    # The reviewed system export contains no user recordings or personal photos.
    if name == "iOS/BracketModular.watchface":
        return True
    if name == "macOS/PrivacyInfo.xcprivacy" or re.fullmatch(
            r"iOS/Privacy/(?:Phone|Watch|WatchWidget|Share|Today)/PrivacyInfo\.xcprivacy", name):
        return True
    if name in ROOT_FILES:
        return True
    if any(x.startswith(".") or x in {"build", "xcuserdata", "DerivedData"} or
           x.endswith((".app", ".local.xcconfig", ".xcarchive")) for x in path.parts):
        return False
    if name.startswith("iOS/") and ".xcassets/" in name:
        return path.name == "Contents.json" or path.suffix in {".png", ".svg", ".pdf"}
    return path.suffix in SUFFIXES.get(path.parts[0], "").split()


def snapshot():
    """Use an isolated index so preflight does not disturb local staging."""
    check_repo()
    changed = set(git("diff", "HEAD", "--name-only", "--no-renames", "-z").split("\0")) - {""}
    new = set(git("ls-files", "--others", "--exclude-standard", "-z").split("\0")) - {""}
    for name in sorted(new):
        if allowed(name):
            changed.add(name)
        elif name.startswith(("Sources/", "ThirdParty/", "iOS/", "macOS/", "scripts/")):
            raise RuntimeError(f"需要核对新文件是否应随构建发布：{name}")
        else:
            print(f"未自动纳入新文件：{name}")
    if not changed:
        return git("rev-parse", "HEAD^{tree}")
    for name in changed:
        path = Path(name)
        if not allowed(name) and not name.startswith("ThirdParty/"):
            raise RuntimeError(f"待复核的跟踪文件：{name}")
        if path.is_symlink() or path.resolve() != path.absolute() or (path.exists() and not path.is_file()):
            raise RuntimeError(f"不自动提交链接或特殊文件：{name}")
        if path.is_file() and path.stat().st_size > 10 * 1024 * 1024:
            raise RuntimeError(f"文件超过自动发布大小限制：{name}")
    with tempfile.TemporaryDirectory() as tmp:
        idx = Path(tmp) / "index"
        git("read-tree", "HEAD", index=idx)
        git("add", "-A", "--", *sorted(changed), index=idx)
        tree = git("write-tree", index=idx)
        for name in changed:
            if Path(name).is_file():
                blob = subprocess.check_output(["git", "show", f"{tree}:{name}"])
                if PRIVATE.search(blob):
                    raise RuntimeError(f"检测到可能的个人路径或凭据，未发布：{name}")
        return tree


def commit(tree, message):
    if snapshot() != tree:
        raise RuntimeError("构建期间源码有变动，未提交，请重新核对后发布")
    if tree != git("rev-parse", "HEAD^{tree}"):
        names = git("diff", "--name-only", "--no-renames", "-z", "HEAD", tree).split("\0")[:-1]
        git("add", "-A", "--", *names)
        if git("write-tree") != tree:
            raise RuntimeError("暂存内容在发布期间变化，已停止")
        git("commit", "--quiet", "--only", "-m", message, "--", *names)
    if git("rev-parse", "HEAD^{tree}") != tree:
        raise RuntimeError("提交与构建快照不同，未推送")
    return git("rev-parse", "HEAD")


def remote_head():
    return git(*transport(), "ls-remote", "--exit-code", "origin", f"refs/heads/{branch()}").split()[0]


def transport():
    opts = ["-c", "http.version=HTTP/1.1", "-c", "http.postBuffer=16777216"]
    if REMOTE.startswith("https://github.com/") and shutil.which("gh"):
        opts += ["-c", "credential.helper=", "-c", "credential.helper=!gh auth git-credential"]
    return opts


def push(base, head):
    check_repo()
    if git("rev-parse", "HEAD") != head or (base != head and git("show", "-s", "--format=%P", head) != base):
        raise RuntimeError("只允许推送本次发布的提交")
    revision = remote_head()
    if revision != head:
        if revision != base:
            raise RuntimeError(f"GitHub {branch()} 已变化，保留本地提交，未覆盖远端")
        git(*transport(), "push", "--no-follow-tags", "origin", f"{head}:refs/heads/{branch()}")
        if remote_head() != head:
            raise RuntimeError("远端提交校验失败，保留本地构建")
    if git("rev-parse", f"origin/{branch()}") == base and base != head:
        # A previous push may have succeeded just before the connection dropped.
        git("update-ref", f"refs/remotes/origin/{branch()}", head, base)
    print(f"已核对 GitHub {branch()} · {head[:12]}")

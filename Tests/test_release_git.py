"""Exercise release publication with an isolated checkout and a file-only remote."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import release_git as pub


REJECTED = (RuntimeError, subprocess.CalledProcessError)


def git(*args):
    return subprocess.check_output(["git", *args], text=True).strip()


class ReleaseGitTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name).resolve()
        self.addCleanup(os.chdir, Path.cwd())
        (root / "workspace").mkdir()
        os.chdir(root / "workspace")
        env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
        env.update(HOME=str(root), GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull,
                   GIT_ALLOW_PROTOCOL="file", GIT_TERMINAL_PROMPT="0")
        self.env = patch.dict(os.environ, env, clear=True)
        self.env.start()
        self.addCleanup(self.env.stop)
        self.bare = root / "remote.git"
        remote = patch.object(pub, "REMOTE", str(self.bare))
        remote.start()
        self.addCleanup(remote.stop)
        git("init", "-q", "--bare", "-b", "main", str(self.bare))
        git("init", "-q", "-b", "main")
        git("config", "user.name", "Fixture")
        git("config", "user.email", "1+fixture@users.noreply.github.com")
        git("remote", "add", "origin", str(self.bare))
        self.source = Path("Sources/macOS/App.swift")
        self.source.parent.mkdir(parents=True)
        self.source.write_text("let version = 1\n")
        git("add", str(self.source))
        git("commit", "-qm", "Initial")
        git("push", "-qu", "origin", "main")
        self.base = git("rev-parse", "HEAD")

    def remote_head(self):
        return git("--git-dir", str(self.bare), "rev-parse", "refs/heads/main")

    def test_publish_only_code_and_skip_empty_commit(self):
        self.source.write_text("let version = 2\n")
        Path("scripts").mkdir()
        Path("scripts/new.py").write_text("print(2)\n")
        Path("local.txt").write_text("fixture\n")
        tree = pub.snapshot()
        self.assertEqual(git("diff", "--cached", "--name-only"), "")
        head = pub.commit(tree, "Release")
        self.assertEqual(git("rev-parse", "HEAD^{tree}"), tree)
        self.assertEqual(git("ls-tree", "-r", "--name-only", head).splitlines(),
                         [str(self.source), "scripts/new.py"])
        self.assertEqual(git("diff", "--cached", "--name-only"), "")
        pub.push(self.base, head)
        self.assertEqual(self.remote_head(), head)
        pub.push(self.base, head)
        self.assertEqual(pub.commit(pub.snapshot(), "Unchanged"), head)
        self.assertEqual(git("rev-list", "--count", "HEAD"), "2")

    def test_reject_concurrent_edit_without_overwriting_it(self):
        self.source.write_text("let version = 2\n")
        tree = pub.snapshot()
        self.source.write_text("let version = 3\n")
        with self.assertRaises(REJECTED):
            pub.commit(tree, "Stale")
        self.assertEqual(self.source.read_text(), "let version = 3\n")
        self.assertEqual(git("rev-parse", "HEAD"), self.base)
        self.assertEqual(git("diff", "--cached", "--name-only"), "")

    def test_preserve_preexisting_index(self):
        self.source.write_text("let version = 2\n")
        git("add", str(self.source))
        index_tree = git("write-tree")
        self.source.write_text("let version = 3\n")
        with self.assertRaises(REJECTED):
            pub.snapshot()
        self.assertEqual(git("write-tree"), index_tree)
        self.assertEqual(self.source.read_text(), "let version = 3\n")

    def test_reject_new_source_with_private_key_marker(self):
        marker = "-----BEGIN " + "PRIVATE KEY-----"
        for secret in (marker, "ghp_" + "x" * 36):
            with self.subTest():
                Path("Sources/macOS/Extra.swift").write_text("// " + secret + "\n")
                with self.assertRaises(REJECTED):
                    pub.snapshot()
                self.assertEqual(git("diff", "--cached", "--name-only"), "")

    def test_refuse_symlinked_source(self):
        external = self.bare.parent / "outside.swift"
        external.write_text("// not part of project\n")
        Path("Sources/macOS/Link.swift").symlink_to(external)
        with self.assertRaises(REJECTED):
            pub.snapshot()
        self.assertEqual(git("diff", "--cached", "--name-only"), "")

    def test_rename_tracked_file(self):
        moved = self.source.with_name("New App.swift")
        self.source.rename(moved)
        head = pub.commit(pub.snapshot(), "Rename")
        self.assertEqual(git("ls-tree", "-r", "--name-only", head), str(moved))
        self.assertEqual(git("status", "--porcelain"), "")

    def test_reject_wrong_branch_or_merge(self):
        git("switch", "-qc", "other")
        with self.assertRaises(REJECTED):
            pub.snapshot()
        git("switch", "-q", "main")
        Path(".git/MERGE_HEAD").write_text(self.base + "\n")
        with self.assertRaises(REJECTED):
            pub.snapshot()

    def test_reject_redirected_origin(self):
        for key in ["url", "pushurl"]:
            with self.subTest(key=key):
                git("config", "remote.origin." + key, str(self.bare.parent / "other.git"))
                with self.assertRaises(REJECTED):
                    pub.snapshot()
                git("config", "remote.origin." + key, str(self.bare))

    def test_retry_offline_push(self):
        self.source.write_text("let version = 2\n")
        head = pub.commit(pub.snapshot(), "Release")
        offline = self.bare.rename(self.bare.parent / "offline.git")
        with self.assertRaises(REJECTED):
            pub.push(self.base, head)
        self.assertEqual(git("rev-parse", "HEAD"), head)
        offline.rename(self.bare)
        pub.push(self.base, head)
        self.assertEqual(self.remote_head(), head)

    def test_never_overwrite_remote_change(self):
        self.source.write_text("let version = 2\n")
        head = pub.commit(pub.snapshot(), "Release")
        other = git("commit-tree", self.base + "^{tree}", "-p", self.base, "-m", "Parallel work")
        git("push", "-q", "origin", other + ":refs/heads/main")
        with self.assertRaises(REJECTED):
            pub.push(self.base, head)
        self.assertEqual(self.remote_head(), other)
        self.assertEqual(git("rev-parse", "HEAD"), head)


if __name__ == "__main__":
    unittest.main()

"""Run with python3 Tests/journal_sqlcipher.py APP/Contents/Helpers/journal-sqlcipher.

SQLCipher's command-line shell creates synthetic fixtures; the app does not require it.
"""
import hashlib
from pathlib import Path
import shutil
import sqlite3
import subprocess
import sys
import tempfile


def fingerprint(path):
    return path.stat().st_mtime_ns, hashlib.sha256(path.read_bytes()).digest()


def exercise(helper, sqlcipher, directory, name, setup_sql, credential):
    source = directory / (name + ".db")
    destination = directory / (name + ".sqlite")
    writer = subprocess.Popen([sqlcipher, str(source)], stdin=subprocess.PIPE,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    try:
        writer.stdin.write(f""".bail on
{setup_sql}
PRAGMA journal_mode=WAL;
PRAGMA wal_autocheckpoint=0;
CREATE TABLE Name2Id(username TEXT);
PRAGMA wal_checkpoint(TRUNCATE);
INSERT INTO Name2Id(rowid,username) VALUES(999,'committed');
BEGIN;
INSERT INTO Name2Id(username) VALUES('uncommitted');
.print READY
""")
        writer.stdin.flush()
        for line in writer.stdout:
            if line.strip() == "READY":
                break
        else:
            raise RuntimeError("Could not prepare synthetic WAL fixture")
        source_files = [source, Path(str(source) + "-wal"), Path(str(source) + "-shm")]
        before = [fingerprint(path) for path in source_files]

        def run(key, output):
            return subprocess.run([helper, str(source), str(output)], input=key,
                                  capture_output=True, timeout=30)

        result = run(credential, destination)
        assert result.returncode == 0, result.stderr.decode()
        assert destination.stat().st_mode & 0o077 == 0
        db = sqlite3.connect(destination.as_uri() + "?mode=ro", uri=True)
        try:
            assert db.execute("SELECT rowid, username FROM Name2Id").fetchall() == [(999, "committed")]
            assert db.execute("PRAGMA integrity_check").fetchone() == ("ok",)
        finally:
            db.close()
        if credential:
            wrong_target = directory / "wrong-key.sqlite"
            rejected = run(b"pass:wrong synthetic key", wrong_target)
            assert rejected.returncode and not wrong_target.exists()
            assert b"wrong synthetic key" not in rejected.stderr
        assert run(credential, destination).returncode != 0
        assert before == [fingerprint(path) for path in source_files]
        assert not list(directory.glob(".journal-cipher.*"))
    finally:
        writer.stdin.close()
        writer.wait(timeout=10)


if __name__ == "__main__":
    sqlcipher = shutil.which("sqlcipher")
    if len(sys.argv) != 2 or not sqlcipher:
        sys.exit("Provide the app helper path and install the SQLCipher CLI to run this test.")
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        exercise(sys.argv[1], sqlcipher, root, "plain", "", b"")
        exercise(sys.argv[1], sqlcipher, root, "pass", "PRAGMA key='测试 '' pass ' ;",
                 "pass:测试 ' pass ".encode())
        raw = "29" * 32
        exercise(sys.argv[1], sqlcipher, root, "raw", f"""PRAGMA key="x'{raw}'";""", ("raw:" + raw).encode())
    print("PASS: plaintext, passphrase, raw key, WAL, sparse rowids, wrong key, collision and source integrity")

"""macOS housekeeping for existing local exports. Dry run unless --apply.

Schedule --apply after daily generation, separately from the publisher. The
legacy option is for a single supervised migration after checking all consumers.
No source database, API, credential store or diary writer is used here.
"""
import argparse
import datetime as dt
import fcntl
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import stat
import subprocess

ZONE = dt.timezone(dt.timedelta(hours=8))
ID = re.compile('[a-f0-9]{32}')
RUN = re.compile(r'run-\d{8}T\d{6}Z-[a-f0-9]{8}')
FILES = {'manifest.json', 'messages.json', 'pages.ndjson', 'evidence.md', 'evidence.json'}
MARKER = {'version': 1, 'mode': 'isolated-snapshots-no-legacy-fallback'}


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def read(path):
    require(path.resolve(strict=True) == path and path.is_file(), 'unexpected metadata path')
    return json.loads(path.read_bytes())


def stamp(value):
    t = dt.datetime.fromisoformat(value.replace('Z', '+00:00'))
    require(t.tzinfo, 'timestamp without timezone')
    return t


def files(root):
    require(root.resolve(strict=True) == root and root.is_dir(), 'unsafe directory')
    result = {}
    for path in root.rglob('*'):
        s = path.lstat()
        require(s.st_uid == os.getuid() and s.st_dev == root.stat().st_dev, 'unexpected owner or volume')
        if stat.S_ISDIR(s.st_mode):
            continue
        require(stat.S_ISREG(s.st_mode) and s.st_nlink == 1, 'unexpected link or file')
        result[str(path.relative_to(root))] = [s.st_ino, s.st_size, s.st_mtime_ns, s.st_ctime_ns]
    return result


def snapshot(folder, account):
    r = read(folder / 'receipt.json')
    key = folder.name
    identity = r['source_identity']
    require(ID.fullmatch(key) and r['version'] == 1 and r['snapshot_id'] == key
            and r['snapshot_root'] == str(folder.parent) and r['output_relative'] == key + '/decrypted'
            and identity['verified'] is True and identity['id'] == account and identity['snapshot_id'] == key,
            'snapshot identity mismatch')
    data = files(folder)
    outputs = r['outputs']
    require({f[10:]: v for f, v in data.items() if f.startswith('decrypted/')} == outputs
            and all(f.endswith('.db') and v[1] > 0 for f, v in outputs.items())
            and 'message/message_0.db' in outputs, 'database inventory mismatch')
    require(all(f.startswith('decrypted/') or f in ('receipt.json', 'corpus-inventory-v1.json')
                or re.fullmatch('corpus-window-[a-f0-9]{64}.json', f) for f in data), 'extra files')
    return r, data


def exports(root, account):
    for day in root.iterdir():
        if not re.fullmatch(r'\d{4}-\d{2}-\d{2}', day.name) or day.is_symlink() or not day.is_dir():
            continue
        for folder in day.iterdir():
            if not RUN.fullmatch(folder.name) or folder.is_symlink():
                continue
            try:
                m = read(folder / 'manifest.json')
                identity = m['source_identity']
                date = dt.date.fromisoformat(day.name)
                when = stamp(m['snapshot_created_at'])
                if (m['schema_version'] == 1 and m['date'] == day.name and m['timezone'] == 'Asia/Shanghai'
                        and when.astimezone(ZONE).date() > date and m['pages'] > 0
                        and m['export_complete'] is True and m['reused_snapshot'] is False
                        and m['coverage']['all_snapshot_message_shards_counted'] is True
                        and identity['verified'] is True and identity['id'] == account
                        and identity['snapshot_id'] == m['snapshot_generation']
                        and (folder / 'messages.json').stat().st_size >= 2):
                    data = files(folder)
                    if FILES <= data.keys():
                        yield folder, m, data
            except (ValueError, KeyError, OSError, TypeError, AttributeError):
                continue  # A failed or still-being-written export is never a deletion target.


def schedule():
    prefs = plistlib.loads(subprocess.check_output(['/usr/bin/defaults', 'export', 'com.neven.suishouinbox', '-']))
    state = json.loads(prefs['journal.wechat.dailySchedule.v1'])
    queue = state['pending']
    require(isinstance(queue, list) and len(queue) % 2 == 0, 'unknown pending queue')
    def date(t):
        return dt.datetime.fromtimestamp(978307200 + t, ZONE).date()
    return date(state['nextDay']), {date(t) for t in queue[::2]}


def finished(home, day, queue):
    if day >= queue[0] or day in queue[1]:
        return False
    path = home / 'Library/Application Support/SuishouInbox/JournalPages' / (day.isoformat() + '.json')
    if not path.is_file():
        return False
    page = read(path)
    g = page.get('generation') or {}
    return (g.get('waitingForWeChat') is False and g.get('waitingForFeishu') is False
            and g.get('waitingForLocal', False) is False and g.get('waitingForFeishuCalendar', False) is False
            and not page.get('pending')
            and isinstance(page.get('items'), list))


def plan(home, now, queue, legacy=False):
    ctl = home / '.vchat/data'
    root = home / '.local/share/vchat-snapshots'
    daily = home / '.local/share/vchat-diary'
    cfg = read(home / '.config/wechat-diary/config.json')
    account = cfg['expected_source_id']
    require(account and [cfg[k] for k in ('data_dir', 'snapshot_root', 'output_root')]
            == list(map(str, (ctl, root, daily))) and daily.resolve() == daily, 'configuration changed')
    require(read(ctl / 'vchat-snapshot-managed.json') == MARKER, 'not managed')
    active = read(ctl / 'vchat-snapshot.json')
    key = active['snapshot_id']
    require(ID.fullmatch(key) and snapshot(root / key, account)[0] == active, 'invalid publication')
    # The resource index is not a message shard. Do not tolerate other missing files.
    require(set(active['source_files']) - active['outputs'].keys() <= {'message/message_resource.db'}
            and active['state'] in ('complete', 'partial'), 'incomplete publication')
    runs = list(exports(daily, account))
    created = stamp(active['created_at'])
    require(dt.timedelta() <= now - created <= dt.timedelta(hours=48) and any(
        m['snapshot_generation'] == key and m['snapshot_created_at'] == active['created_at']
        and m['date'] == (now.date() - dt.timedelta(days=1)).isoformat() for _, m, _ in runs),
        'no verified export for yesterday')
    yesterday = now.date() - dt.timedelta(days=1)
    page = home / 'Library/Application Support/SuishouInbox/JournalPages' / (yesterday.isoformat() + '.json')
    require((read(page).get('generation') or {}).get('waitingForWeChat') is False,
            'yesterday still needs WeChat')
    targets = {}
    for folder in root.iterdir():
        if not ID.fullmatch(folder.name) or folder.name == key:
            continue
        try:
            old, data = snapshot(folder, account)
            if (stamp(old['created_at']) < created and old['outputs'].keys() <= active['outputs'].keys()
                    and all(active['outputs'][k][1] >= v[1] for k, v in old['outputs'].items())):
                targets[folder] = data
        except (ValueError, KeyError, OSError, TypeError, AttributeError):
            continue
    if legacy:
        # Only on explicit one-time request. Leave the directory for vchat discovery.
        folder = ctl / 'decrypted'
        data = files(folder)
        require(data.keys() == active['outputs'].keys() and all(
            v[1] <= active['outputs'][k][1] and v[2] < (created.timestamp()-30*86400)*1e9
            for k, v in data.items()), 'legacy files changed')
        targets[folder] = data
    cutoff = now - dt.timedelta(days=30)
    for folder, m, data in runs:
        if (dt.date.fromisoformat(m['date']) < cutoff.date() and data.keys() == FILES and m['snapshot_generation'] != key
                and stamp(m['collected_at']) < cutoff
                and all(v[2] < cutoff.timestamp()*1e9 for v in data.values())
                and finished(home, dt.date.fromisoformat(m['date']), queue)):
            targets[folder] = data
    return targets


def idle(path):
    result = subprocess.run(['/usr/sbin/lsof', '-nP', '-t', '+D', str(path)],
                            capture_output=True, timeout=15)
    return result.returncode == 1 and not result.stdout and not result.stderr


def clean(home, apply=False, legacy=False):
    now = dt.datetime.now(ZONE)
    targets = plan(home, now, schedule(), legacy)
    for path, data in targets.items():
        print(path.parent.name, path.name, sum(v[1] for v in data.values()), 'bytes')
    print('apply' if apply else 'preview', len(targets), 'candidates')
    if not apply or not targets:
        return
    safe = {p for p in targets if idle(p)}
    # Share the publisher's nonblocking lock only during the final recheck and removal.
    lock = home / '.vchat/data/vchat-refresh.lock'
    require(lock.resolve(strict=True) == lock, 'unexpected lock')
    with os.fdopen(os.open(lock, os.O_RDWR | os.O_NOFOLLOW), 'r+b') as handle:
        fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
        current = plan(home, dt.datetime.now(ZONE), schedule(), legacy)
        for path in safe:
            if current.get(path) != targets[path] or files(path) != targets[path]:
                continue
            if path == home / '.vchat/data/decrypted':
                for name in targets[path]:
                    (path / name).unlink()
            else:
                shutil.rmtree(path)
            print('removed', path.name)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--apply', action='store_true')
    parser.add_argument('--legacy-once', action='store_true')
    args = parser.parse_args()
    clean(Path.home(), args.apply, args.legacy_once)

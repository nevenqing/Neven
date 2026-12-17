#!/usr/bin/env python3
"""Offline JSONL fixture. Set NEVEN_TEST_DIR to one scratch directory per scenario.

Change its mode file between calls. requests.jsonl records every request.
deliveries.jsonl contains the original params of each accepted queue/add, even
when the process exits before acknowledging it. No Codex installation is used.
"""
import argparse
import fcntl
import json
import os
from pathlib import Path
import sys
import time
import uuid


PROJECT = "0193a111-2222-7333-8444-555555555555"
THREAD = "0193b111-2222-7333-8444-555555555555"
DROP_THREADS = [
    ("优化任务拖放体验", "Neven"),
    ("移动端输入与交互", "Neven · iOS"),
    ("整理产品迭代清单", "产品设计"),
    ("日记同步排查", "日记自动化"),
]
STATUSES = {"running": "inProgress", "completed": "completed", "failed": "failed", "interrupted": "interrupted",
            "desktop": "interrupted", "stale": "interrupted", "superseded": "interrupted"}
MODES = {"queued", "unrelated", "lost", "moved", "archived", "reject", "badack"} | set(STATUSES)


def append(path, payload):
    with path.open("a", encoding="utf-8") as stream:
        stream.write(json.dumps(payload, ensure_ascii=False) + "\n")


def conversations(root):
    if root.name != "drop":
        return [(THREAD, PROJECT, "任务测试", root)]
    return [(str(uuid.UUID(int=uuid.UUID(THREAD).int + i)),
             str(uuid.UUID(int=uuid.UUID(PROJECT).int + i)), name, root / project)
            for i, (name, project) in enumerate(DROP_THREADS)]


def submission(index, params):
    return dict(id=str(uuid.UUID(int=index)), input=params["input"],
                clientUserMessageId=params["clientUserMessageId"],
                responsesapiClientMetadata=params.get("responsesapiClientMetadata"))


def turn(item, mode):
    # Even the unrelated turn has identical text. Only the originating
    # clientId identifies the right message, not its text or its position.
    client = item["clientUserMessageId"] if mode != "unrelated" else "other-client"
    message = dict(type="userMessage", id=item["id"], clientId=client, content=item["input"])
    error = dict(message="Synthetic failure", codexErrorInfo=None, additionalDetails=None,
                 misalignment=None) if mode == "failed" else None
    prefix = "unrelated-" if mode == "unrelated" else "turn-"
    unfinished = mode in {"running", "desktop", "stale", "superseded"}
    start = int(time.time()) - (86400 if mode == "stale" else 5)
    return dict(id=prefix + item["id"], itemsView="summary", items=[message],
                clientTurnId=None, rootTurnId=None, metadata=None, error=error,
                status=STATUSES.get(mode, "completed"), startedAt=start if unfinished else 1,
                completedAt=None if unfinished else 2, durationMs=None)


def respond(root, method, params):
    marker = root / "mode"
    mode = marker.read_text(encoding="utf-8").strip() if marker.exists() else "queued"
    if mode not in MODES:
        raise ValueError("Unknown test mode")
    if method == "initialize":
        return dict(userAgent="neven-test", platformFamily="unix", platformOs="macos", codexHome=str(root))
    if method == "initialized":
        return {}
    if method == "project/list":
        project = dict(id=PROJECT, name="示例项目", roots=[dict(path=str(root))], metadata={},
                       createdAt=1, updatedAt=2, recencyAt=2)
        return dict(data=[project], nextCursor=None)
    if method == "thread/list":
        included = params.get("includedThreadIds")
        threads = []
        state = dict(type="active", activeFlags=[]) if mode == "running" else dict(type="idle")
        for i, (thread, project, name, cwd) in enumerate(conversations(root)):
            if (mode == "archived" or params.get("archived")
                    or (included is not None and thread not in included)
                    or thread in (params.get("excludedThreadIds") or [])
                    or params.get("projectId") not in (None, project)):
                continue
            if mode == "moved":
                cwd = root / "moved"
            stamp = int(time.time()) - (i + 1) * 900 if root.name == "drop" else 2
            threads.append(dict(id=thread, sessionId=thread, projectId=project, name=name, cwd=str(cwd),
                                canAcceptDirectInput=True, status=state, source="cli", preview="", turns=[],
                                ephemeral=False, historyMode="paginated", createdAt=1, updatedAt=stamp, recencyAt=stamp))
        return dict(data=threads, nextCursor=None, backwardsCursor=None, readStates=None)
    if method not in {"thread/queue/add", "thread/queue/list", "thread/turns/list"}:
        raise NotImplementedError(method)
    if params.get("threadId") not in {row[0] for row in conversations(root)}:
        raise ValueError("Unknown test thread")

    path = root / "deliveries.jsonl"
    lines = path.read_text(encoding="utf-8").splitlines() if path.exists() else []
    items = [submission(i, entry) for i, entry in enumerate(map(json.loads, lines), 1)
             if entry["threadId"] == params["threadId"]]
    if method == "thread/queue/add":
        if mode == "reject":
            raise ValueError("Request rejected by fixture")
        if not params.get("clientUserMessageId") or not params.get("input"):
            raise ValueError("Missing client message ID or input")
        append(path, params)
        if mode == "lost":
            raise SystemExit(0)
        record = submission(len(lines) + 1, params)
        if mode == "badack":
            record["clientUserMessageId"] = "wrong-receipt"
        return dict(queuedSubmission=record)
    consumed = mode in STATUSES or mode == "unrelated"
    if method == "thread/queue/list":
        return dict(data=[] if consumed else items, nextCursor=None)
    turns = [turn(item, mode) for item in reversed(items)] if consumed else []
    if mode == "superseded":
        turns.insert(0, dict(id="different-turn", status="inProgress", items=[]))
    return dict(data=turns, nextCursor=None, backwardsCursor=None)


def handle(root, request):
    with (root / "requests.jsonl").open("a", encoding="utf-8") as log:
        fcntl.flock(log, fcntl.LOCK_EX)
        log.write(json.dumps(request, ensure_ascii=False) + "\n")
        if "id" not in request:
            return None
        return respond(root, request["method"], request.get("params") or {})


def main():
    root = Path(os.environ["NEVEN_TEST_DIR"]).resolve(strict=True)
    # The shared-server CLI chooses a different client ID than the caller.
    if sys.argv[1:2] == ["queue"]:
        parser = argparse.ArgumentParser()
        parser.add_argument("--thread", required=True)
        parser.add_argument("--message", required=True)
        parser.add_argument("--resume", action="store_true", required=True)
        args = parser.parse_args(sys.argv[2:])
        params = dict(threadId=args.thread, clientUserMessageId=str(uuid.uuid4()),
                      input=[dict(type="text", text=args.message, text_elements=[])])
        result = handle(root, dict(id=1, method="thread/queue/add", params=params))
        print(f"Queued message {result['queuedSubmission']['id']} for thread {args.thread}.")
        return
    for line in sys.stdin:
        request = json.loads(line)
        reply = {"id": request.get("id")}
        try:
            reply["result"] = handle(root, request)
        except (ValueError, NotImplementedError) as exc:
            reply["error"] = dict(code=-32601 if isinstance(exc, NotImplementedError) else -32602,
                                  message=str(exc))
        if "id" not in request:
            continue
        print(json.dumps(reply, ensure_ascii=False), flush=True)


if __name__ == "__main__":
    main()

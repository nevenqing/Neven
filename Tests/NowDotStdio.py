"""Exercise actual newline-framed MCP over stdio, not a mock model or a database edit."""
import json
import os
from pathlib import Path
import subprocess
import sys
import time

root = Path(sys.argv[1])
for _ in range(200):
    if (root / "fixture.json").exists():
        break
    time.sleep(.05)
fixture = json.loads((root / "fixture.json").read_text())


class Client:
    def __init__(self, name):
        self.proc = subprocess.Popen([root / "nowdot-mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                     text=True, env=dict(os.environ, NOWDOT_MCP_ACCESS=fixture[name]))
        self.n = 0
        result = self.send("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}})
        assert result["protocolVersion"] == "2025-06-18"
        self.proc.stdin.write('{"jsonrpc":"2.0","method":"notifications/initialized"}\n')
        listing = self.send("tools/list", {})
        tools = {t["name"] for t in listing["tools"]}
        if name == "voice":
            assert tools == {"get_record", "list_folders", "search_records", "read_personal_memory"}
            assert listing["_meta"]["read_scope"] == ["diary", "memory", "task"]
        else:
            assert len(tools) == 9 and "read_personal_memory" not in tools

    def send(self, method, args):
        self.n += 1
        self.proc.stdin.write(json.dumps({"jsonrpc":"2.0", "method":method, "params":args, "id":self.n}) + "\n")
        self.proc.stdin.flush()
        reply = json.loads(self.proc.stdout.readline())
        assert reply["id"] == self.n and "result" in reply, reply
        return reply["result"]

    def call(self, tool, reject=False, **arguments):
        response = self.send("tools/call", {"name":tool, "arguments":arguments})
        assert bool(response.get("isError")) == reject, (tool, response)
        data = response["content"][0]
        return json.loads(data["text"]) if "text" in data else data

    def close(self):
        self.proc.stdin.close()
        assert self.proc.wait(timeout=3) == 0


a, b = Client("codex"), Client("buddy")
voice = Client("voice")
for other in (a, b):
    other.call("read_personal_memory", reject=True)
entries = voice.call("read_personal_memory")["items"]
assert len(entries) == 1 and entries[0]["text"] == "请先说结论，再解释。"
assert not voice.call("read_personal_memory", query="停用")["items"]
voice.call("read_personal_memory", limit=1000, reject=True)
voice.call("get_record", id=fixture["note"], reject=True)
voice.call("create_record", kind="task", title="拒绝创建", request_id="never", reject=True)
voice.call("report_result", id=fixture["task"], receipt=fixture["ticket"], request_id="no", summary="no", reject=True)
assert voice.call("search_records", kind="task")["records"][0]["id"] == fixture["task"]
assert voice.call("search_records", kind="diary")["records"][0]["text"] == "日记示例"
assert not voice.call("search_records", kind="note")["records"]
assert all("结论" not in str(x) for x in b.call("search_records")["records"])
voice.close()
print("PASS · independent memory, disabled row excluded, isolated clients and read-only voice permissions")
assert not a.call("search_records")["records"]
assert b.call("search_records", source="watch")["records"][0]["preview"] == "手表原文"
assert b.call("search_records", kind="diary", section="生活")["records"][0]["time"] == "上午"
assert b.call("search_records", kind="diary", **{"from":"2026-05-24"})["records"] == []
a.call("search_records", kind="diary", reject=True)
a.call("search_records", limit=-1, reject=True)
a.call("search_records", offset=True, reject=True)
a.call("get_record", id=fixture["note"], reject=True)
a.call("read_attachment", id=fixture["image"], index=0, reject=True)
assert b.call("read_attachment", id=fixture["image"], index=0)["type"] == "image"
b.call("read_attachment", id=fixture["image"], index=-1, reject=True)
b.call("read_attachment", id=fixture["image"], index=0, path="/tmp", reject=True)
report = dict(id=fixture["task"], request_id="result", summary="测试结果", receipt=fixture["ticket"])
a.call("report_result", id=fixture["task"], request_id="missing", summary="未授权", reject=True)
b.call("report_result", **report, reject=True)
assert not a.call("report_result", **report)["duplicate"]
report["request_id"] = "replay"
assert a.call("report_result", **report)["duplicate"]
a.call("report_result", **dict(report, summary="冲突结果"), reject=True)
check = b.call("get_record", id=fixture["task"])
assert "保留这段" in check["text"] and not check["completed"] and check["text"].count("测试结果") == 1
assert not a.call("search_records")["records"]
data = dict(kind="note", title="跨端笔记", body="一段中文\n\n**保留加粗**", request_id="test-note")
note = a.call("create_record", **data)
assert a.call("create_record", **data)["id"] == note["id"]
a.call("create_record", **dict(data, title="冲突"), reject=True)
assert "**保留加粗**" in a.call("get_record", id=note["id"])["text"]
a.call("append_text", id=note["id"], revision=note["revision"], text="不能修改", reject=True)
addition = dict(id=note["id"], revision=note["revision"], text="继续写")
b.call("append_text", **addition)
b.call("append_text", **addition, reject=True)
assert b.call("get_record", id=note["id"])["text"].endswith("继续写")
assert any(row["id"] == fixture["folder"] for row in b.call("list_folders",kind="task")["folders"])
task = b.call("create_record", kind="task", title="测试预约", due="2026-05-23 14:00", folder_id=fixture["folder"], request_id="test-task")
assert task["folder_id"] == fixture["folder"]
assert b.call("search_records", date_field="due", to="2026-05-23", status="open")["records"][0]["id"] == task["id"]
moved = b.call("file_record", id=task["id"], revision=task["revision"], folder_id="unfiled")
assert moved["folder_id"] == "unfiled"
assert b.call("complete_task", id=task["id"], revision=moved["revision"])["completed"]
b.call("complete_task", id=task["id"], revision=moved["revision"], reject=True)
assert a.call("create_record", kind="bookmark", title="官网", url="https://example.org",request_id="test-link")["url"] == "https://example.org"
a.call("create_record", kind="bookmark", title="文件", url="file:///tmp/x", request_id="bad-link",reject=True)
a.call("create_record", kind="task", title="时间", due="2026-02-30", request_id="bad-date",reject=True)
a.close()
b.close()
print("PASS · stdio, search, diary, folders, attachments, creation, retries, handoff, edits, completion")

"""Offline wire tests. Run with the compiled server path. No state changes."""
import json
import select
import subprocess
import sys
from codex_host import STATUS_URI, TOOLS

SERVER = sys.argv[1]


def frame(method, number=None, params=None):
    data = {"jsonrpc": "2.0", "method": method}
    if number is not None:
        data["id"] = number
    if params is not None:
        data["params"] = params
    return json.dumps(data, separators=(",", ":")).encode() + b"\n"


def initialize(version):
    return frame("initialize", "start", {
        "protocolVersion": version,
        "capabilities": {},
        "clientInfo": {"name": "offline-wire-test", "version": "1"},
    })


def run(data):
    process = subprocess.run([SERVER], input=data, capture_output=True, check=True, timeout=15)
    assert not process.stderr, process.stderr[:120]
    assert process.stdout.endswith(b"\n")
    messages = [json.loads(line) for line in process.stdout.split(b"\n")[:-1]]
    assert all(m["jsonrpc"] == "2.0" and ("result" in m) != ("error" in m) for m in messages)
    return messages


def session(version):
    return initialize(version) + frame("notifications/initialized")


def check_versions():
    v = ["2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25"]
    for requested in v + ["unsupported"]:
        expected = requested if requested in v else v[-1]
        data = session(requested) + frame("ping", 0) + frame("tools/list", 1)
        data += frame("tools/call", 2, {"name": "get_status", "_meta": {"progressToken": 42}})
        responses = run(data)
        assert [r["id"] for r in responses] == ["start", 0, 1, 2]
        init, ping, listing, status = [r["result"] for r in responses]
        assert init["protocolVersion"] == expected and "tools" in init["capabilities"]
        assert init["serverInfo"]["version"]=="1.6.0" and "piano_only" in init["instructions"]
        assert init["capabilities"]["resources"]["subscribe"] is True
        schemas={item["name"]:item["inputSchema"]["properties"] for item in listing["tools"]}
        assert schemas["play_performance"]["mode"]["enum"]==["piano_and_voice","piano_only"]
        assert schemas["import_score"]["score"]["properties"]["version"]["enum"]==[1,2,3]
        assert schemas["enqueue_performance"]["mode"]==schemas["play_performance"]["mode"]
        for tool in ("enqueue_song", "enqueue_performance", "remove_queued",
                     "clear_queue", "skip_playback", "stop_playback"):
            assert "expected_playback_id" in schemas[tool]
        assert "queue_id" in schemas["remove_queued"]
        wait = schemas["wait_for_status"]
        assert wait["after"]["type"] == "string"
        assert wait["timeout_ms"]["minimum"] == 50 and wait["timeout_ms"]["maximum"] == 15000
        assert ping == {}
        names = [item["name"] for item in listing["tools"]]
        assert len(names) == len(TOOLS) and set(names) == TOOLS
        if expected == "2024-11-05":
            assert all("annotations" not in item for item in listing["tools"])
        body = json.loads(status["content"][0]["text"])
        assert status["isError"] is (not body["ok"])
        if expected >= "2025-06-18":
            assert body == status["structuredContent"]
        else:
            assert "structuredContent" not in status
        print(f"PASS {requested} → {expected}, {len(names)} tools, matching tool envelope")


def check_resources():
    data = session("2025-11-25")
    data += frame("resources/list", 1, {}) + frame("resources/templates/list", 2, {})
    data += frame("resources/read", 3, {"uri": STATUS_URI})
    data += frame("resources/read", 4, {"uri": "dafeiyu://pet/unlisted"})
    data += frame("resources/read", 5, {"uri": STATUS_URI, "path": "unexpected"})
    data += frame("resources/subscribe", 6, {"uri": "dafeiyu://pet/unlisted"})
    messages = run(data)[1:]
    assert [m["id"] for m in messages] == list(range(1, 7))
    listing, templates, reading = [m["result"] for m in messages[:3]]
    assert [r["uri"] for r in listing["resources"]] == [STATUS_URI]
    assert listing["resources"][0]["mimeType"] == "application/json"
    assert templates["resourceTemplates"] == []
    item, = reading["contents"]
    assert item["uri"] == STATUS_URI and item["mimeType"] == "application/json"
    reply = json.loads(item["text"])
    if reply["ok"]:
        assert reply["phase"] == "completed" and "playback" in reply["state"]
    else:
        assert reply["state"] is None and reply["error"]["code"]
    assert all("error" in m for m in messages[3:])
    print("PASS one JSON status resource, read, unlisted URI and extra arguments rejected")


def check_invalid():
    version = "2025-11-25"
    data = frame("tools/list", 0)
    data += frame("notifications/initialized") + frame("initialize", 1, {})
    data += initialize(version) + frame("tools/list", 2)
    data += frame("notifications/initialized", params={"_meta": {}})
    data += frame("tools/call", params={"name": "get_status"})
    data += frame("notifications/cancelled", params={"requestId": "unused"})
    data += frame("not-a-method", 3) + frame("tools/call", 4, {"name": "get_status", "extra": True})
    data += frame("tools/call", 5, {"name": "get_status", "arguments": []})
    data += frame("tools/call", 6, {"name": "get_status", "_meta": 1})
    data += frame("tools/call", 7, {"name": "get_status", "arguments": None})
    data += frame("ping", True) + b'[]\n{\n\xff\n'
    data += frame("ping", 8).replace(b"\n", b"\r\n")
    data += initialize(version)
    data += frame("ping", 9).rstrip()  # Truncated at EOF.
    results = run(data)
    checks = [(r["id"], r.get("error", {}).get("code")) for r in results]
    assert checks == [
        (0, -32002), (1, -32602), ("start", None), (2, -32002), (3, -32601),
        (4, -32602), (5, -32602), (6, -32602), (7, -32602), (None, -32600),
        (None, -32600), (None, -32700), (None, -32700), (8, None), ("start", -32600)
    ], checks
    print("PASS initialization order, notifications, malformed IDs and params, unknown method, bad JSON/UTF-8, CRLF and EOF")


def check_framing():
    exact = frame("ping", 1).rstrip().ljust(512*1024, b" ") + b"\n"
    oversized = b"x" * (512*1024+1) + frame("ping", 2)
    first, rejection, last = run(exact + oversized + frame("ping", 3))
    assert first["id"] == 1 and rejection["error"]["code"] == -32600 and last["id"] == 3
    with subprocess.Popen([SERVER], stdin=subprocess.PIPE, stdout=subprocess.PIPE, bufsize=0) as proc:
        try:
            data = frame("ping", "split")
            proc.stdin.write(data[:12])
            proc.stdin.write(data[12:])
            assert select.select([proc.stdout], [], [], 5)[0], "no response before EOF"
            assert json.loads(proc.stdout.readline())["id"] == "split"
            proc.stdin.close()
            assert proc.wait(timeout=5) == 0
        finally:
            if proc.poll() is None:
                proc.terminate()
    print("PASS bounded line, overflow recovery and interactive flush before EOF")


def check_error_envelopes():
    data = session("2025-11-25")
    for number, name in enumerate(["unknown_tool", "get_status"]):
        data += frame("tools/call", number, {
            "name": name,
            "arguments": {"unexpected": True, "command_id": f"wire-{number}"},
        })
    responses = run(data)[1:]
    assert len(responses) == 2
    for number, response in enumerate(responses):
        result = response["result"]
        detail = result["structuredContent"]
        assert result["isError"] and not detail["ok"] and detail["error"]
        assert json.loads(result["content"][0]["text"]) == detail
        assert detail["command_id"] == f"wire-{number}"
    print("PASS tool failures keep command IDs and agree across text and structured content")


if __name__ == "__main__":
    check_versions()
    check_resources()
    check_invalid()
    check_framing()
    check_error_envelopes()

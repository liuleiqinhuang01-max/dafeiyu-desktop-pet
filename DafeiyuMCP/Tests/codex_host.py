"""Offline integration check through Codex app-server. Requires an enabled pet.

Usage: python3 -B codex_host.py /absolute/path/to/dafeiyu-mcp [--check-only | --check-registered]
With --check-only, use the generated configuration and read status/catalog only.
With --check-registered, read just the dafeiyu entry from the local CLI, verify
the transport and open an isolated Host with only this registration.
Otherwise start idle. The test plays Canon briefly, switches to Träumerei, and stops.
No model turn.
"""
import json
import os
from pathlib import Path
import queue
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import uuid


TOOLS = {"speak_text", "stop_speaking", "set_speech_voice", "enqueue_piano", "get_status", "list_songs", "play_song", "stop_playback", "set_mode",
         "set_skin", "set_expression", "set_piano_enabled", "set_humming_enabled",
         "list_saved_scores", "play_saved_score", "delete_saved_score", "start_random_show",
         "import_score", "play_performance", "discard_score", "wait_for_status",
         "enqueue_song", "enqueue_performance", "remove_queued", "clear_queue", "skip_playback"}
STATUS_URI = "dafeiyu://pet/status"
# Apply only to this Host and its children. Local UNIX sockets remain available.
PROFILE = """(version 1)(allow default)
(deny network-outbound (remote ip))
(deny network-inbound (local ip))
(deny network-bind (local ip))"""


def check(condition, reason):
    if not condition:
        raise RuntimeError(reason)


def registration(codex, server):
    """Read the one approved local registration, excluding other settings and credentials."""
    result = subprocess.run(["/usr/bin/sandbox-exec", "-p", PROFILE, codex,
                             "mcp", "get", "dafeiyu", "--json"],
                            capture_output=True, check=False, timeout=10)
    check(result.returncode == 0, "could not read the dafeiyu registration")
    spec = json.loads(result.stdout)
    tr = spec.get("transport") or {}
    check(spec.get("name") == "dafeiyu" and spec.get("enabled") is True
          and tr.get("type") == "stdio" and tr.get("command") == str(server)
          and tr.get("args") == [] and not tr.get("cwd")
          and not tr.get("env") and not tr.get("env_vars"),
          "unexpected registered stdio command or environment")
    check(spec.get("enabled_tools") is None and not spec.get("disabled_tools"),
          "registration filters tools, cannot reproduce the full catalog")
    print("PASS codex mcp get dafeiyu, enabled, expected stdio executable, no arguments", flush=True)
    return {"command": tr["command"], "args": tr["args"]}


class Host:
    def __init__(self, process):
        self.process = process
        self.messages = queue.Queue()
        self.seq = 0
        threading.Thread(target=self.read, daemon=True).start()

    def read(self):
        try:
            for line in self.process.stdout:
                obj = json.loads(line)
                if "id" in obj:
                    self.messages.put(obj)
        finally:
            self.messages.put(None)

    def rpc(self, method, params, timeout=10):
        self.seq += 1
        request = {"id": self.seq, "method": method, "params": params}
        self.process.stdin.write(json.dumps(request, ensure_ascii=False, allow_nan=False) + "\n")
        self.process.stdin.flush()
        try:
            reply = self.messages.get(timeout=timeout)
        except queue.Empty:
            raise RuntimeError(method + " timed out") from None
        check(reply is not None, method + " Host exited")
        check(reply.get("id") == self.seq, "unexpected Host request")
        check("result" in reply, method + " failed, code " + str(reply.get("error", {}).get("code")))
        return reply["result"]

    def discover(self, home):
        self.rpc("initialize", {
            "clientInfo": {"name": "dafeiyu-local-test", "version": "1", "title": None},
            "capabilities": {"experimentalApi": True, "requestAttestation": False},
        })
        self.process.stdin.write('{"method":"initialized"}\n')
        # This CLI requires a thread handle for mcpServer/tool/call. Never start a turn.
        self.thread_id = self.rpc("thread/start", {"ephemeral": True, "cwd": home})["thread"]["id"]
        status = self.rpc("mcpServerStatus/list", {
            "threadId": self.thread_id, "serverName": "dafeiyu", "detail": "full"})
        servers = [entry for entry in status["data"] if entry["name"] == "dafeiyu"]
        check(len(servers) == 1 and servers[0].get("runtimeStatus") == "connected",
              "Dafeiyu did not connect")
        check(not servers[0].get("httpUrl") and set(servers[0]["tools"]) == TOOLS,
              f"expected exactly {len(TOOLS)} stdio tools")
        resources = servers[0]["resources"]
        check([r["uri"] for r in resources] == [STATUS_URI]
              and resources[0]["mimeType"] == "application/json"
              and not servers[0]["resourceTemplates"], "unexpected resource catalog")
        print(f"PASS Codex app-server, IP denied, {len(TOOLS)} tools, status resource", flush=True)

    def read_status(self):
        content = self.rpc("mcpServer/resource/read", {
            "threadId": self.thread_id, "server": "dafeiyu", "uri": STATUS_URI})["contents"]
        check(len(content) == 1 and content[0]["uri"] == STATUS_URI
              and content[0]["mimeType"] == "application/json", "unexpected resource reply")
        value = json.loads(content[0]["text"])
        check(value["ok"] is True and value["phase"] == "completed", "state resource unavailable")
        return value["state"]

    def call(self, name, timeout=5, *, expected_error=None, **arguments):
        body = self.rpc("mcpServer/tool/call", {
            "threadId": self.thread_id, "server": "dafeiyu",
            "tool": name, "arguments": arguments}, timeout)
        value = body.get("structuredContent")
        if value is None:
            value = json.loads(body["content"][0]["text"])
        code = (value.get("error") or {}).get("code")
        if expected_error is None:
            check(not body.get("isError") and value.get("ok") is True, name + " failed: " + str(code))
        else:
            check(body.get("isError") is True and value.get("ok") is False and
                  value.get("phase") == "failed" and code == expected_error,
                  name + " expected rejection " + expected_error)
        check(value["command_id"] and ("command_id" not in arguments or
              value["command_id"] == arguments["command_id"]), name + " wrong command ID")
        return value


def playing(host, song, require_output):
    deadline = time.monotonic() + 8
    keys = output = False
    while time.monotonic() < deadline:
        state = host.call("get_status", timeout=max(0.01, deadline-time.monotonic()))["state"]
        if state["current_song"] == song and state["playback"] == "playing":
            keys |= bool(state["active_keys"])
            output |= state["output_active"] is True
            if not require_output or (keys and output):
                return state
        time.sleep(0.05)
    raise RuntimeError(song + " did not reach the expected playback state")


def exercise(host):
    baseline = host.call("get_status")["state"]
    check(baseline["current_song"] is None and baseline.get("mode") == "idle",
          "start the test with an idle pet")
    songs = host.call("list_songs")["songs"]
    ids = {song["id"] for song in songs}
    check(len(ids) == len(songs) == 30 and {"canon", "reverie"} <= ids, "unexpected song list")
    print("PASS initial idle, 30 distinct songs", flush=True)
    run = uuid.uuid4().hex
    first, second = "canon-" + run, "reverie-" + run
    outstanding = False
    try:
        ack = host.call("play_song", song_id="canon", command_id=first)
        outstanding = True
        check(ack["phase"] == "accepted", "Canon not acknowledged")
        before = playing(host, "canon", True)
        again = host.call("play_song", song_id="canon", command_id=first)
        after = host.call("get_status")["state"]
        check(again.get("replayed") is True and before["playback_id"] and
              after["playback_id"] == before["playback_id"] and
              after["elapsed_ms"] >= before["elapsed_ms"], "retry restarted Canon")
        print("PASS canon accepted → playing, active keys, output, replayed without restart",
              before["elapsed_ms"], after["elapsed_ms"], "ms", flush=True)
        check(host.call("play_song", song_id="reverie", command_id=second)["phase"] == "accepted",
              "Träumerei not acknowledged")
        playing(host, "reverie", False)
        host.call("stop_playback", command_id="stop-" + run)
        outstanding = False
        for query, expected in [(first, "superseded"), (second, "stopped")]:
            status = host.call("get_status", query_id=query)
            op = status["operation"]
            check(op["command_id"] == query and op["phase"] == expected, "wrong history: " + expected)
            check(status["state"]["current_song"] is None and status["state"]["mode"] == "idle",
                  "stop did not restore idle")
        print("PASS switched to reverie, stopped, idle, history superseded/stopped", flush=True)
    finally:
        if outstanding:
            current = host.call("get_status")["state"]
            if current.get("playback_id") in (first, second):
                host.call("stop_playback", command_id="cleanup-" + run)


def main(server, check_only=False, *, run_test=exercise, registered=False):
    codex = shutil.which("codex")
    check(codex, "codex CLI not found")
    check(server.is_absolute() and server.is_file() and os.access(server, os.X_OK),
          "expected an absolute path to the executable MCP server")
    with tempfile.TemporaryDirectory(prefix="dafeiyu-host-") as home:
        # A file-only provider prevents thread/start's default WebSocket prewarm.
        config = {
            "check_for_update_on_startup": False,
            "model_provider": "offline",
            "model_providers.offline.name": "Offline MCP test",
            "model_providers.offline.base_url": "file:///dev/null",
            "model_providers.offline.wire_api": "responses",
            "model_providers.offline.supports_websockets": False,
            "model_providers.offline.requires_openai_auth": False,
            "model_providers.offline.request_max_retries": 0,
            "model_providers.offline.stream_max_retries": 0,
        }
        if registered:
            spec = registration(codex, server)
            config.update({"mcp_servers.dafeiyu." + key: value for key, value in spec.items()})
        elif check_only:
            import tomllib
            raw = server.with_name("codex.toml").read_bytes()
            spec = {"command": str(server), "args": []}
            check(tomllib.loads(raw.decode()) == {"mcp_servers": {"dafeiyu": spec}}, "invalid TOML example")
            check(json.loads(server.with_name("mcp.json").read_bytes()) == {"mcpServers": {"dafeiyu": spec}},
                  "invalid JSON example")
            (Path(home) / "config.toml").write_bytes(raw)
        else:
            config["mcp_servers.dafeiyu.command"] = str(server)
        command = ["/usr/bin/sandbox-exec", "-p", PROFILE, codex, "app-server", "--stdio",
                   "--disable", "apps", "--disable", "remote_plugin", "--disable", "api_key_model_discovery"]
        for key, value in config.items():
            command.extend(["-c", key + "=" + json.dumps(value, ensure_ascii=False)])
        env = dict(CODEX_HOME=home, HOME=home, TMPDIR=tempfile.gettempdir(),
                   PATH="/usr/bin:/bin:/usr/sbin:/sbin", LANG="en_US.UTF-8")
        proc = subprocess.Popen(command, env=env, cwd=home, encoding="utf-8", stdin=subprocess.PIPE,
                                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        try:
            host = Host(proc)
            host.discover(home)
            if check_only:
                state = host.call("get_status")["state"]
                resource = host.read_status()
                check(resource["app_version"] == state["app_version"]
                      and all(isinstance(s["status_token"], str) and s["status_token"]
                              and isinstance(s["queue"], list) for s in (resource, state)),
                      "resource and get_status contracts disagree")
                songs = host.call("list_songs")["songs"]
                ids = {s["id"] for s in songs}
                check(len(ids) == len(songs) == 30 and "canon" in ids, "unexpected song list")
                source = "registered stdio command" if registered else "generated TOML, matching JSON"
                print("PASS", source, "isolated CODEX_HOME, read-only status resource and tools",
                      state["app_version"], state["mode"], state["playback"], len(songs), "songs", flush=True)
            else:
                run_test(host)
        finally:
            proc.stdin.close()
            try:
                proc.wait(timeout=4)
            except subprocess.TimeoutExpired:
                proc.terminate()
                proc.wait(timeout=5)


if __name__ == "__main__":
    if len(sys.argv) < 2 or sys.argv[2:] not in ([], ["--check-only"], ["--check-registered"]):
        sys.exit("Usage: python3 -B codex_host.py /absolute/path/to/dafeiyu-mcp [--check-only | --check-registered]")
    try:
        main(Path(sys.argv[1]), bool(sys.argv[2:]), registered="--check-registered" in sys.argv[2:])
    except (OSError, RuntimeError, ValueError, KeyError, TypeError, subprocess.TimeoutExpired) as failure:
        sys.exit("FAIL Codex Host: " + str(failure))

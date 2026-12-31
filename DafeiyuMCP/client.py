"""Synchronous stdio client. A subscribed client can also wait for MCP notifications."""
from collections import deque
import json
import os
import select
import subprocess
import time


STATUS_URI = "dafeiyu://pet/status"


class Session:
    def __init__(self, server):
        self.process = subprocess.Popen([str(server)], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        self.seq = 0
        self.buffer = bytearray()
        self.notifications = deque(maxlen=64)
        self.info = self.request("initialize", dict(protocolVersion="2025-11-25", capabilities={},
                                                     clientInfo={"name": "dafeiyu-local", "version": "1.5"}))
        self.request("notifications/initialized", {}, notification=True)

    def _send(self, message):
        wire = json.dumps(message, ensure_ascii=False, separators=(",", ":"), allow_nan=False).encode("utf-8")
        if len(wire) > 512 * 1024:
            raise ValueError("MCP 报文超过 512 KiB。")
        self.process.stdin.write(wire + b"\n")
        self.process.stdin.flush()

    def _receive(self, deadline):
        # Both a reply and a notification can arrive in one pipe read. Do not
        # mix select with buffered readline, which can hide the second frame.
        while True:
            end = self.buffer.find(b"\n")
            if end >= 0:
                line = self.buffer[:end]
                del self.buffer[:end + 1]
                return json.loads(line)
            if len(self.buffer) > 1024 * 1024:
                raise RuntimeError("MCP 回复过长。")
            remaining = deadline - time.monotonic()
            if not select.select([self.process.stdout], [], [], max(0, remaining))[0]:
                return None
            data = os.read(self.process.stdout.fileno(), 65536)
            if not data:
                raise RuntimeError("MCP 连接已关闭。")
            self.buffer.extend(data)

    def request(self, method, params, notification=False, *, timeout=5):
        msg = {"method": method, "jsonrpc": "2.0", "params": params}
        if not notification:
            self.seq += 1
            msg["id"] = self.seq
        self._send(msg)
        if notification:
            return
        deadline = time.monotonic() + timeout
        while True:
            response = self._receive(deadline)
            if response is None:
                self.request("notifications/cancelled", {"requestId": self.seq}, notification=True)
                raise TimeoutError("MCP 请求超时。")
            if "id" not in response and "method" in response:
                self.notifications.append(response)
                continue
            if response.get("id") != self.seq:
                raise RuntimeError("MCP 回复 ID 不匹配。")
            if "error" in response:
                raise RuntimeError(response["error"]["message"])
            return response["result"]

    def call(self, name, **args):
        result = self.request("tools/call", {"name": name, "arguments": args},
                              timeout=20 if name == "wait_for_status" else 5)
        value = result["structuredContent"]
        assert result["isError"] != value["ok"]
        return value

    def subscribe_status(self):
        return self.request("resources/subscribe", {"uri": STATUS_URI})

    def read_status(self):
        reply = self.request("resources/read", {"uri": STATUS_URI})
        return json.loads(reply["contents"][0]["text"])

    def unsubscribe_status(self):
        reply = self.request("resources/unsubscribe", {"uri": STATUS_URI})
        self.notifications.clear()
        return reply

    def next_notification(self, timeout=10):
        """Return one buffered or new notification, or None on timeout."""
        if self.notifications:
            return self.notifications.popleft()
        message = self._receive(time.monotonic() + timeout)
        if message is not None and ("id" in message or "method" not in message):
            raise RuntimeError("等待通知时收到意外的 MCP 回复。")
        return message

    def close(self):
        self.process.stdin.close()
        self.process.wait(timeout=4)
        self.process.stdout.close()

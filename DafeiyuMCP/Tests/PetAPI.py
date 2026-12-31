"""Offline in-memory HTTP and routing tests. Only tools/list uses the local binary.

Run from the project root with python3 -B DafeiyuMCP/Tests/PetAPI.py.
No phone-home, playback, actual HTTP listener, user score, or desktop app.
"""
from copy import deepcopy
from hashlib import sha256
from http.client import HTTPResponse
from io import BytesIO
import json
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import pet_api as api


def canonical(obj):
    return json.dumps(obj, ensure_ascii=False, sort_keys=True, allow_nan=False,
                      separators=(",", ":")).encode("utf-8")


def notation():
    return dict(version=3, ppq=48, bpm=99, length_ticks=96, title="测试和弦",
                notes=[dict(at=0, ticks=90, midi=48, hand="left", velocity=55),
                       dict(at=0, ticks=42, midi=68, hand="right", velocity=62)])


def singing_notation(version=2):
    # One original sustained syllable. No external score or voice assets.
    return dict(version=version, key="C", meter="2/4", bpm=96, title="单音测试",
                bars=[[dict(midi=60, ticks=48, lyric="啊")]])


def reply_body(action, *, uid="reply-1", expected="", user_text=None, **fields):
    body = dict(version=1, action=action, **fields)
    result = dict(command_id=uid, expected_playback_id=expected, content=canonical(body).decode())
    if action in ("score", "sing") and "score" in fields:
        result["user_text"] = user_text if user_text is not None else canonical(fields["score"]).decode()
    elif user_text is not None:
        result["user_text"] = user_text
    return result


class FakeSession:
    """Record exact forwarded arguments. Simulate the pet's write journal by ID."""

    def __init__(self, catalog):
        self.catalog = catalog
        self.calls, self.writes, self.history = [], [], {}
        self.songs = [{"id": "canon", "title": "D大调卡农"}, {"id": "elise", "title": "致爱丽丝"}]
        self.playback_id = None
        self.speech_error = None
        self.offline = False
        self.closed = 0

    def request(self, method, args):
        assert (method, args) == ("tools/list", {})
        return deepcopy(self.catalog)

    def call(self, name, **args):
        self.calls.append((name, deepcopy(args)))
        if self.offline:
            return dict(ok=False, phase="failed", error=dict(code="control_disabled"))
        reply = dict(ok=True, phase="completed", state={"mode": "idle"})
        if name == "list_songs":
            reply["state"].update(playback_id=self.playback_id, queue=[{"title": "私有队列内容"}])
            return dict(reply, songs=deepcopy(self.songs))
        if name == "get_status":
            return reply
        uid = args["command_id"]
        key = (name, canonical(args))
        if uid in self.history:
            prior, response = self.history[uid]
            if prior != key:
                return dict(ok=False, command_id=uid, phase="failed",
                            error=dict(code="command_conflict"))
            return dict(response, replayed=True)
        guard = args.get("expected_playback_id")
        if guard == "stale" or (self.playback_id is not None and guard not in (None, self.playback_id)):
            reply = dict(ok=False, command_id=uid, phase="failed", error=dict(code="playback_changed"))
        elif name == "speak_text" and self.speech_error:
            reply = dict(ok=False, command_id=uid, phase="failed", error=dict(code=self.speech_error))
        else:
            self.writes.append((name, deepcopy(args)))
            reply.update(command_id=uid, phase="queued", queue_id=uid)
        self.history[uid] = (key, deepcopy(reply))
        return reply

    def close(self):
        self.closed += 1


class Pipe:
    """Back BaseHTTPRequestHandler and HTTPResponse with bytes only."""

    def __init__(self, data):
        self.input = BytesIO(data)
        self.output = bytearray()

    def settimeout(self, timeout):
        pass

    def makefile(self, mode, *args):
        assert mode == "rb"
        return self.input

    def sendall(self, data):
        self.output.extend(data)


class PetAPI(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        # Schema discovery is a local stdio operation. Never send tools/call
        # to the live server, even if a running pet happens to be available.
        discovery = api.Session(api.SERVER)
        try:
            cls.catalog = discovery.request("tools/list", {})
        finally:
            discovery.close()
            discovery.process.stdout.close()

    def setUp(self):
        self.pet = FakeSession(self.catalog)
        self.session = patch.object(api, "Session", return_value=self.pet)
        self.session.start()
        self.addCleanup(self.session.stop)

    def http(self, path, data=None, *, status=200, headers=(), mime="application/json"):
        method = "GET" if data is None else "POST"
        body = b"" if data is None else data if isinstance(data, bytes) else canonical(data)
        fields = [f"{method} /v1/{path} HTTP/1.1", "Host: local", f"Content-Type: {mime}",
                  f"Content-Length: {len(body)}", *headers]
        conn = Pipe(("\r\n".join(fields) + "\r\n\r\n").encode("ascii") + body)
        api.Request(conn, ("local", 0), object())
        result = HTTPResponse(Pipe(conn.output))
        result.begin()
        raw = result.read()
        self.assertEqual(result.status, status, raw[:120])
        self.assertEqual(result.getheader("Cache-Control"), "no-store")
        self.assertEqual(int(result.getheader("Content-Length")), len(raw))
        self.assertEqual(result.headers.get_content_type(), "application/json")
        response = json.loads(raw)
        self.assertIs(response["ok"], status == 200)
        return response

    def test_score_schema_matches_mcp_and_excludes_model_source_hash(self):
        info = self.http("score-schema")
        tools = {v["name"]: v["inputSchema"] for v in self.catalog["tools"]}
        self.assertIn("enqueue_piano", tools)
        self.assertEqual(info["score"], tools["import_score"]["properties"]["score"])
        self.assertEqual(info["modes"], {"1": "piano_and_voice", "2": "piano_and_voice", "3": "piano_only"})
        gen = info["generation"]
        self.assertNotIn("仅原创", gen["description"])
        self.assertIs(gen["additionalProperties"], False)
        fields = gen["properties"]
        self.assertEqual(set(fields), {"version", "title", "ppq", "bpm", "length_ticks", "notes"})
        self.assertEqual(set(gen["required"]), set(fields) - {"title"})
        self.assertEqual(fields["version"]["enum"], [3])
        note = fields["notes"]["items"]
        self.assertEqual(note["properties"]["hand"]["enum"], ["left", "right"])
        self.assertEqual(fields["notes"]["maxItems"], 4096)
        self.assertIs(note["additionalProperties"], False)
        singing = info["singing"]
        self.assertIs(singing["additionalProperties"], False)
        self.assertEqual(set(singing["properties"]["version"]["enum"]), {1, 2})
        self.assertNotIn("source_sha256", singing["properties"])
        self.assertNotIn("notes", singing["properties"])
        self.assertIn("lyric", singing["properties"]["bars"]["items"]["items"]["properties"])
        self.assertEqual(self.pet.calls, [])
        self.assertEqual(self.pet.closed, 1)

    def test_dialogue_exposes_only_catalog_and_contract_without_private_state(self):
        self.pet.songs.extend(dict(id=f"piece{i}", title=f"测试曲{i}", composer="额外数据")
                              for i in range(20))
        brief = self.http("dialogue")
        self.assertEqual(set(brief), {"ok", "system", "schema", "playback_id"})
        self.assertEqual(brief["playback_id"], "")
        self.assertEqual(self.pet.calls, [("list_songs", {})])
        prompt = brief["system"]
        self.assertNotIn("额外数据", prompt)
        self.assertNotIn("私有队列内容", prompt)
        self.assertIn(canonical(brief["schema"]).decode(), prompt)
        for song in self.pet.songs:
            self.assertIn(song["title"], prompt)
            self.assertIn(song["id"], prompt)
        for term in ("曲库外", "仅供参考", "95", "公版", "原创", "原谱", "受保护", "JSON", "120",
                     "sing", "唱歌", "弹唱"):
            self.assertIn(term, prompt)
        for term in ("出版至少95年", "不得凭曲名猜谱", "不补缺", "不上传", "不外部抓取受保护音乐", "不模仿任何已有作品"):
            self.assertIn(term, prompt)
        for forbidden in ("曲库外也可点歌", "不要仅因曲单没有收录就拒绝", "曲库外乐谱用 score 动作"):
            self.assertNotIn(forbidden, prompt)
        for obsolete in ("不搜索外部音乐", "仅原创双手钢琴", "指定曲目只能", "只有用户明确要求原创"):
            self.assertNotIn(obsolete, prompt)
        self.pet.playback_id = "private-track-id"
        self.assertEqual(self.http("dialogue"), dict(brief, playback_id=self.pet.playback_id))
        variants = brief["schema"]["oneOf"]
        self.assertEqual(len(variants), 7)
        fields = {}
        for variant in variants:
            props = variant["properties"]
            self.assertEqual(set(variant["required"]), set(props))
            self.assertIs(variant["additionalProperties"], False)
            self.assertEqual(props["version"], {"type": "integer", "enum": [1]})
            action, = props["action"]["enum"]
            fields[action] = {k: v for k, v in props.items() if k not in ("version", "action")}
        self.assertEqual(set(fields), {"chat", "lookup", "song", "score", "sing", "skip", "stop"})
        self.assertEqual(fields["chat"]["text"]["maxLength"], 120)
        self.assertEqual(fields["song"]["song_id"]["enum"], [s["id"] for s in self.pet.songs])
        formats = self.http("score-schema")
        self.assertEqual(fields["score"], {"score": formats["generation"]})
        self.assertEqual(fields["sing"], {"score": formats["singing"]})
        self.assertEqual((fields["skip"], fields["stop"]), ({}, {}))
        self.http("dialogue", {}, status=404)
        self.http("reply", status=404)
        self.assertFalse(self.pet.writes)

    def test_empty_catalog_keeps_score_and_sing_actions_without_empty_enum(self):
        self.pet.songs = []
        brief = self.http("dialogue")
        actions = [v["properties"]["action"]["enum"][0] for v in brief["schema"]["oneOf"]]
        self.assertEqual(set(actions), {"chat", "lookup", "score", "sing", "skip", "stop"})
        self.assertNotIn('"enum":[]', brief["system"])
        response = self.http("reply", reply_body("score", score=notation()))
        self.assertEqual(response["action"], "score")
        self.assertEqual([name for name, args in self.pet.writes], ["enqueue_piano"])

    def test_lookup_returns_metadata_intent_only_and_rejects_unrelated_queries(self):
        valid = reply_body("lookup", query="公版练习", user_text="帮我找公版练习的乐谱书目")
        self.assertEqual(self.http("reply", valid),
                         dict(ok=True, action="lookup", query="公版练习", metadata_only=True))
        for query, user in (("外造曲名", "弹测试曲"), ("https://bad.invalid", "查https://bad.invalid"),
                            ("歌词", "查歌词"), ("密码", "查密码"), ("原曲", "你好原曲"),
                            ("测试曲", None), ("测试曲", "你好测试曲"), ("家庭地址", "请查家庭地址"), ("0123456789", "请查0123456789的乐谱")):
            self.http("reply", reply_body("lookup", query=query, user_text=user), status=422)
        self.http("reply", reply_body("lookup", query="测试曲", user_text="找测试曲",
                                    score=notation()), status=422)
        self.assertFalse(self.pet.writes)
        self.assertFalse(self.pet.calls)

    def test_singing_routes_add_digest_and_dispatch_only_once(self):
        self.pet.songs = []
        self.pet.playback_id = "live"
        for version in (1, 2):
            score = singing_notation(version)
            expected = dict(score, source_sha256=sha256(canonical(score)).hexdigest())
            for path in ("reply", "perform", "sing", "model-response"):
                with self.subTest(version=version, path=path):
                    uid = f"voice-{version}-{path}"
                    guard = dict(command_id=uid, expected_playback_id="live")
                    if path == "reply":
                        request = reply_body("sing", uid=uid, expected="live", score=score)
                    elif path in ("perform", "sing"):
                        request = dict(guard, score=score)
                    else:
                        request = dict(guard, content=canonical(score).decode(), user_text=canonical(score).decode())
                    ack = dict(ok=True, phase="accepted", action="sing")
                    with patch.object(api, "enqueue_singing", return_value=ack) as enqueue:
                        result = self.http(path, request)
                        enqueue.assert_called_once_with(self.pet, expected, uid, "live")
                    self.assertEqual((result["action"], result["phase"]), ("sing", "accepted"))
        self.assertEqual(self.pet.calls, [])
        self.assertEqual(self.pet.writes, [])

    def test_singing_rejects_wrong_action_fields_and_invalid_scores_before_dispatch(self):
        score = singing_notation()
        with patch.object(api, "enqueue_singing") as enqueue:
            self.http("reply", reply_body("sing"), status=422)
            self.http("reply", reply_body("sing", score=score, text="啊"), status=422)
            self.http("reply", reply_body("sing", score=notation()), status=422)
            self.http("reply", reply_body("score", score=score), status=422)
            forged = dict(score, source_sha256="f" * 64)
            self.http("reply", reply_body("sing", score=forged, user_text="即兴唱两句"), status=422)
            self.http("model-response", dict(content=canonical(forged).decode()), status=422)
            for bad in (dict(score, version=True), dict(score, bars=[]), dict(score, path="/unused"),
                        dict(score, bars=[[dict(midi=60, ticks=48, lyric=None)]]),
                        dict(score, bars=[[dict(midi=60, ticks=0, lyric="啊")]])):
                self.http("reply", reply_body("sing", score=bad), status=422)
                self.http("perform", dict(score=bad), status=422)
                self.http("sing", dict(score=bad), status=422)
                self.http("model-response", dict(content=canonical(bad).decode()), status=422)
            enqueue.assert_not_called()
        self.assertEqual(self.pet.calls, [])

    def test_reply_chat_preserves_text_without_parsing_it_as_a_command(self):
        text = "大肥鱼，弹卡农。"
        request = reply_body("chat", text=text, expected="old")
        for _ in range(2):
            self.assertEqual(self.http("reply", request), dict(ok=True, action="chat", text=text, spoken=True))
        self.assertEqual(self.pet.writes, [("speak_text", dict(command_id="reply-1", text=text))])
        self.http("reply", reply_body("chat", uid="limit", text="好" * 120))
        err = self.http("reply", reply_body("chat", text="改口。"), status=409)
        self.assertEqual(err["error"]["code"], "command_conflict")

    def test_reply_chat_text_only_if_busy_or_local_voice_unavailable(self):
        for reason in ("busy", "voice_unavailable", "speech_failed"):
            self.pet.speech_error = reason
            req = reply_body("chat", uid=reason, text="我在。")
            result = self.http("reply", req)
            self.assertEqual(result, dict(ok=True, action="chat", text="我在。", spoken=False, reason=reason))
            self.pet.speech_error = None
            self.assertEqual(self.http("reply", req), result)
        self.assertFalse(self.pet.writes)

    def test_reply_song_score_and_controls_dispatch_only_corresponding_actions(self):
        score = notation()
        hashed = dict(score, source_sha256=sha256(canonical(score)).hexdigest())
        self.pet.songs.append(dict(id="new_piece", title="新增测试曲"))
        with patch.object(api, "compose", side_effect=AssertionError), \
                patch.object(api, "interpret", side_effect=AssertionError):
            for action, name, extra, sent, title in [
                ("song", "enqueue_song", {"song_id": "new_piece"}, {"song_id": "new_piece"}, "新增测试曲"),
                ("score", "enqueue_piano", {"score": score}, {"score": hashed}, score["title"]),
                ("skip", "skip_playback", {}, {}, None), ("stop", "stop_playback", {}, {}, None),
            ]:
                command = reply_body(action, uid=action, expected="live", **extra)
                result = self.http("reply", command)
                self.assertEqual(result["action"], action)
                self.assertEqual(result["command_id"], action)
                self.assertEqual(result.get("title"), title)
                self.assertNotIn("score", result)
                self.assertEqual(self.pet.writes[-1], (name, dict(command_id=action, expected_playback_id="live",
                                                                  **sent)))
            del score["title"]
            result = self.http("reply", reply_body("score", uid="untitled", score=score))
            self.assertEqual(result["title"], "临时独奏")
            self.assertNotIn("title", self.pet.writes[-1][1]["score"])

    def test_reply_off_catalog_score_does_not_require_song_lookup_or_local_composition(self):
        score = notation()
        score["title"] = "outside_catalog"
        self.assertNotIn(score["title"], {s["title"] for s in self.pet.songs})
        self.http("reply", reply_body("song", uid="unknown", song_id=score["title"]), status=422)
        self.assertFalse(self.pet.writes)
        self.pet.calls.clear()
        self.pet.playback_id = "live"
        with patch.object(api, "compose", side_effect=AssertionError), \
                patch.object(api, "interpret", side_effect=AssertionError):
            result = self.http("reply", reply_body("score", uid="outside", expected="live", score=score))
        self.assertEqual((result["action"], result["title"], result["phase"]), ("score", score["title"], "queued"))
        sent = dict(score, source_sha256=sha256(canonical(score)).hexdigest())
        self.assertEqual(self.pet.calls, [("enqueue_piano", dict(command_id="outside",
                                                                expected_playback_id="live", score=sent))])
        self.assertEqual(self.pet.writes, self.pet.calls)

    def test_dialogue_music_origin_gate_before_dispatch(self):
        for text in ("弹一首陌生曲", "原创《陌生曲》", "即兴模仿某歌", "原谱", "弹一首出版95年的曲子"):
            self.http("reply", reply_body("score", score=notation(), user_text=text), status=422)
            self.http("reply", reply_body("sing", score=singing_notation(), user_text=text), status=422)
        no_origin = reply_body("score", score=notation())
        del no_origin["user_text"]
        self.http("reply", no_origin, status=422)
        self.http("model-response", {"content": canonical(notation()).decode()}, status=422)
        # Partial source may not be silently completed or changed.
        exact = notation()
        changed = dict(exact, notes=exact["notes"] + [dict(at=1, ticks=1, midi=72)])
        self.http("reply", reply_body("score", score=changed, user_text=canonical(exact).decode()), status=422)
        self.assertFalse(self.pet.writes)
        result = self.http("reply", reply_body("score", score=notation(), user_text="即兴弹一个和弦"))
        self.assertEqual(result["title"], "原创短练习")
        self.assertEqual(self.pet.writes[-1][1]["score"]["title"], "原创短练习")
        with patch.object(api, "enqueue_singing", return_value={"ok":True,"phase":"accepted"}) as sing:
            self.http("reply", reply_body("sing", score=singing_notation(), user_text="即兴唱两句"))
            self.assertEqual(sing.call_args.args[1]["title"], "原创短练习")
        self.http("reply", reply_body("score", uid="exact", score=exact, user_text=canonical(exact).decode()))
        self.assertEqual(self.pet.writes[-1][1]["score"]["notes"], exact["notes"])

    def test_reply_lost_ack_replay_precedes_playback_guard(self):
        for action, args in [("song", dict(song_id="canon")), ("score", dict(score=notation())),
                             ("skip", {}), ("stop", {})]:
            self.pet.playback_id = "before"
            req = reply_body(action, uid=action, expected="before", **args)
            self.http("reply", req)  # Discard the first acknowledgement.
            self.pet.playback_id = "after"
            self.assertTrue(self.http("reply", req)["replayed"])
            for changed, code in [(dict(command_id=action + "-late"), "playback_changed"),
                                  (dict(expected_playback_id="after"), "command_conflict")]:
                err = self.http("reply", dict(req, **changed), status=409)
                self.assertEqual((err["error"]["code"], err["action"]), (code, action))
                self.assertNotIn("title", err)
        self.assertEqual(len(self.pet.writes), 4)

    def test_reply_requires_exact_envelope_and_nonempty_control_target(self):
        req = reply_body("skip", expected="live")
        for field in req:
            self.http("reply", {k: v for k, v in req.items() if k != field}, status=422)
        for changes in (dict(extra=1), dict(command_id=""), dict(command_id="a" * 65),
                        dict(expected_playback_id=None), dict(expected_playback_id="id/2"),
                        dict(content={}), dict(content="")):
            self.http("reply", dict(req, **changes), status=422)
        for action in ("skip", "stop"):
            self.http("reply", reply_body(action), status=422)
        self.assertFalse(self.pet.calls)

    def test_reply_rejects_malformed_or_unapproved_actions_before_dispatch(self):
        req = reply_body("skip", expected="live")
        for bad in ('[]', '{}', '{"version":true,"action":"stop"}', '{"version":1.0,"action":"stop"}',
                    '{"version":1,"action":"skip","action":"stop"}', '{"version":1,"action":[]}',
                    '{"version":1,"action":"stop","command_id":"injected"}',
                    '{"version":1,"action":"skip","expected_playback_id":"injected"}',
                    '{"version":1,"action":"score","score":{"version":3,"version":2}}'):
            self.http("reply", dict(req, content=bad), status=422)
        for bad in (" ", "not json", "{}{}", "~~~json\n{}\n~~~"):
            self.http("reply", dict(req, content=bad), status=400)
        for action in ("", "clear_queue", "tools/call", "enqueue_piano", "run_shell", "set_speech_voice"):
            self.http("reply", reply_body(action, expected="live"), status=422)
        for bad in ("", " ", "hello", "你\n好", "好" * 121, "你\u200b好", "你\u0000好", 1, ["你好"]):
            self.http("reply", reply_body("chat", text=bad), status=422)
        for bad in (None, "原谱", {}, dict(notation(), version=True), dict(notation(), source_sha256="f" * 64),
                    dict(notation(), bpm=99.0), dict(notation(), url="file:///private"),
                    dict(notation(), notes=[dict(at=0, ticks=1, midi=60, command="stop")])):
            self.http("reply", reply_body("score", score=bad, user_text="即兴弹一个和弦"), status=422)
        self.assertFalse(self.pet.calls)

    def test_reply_unknown_song_and_offline_fail_closed(self):
        for song in ("", None, [], "canon/1", "卡农", "nonexistent"):
            self.http("reply", reply_body("song", song_id=song), status=422)
        self.pet.offline = True
        for path, body in [("dialogue", None), ("reply", reply_body("song", song_id="canon")),
                           ("reply", reply_body("chat", text="你好。"))]:
            result = self.http(path, body, status=409)
            self.assertEqual(result["error"]["code"], "control_disabled")
            self.assertNotIn("system", result)
        self.assertFalse(self.pet.writes)

    def test_generate_is_local_reproducible_and_has_no_side_effects(self):
        req = dict(command_id="dry-1", prompt="三拍轻快的原创", bars=6, bpm=109)
        a = self.http("generate", req)
        b = self.http("generate", dict(reversed(list(req.items()))))
        self.assertEqual(a, b)
        self.assertEqual(a["command_id"], req["command_id"])
        self.assertEqual(a["source"], "local")
        score = a["score"]
        self.assertEqual(score["version"], 3)
        self.assertEqual(score["bpm"], 109)
        self.assertEqual(score["length_ticks"], 3 * 6 * score["ppq"])
        self.assertEqual({n["hand"] for n in score["notes"]}, {"left", "right"})
        self.assertTrue(all(0 <= n["at"] < n["at"] + n["ticks"] <= score["length_ticks"]
                            and 21 <= n["midi"] <= 108 and 1 <= n["velocity"] <= 127
                            for n in score["notes"]))
        digest = score.pop("source_sha256")
        self.assertEqual(digest, sha256(canonical(score)).hexdigest())
        self.assertNotIn(req["prompt"].encode(), canonical(score))
        self.assertEqual(self.pet.calls, [])

    def test_perform_provided_score_preserved_and_retries_deduplicate(self):
        score = dict(notation(), source_sha256="ab" * 32)
        body = dict(score=score, command_id="play-1", expected_playback_id="")
        output = self.http("perform", body)
        self.assertEqual((output["source"], output["score"]), ("provided", score))
        self.assertEqual(self.pet.writes, [("enqueue_piano", body)])
        self.assertTrue(self.http("perform", body)["replayed"])
        conflict = self.http("perform", dict(body, score=dict(score, bpm=100)), status=409)
        self.assertEqual(conflict["error"]["code"], "command_conflict")
        self.assertEqual(len(self.pet.writes), 1)

    def test_perform_prompt_and_generate_agree_and_guard_errors_propagate(self):
        prompt = dict(command_id="local-1", prompt="慢一点的原创", bars=3)
        dry = self.http("generate", prompt)
        play = self.http("perform", dict(prompt, expected_playback_id="current"))
        self.assertEqual(dry["score"], play["score"])
        self.assertEqual(self.pet.writes, [("enqueue_piano", dict(score=dry["score"],
                          command_id="local-1", expected_playback_id="current"))])
        stale = self.http("perform", dict(prompt, command_id="local-2", expected_playback_id="stale"), status=409)
        self.assertEqual(stale["error"]["code"], "playback_changed")
        self.assertNotIn("score", stale)
        self.assertEqual(len(self.pet.writes), 1)

    def test_model_response_hashes_canonical_notation_and_only_forwards_notes(self):
        score = notation()
        req = dict(content=json.dumps(score, indent=3), command_id="model-1", user_text=canonical(score).decode())
        response = self.http("model-response", req)
        self.assertEqual(response["source"], "model_response")
        expected = dict(score, source_sha256=sha256(canonical(score)).hexdigest())
        self.assertEqual(self.pet.writes, [("enqueue_piano", dict(command_id="model-1", score=expected))])
        retry = dict(req, content=canonical(score).decode("utf-8"))
        self.assertTrue(self.http("model-response", retry)["replayed"])
        self.assertEqual(len(self.pet.writes), 1)

    def test_command_original_canon_and_generic_music(self):
        line = "大肥鱼，给我弹一首轻快的原创音乐"
        body = dict(text=line, command_id="music-1", expected_playback_id="live")
        output = self.http("command", body)
        self.assertEqual(output["source"], "local")
        self.assertGreater(output["score"]["bpm"], 100)
        self.assertEqual({n["hand"] for n in output["score"]["notes"]}, {"left", "right"})
        retry = self.http("command", body)
        self.assertTrue(retry["replayed"])
        self.assertEqual(retry["score"], output["score"])
        self.http("command", dict(text="大肥鱼弹卡农", command_id="canon-1"))
        generic = self.http("command", dict(text="演奏音乐", command_id="music-2"))
        self.assertEqual(generic["source"], "local")
        self.assertEqual(self.pet.writes, [
            ("enqueue_piano", dict(command_id="music-1", expected_playback_id="live", score=output["score"])),
            ("enqueue_song", dict(command_id="canon-1", song_id="canon")),
            ("enqueue_piano", dict(command_id="music-2", score=generic["score"])),
        ])

    def test_command_tempo_length_and_spoken_controls(self):
        for count, bars in (("十一", 11), ("十二", 12), ("二十一", 21), ("两", 2), ("32", 32)):
            request = dict(text=f"请即兴弹一段{count}小节的音乐，每分钟96拍", command_id=f"length-{bars}")
            score = self.http("command", request)["score"]
            self.assertEqual(score["bpm"], 96)
            self.assertEqual(score["length_ticks"], bars * 4 * score["ppq"])
        self.http("command", {"text": "演奏一首钢琴曲"})
        self.assertEqual(self.pet.writes[-1][0], "enqueue_piano")
        self.http("command", {"text": "即兴弹一小节"}, status=422)
        self.http("command", {"text": "即兴弹三十三小节"}, status=422)
        for index, (text, name) in enumerate([("朗读：春天", "speak_text"), ("别说了", "stop_speaking"),
                                               ("下一首", "skip_playback"), ("停一下", "stop_playback")]):
            self.http("command", dict(text=text, command_id=f"control-{index}"))
            self.assertEqual(self.pet.writes[-1][0], name)
        self.assertEqual(self.pet.writes[-4][1]["text"], "春天")
        for text in ("朗读：春天", "别说了"):
            self.http("command", dict(text=text, expected_playback_id="live"), status=422)

    def test_unknown_song_bad_commands_and_offline_catalog_never_enqueue(self):
        for text in ("大肥鱼，弹《没有这首测试曲》", "弹《安静》", "大肥鱼，给我弹一首《轻快测试曲》",
                     "", "   ", "弹卡农\n停止", "a" * 513, 12):
            self.http("command", dict(text=text), status=422)
        self.pet.offline = True
        err = self.http("command", dict(text="演奏音乐"), status=409)
        self.assertEqual(err["error"]["code"], "control_disabled")
        self.assertEqual(self.pet.writes, [])

    def test_wake_word_greetings_and_known_quoted_titles(self):
        for text in ("你好", "大肥鱼，你好呀", "大肥鱼，说：早上好"):
            self.http("command", dict(text=text))
            self.assertEqual(self.pet.writes[-1][0], "speak_text")
        self.assertEqual(self.pet.writes[-1][1]["text"], "早上好")
        for text, song in (("大肥鱼弹《卡农》", "canon"), ("请播放《致爱丽丝》", "elise")):
            self.http("command", dict(text=text))
            name, args = self.pet.writes[-1]
            self.assertEqual((name, args["song_id"]), ("enqueue_song", song))

    def test_bad_model_response_never_becomes_a_tool_call(self):
        bad = [dict(notation(), source_sha256="e" * 64), dict(notation(), command_id="extra"),
               {"name": "stop_playback"}, dict(notation(), path="/unused"), dict(notation(), version=2)]
        for content in [json.dumps(x) for x in bad] + [notation(), "[]", '{"version":3,"version":3}']:
            self.http("model-response", dict(content=content), status=422)
        self.http("model-response", dict(content="```json\n{}\n```"), status=400)
        self.assertEqual(self.pet.calls, [])

    def test_invalid_scores_prompts_and_ids_fail_before_dispatch(self):
        good = dict(notation(), source_sha256="f" * 64)
        note = good["notes"][0]
        for change in ({"midi": 109}, {"midi": 20}, {"hand": "third"}, {"at": -1},
                       {"velocity": 128}, {"midi": True}, {"ticks": 97}, {"lyric": "字"}):
            self.http("perform", {"score": dict(good, notes=[dict(note, **change)])}, status=422)
        for score in [notation(), dict(good, source_sha256="x"), dict(good, notes=[]),
                      dict(good, notes=[note] * 33), dict(good, notes=[note] * 4097),
                      dict(good, length_ticks=good["bpm"] * good["ppq"] * 10 + 1)]:
            self.http("perform", {"score": score}, status=422)
        for data in ({}, {"prompt": ""}, {"prompt": "原创", "bars": 33},
                     {"prompt": "原创", "bpm": True}, {"prompt": "原创", "seed": 1},
                     {"prompt": "原创", "command_id": "invalid id"},
                     {"prompt": "原创", "expected_playback_id": "x" * 65}):
            self.http("perform", data, status=422)
        self.assertEqual(self.pet.calls, [])

    def test_readonly_endpoints_and_allowlist(self):
        self.http("status")
        self.http("songs")
        self.http("tools/get_status", {"query_id": "job-1"})
        self.http("tools/run_shell", {}, status=422)
        self.http("unknown", status=404)
        self.http("unknown", {}, status=404)
        self.assertEqual(self.pet.calls, [("get_status", {}), ("list_songs", {}),
                                          ("get_status", {"query_id": "job-1"})])

    def test_transport_error_closes_session_without_leaking_internal_detail(self):
        with patch.object(self.pet, "call", side_effect=OSError("private error text")):
            body = self.http("status", status=503)
        self.assertEqual(body["error"]["code"], "unavailable")
        self.assertNotIn(b"private error text", canonical(body))
        self.assertEqual(self.pet.closed, 1)

    def test_http_boundaries_reject_ambiguous_requests_before_session(self):
        for raw, status in [(b"{", 400), (b"\xff", 400), (b'{"bpm":NaN}', 422),
                            (b'{"prompt":"a","prompt":"b"}', 422), (b"[]", 422),
                            (b"", 422), (b"x" * (api.WIRE_LIMIT + 1), 422)]:
            self.http("generate", raw, status=status)
        for header in ("Transfer-Encoding: chunked", "Origin: null", "Content-Length: 2"):
            self.http("perform", {}, headers=[header], status=422)
        self.http("perform", {}, mime="text/plain", status=422)
        self.assertEqual(self.pet.closed, 0)


if __name__ == "__main__":
    unittest.main(verbosity=2)

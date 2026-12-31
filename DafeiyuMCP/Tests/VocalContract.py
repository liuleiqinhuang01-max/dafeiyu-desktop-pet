"""In-memory singing preflight. No model, microphone, audio, MCP or pet."""
from copy import deepcopy
import hashlib
import json
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from vocal_contract import singing_contract, validate_singing


def note(**fields):
    return {"midi": 60, "ticks": 24, "lyric": "啊", **fields}


def sample(**fields):
    return {"version": 1, "meter": "4/4", "key": "C", "bpm": 100, "bars": [[note()]], **fields}


class Singing(unittest.TestCase):
    def test_model_schema(self):
        event = {"properties": {"lyric": {}, "overlay": {}}}
        source = {"properties": {"key": {}, "meter": {}, "version": {}, "source_sha256": {},
                                 "title": {}, "bpm": {}, "notes": {}, "counter": {},
                                 "bars": {"items": {"items": event}}}}
        original = deepcopy(source)
        obj = singing_contract(source)
        self.assertEqual(source, original)
        self.assertIs(obj["additionalProperties"], False)
        fields = obj["properties"]
        self.assertEqual(set(fields), set(sample()) | {"title", "counter"})
        self.assertEqual(set(obj["required"]), set(sample()))
        self.assertEqual(fields["version"]["enum"], [1, 2])
        self.assertEqual(fields["bpm"]["minimum"], 40)
        self.assertEqual(fields["bpm"]["maximum"], 200)
        self.assertNotIn("source_sha256", json.dumps(obj))

    def test_provenance(self):
        value = sample(title="测试")
        original = deepcopy(value)
        source = json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode()
        result = validate_singing(value)
        self.assertEqual(result, dict(original, source_sha256=hashlib.sha256(source).hexdigest()))
        self.assertEqual(value, original)
        self.assertEqual(validate_singing(value, provided=True), result)
        existing = sample(source_sha256="0" * 64)
        self.assertEqual(validate_singing(existing, provided=True), existing)
        with self.assertRaises(ValueError):
            validate_singing(existing)
        for digest in ["A" * 64, "a" * 63, False, None]:
            with self.assertRaises(ValueError):
                validate_singing(sample(source_sha256=digest), provided=True)

    def test_instrumental_and_ties(self):
        voice = note(overlay=[dict(midi=60, ticks=24)])
        bar = [note(lyric=None), note(lyric=""), voice, note(lyric="", breath=True)]
        value = sample(version=2, bars=[bar], counter=[dict(at=48, **note())])
        self.assertEqual(validate_singing(value)["bars"], [bar])
        # A single very short event is valid as part of a tied note.
        validate_singing(sample(bars=[[note(ticks=1), note(lyric="")]]))
        validate_singing(sample(bars=[[note(ticks=96)], [note(ticks=1, lyric="")]]))
        validate_singing(sample(bars=[[{"midi": 0, "ticks": 12}, note()]]))

    def test_bad_values_and_silence(self):
        invalid = [None, [], {}, sample(version=3), sample(version=True), sample(bpm=100.0),
                   sample(key=1), sample(meter=[]), sample(url="abc"), sample(title="\n"),
                   sample(bars=[[]]), sample(bars=[[note()], [note()]]),
                   sample(bars=[[note(ticks=96), note()]]), sample(counter=[]),
                   sample(bars=[[dict(midi=60, ticks=24)]]),
                   sample(bars=[[note(), note(midi=0, lyric=""), note(lyric="")]]),
                   sample(bars=[[note(breath=True), note(lyric="")]]),
                   sample(version=2, bars=[[note(lyric=None)]]),
                   sample(version=2, bars=[[note(overlay=[dict(midi=60, ticks=25)])]]),
                   sample(version=2, counter=[dict(at=1, **note())]),
                   sample(version=2, counter=[dict(at=0, **note())] * 2)]
        for event in [note(lyric=s) for s in ("", None, "a", "啊啊", [], "，")] + [
                note(breath=1), note(midi=60.0), note(ticks=True), note(midi=0),
                note(ticks=1), note(overlay=[]), note(midi=80), note(file="abc")]:
            invalid.append(sample(bars=[[event]]))
        for value in invalid:
            with self.subTest(score=value), self.assertRaises(ValueError):
                validate_singing(value)

    def test_limits(self):
        for version, limit in [(1, 32), (2, 512)]:
            bars = [[note()] * 4 for _ in range(limit // 4)]
            validate_singing(sample(version=version, bpm=120, bars=bars))
            with self.assertRaises(ValueError):
                validate_singing(sample(version=version, bpm=120, bars=bars + [[note()]]))
        for version, count in [(1, 4), (2, 60)]:
            value = sample(version=version, bpm=40, bars=[[note(ticks=96)]] * count)
            validate_singing(value)
            with self.assertRaises(ValueError):
                validate_singing(dict(value, bars=value["bars"] + [[note()]]))
        # Overlay notes share the event cap with the main line.
        bar = [note(ticks=24, breath=False, overlay=[dict(midi=60, ticks=24)])] * 4
        validate_singing(sample(version=2, bars=[bar] * 128))
        with self.assertRaisesRegex(ValueError, "事件"):
            validate_singing(sample(version=2, bars=[bar] * 128 + [[note()]]))
        long_bar = [note(ticks=24, breath=False)] + [note(ticks=24, lyric="", breath=False)] * 3
        validate_singing(sample(version=2, bpm=200, bars=[long_bar] * 256))
        with self.assertRaisesRegex(ValueError, "小节"):
            validate_singing(sample(version=2, bpm=200, bars=[long_bar] * 257))


if __name__ == "__main__":
    unittest.main(verbosity=2)

"""Offline score checks. No pet, model, network or audio device required."""
import hashlib
import json
from pathlib import Path
import random
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from composer import compose, piano_digest, validate_piano


class Composition(unittest.TestCase):
    def test_style_tempo_and_meter(self):
        for text, tempo, beats in [
            ("原创钢琴短曲", 92, 4), ("华尔兹，欢快", 120, 3),
            ("安静的摇篮曲", 68, 4), ("慢一点的小调", 62, 4),
            ("伤感的三拍子曲子", 76, 3), ("激昂的 3/4", 126, 3),
            ("快速可爱", 138, 4),
        ]:
            with self.subTest(text=text):
                score = compose(text, seed=0)
                self.assertEqual(score["bpm"], tempo)
                self.assertEqual(score["length_ticks"], 8 * beats * score["ppq"])
                self.assertTrue(score["title"].startswith("原创"))
        self.assertEqual(compose("慢一点", bpm=112)["bpm"], 112)

    def test_reproducibility_and_private_text(self):
        text = "演奏一首活泼的圆舞曲，私有描述不回传"
        state = random.getstate()
        score = compose(text, seed=10)
        self.assertEqual(score, compose(text, seed=10))
        self.assertNotEqual(score["notes"], compose(text, seed=11)["notes"])
        self.assertEqual(state, random.getstate())
        self.assertEqual(score, compose("活泼的圆舞曲", seed=10))
        digest = score.pop("source_sha256")
        raw = json.dumps(score, separators=(",", ":"), ensure_ascii=False, sort_keys=True)
        self.assertNotIn("私有描述", raw)
        self.assertEqual(digest, hashlib.sha256(raw.encode()).hexdigest())
        self.assertEqual(piano_digest(dict(score, source_sha256="placeholder")), digest)

    def test_phrase_lengths_and_playability(self):
        for bars in range(2, 33):
            for text in ("温柔", "欢快的小调圆舞曲", "悲伤", "热烈的华尔兹"):
                score = compose(text, bars=bars, bpm=300, seed=bars)
                beats = 3 if ("华尔兹" in text or "圆舞曲" in text) else 4
                measure = beats * score["ppq"]
                self.assertEqual(score["length_ticks"], bars * measure)
                self.assertIs(score, validate_piano(score))
                notes = score["notes"]
                self.assertEqual(notes, sorted(notes, key=lambda n: (n["at"], n["midi"])))
                for hand in ("left", "right"):
                    part = [n for n in notes if n["hand"] == hand]
                    self.assertEqual({n["at"] // measure for n in part}, set(range(bars)))
                    self.assertGreater(len({n["velocity"] for n in part}), 1)
                    self.assertTrue(all(36 <= n["midi"] <= 84 for n in part))
                left = [n["midi"] for n in notes if n["hand"] == "left"]
                right = [n for n in notes if n["hand"] == "right"]
                self.assertLess(max(left), min(n["midi"] for n in right))
                self.assertLessEqual(max(left) - min(left), 11)
                for a, b in zip(right, right[1:]):
                    self.assertLessEqual(a["at"] + a["ticks"], b["at"])
                    self.assertLessEqual(abs(a["midi"] - b["midi"]), 7)
                self.assertEqual(right[-1]["midi"] % 12, min(left) % 12)

    def test_invalid_arguments(self):
        for prompt in (False, 0, None, "", "  ", "空\x00白", "甲"*513, "\ud800"):
            with self.assertRaises(ValueError):
                compose(prompt)
        for kwargs in (dict(seed=False), dict(seed=3.5), dict(bars=True), dict(bars=1),
                       dict(bars=33), dict(bars=3.0), dict(bpm="90"), dict(bpm=301),
                       dict(bpm=19), dict(bpm=False)):
            with self.assertRaises(ValueError):
                compose("欢乐", **kwargs)


class PianoValidation(unittest.TestCase):
    def setUp(self):
        self.note = dict(at=0, ticks=1, midi=21)
        self.score = dict(version=3, bpm=20, ppq=1, length_ticks=200,
                          source_sha256="ab"*32, notes=[self.note])

    def test_limits_and_exact_releases(self):
        self.assertIs(validate_piano(self.score), self.score)
        a = dict(self.note, midi=108, velocity=127, hand="right")
        b = dict(self.note, at=1, velocity=1, hand="left")
        validate_piano(dict(self.score, notes=[b]*32 + [a]*32))
        with self.assertRaises(ValueError):
            validate_piano(dict(self.score, notes=[a]*33))
        big = dict(self.score, bpm=300, ppq=9600, length_ticks=28_800_000,
                   notes=[dict(a, at=i*120) for i in range(4096)])
        validate_piano(big)
        with self.assertRaises(ValueError):
            validate_piano(dict(big, notes=big["notes"] + [a]))
        # Distinct one-tick attacks mapped to the same 44.1 kHz sample frame.
        collision = [dict(a, at=6)]*32 + [dict(b, at=7)]
        with self.assertRaises(ValueError):
            validate_piano(dict(big, notes=collision))

    def test_bad_header(self):
        for field in self.score:
            with self.assertRaises(ValueError):
                validate_piano({k: v for k, v in self.score.items() if k != field})
        for patch in (
            dict(version=2), dict(version=3.0), dict(title=" "), dict(title="甲"*65),
            dict(title="x\ny"), dict(title="x\u200by"), dict(title="\udfff"), dict(title=None),
            dict(source_sha256="A"*64), dict(source_sha256="f"*63), dict(source_sha256=0),
            dict(bpm=19), dict(bpm=301), dict(bpm=60.0), dict(ppq=True), dict(ppq=9601),
            dict(length_ticks=0), dict(length_ticks=201), dict(notes=[]), dict(notes=[None]),
            dict(path="file"), dict(bars=[]), dict(notes="[]"),
        ):
            with self.subTest(patch=patch), self.assertRaises(ValueError):
                validate_piano(dict(self.score, **patch))

    def test_bad_note(self):
        for field in self.note:
            with self.assertRaises(ValueError):
                validate_piano(dict(self.score, notes=[{k: v for k, v in self.note.items() if k != field}]))
        for patch in (
            dict(at=-1), dict(at=False), dict(at=200), dict(at=199, ticks=2), dict(ticks=0),
            dict(ticks=1.0), dict(midi="64"), dict(midi=20), dict(midi=109), dict(hand="none"),
            dict(hand=None), dict(velocity=None), dict(velocity=0), dict(velocity=128),
            dict(velocity=True), dict(lyric="x"),
        ):
            with self.subTest(patch=patch), self.assertRaises(ValueError):
                validate_piano(dict(self.score, notes=[dict(self.note, **patch)]))


if __name__ == "__main__":
    unittest.main()

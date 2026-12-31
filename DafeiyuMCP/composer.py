"""Local original two-hand piano miniatures and the pet's v3 score checks.

No score lookup, model, network, playback or global RNG. The prompt only selects
musical parameters. The result contains neither the prompt nor the request ID.
"""
from __future__ import annotations

import hashlib
import json
import random
import re
import unicodedata

if __package__:
    from .piano_import import MAX_NOTES, check, check_polyphony
else:
    from piano_import import MAX_NOTES, check, check_polyphony


def _bytes(obj):
    return json.dumps(obj, ensure_ascii=False, sort_keys=True, separators=(",", ":"),
                      allow_nan=False).encode("utf-8")


def piano_digest(score: dict) -> str:
    """Hash canonical generated source. For file imports keep the original file hash."""
    source = {k: v for k, v in score.items() if k != "source_sha256"}
    return hashlib.sha256(_bytes(source)).hexdigest()


def _integer(value, low, high, field):
    check(type(value) is int and low <= value <= high,
          f"{field} 须为 {low} 至 {high} 的整数")
    return value


def _visible(text, limit, field):
    check(isinstance(text, str) and 1 <= len(text) <= limit and text.strip()
          and all(unicodedata.category(c) not in ("Cc", "Cf", "Cs") for c in text),
          f"{field} 须为 1 至 {limit} 个可显示字符")


def validate_piano(score: dict) -> dict:
    """Check v3 JSON before dispatch. Never fix or drop malformed fields silently."""
    required = {"version", "source_sha256", "bpm", "ppq", "length_ticks", "notes"}
    check(isinstance(score, dict) and required <= score.keys() <= required | {"title"},
          "双手钢琴谱字段缺失或含未知字段")
    _integer(score["version"], 3, 3, "version")
    if "title" in score:
        _visible(score["title"], 64, "标题")
    digest = score["source_sha256"]
    check(isinstance(digest, str) and re.fullmatch("[0-9a-f]{64}", digest),
          "source_sha256 须为 64 位小写十六进制")
    bpm = _integer(score["bpm"], 20, 300, "bpm")
    ppq = _integer(score["ppq"], 1, 9600, "ppq")
    length = _integer(score["length_ticks"], 1, 10 * bpm * ppq, "length_ticks")
    notes = score["notes"]
    check(isinstance(notes, list) and 1 <= len(notes) <= MAX_NOTES,
          f"notes 须含 1 至 {MAX_NOTES} 个音符")
    required = {"at", "ticks", "midi"}
    allowed = required | {"hand", "velocity"}
    for i, n in enumerate(notes, 1):
        label = f"第 {i} 音"
        check(isinstance(n, dict) and required <= n.keys() <= allowed,
              label + "字段缺失或含未知字段")
        at = _integer(n["at"], 0, length - 1, label + " at")
        _integer(n["ticks"], 1, length - at, label + " ticks")
        _integer(n["midi"], 21, 108, label + " midi")
        _integer(n.get("velocity", 80), 1, 127, label + " velocity")
        check(n.get("hand", "left") in ("left", "right"), label + " hand 须为 left 或 right")
    check_polyphony(notes, bpm * ppq)
    check(len(_bytes(score)) <= 384 * 1024, "规范化双手钢琴谱不得超过 384 KiB")
    return score


def _style(prompt):
    text = unicodedata.normalize("NFKC", prompt).lower()

    def has(words):
        return any(w in text for w in words.split())

    waltz = has("华尔兹 圆舞 三拍 三四拍 3/4 waltz")
    minor = has("小调 忧伤 悲伤 悲凉 伤感 哀伤 伤心 难过 忧郁 惆怅 孤独 寂寞 思念 夜曲 minor sad")
    gentle = has("温柔 柔和 抒情 轻柔 治愈 舒缓 安静 平静 宁静 静谧 摇篮 助眠 催眠 晚安 gentle calm")
    lively = has("欢快 轻快 快乐 欢乐 可爱 活泼 俏皮 开心 明快 跳跃 轻盈 童趣 happy playful")
    strong = has("激昂 热血 雄壮 激情 热烈 壮阔 powerful")
    if strong:
        name, tempo, velocity = "浪花行进曲", 126, 92
    elif lively:
        name, tempo, velocity = "水珠跳跳", 120, 79
    elif gentle:
        name, tempo, velocity = "海湾晚安", 68, 58
    elif minor:
        name, tempo, velocity = "潮声渐远", 76, 66
    else:
        name, tempo, velocity = "蓝色浅滩", 92, 72
    if has("慢 缓缓 slow"):
        tempo = 62
    elif has("快速 快节奏 快一点 快点 快些 快板 快的 弹快 fast") or text == "快":
        tempo = 138
    if waltz:
        name += "圆舞曲"
    return "原创 · " + name, tempo, velocity, minor, lively, (3 if waltz else 4)


def _phrases(rng, bars):
    """Four-bar antecedents and responses, fitting a short or odd final phrase."""
    number = 0
    while bars:
        count = 4 if bars >= 6 else bars
        bars -= count
        # Zero-based diatonic roots. An open question ends on V, an answer on I.
        cadence = [3, 4] if bars and number % 2 == 0 else [4, 0]
        roots = [0, rng.choice((3, 5, 2)), rng.choice((3, 5))]
        yield number, roots[:count - 2] + cadence
        number += 1


def _rhythm(rng, beats, lively):
    """Durations in eighths. Reuse one rhythmic cell across varied harmonies."""
    durations = []
    for beat in range(beats):
        if rng.random() < (0.62 if lively else 0.30):
            durations.extend((1, 1))
        else:
            durations.append(2)
    if len(durations) > beats and rng.random() < 0.60:
        i = rng.randrange(len(durations) - 1)
        durations[i:i + 2] = [durations[i] + durations[i + 1]]
    return durations


def compose(prompt: str, *, bars: int = 8, bpm: int | None = None,
            seed: int | None = None) -> dict:
    """Generate a piano_only score. An integer seed makes retries reproducible."""
    _visible(prompt, 512, "创作描述")
    _integer(bars, 2, 32, "bars")
    check(seed is None or type(seed) is int, "seed 须为整数")
    title, tempo, velocity, minor, lively, beats = _style(prompt)
    bpm = tempo if bpm is None else _integer(bpm, 20, 300, "bpm")
    rng = random.Random(seed)
    tonic = rng.choice((60, 62, 65, 67))
    scale = (0, 2, 3, 5, 7, 8, 10) if minor else (0, 2, 4, 5, 7, 9, 11)
    ppq = 48
    measure = beats * ppq
    patterns = [_rhythm(rng, beats, lively) for _ in range(3)]
    contour = [rng.choice((-2, -1, 1, 2)) for _ in range(beats * 2)]
    previous = 4
    notes = []
    offset = 0
    for phrase, roots in _phrases(rng, bars):
        for index, root in enumerate(roots):
            closing = index == len(roots) - 1
            resolution = closing and root == 0
            final = offset + measure == bars * measure
            # Raise the leading tone in the minor dominant for both hands.
            intervals = scale[:6] + (11,) if minor and root == 4 else scale

            def pitch(degree):
                return tonic + intervals[degree % 7] + 12 * (degree // 7)

            def play(hand, start, length, key, force):
                notes.append(dict(at=offset + start, ticks=length, midi=key, hand=hand,
                                  velocity=force + rng.randint(-2, 2)))

            # Keep the left hand within one octave. Select the closest inversion
            # in that register, leaving space below the right-hand melody.
            chord = {(root + step) % 7 for step in (0, 2, 4)}
            low, mid, high = sorted(pitch(i) - 12 for i in chord)
            swell = (0, 5, 9, 4, 0)[index]
            force = velocity + swell - (8 if final else 0)
            bass = force - 17
            if final:
                play("left", 0, measure - 3, low, bass)
                play("left", ppq // 2, measure - ppq // 2 - 3, high, bass - 5)
                play("left", ppq, measure - ppq - 3, mid, bass - 7)
            elif beats == 3 or lively:
                for beat in range(beats):
                    if beat == 0 or (beats == 4 and beat == 2):
                        play("left", beat * ppq, ppq - 6, low, bass)
                    else:
                        for key in (mid, high):
                            play("left", beat * ppq, ppq * 2 // 3, key, bass - 6)
            else:
                for beat, key in enumerate((low, high, mid, high)):
                    play("left", beat * ppq, ppq - 2, key, bass - (4 if beat else 0))

            # Repeat the opening rhythm, invert the contour in the answer, and
            # use passing notes on weak subdivisions. Cadences lead to the tonic.
            rhythm = patterns[(index + (phrase // 2) % 2) % 3]
            if resolution:
                rhythm = [2 * beats] if final else [2 * beats - 2, 2]
            cursor = 0
            for j, units in enumerate(rhythm):
                end = cursor + units
                direction = contour[j] * (-1 if phrase % 2 else 1)
                target = previous + direction
                strong = cursor == 0 or units >= 2 or cursor == 4
                choices = [d for d in range(11) if not strong or d % 7 in chord]
                if resolution and j == 0:
                    choices = [7]
                elif root == 4 and not closing:
                    # Approach the cadence early enough to avoid a last-moment
                    # leap from a low passing note to the raised leading tone.
                    if j == len(rhythm) - 1:
                        choices = [6, 8]
                    elif j == len(rhythm) - 2:
                        choices = [d for d in choices if d >= 3]
                # Proximity keeps individual steps playable, the phrase centre
                # prevents the line getting stuck at either end of the register.
                centre = 5 + (index % 3)
                degree = min(choices, key=lambda d: abs(d - target) + 0.5 * abs(d - centre)
                             + 2 * (d == previous) + 3 * max(0, abs(d - previous) - 3)
                             + rng.random() * 1.6)
                length = units * ppq // 2
                gap = length // 4 if lively and not resolution else 2
                if end == 2 * beats and closing and not final:
                    gap += ppq // 4
                emphasis = 4 if cursor == 0 else (-4 if cursor % 2 else 0)
                play("right", cursor * ppq // 2, length - gap, pitch(degree), force + emphasis)
                previous, cursor = degree, end
            offset += measure

    notes.sort(key=lambda n: (n["at"], n["midi"]))
    score = dict(version=3, title=title, bpm=bpm, ppq=ppq, length_ticks=offset, notes=notes)
    score["source_sha256"] = piano_digest(score)
    return validate_piano(score)

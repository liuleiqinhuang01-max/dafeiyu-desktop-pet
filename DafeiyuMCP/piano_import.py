"""Offline piano score converter. Never starts the pet or sends a file path over MCP.

Use expanded, fixed-tempo piano scores. MIDI CC64 extends the sounding note
through pedal-up or the next attack on that key. Port information, mix, layout,
articulation and dynamic markings are outside the note/time/velocity interchange.
MusicXML uses written durations, pitches with <alter>, and default piano velocity.
"""
import argparse
import hashlib
import io
import json
import os
from pathlib import Path
import re
import struct
import unicodedata
import xml.etree.ElementTree as ET


MAX_INPUT = 8 * 1024 * 1024
MAX_NOTES = 4096


def check(condition, message):
    if not condition:
        raise ValueError(message)


def note(at, midi, hand, velocity=None):
    check(21 <= midi <= 108, "音高超出钢琴 88 键范围")
    result = dict(at=at, midi=midi)
    if hand:
        result["hand"] = hand
    if velocity is not None:
        result["velocity"] = velocity
    return result


def read(stream, size):
    data = stream.read(size)
    check(len(data) == size, "MIDI 数据不完整")
    return data


def variable_int(stream):
    value = 0
    for _ in range(4):
        byte = read(stream, 1)[0]
        value = value * 128 + (byte & 127)
        if byte < 128:
            return value
    raise ValueError("无效的 MIDI 变长整数")


def midi_track(stream):
    """Decode channel messages, running status, tempo and explicit track end."""
    check(read(stream, 4) == b"MTrk", "缺少 MIDI 音轨")
    size = int.from_bytes(read(stream, 4), "big")
    chunk = io.BytesIO(read(stream, size))
    running = None
    tick = 0
    while chunk.tell() < size:
        tick += variable_int(chunk)
        first = read(chunk, 1)[0]
        if first == 0xff:
            running = None
            meta = read(chunk, 1)[0]
            payload = read(chunk, variable_int(chunk))
            if meta == 0x2f:
                check(not payload and chunk.tell() == size, "MIDI 轨道结束位置无效")
                yield tick, "end", None, None, None
                return
            if meta == 0x51:
                usec = int.from_bytes(payload, "big")
                check(len(payload) == 3 and usec > 0, "MIDI 速度信息无效")
                bpm = round(60_000_000 / usec)
                check(bpm > 0 and abs(60_000_000 / bpm - usec) <= 1,
                      "MIDI 速度须对应整数 BPM")
                yield tick, "tempo", None, bpm, None
            continue
        if first >= 128:
            check(first < 0xf0, "请先移除 MIDI 系统专有事件")
            running = first
            first = read(chunk, 1)[0]
        check(running is not None, "MIDI 缺少通道状态")
        kind, channel = running >> 4, running & 15
        second = 0 if kind in (12, 13) else read(chunk, 1)[0]
        check(max(first, second) < 128, "无效的 MIDI 数据字节")
        if kind in (8, 9):
            check(channel != 9, "请只导出钢琴轨道，移除打击乐")
            yield tick, "on" if kind == 9 and second else "off", channel, first, second
        elif kind == 11 and first == 64:
            yield tick, "pedal", channel, first, second
        elif kind == 12:
            check(first < 8, "请只导出钢琴音色的 MIDI")
        else:
            check(kind == 11 and first in (0, 7, 10, 11, 32, 91, 93),
                  "请先移除弯音、触后或不支持的 MIDI 控制器")
    raise ValueError("MIDI 音轨缺少结束事件")


def midi_score(data, hands, bpm):
    stream = io.BytesIO(data)
    magic, size, fmt, count, ppq = struct.unpack(">4sIHHH", read(stream, 14))
    check(magic == b"MThd" and size == 6 and fmt in (0, 1)
          and 1 <= count <= 256 and (fmt == 1 or count == 1),
          "仅支持 MIDI 0/1，最多 256 轨")
    check(1 <= ppq <= 9600, "MIDI 须使用 1 至 9600 PPQ，暂不支持 SMPTE")
    events = []
    length = 0
    # Merge tracks for channel-wide sustain. Sort stably so events on one
    # track keep their original order, including release and re-attack.
    for index in range(count):
        for tick, kind, channel, key, value in midi_track(stream):
            if kind == "end":
                length = max(tick, length)
            else:
                events.append((tick, index, kind, channel, key, value))
                check(len(events) <= 100_000, "MIDI 事件过多")
    check(not stream.read(1), "MIDI 末尾有多余数据")
    notes, used = [], set()
    held, sustained, pedal = {}, {}, set()
    for tick, track, kind, channel, key, value in sorted(events, key=lambda e: e[0]):
        if kind == "tempo":
            # Standard MIDI Files start at 120 BPM unless a tempo is supplied.
            check((bpm is None and (tick == 0 or key == 120)) or bpm == key,
                  "MIDI 变速或与 --bpm 不一致")
            bpm = key
        elif kind == "pedal":
            if value >= 64:
                pedal.add(channel)
            else:
                pedal.discard(channel)
                for item in sustained.pop(channel, {}).values():
                    item["ticks"] = tick - item["at"]
        else:
            finger = track, channel, key
            if kind == "on":
                check(finger not in held, "同一 MIDI 音轨和通道重复按下未释放的同音")
                check(len(notes) < MAX_NOTES, "起音超过 4096 个")
                previous = sustained.get(channel, {}).pop((track, key), None)
                if previous is not None:
                    previous["ticks"] = tick - previous["at"]
                item = note(tick, key, hands.get(track), value)
                notes.append(item)
                held[finger] = item
                used.add(track)
            else:
                item = held.pop(finger, None)
                check(item is not None and tick > item["at"], "MIDI 松键没有对应的有效按键")
                item["ticks"] = tick - item["at"]
                if channel in pedal:
                    sustained.setdefault(channel, {})[track, key] = item
    check(not held, "MIDI 有音符缺少松键事件")
    check(set(hands) <= used, "指定的 MIDI 手部分轨不存在或没有钢琴音符，第一轨编号为 0")
    for keys in sustained.values():
        for item in keys.values():
            item["ticks"] = length - item["at"]
    return bpm if bpm is not None else 120, ppq, length, notes


def number(text, field):
    check(text and re.fullmatch(r"-?\d{1,9}(?:\.0+)?", text.strip()),
          f"缺失或无效的 MusicXML {field}，须为整数")
    return int(text.split(".")[0])


def pitch_of(element):
    pitch = element.find("pitch")
    check(pitch is not None, "仅支持有确定音高的 MusicXML 钢琴音符")
    step = pitch.findtext("step")
    offset = dict(C=0, D=2, E=4, F=5, G=7, A=9, B=11)
    check(step in offset, "MusicXML 音名无效")
    octave = number(pitch.findtext("octave"), "octave")
    alter = number(pitch.findtext("alter", "0"), "alter")
    accidental = element.findtext("accidental")
    if accidental is not None:
        signs = {"sharp": 1, "flat": -1, "natural": 0, "double-sharp": 2,
                 "flat-flat": -2, "sharp-sharp": 2}
        check(signs.get(accidental) == alter, "临时记号与 MusicXML alter 不符")
    return 12 * (octave + 1) + offset[step] + alter


def tie_types(element):
    played = {t.get("type") for t in element.findall("tie")}
    printed = {t.get("type") for t in element.findall("notations/tied")}
    if "continue" in printed:
        printed.remove("continue")
        printed.update(("start", "stop"))
    check(not (played and printed and played != printed), "MusicXML 延音线标记不一致")
    ties = played or printed
    check(ties <= {"start", "stop"}, "无法识别 MusicXML 延音线")
    return ties


def xml_tempo(element):
    for tag in element.iter("sound"):
        if "tempo" in tag.attrib:
            yield number(tag.get("tempo"), "tempo")
    for tag in element.iter("metronome"):
        check(tag.findtext("beat-unit") == "quarter" and tag.find("beat-unit-dot") is None,
              "请将节拍器标示换算为四分音符速度")
        yield number(tag.findtext("per-minute"), "per-minute")


def xml_meter(element):
    if element.find("senza-misura") is not None:
        return None
    check(len(element.findall("beats")) == len(element.findall("beat-type")) == 1,
          "暂不支持 MusicXML 复合拍号")
    beats = number(element.findtext("beats"), "beats")
    unit = number(element.findtext("beat-type"), "beat-type")
    check(beats > 0 and unit > 0, "MusicXML 拍号须为正值")
    return beats, unit


def xml_score(data, swap, bpm):
    # Standard MusicXML DOCTYPEs are common. ElementTree does not fetch
    # external DTDs. Restrict input to UTF-8 without custom entities.
    text = data.decode("utf-8-sig")
    check("\0" not in text and "<!ENTITY" not in text, "仅接受不含自定义实体的 UTF-8 XML")
    root = ET.fromstring(text)
    check(root.tag == "score-partwise" and len(root.findall("part")) == 1,
          "仅支持未压缩的单钢琴 part 的 score-partwise MusicXML")
    part = root.find("part")
    unsupported = {"repeat", "ending", "measure-repeat", "multiple-rest", "grace",
                   "transpose", "octave-shift", "pedal", "ornaments", "cue",
                   "segno", "coda", "tuning", "staff-tuning", "unpitched"}
    jumps = {"dacapo", "dalsegno", "tocoda", "fine", "damper-pedal",
             "soft-pedal", "sostenuto-pedal", "time-only", "attack", "release"}
    for tag in part.iter():
        check(tag.tag not in unsupported and not jumps.intersection(tag.attrib),
              f"请先展开反复、转调、踏板和装饰音等演奏记号，遇到 {tag.tag}")
    staves = {number(el.text, "staves") for el in part.iter("staves")}
    check(staves in (set(), {1}, {2}), "仅支持固定一或两个钢琴谱表")
    dual = staves == {2}
    check(not swap or dual, "--swap-staves 适用于双谱表")
    hands = ["right", "left"]
    if swap:
        hands.reverse()

    ppq = meter = None
    length = 0
    notes, tied = [], {}
    for measure in part.findall("measure"):
        cursor = end = length
        anchor = None
        for element in measure:
            kind = element.tag
            if kind == "attributes":
                times = element.findall("time")
                if times:
                    check(end == length and len(times) == 1, "暂不支持小节中途换拍或双手不同拍号")
                    meter = xml_meter(times[0])
                if element.find("divisions") is not None:
                    divisions = number(element.findtext("divisions"), "divisions")
                    check(1 <= divisions <= 9600 and ppq in (None, divisions),
                          "MusicXML divisions 须固定在 1 至 9600")
                    ppq = divisions
                continue
            if kind in ("direction", "sound"):
                for tempo in xml_tempo(element):
                    offset = number(element.findtext("offset", "0"), "offset")
                    check((cursor + offset == 0 and bpm is None) or bpm == tempo,
                          "MusicXML 速度须从开头固定，且与 --bpm 一致")
                    bpm = tempo
                continue
            if kind in ("print", "barline", "harmony", "bookmark", "link", "grouping"):
                continue
            check(kind in ("backup", "forward", "note"), f"不支持的 MusicXML 元素 {kind}")
            duration = number(element.findtext("duration"), "duration")
            check(ppq is not None and duration > 0, "须先指定 divisions，时值须为正")
            if kind != "note":
                cursor += duration if kind == "forward" else -duration
                check(cursor >= length, "MusicXML backup 超出当前小节")
                end = max(end, cursor)
                anchor = None
                continue

            chord = element.find("chord") is not None
            rest = element.find("rest") is not None
            voice = element.findtext("voice", "1")
            if chord:
                check(not rest and anchor is not None and anchor[1] == voice
                      and duration <= anchor[2], "MusicXML 和弦缺少同声部的有效起音")
                at = anchor[0]
            else:
                at = cursor
                cursor += duration
                end = max(end, cursor)
                anchor = None if rest else (at, voice, duration)
            ties = tie_types(element)
            if rest:
                check(not ties and element.find("pitch") is None, "MusicXML 休止符异常")
                continue
            staff = number(element.findtext("staff", None if dual else "1"), "staff")
            check(staff in ((1, 2) if dual else (1,)), "音符所属谱表无效，请核对 staves")
            pitch = pitch_of(element)
            key = staff, voice, pitch
            if "stop" in ties:
                item = tied.pop(key, None)
                check(item is not None and item["at"] + item["ticks"] == at,
                      "延音线缺少连续的同声部同音起点")
                item["ticks"] += duration
            else:
                check(key not in tied, "延音线重复起点")
                check(len(notes) < MAX_NOTES, "起音超过 4096 个")
                item = note(at, pitch, hands[staff - 1] if dual else None)
                item["ticks"] = duration
                notes.append(item)
            if "start" in ties:
                tied[key] = item
        check(end > length, "空小节须写明休止时值")
        if meter and measure.get("implicit") != "yes":
            beats, unit = meter
            check((end - length) * unit == 4 * beats * ppq,
                  "小节时值与拍号不符，请补明休止或按原谱标记 implicit 弱起小节")
        length = end
    check(not tied, "MusicXML 延音线缺少终点")
    check(bpm is not None, "MusicXML 缺少速度，请明确传入 --bpm")
    check(ppq is not None, "MusicXML 缺少 divisions")
    return bpm, ppq, length, notes


def check_polyphony(notes, ticks_per_minute):
    spans = [(n["at"], n["at"] + n["ticks"]) for n in notes]

    def validate(intervals):
        changes = [(start, 1) for start, stop in intervals]
        changes.extend((stop, -1) for start, stop in intervals)
        sounding = 0
        for _, delta in sorted(changes):
            sounding += delta
            check(sounding <= 32, "同时发声超过 32 音")

    validate(spans)
    if ticks_per_minute > 44_100 * 60:
        # ScoreTimeline rounds positive times half-up, then guarantees one frame.
        def frame(tick):
            return int(tick * 60 / ticks_per_minute * 44_100 + 0.5)

        validate([(frame(a), max(frame(a) + 1, frame(b))) for a, b in spans])


def convert(data, *, bpm=None, title=None, left_track=None, right_track=None, swap_staves=False):
    check(0 < len(data) <= MAX_INPUT, "输入文件须非空且不超过 8 MiB")
    if data.startswith(b"MThd"):
        check(not swap_staves, "--swap-staves 仅适用于 MusicXML")
        check(left_track is None or left_track != right_track, "左右手不能指定为同一轨")
        hands = {i: hand for i, hand in ((left_track, "left"), (right_track, "right"))
                 if i is not None}
        bpm, ppq, length, notes = midi_score(data, hands, bpm)
    else:
        check(left_track is None and right_track is None, "分轨参数仅适用于 MIDI")
        check(not data.startswith(b"PK"), "请先导出未压缩的 MusicXML")
        bpm, ppq, length, notes = xml_score(data, swap_staves, bpm)
    check(type(bpm) is int and 20 <= bpm <= 300, "BPM 须为 20 至 300 的整数")
    check(notes and 0 < length <= 10 * bpm * ppq, "须有钢琴音符且总长不超过 600 秒")
    check_polyphony(notes, bpm * ppq)
    notes.sort(key=lambda n: (n["at"], n["midi"]))
    result = dict(version=3, source_sha256=hashlib.sha256(data).hexdigest(),
                  bpm=bpm, ppq=ppq, length_ticks=length, notes=notes)
    if title is not None:
        check(title.strip() and len(title) <= 64
              and all(unicodedata.category(c) not in ("Cc", "Cf") for c in title),
              "标题限 1 至 64 个可显示字符")
        result["title"] = title
    return result


def main(argv=None):
    parser = argparse.ArgumentParser(description="将本机固定速度钢琴 MIDI 或 MusicXML 转为临时 v3 谱，不联网、不播放")
    parser.add_argument("input", type=Path, help="MIDI 格式 0/1 或未压缩、单 part 的 MusicXML")
    parser.add_argument("output", type=Path, help="新建 JSON 文件，拒绝覆盖")
    parser.add_argument("--bpm", type=int, help="速度缺失时指定四分音符速度，MIDI 缺省 120")
    parser.add_argument("--title", help="可选标题，默认不附带文件名")
    parser.add_argument("--left-track", type=int, help="左手 MIDI 轨号，从 0 起，省略则自动分手")
    parser.add_argument("--right-track", type=int, help="右手 MIDI 轨号，从 0 起，省略则自动分手")
    parser.add_argument("--swap-staves", action="store_true", help="交换 MusicXML 默认分手（上右下左）")
    args = vars(parser.parse_args(argv))
    source, target = args.pop("input"), args.pop("output")
    try:
        with source.open("rb") as file:
            score = convert(file.read(MAX_INPUT + 1), **args)
        with open(target, "x", encoding="utf-8",
                  opener=lambda path, flags: os.open(path, flags, 0o600)) as file:
            json.dump(score, file, ensure_ascii=False, separators=(",", ":"))
            file.write("\n")
    except (ValueError, OSError, ET.ParseError) as error:
        parser.error(str(error))
    print(f"已转换 {len(score['notes'])} 个起音，{score['bpm']} BPM，{score['ppq']} PPQ")


if __name__ == "__main__":
    main()

"""Preflight v1/v2 singing scores before the native PetScore parser."""
from copy import deepcopy
import json
import re
import unicodedata

if __package__:
    from .composer import piano_digest
    from .piano_import import check
else:
    from composer import piano_digest
    from piano_import import check


REQUIRED = {"version", "key", "meter", "bpm", "bars"}
CAPACITY = {"2/4": 48, "3/4": 72, "4/4": 96}
LIMITS = {1: (16, 24, 32, 96), 2: (256, 360, 512, 1024)}
# Python 3.9's Unicode database predates some extensions. The native parser
# checks the exact isUnifiedIdeograph property of each scalar on this Mac.
HAN = re.compile(r"[\u3400-\u4dbf\u4e00-\u9fff\ufa0e\ufa0f\ufa11\ufa13\ufa14\ufa1f\ufa21"
                 r"\ufa23\ufa24\ufa27-\ufa29\U00020000-\U0002ee5f\U00030000-\U0003347f]")


def singing_contract(schema: dict) -> dict:
    """Only the notes and singing fields of import_score are model-writable."""
    props = {k: deepcopy(schema["properties"][k])
             for k in ("title", "key", "meter", "bpm", "bars", "counter")}
    props["version"] = {"type": "integer", "enum": [1, 2]}
    props["bpm"].update(minimum=40, maximum=200)
    props["counter"]["minItems"] = 1
    props["bars"]["items"]["items"]["properties"]["overlay"]["minItems"] = 1
    return {
        "type": "object", "properties": props, "required": sorted(REQUIRED),
        "additionalProperties": False,
        "description": (
            "中文弹唱谱，仅限用户确切提供的原谱或明确原创短练习，不猜谱、不补缺、不模仿。bars 是小节数组，每小节为事件数组。四分音符 24 ticks，"
            "2/4、3/4、4/4 每小节分别 48、72、96 ticks，仅末小节可不足。"
            "主唱至少一个汉字，midi 48 至 79，每次起音至少 80 毫秒。"
            "v1 短句最多 16 小节、24 秒、32 字、96 项。"
            "v2 整曲最多 256 小节、360 秒、512 字、1024 项，支持器乐、overlay 和 counter。"
            "总大小上限 56 KiB，摘要由接收端生成，只证明内容完整性，不证明谱源。"
        ),
    }


def _syllable(value):
    return type(value) is str and HAN.fullmatch(value) is not None


def _number(value, low, high):
    return type(value) is int and low <= value <= high


def validate_singing(score, *, provided=False) -> dict:
    """Retain every supplied event exactly. Only a local caller may supply a source hash."""
    check(type(score) is dict and REQUIRED <= score.keys(), "弹唱谱缺少必要字段")
    version = score["version"]
    check(type(version) is int and version in LIMITS, "弹唱谱仅支持整数版本 1 或 2")
    full = version == 2
    allowed = REQUIRED | {"title", "source_sha256"}
    if full:
        allowed.add("counter")
    check(score.keys() <= allowed, "弹唱谱含未知或不支持的字段")
    if "source_sha256" in score:
        check(provided, "模型不得自行填写来源摘要")
        digest = score["source_sha256"]
        check(type(digest) is str and re.fullmatch("[0-9a-f]{64}", digest), "无效的谱源摘要")
    if "title" in score:
        title = score["title"]
        check(type(title) is str and title.strip() and len(title) <= 64
              and all(unicodedata.category(ch) not in ("Cc", "Cf", "Cs") for ch in title),
              "标题须为 1 至 64 个可显示字符")
    check(type(score["key"]) is str and re.fullmatch("[A-G][#b]?m?", score["key"]), "弹唱调号无效")
    bpm, meter, bars = score["bpm"], score["meter"], score["bars"]
    check(_number(bpm, 40, 200) and type(meter) is str and meter in CAPACITY, "弹唱速度或拍号无效")
    capacity = CAPACITY[meter]
    max_bars, seconds, max_words, max_events = LIMITS[version]
    check(type(bars) is list and 1 <= len(bars) <= max_bars, "弹唱小节数量超限或为空")
    event_keys = {"midi", "ticks", "lyric", "breath"}
    if full:
        event_keys.add("overlay")

    elapsed = words = count = 0
    previous_pitch = 0
    can_extend = instrumental = False
    # Delay the duration check until equal-pitch ties have merged.
    attacks = []
    for index, bar in enumerate(bars, 1):
        label = f"第{index}小节，"
        check(type(bar) is list and 1 <= len(bar) <= max_events - count, label + "事件超限或为空")
        count += len(bar)
        end = elapsed + capacity
        for event in bar:
            check(type(event) is dict and event.keys() <= event_keys, label + "事件字段无效")
            pitch, ticks = event.get("midi"), event.get("ticks")
            breath = event.get("breath", False)
            check((_number(pitch, 48, 79) or _number(pitch, 0, 0)) and _number(ticks, 1, end - elapsed)
                  and type(breath) is bool, label + "音高、时值或换气标记无效")
            elapsed += ticks
            check(elapsed * 60 <= seconds * 24 * bpm, label + "超过弹唱时长上限")
            if "overlay" in event:
                overlay = event["overlay"]
                check(pitch and type(overlay) is list and 1 <= len(overlay) <= 8, label + "附加琴音无效")
                count += len(overlay)
                check(count <= max_events, label + "事件数超限")
                remaining = ticks
                for note in overlay:
                    check(type(note) is dict and note.keys() == {"midi", "ticks"}
                          and _number(note["midi"], 48, 79) and _number(note["ticks"], 1, remaining)
                          and note["ticks"] * 60000 >= 80 * 24 * bpm, label + "附加琴音时值或音高无效")
                    remaining -= note["ticks"]
            if pitch == 0:
                check(not breath and event.get("lyric", "") == "", label + "休止不能带唱词或换气")
                previous_pitch = 0
                can_extend = instrumental = False
                continue
            check("lyric" in event, label + "音符缺少 lyric")
            lyric = event["lyric"]
            if lyric is None:
                check(full and not breath, label + "器乐段须用 v2 且不能换气")
                instrumental = True
            elif lyric == "":
                check(can_extend or (instrumental and pitch == previous_pitch and not breath),
                      label + "延音须紧接未换气的唱字或同音器乐")
            else:
                check(_syllable(lyric), label + "唱字须为单个汉字")
                words += 1
                check(words <= max_words, label + "唱字数超限")
                instrumental = False
            if lyric == "" and pitch == previous_pitch:
                attacks[-1] += ticks
            else:
                attacks.append(ticks)
            previous_pitch, can_extend = pitch, not instrumental and not breath
        check(elapsed == end or index == len(bars), label + f"请补齐至 {capacity} ticks")
    check(words > 0, "弹唱谱至少需要一个主唱汉字")
    if "counter" in score:
        line = score["counter"]
        check(type(line) is list and 1 <= len(line) <= 16 and words + len(line) <= max_words
              and count + len(line) <= max_events, "叠唱数量超限或为空")
        last = 0
        for note in line:
            check(type(note) is dict and note.keys() == {"at", "ticks", "midi", "lyric"}
                  and _number(note["at"], last, elapsed - 1) and _number(note["midi"], 48, 79)
                  and _number(note["ticks"], 1, min(capacity, elapsed - note["at"]))
                  and _syllable(note["lyric"]), "叠唱事件无效")
            last = note["at"] + note["ticks"]
            attacks.append(note["ticks"])
    check(min(attacks) * 60000 >= 80 * 24 * bpm, "实际起音须至少 80 毫秒")
    result = score.copy()
    if "source_sha256" not in result:
        result["source_sha256"] = piano_digest(score)
    check(len(json.dumps(result, ensure_ascii=False, separators=(",", ":")).encode()) <= 56 * 1024,
          "规范化唱谱不得超过 56 KiB")
    return result

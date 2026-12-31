"""Local Mandarin inventory. No score, pitches, recorded phrases or user text in the inventory."""
import re
import sys
import sysconfig
from pathlib import Path

# The host's installed Python supplies pypinyin. Do not add the user site or
# import any package paths from the score or the client.
try:
    import pypinyin
except ImportError:
    base=Path(sysconfig.get_path("stdlib"))/"site-packages"
    sys.path.append(str(base))
    import pypinyin

from pypinyin import lazy_pinyin, Style

def romanize(text):
    keys=lazy_pinyin(text,style=Style.NORMAL,strict=True,errors=lambda s:list(s))
    if len(keys)!=len(text):
        raise ValueError("one pronunciation per syllable required")
    return keys

def inventory():
    # Standard everyday, monophonic reference words. GB2312 level 1 supplies
    # less common syllables; prefer a clear sustained tone in an isolated cue.
    favored='阿安昂奥爱白班包杯冰不才草春重从打大当刀道得灯登地东对多朵儿发方风飞非福夫高山哥个给共工光归国海好和黑很红花黄回会几家见将江叫节金今开看口来蓝老了里两林流龙路绿妈马门明梦你年鸟南女那能哦飘平七前桥亲轻情秋去人日如三上手水生声是时说双送天听她同土晚万望温我无问西下小心星香雪一夜有月云雨在再早真中国字走做'
    chars=[]
    for lead in range(0xb0,0xf8):
        for tail in range(0xa1,0xff):
            try:
                chars.append(bytes([lead,tail]).decode('gb2312'))
            except UnicodeDecodeError:
                continue
    best={}
    for rank,c in enumerate(dict.fromkeys(favored+''.join(chars))):
        token=lazy_pinyin(c,style=Style.TONE3,neutral_tone_with_five=True)[0]
        unit=token[:-1] if token[-1].isdigit() else token
        if not re.fullmatch('[a-z]{1,6}',unit) or unit in {'m','n','ng','hm','hng'}:
            continue
        # Prefer characters that have one common reading, then high tones.
        poly=',' in pypinyin.constants.PINYIN_DICT.get(ord(c),'')
        score=(rank>=len(favored),rank>3900,poly,token[-1] not in '12',rank)
        best.setdefault(unit,[]).append((score,c))
    return {key:[c for _,c in sorted(candidates)] for key,candidates in sorted(best.items())}

def parts(key):
    # Retain whole-syllable transitions in the acoustic data. The split only
    # controls attack and sustain lengths, never an orthographic cut in PCM.
    consonant=re.match('zh|ch|sh|[bpmfdtnlgkhjqxrzcs]',key)
    onset=consonant.group() if consonant else ''
    return onset,key[len(onset):]

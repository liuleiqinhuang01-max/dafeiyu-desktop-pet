"""Offline signal and interface checks. No playback, no files containing speech."""
import array
import io
import math
from pathlib import Path
import subprocess
import sys
import time
import wave

SAY = Path(__file__).resolve().with_name("say")
TEST = "早上好，我是大肥鱼。你想听一首钢琴曲吗？"


def run(args, raw):
    return subprocess.run([str(SAY), *args], input=raw, capture_output=True,
                          timeout=30, cwd="/", env={"PATH": "/usr/bin:/bin"})


def test_voice(voice):
    start = time.monotonic()
    result = run([voice], TEST.encode())
    elapsed = time.monotonic() - start
    assert result.returncode == 0 and not result.stderr, result.stderr
    wav = result.stdout
    assert wav[:4] == b"RIFF" and wav[8:12] == b"WAVE"
    assert len(wav) == int.from_bytes(wav[4:8], "little") + 8
    with wave.open(io.BytesIO(wav), "rb") as f:
        assert f.getparams()[:3] == (1, 2, 22050)
        assert f.getcomptype() == "NONE"
        duration = f.getnframes() / f.getframerate()
        assert 1 < duration < 12, duration
        samples = array.array("h", f.readframes(f.getnframes()))
        if sys.byteorder != "little":
            samples.byteswap()
        assert len(samples) == f.getnframes()
    peak = max(map(abs, samples))
    rms = math.sqrt(sum(x*x for x in samples) / len(samples))
    assert rms > 10 and peak > 300
    print(f"PASS {voice} 22050Hz mono PCM16 duration={duration:.3f}s peak={peak} "
          f"rms={rms:.1f} launch_to_eof={elapsed:.3f}s")
    return wav


if __name__ == "__main__":
    for args, raw in [
        ([], TEST.encode()), (["other"], TEST.encode()),
        (["yuyujiang", "extra"], TEST.encode()), (["yuyujiang"], b""),
        (["yuyujie"], b"\xff"), (["yuyujie"], ("鱼" * 201).encode()),
        (["yuyujie"], "鱼\x00鱼".encode()), (["yuyujiang"], b"...")
    ]:
        fail = run(args, raw)
        assert fail.returncode == 2 and not fail.stdout
        assert TEST.encode() not in fail.stderr
    print("PASS invalid ID, argument count, empty input, malformed UTF-8, oversize, NUL, punctuation")
    assert test_voice("yuyujiang") != test_voice("yuyujie")
    print("PASS distinct outputs; no playback or microphone access requested")

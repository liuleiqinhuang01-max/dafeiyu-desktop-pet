"""Local Fishy v2 speech. Never store the text or play the output here."""
import os
from pathlib import Path
import re
import sys
import wave

ROOT = Path(os.environ["DAFEIYU_FISHY_ROOT"])
VOICES = ("yuyujiang", "yuyujie")
MAX_CHARS = 120
RATE = 22050


def synth(voice: str, text: str) -> bytes:
    import numpy as np
    import sherpa_onnx as sherpa

    directory = ROOT / "models" / f"dsh-vits-{voice}-v2"
    # Relative paths also work if a parent directory contains a comma (FST separator).
    os.chdir(directory)
    config = sherpa.OfflineTtsConfig(
        model=sherpa.OfflineTtsModelConfig(
            vits=sherpa.OfflineTtsVitsModelConfig(
                model="model.onnx", lexicon="lexicon.txt", tokens="tokens.txt"
            ),
            num_threads=2,
            provider="cpu",
        ),
        rule_fsts="phone.fst,date.fst,number.fst",
    )
    if not config.validate():
        raise ValueError("model configuration")
    audio = sherpa.OfflineTts(config).generate(text, sid=0, speed=1.08)
    samples = np.asarray(audio.samples, dtype=np.float32)
    if (audio.sample_rate != RATE or samples.ndim != 1 or not 0 < samples.size <= RATE * 90
            or not np.isfinite(samples).all() or np.max(np.abs(samples)) < 0.001):
        raise ValueError("empty or invalid signal")
    return np.rint(np.clip(samples, -1.0, 1.0) * 32767).astype("<i2").tobytes()


def main() -> int:
    if len(sys.argv) != 2 or sys.argv[1] not in VOICES:
        print("usage: Fishy/say yuyujiang|yuyujie", file=sys.stderr)
        return 2
    try:
        raw = sys.stdin.buffer.read(MAX_CHARS * 4 + 1)
        text = raw.decode("utf8").strip()
    except UnicodeDecodeError:
        return 2
    if (len(raw) > MAX_CHARS * 4 or len(text) > MAX_CHARS
            or not re.search(r"[\u4e00-\u9fff0-9]", text)
            or re.search(r"[\x00-\x08\x0b-\x0c\x0e-\x1f\x7f]", text)):
        print("Fishy requires a short Mandarin sentence", file=sys.stderr)
        return 2
    # Native OOV diagnostics can contain the submitted words. Suppress both
    # channels during inference, keeping only a private descriptor for WAV.
    with os.fdopen(os.dup(1), "wb") as output, os.fdopen(os.dup(2), "w") as errors:
        with open(os.devnull, "wb") as null:
            os.dup2(null.fileno(), 1)
            os.dup2(null.fileno(), 2)
        try:
            pcm = synth(sys.argv[1], text)
        except Exception as exc:
            print("Fishy synthesis failed:", type(exc).__name__, file=errors)
            return 1
        with wave.open(output, "wb") as wav:
            wav.setparams((1, 2, RATE, 0, "NONE", "not compressed"))
            wav.writeframes(pcm)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

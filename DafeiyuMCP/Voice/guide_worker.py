"""Generate verified primary guides in order, plus optional pronunciation cues.

Only the coordinator creates the private folder and its lines.csv. The wire
accepts row numbers, never text, model selectors, file names, or commands.
"""
import os
from pathlib import Path
import sys
import tempfile

ENGINE = Path.home() / "Documents" / "GameVoicePipeline"
VOICES = Path(__file__).resolve().with_name("voices.json")


def serve(folder, requests, replies):
    sys.path.insert(0, str(ENGINE))
    import voice_pipeline as vp
    import soundfile as sf

    folder = folder.resolve(strict=True)
    info = folder.stat()
    lines = folder / "lines.csv"
    if info.st_uid != os.geteuid() or info.st_mode & 0o077 or lines.is_symlink():
        raise ValueError("expected a private guide directory")
    rows = vp.get_rows(lines, VOICES)
    engine = vp.get_engine("qwen")
    renderer = vp.Renderer("qwen")
    source = {"dialogue_sha256": vp.sha(lines), "voices_sha256": vp.sha(VOICES)}
    out = folder / "guide"
    audio = out / "audio"
    for path in (out, audio):
        path.mkdir(mode=0o700, exist_ok=True)
        if path.is_symlink():
            raise ValueError("invalid guide directory")
    manifest = out / "voice_manifest.json"
    lock = out / ".voice-build.lock"
    os.close(os.open(lock, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600))
    try:
        entries = {}
        primary=sum(r['id'].startswith('p') for r in rows)
        expected=0
        while True:
            request=requests.readline(16)
            if not request:
                if expected!=primary or not primary:
                    raise ValueError("incomplete guide batch")
                break
            i=int(request)
            if not 0<=i<len(rows) or request!=f"{i}\n".encode('ascii'):
                raise ValueError("invalid row number")
            row=rows[i]
            if i<primary:
                if i!=expected:
                    raise ValueError("out of order")
                expected+=1
            if row['id'] in entries or row["id"] != ('p' if i<primary else 'r')+str(i):
                raise ValueError("inconsistent row ID")
            # Same seed, preset, normalization, PCM format and metadata as
            # voice_pipeline.build. Renderer.render already normalizes the PCM.
            key = vp.digest({"schema": vp.SCHEMA, "engine": engine, "row": row})
            rel = f"audio/{row['id']}-{key[:16]}.wav"
            try:
                samples = renderer.render(row, key)
                if i>=primary and len(samples)>vp.SAMPLE_RATE*4:
                    raise ValueError("unusable single-character cue")
            except (ValueError,RuntimeError):
                if i<primary:
                    raise
                replies.write(b"skip\n")
                replies.flush()
                continue
            fd, filename = tempfile.mkstemp(suffix=".wav", dir=audio)
            os.close(fd)
            temp = Path(filename)
            try:
                sf.write(filename, samples, vp.SAMPLE_RATE, subtype="PCM_16")
                meta = vp.wav_info(temp)
                os.replace(temp, out / rel)
            finally:
                temp.unlink(missing_ok=True)
            entries[row["id"]] = {
                **{k: row[k] for k in ("character", "text", "spoken_text", "emotion")},
                "key": key, "resource": rel, "speaker": row["profile"]["speaker"],
                "audio": meta,
            }
            replies.write(f"guide/{rel}\n".encode("ascii"))
            replies.flush()
        vp.write_json(manifest, {"schema": vp.SCHEMA, "engine": engine,
                                 "source": source, "lines": entries})
        vp.validate(out, quiet=True)
    finally:
        lock.unlink(missing_ok=True)


def main():
    os.umask(0o077)
    os.environ.update(HF_HOME=str(ENGINE / ".hf-cache"), HF_HUB_OFFLINE="1",
                      TRANSFORMERS_OFFLINE="1", HF_HUB_DISABLE_TELEMETRY="1",
                      PYTHONDONTWRITEBYTECODE="1", OMP_NUM_THREADS="1")
    if len(sys.argv) != 2:
        raise ValueError("expected one private working directory")
    # Keep even native library diagnostics out of the reply channel.
    with os.fdopen(os.dup(sys.stdout.fileno()), "wb") as replies:
        os.dup2(sys.stderr.fileno(), sys.stdout.fileno())
        serve(Path(sys.argv[1]), sys.stdin.buffer, replies)


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print(f"guide worker failed ({type(exc).__name__})", file=sys.stderr)
        raise SystemExit(1)

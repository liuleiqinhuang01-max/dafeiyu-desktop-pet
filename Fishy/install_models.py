"""Verify and install two known Fishy v2 archives. Does not access the network."""
import hashlib
from pathlib import Path
import sys
import tarfile
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parent
DIGESTS = {
    "yuyujiang": "f7ff18369018f324d60aa618450cfdea9bd8158fbdbf799f148d15cde2691eed",
    "yuyujie": "6487e8f7f17392b53b835959bf438d1de661ad3f20354aeb9e1493f49117ecf5",
}
FILES = frozenset(("model.onnx", "tokens.txt", "lexicon.txt", "date.fst",
                   "number.fst", "phone.fst", "MODEL_CARD.txt"))


def verify_and_install(voice: str, check_only: bool) -> None:
    name = f"dsh-vits-{voice}-v2"
    tarball = ROOT / ".download" / (name + ".tar.bz2")
    final = ROOT / "models" / name
    with tarball.open("rb") as source:
        digest = hashlib.file_digest(source, "sha256").hexdigest()
        if digest != DIGESTS[voice]:
            raise ValueError(f"Invalid SHA-256 for {name}")
        source.seek(0)
        if not check_only:
            final.parent.mkdir(exist_ok=True)
        with TemporaryDirectory(dir=ROOT) as tmp, tarfile.open(fileobj=source, mode="r:bz2") as files:
            staging = Path(tmp) / name
            if not check_only:
                staging.mkdir(mode=0o700)
            pending = set(FILES)
            for item in files:
                leaf = Path(item.name).name
                if not item.isfile() or leaf not in pending or item.name != name + "/" + leaf:
                    raise ValueError(f"Invalid member in {name}")
                pending.remove(leaf)
                content = files.extractfile(item).read()
                if check_only or final.exists():
                    if (final / leaf).read_bytes() != content:
                        raise ValueError(f"Existing {name}/{leaf} differs from release")
                else:
                    (staging / leaf).write_bytes(content)
            if pending:
                raise ValueError(f"Incomplete {name}")
            if not check_only and not final.exists():
                staging.rename(final)
    print(f"PASS {name} sha256={digest} files={len(FILES)}")


if __name__ == "__main__":
    if sys.argv[1:] not in ([], ["--check"]):
        raise SystemExit("usage: install_models.py [--check]")
    for voice in DIGESTS:
        verify_and_install(voice, "--check" in sys.argv)

"""Explicitly accepted local-only Fishy downloader and installer."""
import argparse, hashlib, json, os, subprocess, sys, tarfile, tempfile, urllib.request,platform,shutil
from pathlib import Path
from protocol import data_dir
HERE=Path(getattr(sys,"_MEIPASS",Path(__file__).resolve().parent))
try:
    MANIFEST=json.loads((HERE/"fishy-manifest.json").read_text(encoding="utf-8"))
    if set(MANIFEST)!={"yuyujiang","yuyujie"} or any(len(v["files"])!=7 for v in MANIFEST.values()):
        raise ValueError("invalid manifest")
    MANIFEST_ERROR=None
except (OSError,ValueError,TypeError,KeyError,AttributeError):
    MANIFEST={};MANIFEST_ERROR="missing_or_invalid_fishy_manifest"
BASE="https://github.com/bbfang2025-cyber/dsh-pet-voice-fishy/releases/download/v1.3.0/"
def sha(path):
    with path.open("rb") as f:return hashlib.file_digest(f,"sha256").hexdigest()
def verify_files(folder, spec):
    files=spec["files"]
    if set(p.name for p in folder.iterdir())!=set(files):raise ValueError("unexpected/missing model files")
    for name,meta in files.items():
        p=folder/name
        if p.is_symlink() or not p.is_file() or p.stat().st_size!=meta["size"] or sha(p)!=meta["sha256"]:
            raise ValueError("invalid model file: "+name)
def extract_checked_archive(archive,stage,name,spec):
    # Archive root directory entry is optional, but only exactly that directory
    # is allowed. Never call tar.extract or trust a path from an archive.
    pending=set(spec["files"]);root_seen=False
    with tarfile.open(archive,"r:bz2") as tar:
        for item in tar:
            if item.isdir() and item.name.rstrip("/")==name and not root_seen:
                root_seen=True;continue
            leaf=Path(item.name).name
            if (not item.isfile() or item.name!=name+"/"+leaf or
                leaf not in pending or item.size!=spec["files"][leaf]["size"]):
                raise ValueError("unexpected tar member")
            pending.remove(leaf)
            with tar.extractfile(item) as src,(stage/leaf).open("xb") as dst:
                shutil.copyfileobj(src,dst,length=1024*1024)
        if pending:raise ValueError("missing archive members")
    verify_files(stage,spec)
def install_voice(root,voice,download=False):
    spec=MANIFEST[voice]; name=f"dsh-vits-{voice}-v2"
    final=root/"models"/name
    if final.exists():verify_files(final,spec);return
    if not download:raise FileNotFoundError(name)
    cache=root/"downloads";cache.mkdir(parents=True,exist_ok=True)
    archive=cache/(name+".tar.bz2")
    if not archive.exists():
        with tempfile.NamedTemporaryFile(dir=cache,delete=False) as f:
            temp=Path(f.name)
            try:
                with urllib.request.urlopen(BASE+archive.name,timeout=60) as r:
                    while block:=r.read(1024*1024):
                        f.write(block)
                        if f.tell()>300*1024*1024:raise ValueError("archive too large")
            except Exception:
                f.close();temp.unlink(missing_ok=True);raise
        if sha(temp)!=spec["archive_sha256"]:
            temp.unlink();raise ValueError("archive digest mismatch")
        temp.rename(archive)
    if sha(archive)!=spec["archive_sha256"]:raise ValueError("existing archive digest mismatch")
    final.parent.mkdir(parents=True,exist_ok=True)
    with tempfile.TemporaryDirectory(dir=final.parent) as tmp:
        stage=Path(tmp)/name;stage.mkdir()
        extract_checked_archive(archive,stage,name,spec);stage.rename(final)
def python_path(root):
    return root/"venv"/("Scripts/python.exe" if os.name=="nt" else "bin/python")
def check(root):
    if MANIFEST_ERROR:raise ValueError(MANIFEST_ERROR)
    for voice in MANIFEST:install_voice(root,voice,False)
    exe=python_path(root)
    if not exe.is_file():raise FileNotFoundError("Fishy venv missing")
    subprocess.run([str(exe),"-I","-c","import numpy, sherpa_onnx"],check=True,timeout=30)
def main():
    parser=argparse.ArgumentParser();parser.add_argument("--install",action="store_true");args=parser.parse_args()
    if MANIFEST_ERROR:raise SystemExit(MANIFEST_ERROR)
    root=data_dir(False)/"Fishy"
    if not args.install:
        try:check(root);print("Fishy model files verified and Python imports passed")
        except Exception as e:raise SystemExit("Not ready: "+str(e))
        return
    print("Fishy v2 model weights: only personal, non-commercial use; do not redistribute. Code MIT, sherpa-onnx Apache 2.0. https://github.com/bbfang2025-cyber/dsh-pet-voice-fishy/releases/tag/v1.3.0")
    print("Installs Python dependencies from PyPI and two verified archives from the official GitHub release; no upload of text/audio.")
    if input("Type ACCEPT to install: ").strip()!="ACCEPT":raise SystemExit("Cancelled")
    if os.name!="nt" or sys.version_info[:2]!=(3,12) or platform.machine().lower() not in ("amd64","x86_64"):raise SystemExit("Run on Windows Python 3.12 x64")
    root.mkdir(parents=True,exist_ok=True);exe=python_path(root)
    if not exe.exists():subprocess.run([sys.executable,"-m","venv",str(root/"venv")],check=True)
    try:subprocess.run([str(exe),"-I","-c","import sherpa_onnx,numpy"],check=True)
    except subprocess.CalledProcessError:
        subprocess.run([str(exe),"-m","pip","--isolated","install","--only-binary=:all:","--index-url","https://pypi.org/simple","sherpa-onnx==2.0.4","numpy==2.6.0"],check=True)
    for voice in MANIFEST:install_voice(root,voice,True)
    check(root);print("Ready for offline Fishy synthesis; actual speech playback still needs verification.")
if __name__=="__main__":main()

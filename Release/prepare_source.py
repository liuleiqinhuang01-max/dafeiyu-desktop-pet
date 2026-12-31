"""Create deterministic clean source ZIP (not Git history or working tree dump)."""
from pathlib import Path,PurePosixPath
import argparse,hashlib,stat,zipfile
ROOT=Path(__file__).resolve().parents[1]
FORBIDDEN={".git","work","outputs","dist","build","private","PrivateScores","__pycache__",".venv","VoiceRuntime","models","cache","hum-bank",".download"}
BAD_EXT={".pth",".pt",".onnx",".safetensors",".index",".npz",".webm",".mp4",".mp3",".m4a",".aac",".pem",".key",".zip",".exe",".dmg"}
def paths():
    p=ROOT/"Release/files.txt"
    rows=p.read_text(encoding="utf8").splitlines()
    if not rows or rows!=sorted(set(rows)):raise ValueError("unsorted/duplicate manifest")
    for rel in rows:
        q=PurePosixPath(rel)
        if q.is_absolute() or any(n in FORBIDDEN or n.startswith(".env") or n==".." or n.endswith(".app") for n in q.parts) or q.suffix in BAD_EXT:
            raise ValueError("disallowed asset: "+rel)
        if q.suffix==".wav" and q.parts[:2]!=("Assets","Salamander"):raise ValueError("unexpected audio: "+rel)
        f=ROOT/rel
        if f.is_symlink() or not f.is_file() or f.resolve()!=ROOT.resolve()/rel:raise ValueError("unsafe source: "+rel)
        yield rel,f
def build(out,windows_only=False):
    out.parent.mkdir(parents=True,exist_ok=True)
    with zipfile.ZipFile(out,"w",compression=zipfile.ZIP_DEFLATED,compresslevel=9) as z:
        for rel,p in paths():
            if windows_only and not (rel.startswith(("Windows/","Assets/Scores/")) or rel in {"Assets/Whale.png","VERSION","Info.plist","README.md","TUTORIAL.md","RELEASE-6.7.md","LICENSE","THIRD_PARTY_NOTICES.md","DafeiyuMCP/README.md"}):continue
            prefix="dafeiyu-windows-6.7/" if windows_only else "dafeiyu-desktop-pet-6.7/"
            info=zipfile.ZipInfo(prefix+rel,(2026,12,31,0,0,0))
            info.create_system=3
            info.external_attr=(stat.S_IFREG | (0o755 if p.stat().st_mode&0o111 else 0o644))<<16
            info.compress_type=zipfile.ZIP_DEFLATED
            z.writestr(info,p.read_bytes(),compresslevel=9)
    print(out.name,out.stat().st_size,hashlib.sha256(out.read_bytes()).hexdigest())
if __name__=="__main__":
    p=argparse.ArgumentParser();p.add_argument("--output",type=Path,required=True);p.add_argument("--windows-only",action="store_true");a=p.parse_args();build(a.output,a.windows_only)

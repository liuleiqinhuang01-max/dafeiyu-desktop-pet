"""Only source/runtime helper allowlist. No user data/model discovery or network."""
import argparse, hashlib, json, os, shutil, stat
from pathlib import Path
BASE=Path(__file__).resolve().parents[1]
FILES=(
 "Installer/install_voice.py","Installer/model-manifest.json","Installer/seed-requirements-macos-arm64-py312.txt","Installer/seed-vc-mps-score.patch",
 "Installer/LICENSE-Seed-VC-GPL-3.0.txt","Installer/README.md","Installer/安装歌声能力.command",
 "Fishy/say","Fishy/synth.py","Fishy/units.py","Fishy/install_models.py","Fishy/requirements-macos-arm64-py312.txt",
 "DafeiyuMCP/client.py","DafeiyuMCP/composer.py","DafeiyuMCP/pet_api.py","DafeiyuMCP/singing_queue.py","DafeiyuMCP/vocal_contract.py",
 "DafeiyuMCP/Voice/seed_singer.py","DafeiyuMCP/Voice/seed_progress.py","DafeiyuMCP/Voice/seed_progress_launcher.py","DafeiyuMCP/Voice/portable_guide.py",
 "Mac/runtime_template.py","VERSION","THIRD_PARTY_NOTICES.md","LICENSE")
SERVER="DafeiyuMCP/构建/dafeiyu-mcp"
EXEC={"Installer/安装歌声能力.command","Fishy/say",SERVER}
MARKER="runtime-files.json"
def hashfile(p):return hashlib.sha256(p.read_bytes()).hexdigest()
def local_root():
    return Path.home()/"Library/Application Support/Dafeiyu"/("Runtime-"+(BASE/"VERSION").read_text().strip())
def safe_dest(root,rel):
    path=root/rel
    if Path(rel).is_absolute() or ".." in Path(rel).parts or path.resolve()!=root.resolve()/rel:raise ValueError("unsafe runtime destination")
    return path
def stage(source,dest,server=None):
    source=Path(source);dest=Path(dest)
    if dest.is_symlink():raise ValueError("symlink runtime directory")
    dest.mkdir(parents=True,exist_ok=True,mode=0o700)
    result=[]
    for rel in FILES+( (SERVER,) if server is not None else () ):
        src=Path(server) if rel==SERVER else source/rel
        if src.is_symlink() or not src.is_file():raise ValueError("missing/unsafe helper: "+rel)
        if src.stat().st_size>16*1024*1024:raise ValueError("unexpectedly large helper: "+rel)
        dst=safe_dest(dest,rel)
        dst.parent.mkdir(parents=True,exist_ok=True,mode=0o700)
        digest=hashfile(src)
        if dst.exists():
            if not dst.is_file() or hashfile(dst)!=digest:raise ValueError("existing helper differs; preserve it: "+rel)
        else:shutil.copyfile(src,dst)
        dst.chmod(0o700 if rel in EXEC else 0o600)
        result.append({"path":rel,"sha256":digest,"size":src.stat().st_size,"executable":rel in EXEC})
    marker=dest/MARKER
    if marker.is_symlink():raise ValueError("symlink runtime marker")
    marker.write_text(json.dumps({"schema":1,"version":(source/"VERSION").read_text().strip(),"files":result},ensure_ascii=False,indent=2)+"\n")
    marker.chmod(0o600)
    return dest
if __name__=="__main__":
    parser=argparse.ArgumentParser();parser.add_argument("--output",type=Path,required=True);parser.add_argument("--source",type=Path,default=BASE);parser.add_argument("--server",type=Path);args=parser.parse_args()
    print(stage(args.source,args.output,args.server))

#!/usr/bin/env python3
"""Local, explicit installer for optional Fishy and Seed-VC capabilities.
No user audio, private scores, API keys, or trial data is sent. Only pinned
public code, dependency packages and declared model files are downloaded.
"""
import argparse, hashlib, json, os, platform, shutil, subprocess, sys, tarfile, tempfile, urllib.request
from pathlib import Path
SOURCE=Path(__file__).resolve().parents[1]
VERSION=(SOURCE/"VERSION").read_text().strip()
USER_ROOT=Path.home()/"Library/Application Support/Dafeiyu"/("Runtime-"+VERSION)
ROOT=SOURCE if (SOURCE/"runtime-files.json").is_file() else USER_ROOT
MANIFEST=json.loads((SOURCE/"Installer/model-manifest.json").read_text())
SEED=ROOT/"work/SeedVCTrial/seed-vc"
SEED_PY=ROOT/"work/SeedVCTrial/.venv/bin/python"
FISHY_PY=ROOT/"Fishy/.venv/bin/python"
GUIDE=MANIFEST["portable_guide"]
SINGING_MARKER=ROOT/"singing-verified.json"
FISHY_ARCHIVES={
 "yuyujiang":"f7ff18369018f324d60aa618450cfdea9bd8158fbdbf799f148d15cde2691eed",
 "yuyujie":"6487e8f7f17392b53b835959bf438d1de661ad3f20354aeb9e1493f49117ecf5"
}
def sha(path):
    with open(path,"rb") as f:
        h=hashlib.sha256()
        for b in iter(lambda:f.read(2**20),b""):h.update(b)
        return h.hexdigest()
def verified(item):
    p=ROOT/item["path"]
    return p.is_file() and p.stat().st_size==item["size"] and sha(p)==item["sha256"]
def call(args,**kw):subprocess.run([str(a) for a in args],check=True,**kw)
def python_ok(p,modules):
    if not p.is_file():return False
    return subprocess.run([str(p),"-B","-c","import "+",".join(modules)],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL).returncode==0
def source_ok():
    if not (SEED/".git").is_dir() or not (SEED/"inference.py").is_file():return False
    try:return subprocess.check_output(["git","-C",str(SEED),"rev-parse","HEAD"],text=True).strip()==MANIFEST["seed_commit"] and sha(SEED/"inference.py")==MANIFEST["seed_inference_sha256"]
    except Exception:return False
def guide_ok():
    try:
        return (GUIDE["path"]=="DafeiyuMCP/Voice/portable_guide.py" and GUIDE["experimental"] is True and
                (ROOT/GUIDE["path"]).is_file() and sha(ROOT/GUIDE["path"])==GUIDE["sha256"])
    except (OSError,KeyError,TypeError):return False
def marker_voices():
    try:
        marker=json.loads(SINGING_MARKER.read_text())
        if (marker["schema"]==1 and marker["experimental"] is True and marker["engine"]==GUIDE["engine"] and
            marker["guide_version"]==GUIDE["version"] and marker["manifest_sha256"]==sha(ROOT/"Installer/model-manifest.json") and
            marker["guide_sha256"]==GUIDE["sha256"]):
            voices=marker["voices"]
            return voices if isinstance(voices,dict) else {}
    except (OSError,ValueError,KeyError,TypeError):pass
    return {}
def status():
    fish={voice:all(verified(i) for i in entries) for voice,entries in MANIFEST["fishy"].items()}
    fish_runtime=python_ok(FISHY_PY,["sherpa_onnx","numpy"])
    speech={voice:ok and fish_runtime for voice,ok in fish.items()}
    seed=[i for i in MANIFEST["seed_models"] if not verified(i)]
    seed_code=source_ok()
    seed_runtime=python_ok(SEED_PY,["torch","torchaudio","transformers","huggingface_hub","soundfile","numpy","scipy"])
    guide_code=guide_ok()
    eligible={v:ok and seed_code and seed_runtime and not seed and guide_code for v,ok in speech.items()}
    marker=marker_voices()
    enabled={v:ok and marker.get(v) is True for v,ok in eligible.items()}
    return {"fishy_models":fish,"fishy_runtime":fish_runtime,
      "seed_code":seed_code,"seed_runtime":seed_runtime,
      "seed_missing":[i["filename"] for i in seed],"seed_missing_bytes":sum(i["size"] for i in seed),
      "guide_version":GUIDE["version"],"guide_missing":[] if guide_code else ["portable-guide-source-not-verified"],
      "guide_runtime":seed_runtime and fish_runtime,"speech_ready":speech,
      "humming_files":{v:all((ROOT/"Fishy/hum-bank"/f"ah-{v}-{n}.wav").is_file() for n in (55,59,63,67,71,75)) for v in fish},
      "experimental_singing_eligible":eligible,"experimental_singing_ready":enabled,
      "singing_ready":False,
      "guide_note":"独立实验性歌声：两个声线原创短样本工程通过，未完成真人听感/广音域/长曲/干净账号验收；用户主动接受许可及启用后可试单声部120秒内歌谱，不能声明正式可用。"}
def write_singing_marker(state):
    if set(state["experimental_singing_eligible"])!={"yuyujiang","yuyujie"} or not all(state["experimental_singing_eligible"].values()):
        raise RuntimeError("public singing dependencies not verified")
    # Only a fully verified, explicitly opted-in installation writes this marker.
    stamp={"schema":1,"experimental":True,"engine":GUIDE["engine"],"guide_version":GUIDE["version"],
           "manifest_sha256":sha(ROOT/"Installer/model-manifest.json"),"guide_sha256":GUIDE["sha256"],
           "voices":state["experimental_singing_eligible"]}
    fd,name=tempfile.mkstemp(prefix="singing-verified-",dir=ROOT)
    try:
        with os.fdopen(fd,"w") as f:json.dump(stamp,f,ensure_ascii=False);f.write("\n");f.flush();os.fsync(f.fileno())
        os.replace(name,SINGING_MARKER)
    finally:
        if os.path.exists(name):os.unlink(name)
def py312():
    paths=[Path("/Library/Frameworks/Python.framework/Versions/3.12/bin/python3.12"),Path(shutil.which("python3.12") or "/nonexistent"),SEED_PY,FISHY_PY]
    for p in paths:
        if p.is_file() and subprocess.check_output([str(p),"-c","import sys;print(sys.version_info[:2]==(3,12))"],text=True).strip()=="True":return p
    raise RuntimeError("请先安装 Apple Silicon Python 3.12；不会覆盖现有 Python。")
def install_env(p,requirements,hashed=False):
    if not p.is_file():call([py312(),"-m","venv",p.parent.parent])
    uv=shutil.which("uv") or str(Path.home()/".local/bin/uv")
    if Path(uv).is_file():
        cmd=[uv,"pip","install","--python",p,"--index-url","https://pypi.org/simple"]
    else:cmd=[p,"-m","pip","install","--index-url","https://pypi.org/simple"]
    if hashed:cmd.append("--require-hashes")
    call(cmd+["-r",requirements])
def fetch(url,dest,digest):
    dest.parent.mkdir(parents=True,exist_ok=True)
    if dest.exists():
        if dest.is_file() and not dest.is_symlink() and sha(dest)==digest:return
        raise RuntimeError("Existing archive differs; preserved: "+dest.name)
    fd,tmp=tempfile.mkstemp(dir=dest.parent,prefix="download-")
    try:
        with os.fdopen(fd,"wb") as out,urllib.request.urlopen(url,timeout=90) as response:shutil.copyfileobj(response,out)
        if sha(tmp)!=digest:raise RuntimeError("SHA-256 mismatch: "+dest.name)
        os.replace(tmp,dest)
    finally:
        if os.path.exists(tmp):os.unlink(tmp)
def install_fishy():
    for voice,entries in MANIFEST["fishy"].items():
        if all(verified(i) for i in entries):print("Fishy already verified",voice,flush=True);continue
        name=f"dsh-vits-{voice}-v2";archive=ROOT/"Fishy/.download"/(name+".tar.bz2")
        fetch("https://github.com/bbfang2025-cyber/dsh-pet-voice-fishy/releases/download/v1.3.0/"+archive.name,archive,FISHY_ARCHIVES[voice])
        with tarfile.open(archive,"r:bz2") as tar:
            mapping={Path(i["path"]).name:i for i in entries}
            for leaf,item in mapping.items():
                p=ROOT/item["path"];member=tar.getmember(name+"/"+leaf)
                if not member.isfile() or member.size!=item["size"]:raise RuntimeError("unexpected model archive entry")
                data=tar.extractfile(member).read()
                if hashlib.sha256(data).hexdigest()!=item["sha256"]:raise RuntimeError("model digest mismatch")
                if p.exists() and not verified(item):raise RuntimeError("已有不匹配文件，不覆盖："+str(p))
                if not p.exists():
                    p.parent.mkdir(parents=True,exist_ok=True);p.write_bytes(data);p.chmod(0o600)
    if not python_ok(FISHY_PY,["sherpa_onnx","numpy"]):install_env(FISHY_PY,ROOT/"Fishy/requirements-macos-arm64-py312.txt",True)
def install_seed_code():
    if source_ok():return
    if SEED.exists():raise RuntimeError("Seed-VC existing source differs; no overwrite")
    SEED.parent.mkdir(parents=True,exist_ok=True)
    call(["git","clone","--depth","1","--filter=blob:none","--no-checkout","https://github.com/Plachtaa/seed-vc.git",SEED])
    commit=MANIFEST["seed_commit"]
    if subprocess.check_output(["git","-C",str(SEED),"rev-parse","HEAD"],text=True).strip()!=commit:
        call(["git","-C",SEED,"fetch","--depth","1","--filter=blob:none","origin",commit])
        call(["git","-C",SEED,"update-ref","HEAD",commit])
    paths=subprocess.check_output(["git","-C",str(SEED),"ls-tree","-r","--name-only",commit],text=True).splitlines()
    code=[p for p in paths if Path(p).suffix.lower() in {".py",".yaml",".yml",".json",".txt",".md",".sh",".toml"} and not p.startswith(("examples/","demo/","assets/"))]
    if "LICENSE" in paths:code.append("LICENSE")
    call(["git","-C",SEED,"checkout",commit,"--",*code])
    call(["git","-C",SEED,"apply",ROOT/"Installer/seed-vc-mps-score.patch"])
def install_seed_models():
    dl='''import sys,json,os
from pathlib import Path
from huggingface_hub import hf_hub_download
root=Path(sys.argv[1]);items=json.loads(sys.argv[2])
for i in items:
 cache=root/i["cache"]
 hf_hub_download(repo_id=i["repo"],filename=i["filename"],revision=i["revision"],cache_dir=cache,token=False)
 repo=cache/("models--"+i["repo"].replace("/","--"))
 refs=repo/"refs";refs.mkdir(exist_ok=True);(refs/"main").write_text(i["revision"])
 print("Downloaded",i["filename"],flush=True)
'''
    missing=[i for i in MANIFEST["seed_models"] if not verified(i)]
    if missing:
        env={k:v for k,v in os.environ.items() if k not in {"HF_TOKEN","HUGGING_FACE_HUB_TOKEN","HF_TOKEN_PATH"}}
        env.update(HF_HUB_DISABLE_TELEMETRY="1",HF_HUB_DISABLE_IMPLICIT_TOKEN="1",HF_HOME=str(ROOT/"work/hf"))
        call([SEED_PY,"-B","-c",dl,SEED,json.dumps(missing)],env=env)
    if not all(verified(i) for i in MANIFEST["seed_models"]):raise RuntimeError("Seed-VC model verification failed")
    for i in MANIFEST["seed_models"]:
        repo=SEED/i["cache"]/("models--"+i["repo"].replace("/","--"));refs=repo/"refs";refs.mkdir(exist_ok=True);(refs/"main").write_text(i["revision"])
def main():
    ap=argparse.ArgumentParser();ap.add_argument("--check",action="store_true");ap.add_argument("--install",action="store_true");ap.add_argument("--accept-noncommercial",action="store_true");ap.add_argument("--speech-only",action="store_true");ap.add_argument("--enable-experimental-singing",action="store_true");args=ap.parse_args()
    if args.install and (platform.system()!="Darwin" or platform.machine()!="arm64"):raise RuntimeError("当前安装器仅验证 Apple Silicon macOS")
    state=status();print(json.dumps(state,ensure_ascii=False,indent=2),flush=True)
    if not args.install:return 0
    if args.speech_only and args.enable_experimental_singing:
        raise ValueError("choose speech only or experimental singing")
    if not args.speech_only and not args.enable_experimental_singing:
        print("请选择 --speech-only 或明确选择 --enable-experimental-singing；没有开始下载。")
        return 2
    if not args.accept_noncommercial:
        print("仅 Fishy 离线说话（两套模型及依赖）。" if args.speech_only else "可选本地实验性歌声包约 3.5 GB；仅原创短音阶工程验收，真人听感/复杂或长曲尚未验收。不会自动下载。");print("Fishy 模型仅限个人非商业使用。Seed-VC 代码 GPL-3.0。不会发送语音、曲谱或 API 密钥。")
        if input("接受上述许可并安装缺失的模型？请输入 YES: ").strip()!="YES":return 2
    # Source checkout install and standalone launcher share the same fixed runtime.
    # Only code helpers materialize; do not copy source directory models or caches.
    if SOURCE!=ROOT:
        sys.path.insert(0,str(SOURCE/"Mac"))
        from runtime_template import stage,SERVER
        bridge=SOURCE/SERVER
        stage(SOURCE,ROOT,bridge if bridge.is_file() else None)
    os.umask(0o077)
    install_fishy()
    state=status()
    print(json.dumps(state,ensure_ascii=False,indent=2),flush=True)
    # Readiness requires the installer verification, not merely a model pathname.
    marker=ROOT/"speech-verified.json"
    marker.write_text(json.dumps({"schema":1,"voices":state["speech_ready"]})+"\n")
    marker.chmod(0o600)
    if args.speech_only:return 0
    install_seed_code()
    if not python_ok(SEED_PY,["torch","torchaudio","transformers","huggingface_hub","soundfile","numpy","scipy"]):install_env(SEED_PY,ROOT/"Installer/seed-requirements-macos-arm64-py312.txt")
    install_seed_models()
    state=status();print(json.dumps(state,ensure_ascii=False,indent=2))
    if not all(state["experimental_singing_eligible"].values()):
        print("实验性歌声缺少可验证公开依赖；不会标记启用。")
        return 3
    write_singing_marker(state)
    print(json.dumps(status(),ensure_ascii=False,indent=2))
    print("两套声线实验性独立歌声已启用（未获正式听感及长曲验收）。")
    return 0
if __name__=="__main__":sys.exit(main())

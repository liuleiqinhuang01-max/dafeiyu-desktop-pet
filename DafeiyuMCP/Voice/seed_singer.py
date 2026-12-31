# Local optional Seed-VC singing adapter; Fishy TTS and live humming remain independent.
import hashlib,json,os,signal,subprocess,sys,tempfile,threading,time
from pathlib import Path
import numpy as np
from scipy.io import wavfile
# -I excludes the script folder; only add this app-owned directory.
sys.path.insert(0,str(Path(__file__).resolve().parent))
from seed_progress import ProgressEmitter, parse_child, relay
from seed_progress_launcher import pinned as pinned_observation
from portable_guide import validate as validate_portable, GUIDE_VERSION, ENGINE

ROOT=Path(__file__).resolve().parents[2]
TRIAL=ROOT/"work/SeedVCTrial"
REPO=TRIAL/"seed-vc"
PY=TRIAL/".venv/bin/python"
CACHE=ROOT/"cache"/"SeedVC-portable-guide-v2-r1"
VOICE_IDS={"yuyujiang","yuyujie"}
RATE=44100
MAX_CACHE=1024*1024*1024
child=None
child_lock=threading.Lock()
owner_pid=os.getppid()
os.umask(0o077)

def terminate(*_):
    global child
    if child is not None and child.poll() is None:
        try:os.killpg(child.pid,signal.SIGTERM)
        except ProcessLookupError:pass
        try:child.wait(timeout=2)
        except subprocess.TimeoutExpired:
            try:os.killpg(child.pid,signal.SIGKILL)
            except ProcessLookupError:pass
    raise SystemExit(143)
signal.signal(signal.SIGTERM,terminate)
signal.signal(signal.SIGINT,terminate)

def watch_owner():
    # App termination can bypass its graceful shutdown callback. Reap only our own worker tree.
    while owner_pid!=1 and os.getppid()==owner_pid:
        time.sleep(.35)
    with child_lock:
        p=child
        if p is not None and p.poll() is None:
            try:os.killpg(p.pid,signal.SIGTERM)
            except ProcessLookupError:pass
            try:p.wait(timeout=2)
            except subprocess.TimeoutExpired:
                try:os.killpg(p.pid,signal.SIGKILL)
                except ProcessLookupError:pass
    os._exit(143)

def run(args,*,data=None,cwd=None,env=None,timeout=1700):
    global child
    with child_lock:
        if owner_pid==1 or os.getppid()!=owner_pid:raise RuntimeError("desktop pet exited")
        child=subprocess.Popen(args,stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE,cwd=cwd,env=env,start_new_session=True)
    try:
        out,err=child.communicate(data,timeout=timeout)
        if child.returncode:
            ensure_cache();(CACHE/"last-subprocess-error.log").write_text("local engine failed; returncode="+str(child.returncode)+"\n")
            raise RuntimeError("local engine failed: "+str(child.returncode))
        return out
    except subprocess.TimeoutExpired:
        try:os.killpg(child.pid,signal.SIGTERM)
        except ProcessLookupError:pass
        try:child.wait(timeout=5)
        except subprocess.TimeoutExpired:os.killpg(child.pid,signal.SIGKILL)
        raise
    finally:child=None

def run_observed(args,*,data=None,cwd=None,env=None,timeout=1700,on_stdout=None,on_stderr=None):
    """Drain both child pipes concurrently, retain original stdout bytes.
    Callback errors degrade visibility, never the original audio output.
    """
    global child
    with child_lock:
        if owner_pid==1 or os.getppid()!=owner_pid:raise RuntimeError("desktop pet exited")
        p=subprocess.Popen(args,stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE,cwd=cwd,env=env,start_new_session=True)
        child=p
    out=bytearray();err=bytearray();errors=[]
    def notify(cb,value):
        if cb:
            try:cb(value)
            except Exception:pass
    def stdout_reader():
        try:
            while True:
                # read1 exposes each available guide block without waiting 64KB.
                raw=p.stdout.read1(65536)
                if not raw:break
                out.extend(raw);notify(on_stdout,raw)
        except OSError as exc:errors.append(type(exc).__name__)
    def stderr_reader():
        try:
            for raw in iter(p.stderr.readline,b""):
                err.extend(raw)
                if len(err)>6000:del err[:-6000]
                if on_stderr:
                    for line in raw.decode("utf8","replace").splitlines():
                        if line.startswith("DFY_CHILD_V1 "):notify(on_stderr,line)
        except OSError as exc:errors.append(type(exc).__name__)
    def send():
        try:
            if data:p.stdin.write(data);p.stdin.flush()
        except BrokenPipeError:pass
        finally:p.stdin.close()
    tasks=[threading.Thread(target=f,daemon=True) for f in (stdout_reader,stderr_reader,send)]
    for t in tasks:t.start()
    try:
        code=p.wait(timeout=timeout)
        for t in tasks:t.join(timeout=5)
        if any(t.is_alive() for t in tasks) or errors:raise RuntimeError("local pipe drain failed")
        if code:
            ensure_cache();(CACHE/"last-subprocess-error.log").write_text("local engine failed; returncode="+str(code)+"\n")
            raise RuntimeError("local engine failed: "+str(code))
        return bytes(out)
    except subprocess.TimeoutExpired:
        try:os.killpg(p.pid,signal.SIGTERM)
        except ProcessLookupError:pass
        try:p.wait(timeout=5)
        except subprocess.TimeoutExpired:os.killpg(p.pid,signal.SIGKILL);p.wait()
        for t in tasks:t.join(timeout=2)
        raise
    finally:
        child=None

def emit_progress(em,phase,**kwargs):
    if em is not None:
        try:return em.emit(phase,**kwargs)
        except Exception:pass
    return None

def guide_observer(em,total):
    # Existing guide stdout is YU57 + exactly total f32 samples + DONE.
    # Count actual received complete samples, never the input note count.
    if em is None:return None
    seen=0;head=bytearray();last=0
    def progress(raw):
        nonlocal seen,last
        if len(head)<4:head.extend(raw[:4-len(head)])
        seen+=len(raw)
        if head!=b"YU57":return
        available=min(total,max(0,(seen-4)//4))
        if available-last>=RATE//2 or available==total and available>last:
            emit_progress(em,"guide",guide=available);last=available
    return progress

def validate(plan):
    return validate_portable(plan)

def experimental_verified(voice):
    # Local installer marker, bound to this manifest and guide code. Refuse
    # unverified source-tree or an older runtime. User installation is explicit.
    try:
        mp=ROOT/"Installer/model-manifest.json";m=json.loads(mp.read_text())
        g=m["portable_guide"]
        marker=json.loads((ROOT/"singing-verified.json").read_text())
        guide=ROOT/g["path"]
        return (marker.get("schema")==1 and marker.get("experimental") is True and g["path"]=="DafeiyuMCP/Voice/portable_guide.py" and
                marker.get("engine")==ENGINE==g["engine"] and marker.get("guide_version")==GUIDE_VERSION==g["version"] and
                marker.get("manifest_sha256")==hashlib.sha256(mp.read_bytes()).hexdigest() and
                marker.get("guide_sha256")==g["sha256"]==hashlib.sha256(guide.read_bytes()).hexdigest() and
                marker.get("voices",{}).get(voice) is True)
    except (OSError,ValueError,KeyError,TypeError):return False

def key(plan):
    return hashlib.sha256((ENGINE+"\n"+json.dumps(plan,sort_keys=True,separators=(",",":"),ensure_ascii=False)).encode()).hexdigest()

def ensure_cache():
    CACHE.mkdir(parents=True,exist_ok=True,mode=0o700)
    CACHE.chmod(0o700)

def waveform(path,plan):
    sr,x=wavfile.read(path)
    if x.ndim!=1 or sr!=RATE:raise ValueError("wrong audio format")
    if np.issubdtype(x.dtype,np.integer):x=x.astype(np.float32)/float(max(abs(np.iinfo(x.dtype).min),np.iinfo(x.dtype).max))
    else:x=x.astype(np.float32)
    if not np.isfinite(x).all() or np.sqrt(np.mean(x*x))<.003:raise ValueError("empty audio")
    if abs(len(x)-plan["end"])>RATE*.15:raise ValueError("lost score alignment")
    x=np.pad(x[:plan["end"]],(0,max(0,plan["end"]-len(x))))
    # Only converted voice; preserve written rests and natural releases.
    mask=np.zeros(plan["end"],dtype=np.float32)
    for word in plan["syllables"]+plan.get("counter",[]):
        if not word["notes"]:continue
        a=max(0,word["notes"][0]["on"]-int(.045*RATE));b=min(plan["end"],word["notes"][-1]["off"]+int(.065*RATE))
        fade=min(int(.015*RATE),(b-a)//4)
        if fade:
            mask[a:a+fade]=np.maximum(mask[a:a+fade],np.linspace(0,1,fade))
            mask[a+fade:b-fade]=1
            mask[b-fade:b]=np.maximum(mask[b-fade:b],np.linspace(1,0,fade))
        else:mask[a:b]=1
    x*=mask
    if np.sqrt(np.mean(x*x))<.003:raise ValueError("silent score")
    return np.clip(x,-.94,.94).astype("<f4")

def store(plan,x):
    ensure_cache();p=CACHE/(key(plan)+".f32")
    fd,tmp=tempfile.mkstemp(prefix="part-",dir=CACHE)
    try:
        with os.fdopen(fd,"wb") as f:f.write(x.tobytes());f.flush();os.fsync(f.fileno())
        os.replace(tmp,p)
    finally:
        if os.path.exists(tmp):os.unlink(tmp)
    files=sorted((f for f in CACHE.glob("*.f32") if f.is_file()),key=lambda f:f.stat().st_mtime)
    size=sum(f.stat().st_size for f in files)
    for f in files:
        if size<=MAX_CACHE:break
        if f!=p:size-=f.stat().st_size;f.unlink()
    return p

def reference(voice,folder):
    # A fresh-user runtime always derives the reference from its selected licensed Fishy model.
    name="鱼鱼酱" if voice=="yuyujiang" else "鱼鱼姐"
    text=f"你好呀，我是{name}。今天的天气很舒服。希望你心情愉快，忙完也要记得休息哦。"
    data=run([str(ROOT/"Fishy/say"),voice],data=text.encode(),timeout=60)
    p=folder/"reference.wav";p.write_bytes(data);return p

def render(plan,em=None):
    if not experimental_verified(plan["voice"]):raise RuntimeError("experimental singing pack not verified")
    ensure_cache();cached=CACHE/(key(plan)+".f32")
    if cached.is_file() and cached.stat().st_size==4*plan["end"]:
        x=np.fromfile(cached,dtype="<f4")
        if np.isfinite(x).all() and np.sqrt(np.mean(x*x))>.003:
            os.utime(cached,None)
            emit_progress(em,"cache_hit",converted=plan["end"],playable=plan["end"])
            return x
    emit_progress(em,"cache_miss")
    if not PY.is_file() or not REPO.joinpath("inference.py").is_file():raise RuntimeError("Seed-VC capability pack not installed")
    with tempfile.TemporaryDirectory(prefix="seed-vc-",dir=CACHE) as directory:
        folder=Path(directory);p=folder/"plan.json";p.write_text(json.dumps(plan,ensure_ascii=False))
        env=dict(os.environ,HF_HUB_OFFLINE="1",TRANSFORMERS_OFFLINE="1",HF_HUB_DISABLE_TELEMETRY="1",PYTORCH_ENABLE_MPS_FALLBACK="1",TOKENIZERS_PARALLELISM="false",DAFEIYU_SCORE_PLAN=str(p))
        env.pop("PYTHONPATH",None);env.pop("PYTHONHOME",None)
        emit_progress(em,"guide")
        guide_args=[sys.executable,"-IB",str(ROOT/"DafeiyuMCP/Voice/portable_guide.py")]
        if em is None:raw=run(guide_args,data=p.read_bytes()+b"\n",cwd=ROOT,env=env,timeout=1200)
        else:raw=run_observed(guide_args,data=p.read_bytes()+b"\n",cwd=ROOT,env=env,timeout=1200,on_stdout=guide_observer(em,plan["end"]))
        if raw[:4]!=b"YU57" or raw[-4:]!=b"DONE" or len(raw[4:-4])!=plan["end"]*4:raise ValueError("guide invalid")
        guide=np.frombuffer(raw[4:-4],dtype="<f4");guidefile=folder/"guide.wav";wavfile.write(guidefile,RATE,(np.clip(guide,-.95,.95)*32767).astype(np.int16))
        emit_progress(em,"guide",guide=plan["end"])
        emit_progress(em,"reference")
        ref=reference(plan["voice"],folder)
        octave=0  # V2 preserves written pitch; no implicit transposition.
        output=folder/"output"
        script=REPO/"inference.py";annotated=False
        if em is not None:
            try:
                pinned_observation()
                script=Path(__file__).resolve().parent/"seed_progress_launcher.py"
                annotated=True
            except (OSError,ValueError,KeyError):
                # Preserve the unchanged existing singer when ONLY observation
                # is unavailable. Do not claim known stages or change voice.
                emit_progress(em,"unavailable")
        args=[str(PY),"-Bs",str(script),"--source",str(guidefile),"--target",str(ref),"--output",str(output),"--diffusion-steps","50","--length-adjust","1.0","--inference-cfg-rate","0.7","--f0-condition","True","--auto-f0-adjust","False","--semi-tone-shift",str(octave),"--fp16","False"]
        if annotated:
            def child_line(line):
                event=parse_child(line)
                if event is not None:
                    try:relay(em,event)
                    except Exception:pass
            run_observed(args,cwd=REPO,env=env,timeout=1700,on_stderr=child_line)
        else:run(args,cwd=REPO,env=env,timeout=1700)
        files=list(output.glob("*.wav"))
        if len(files)!=1:raise ValueError("no unique Seed-VC output")
        emit_progress(em,"finalize",converted=plan["end"])
        x=waveform(files[0],plan);store(plan,x);return x

def serve():
    # Full conversion is slower than realtime; publish ready PCM only after synthesis.
    with os.fdopen(os.dup(1),"wb") as sink:
        os.dup2(2,1)
        for line in sys.stdin.buffer:
            em=None
            try:
                if len(line)>196609+256:raise ValueError("oversize plan")
                value=json.loads(line)
                if isinstance(value,dict) and set(value)=={"plan","progress_id"}:
                    plan=validate(value["plan"])
                    if len(json.dumps(plan,ensure_ascii=False,separators=(",",":")).encode())>196609:raise ValueError("oversize plan")
                    em=ProgressEmitter(value["progress_id"],plan["end"],sys.stderr)
                else:
                    if len(line)>196609:raise ValueError("oversize legacy plan")
                    plan=validate(value)
                x=render(plan,em)
                sink.write(b"YU57");sink.write(x.tobytes());sink.write(b"DONE");sink.flush()
                if em is not None and em.last_phase!="cache_hit":
                    emit_progress(em,"done",converted=plan["end"],playable=plan["end"])
            except Exception as e:
                emit_progress(em,"failed")
                # A source-only checkout/unverified runtime must not create
                # a cache on a rejected input or persist user lyrics.
                if (ROOT/"singing-verified.json").is_file():
                    ensure_cache();(CACHE/"last-error.txt").write_text(type(e).__name__+"\n")
                raise

if __name__=="__main__":
    threading.Thread(target=watch_owner,name="pet-owner-watch",daemon=True).start()
    serve()

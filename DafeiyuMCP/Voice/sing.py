"""Private local renderer. Input: validated sample plan on stdin, output: mono f32le.
No model or file selectors on the wire. The app owns the synthesis process.
"""
import csv
from contextlib import contextmanager
from concurrent.futures import ThreadPoolExecutor, TimeoutError as CueTimeout
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
ENGINE = Path.home() / 'Documents' / 'GameVoicePipeline'
VOICE = ROOT / 'VoiceRuntime'
BANK = ROOT / '音色调试' / 'yu01'
os.environ.update(HF_HUB_OFFLINE='1', TRANSFORMERS_OFFLINE='1', HF_HUB_DISABLE_TELEMETRY='1',
                  OMP_NUM_THREADS='1', PYTHONDONTWRITEBYTECODE='1')
os.umask(0o077)
sys.path.insert(0, str(ROOT / 'Tune'))
import numpy as np
from scipy.signal import resample_poly, butter, sosfiltfilt, correlate
from scipy.interpolate import interp1d
from scipy.ndimage import gaussian_filter1d, median_filter
from scipy.spatial.distance import cdist
from safetensors.numpy import load_file
import content
sys.path.insert(0,str(Path(__file__).resolve().parent))
from fast_decoder import FastYu01

RATE = 44100
HOP = RATE // 100


def phrases(plan):
    if plan['rate'] != RATE or not 0 < plan['end'] < RATE * 362 or not 1 <= len(plan['syllables']) <= 512:
        raise ValueError("invalid timeline")
    items = []
    previous = 0
    for syllable in plan['syllables']:
        lyric = syllable['lyric']
        if len(lyric) != 1 or not lyric.isalpha():
            raise ValueError("invalid syllable")
        start = syllable['notes'][0]['on']
        if items and (items[-1]['breath'] or start-previous > RATE*.105 or len(items) >= 10 or
                      start-items[0]['notes'][0]['on'] > 7*RATE):
            yield items
            items = []
        items.append(syllable)
        for note in syllable['notes']:
            if not (previous <= note['on'] < note['off'] <= plan['end'] and 48 <= note['midi'] <= 79):
                raise ValueError("invalid pitch or note position")
            previous = note['off']
    if items:
        yield items


@contextmanager
def guides(folder, groups):
    # One persistent offline Qwen process. Hand off the GPU after each line.
    lines = folder / 'lines.csv'
    with lines.open('w', newline='', encoding='utf8') as stream:
        writer = csv.writer(stream)
        writer.writerow(['id','character','text','emotion','spoken_text'])
        for i, group in enumerate(groups):
            writer.writerow([f'p{i}', 'pet', ''.join(s['lyric'] for s in group)+'。', '轻柔连贯，带一点微笑', ''])
        # Optional per-character rearticulation. Only ask Qwen for a fresh cue
        # if the phrase output leaves a weak vowel in a scored word window.
        chars=dict.fromkeys(s['lyric'] for g in groups for s in g)
        for i,c in enumerate(chars,len(groups)):
            writer.writerow([f'r{i}', 'pet', c+'。', '清晰自然地读出单字，舒展元音', ''])
    command = [str(ENGINE/'.venv/bin/python'), '-I', '-B',
               str(Path(__file__).with_name('guide_worker.py')), str(folder)]
    with subprocess.Popen(command,stdin=subprocess.PIPE,stdout=subprocess.PIPE) as process:
        def next_guide(index):
            process.stdin.write(f"{index}\n".encode('ascii'))
            process.stdin.flush()
            reply=process.stdout.readline(256).decode('ascii').strip()
            if index>=len(groups) and reply=='skip':
                return None
            path = (folder/reply).resolve()
            if path.parent != (folder/'guide/audio').resolve() or not path.is_file() or path.suffix!='.wav':
                raise RuntimeError("local speech engine unavailable")
            return path
        try:
            yield next_guide
            process.stdin.close()
            if process.wait(timeout=30):
                raise RuntimeError("guide verification failed")
        finally:
            if process.poll() is None:
                process.kill()
                process.wait()


def trimmed(x):
    energy = np.sqrt((x[:len(x)//160*160].reshape(-1,160)**2).mean(axis=1))
    valid = np.flatnonzero(energy > max(.008, energy.max()*.037))
    if not len(valid) or len(x) > 16000*16:
        raise ValueError("speech guide out of range")
    return x[max(0,valid[0]*160-240):min(len(x),valid[-1]*160+400)]


def speech(file):
    return trimmed(content.get_input(file, VOICE/'bin/ffmpeg'))


def landmark(anchor, char):
    # A busy system speech service can return a partial header or an empty
    # file. Retry just this character. If a cue is unavailable, use the
    # verified phrase's vowel energy and periodicity to place boundaries.
    for attempt in range(3):
        try:
            return read_cue(anchor,char)
        except (OSError,ValueError,subprocess.SubprocessError):
            if attempt==2:
                return None
            time.sleep(.15*(attempt+1))


def read_cue(anchor, char):
    # Some GUI-launched speech services finish writing PCM but do not close
    # the AIFF stream. Only use this private, fixed-format pronunciation cue.
    anchor.unlink(missing_ok=True)
    with subprocess.Popen(['/usr/bin/say','-v','Tingting','-r','145','-o',str(anchor),char],
                          stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL) as child:
        try:
            until=time.monotonic()+3
            last, stable=0,0
            while time.monotonic()<until:
                if child.poll() is not None:
                    if child.returncode==0:
                        return speech(anchor)
                    break
                time.sleep(.075)
                size=anchor.stat().st_size if anchor.exists() else 0
                stable=stable+1 if size==last and size>8500 else 0
                last=size
                if stable>=6:
                    break
        finally:
            if child.poll() is None:
                child.kill()
                child.wait()
    raw=anchor.read_bytes()
    if (len(raw)<8500 or len(raw)>200000 or raw[8:12]!=b'AIFC' or
            raw[32:34]!=b'\x00\x01' or raw[38:44]!=bytes.fromhex("0010400dac44") or
            raw[50:54]!=b'twos' or raw[4080:4084]!=b'SSND'):
        raise ValueError("invalid timing landmark")
    samples=np.frombuffer(raw[4096:],dtype='>i2').astype('f')
    x=resample_poly(samples,320,441)
    return trimmed(x*(.99/max(1,np.max(abs(x)))))


def features(x, weights):
    value=np.pad(x,(3200,3200))
    # MLX modules inherit from dict, but expose features via their callable.
    if not callable(weights):
        f=content.encode(value,weights)
    else:
        import mlx.core as mx
        f=np.array(weights(mx.array(value[None,:],dtype=mx.float32))['x'][0])
        if f.ndim!=2 or f.shape[1]!=768 or not np.isfinite(f).all():
            raise ValueError("invalid device features")
    times = (np.arange(len(f))*320+200-3200)/16000
    return interp1d(times,f,axis=0,fill_value='extrapolate')(np.arange(len(x)//160+1)*.01).astype('f')


def boundaries(refs, target):
    # DTW against independent pronunciation landmarks. No reference speech is mixed in.
    bounds = np.cumsum([len(ref) for ref in refs])
    cost = cdist(np.concatenate(refs),target,metric='cosine')
    n,m = cost.shape
    dp = np.full((n+1,m+1),1e9)
    dp[0,0] = 0
    back = np.zeros((n,m),np.int8)
    # Anti-diagonals have no internal dependencies. Keep the original
    # tie-break order (diagonal, then up, then left).
    for d in range(n+m-1):
        i = np.arange(max(0,d-m+1),min(n,d+1))
        j = d-i
        a,b,c = dp[i,j], dp[i,j+1]+.065, dp[i+1,j]+.065
        v = np.minimum(a,np.minimum(b,c))
        dp[i+1,j+1] = v+cost[i,j]
        back[i,j] = np.where(v==a,0,np.where(v==b,1,2))
    i,j = n-1,m-1
    pairs = []
    while i >= 0 and j >= 0:
        pairs.append((i,j))
        k = back[i,j]
        if k!=2: i -= 1
        if k!=1: j -= 1
    pairs = np.array(pairs)
    cuts = [0]
    if m < 5*len(refs)+1:
        raise ValueError("guide too short")
    for k,b in enumerate(bounds[:-1]):
        p = np.median(pairs[abs(pairs[:,0]-b)<=1,1])
        cuts.append(int(np.clip(round(p),cuts[-1]+5,m-1-(len(refs)-1-k)*5)))
    return cuts+[m-1]


def voicing(x, n):
    frames = np.lib.stride_tricks.sliding_window_view(np.pad(x,(320,320)),640)[::160][:n]
    rms = np.sqrt((frames**2).mean(axis=1))
    periodic = []
    for frame in frames:
        y = (frame-frame.mean())*np.hanning(len(frame))
        ac = correlate(y,y,mode='full')[len(y)-1:]
        periodic.append(ac[31:150].max()/max(1e-8,ac[0]))
    mask = median_filter(np.array(periodic),3) > .32
    return mask & (rms>.012), rms


def nucleus_cuts(energy,voiced,count,targets=None):
    # Align syllable windows to low-energy transitions. Every assigned
    # Chinese syllable needs a vowel. Avoid stretching a pause to a full beat.
    end=len(energy)-1
    if end<count*5:
        raise ValueError("guide too short")
    if count==1:
        return [0,end]
    step=end/count
    if targets is None:
        targets=np.linspace(0,end,count+1)
    strength=energy/max(.001,np.percentile(energy,90))
    boundary=gaussian_filter1d(np.minimum(strength,1.),1)
    peaks=np.cumsum(np.r_[0.,voiced[:-1]*(strength[:-1]>.13)])
    prev=np.full(end+1,np.inf)
    prev[0]=0.
    trace=[]
    for k in range(1,count+1):
        hi=np.arange(k*5,end-(count-k)*5+1) if k<count else np.array([end])
        lo=np.arange(end+1)[:,None]
        width=hi-lo
        loss=prev[:,None]+.5*((width-step)/step)**2
        loss+=np.maximum(0,3-(peaks[hi]-peaks[lo]))*2
        loss[width<5]=np.inf
        best=np.argmin(loss,axis=0)
        cost=loss[best,np.arange(len(hi))]
        prev=np.full(end+1,np.inf)
        prev[hi]=cost+boundary[hi]+.9*((hi-targets[k])/step)**2
        trace.append((int(hi[0]),best))
    cuts=[end]
    for base,best in reversed(trace):
        cuts.append(int(best[cuts[-1]-base]))
    return cuts[::-1]


def analyze(items, guide, refs, weights):
    x = speech(guide)
    f = features(x,weights)
    voiced, energy = voicing(x,len(f))
    anchors=[refs.get(s['lyric']) for s in items]
    if all(a is not None for a in anchors):
        cuts=boundaries(anchors,f)
        if any(np.sum(voiced[a:b] & (energy[a:b]>.025))<3 for a,b in zip(cuts,cuts[1:])):
            cuts=nucleus_cuts(energy,voiced,len(items),cuts)
    else:
        cuts=nucleus_cuts(energy,voiced,len(items))
    return f,voiced,energy,cuts


def replace_spans(analysis,repairs):
    """Replace only selected speech features before rendering the whole phrase."""
    f,v,e,cuts=analysis
    segments=[]
    edges=[0]
    for i,(a,b) in enumerate(zip(cuts,cuts[1:])):
        if i in repairs:
            r,w,q,limits=repairs[i]
            span=r[:limits[-1]],w[:limits[-1]],q[:limits[-1]]
        else:
            span=f[a:b],v[a:b],e[a:b]
        segments.append(span)
        edges.append(edges[-1]+len(span[0]))
    segments.append((f[-1:],v[-1:],e[-1:]))
    return (*[np.concatenate(parts) for parts in zip(*segments)],edges)


def weak_words(items,start,y):
    peak=np.max(abs(y))
    scale=min(.72/max(peak,1e-8),.108/max(np.sqrt(np.mean(y*y)),1e-8))
    weak=[]
    for i,s in enumerate(items):
        lo=max(0,s['notes'][0]['on']-start)
        hi=min(len(y),s['notes'][-1]['off']-start)
        part=y[lo:hi]
        if not len(part) or scale*np.sqrt(np.mean(part*part))<.008:
            weak.append(i)
    return weak


def render_phrase(items, analysis, model, rest, index):
    f,voiced,energy,cuts = analysis
    onset = [s['notes'][0]['on'] for s in items]
    off = items[-1]['notes'][-1]['off']
    # Lead the key by the consonant only. All reference times are relative to
    # the original piano sample positions, never a sum of rounded note lengths.
    spans, starts = [], []
    for i,(a,b) in enumerate(zip(cuts,cuts[1:])):
        active = np.flatnonzero(energy[a:b] > max(.013,energy[a:b].max()*.075))
        if len(active):
            a,b = max(a,a+active[0]-1),min(b,a+active[-1]+2)
        nuclei = np.flatnonzero(voiced[a:b])
        va,vb = (a+nuclei[0], a+nuclei[-1]) if len(nuclei)>=2 else (a,b-1)
        # Pull trailing nasal/vowel decay toward the end instead of stretching
        # the fading, weak part of the source over most of a long note.
        nucleus = np.flatnonzero(energy[va:vb+1] >= .53*energy[va:vb+1].max())
        sustain = va+nucleus[-1] if len(nucleus) else vb
        spans.append((a,va,vb,b,max(va+.5*(vb-va),sustain)))
        lead = min(8, max(2,va-a+1,4 if onset[i]+.23*RATE>items[i]['notes'][-1]['off'] else 0))
        if i: lead=min(lead,(onset[i]-onset[i-1])//(3*HOP))
        starts.append(round(onset[i]/HOP)-lead)
    starts.append(round(off/HOP))
    pos,pitch,gains = [],[],[]
    for i,(a,va,vb,b,sustain) in enumerate(spans):
        n = starts[i+1]-starts[i]
        t = np.arange(n)
        attack = min(max(1,round(onset[i]/HOP)-starts[i]),n//3)
        tail = min(max(2,b-vb),n//4)
        hold=attack+max(.8,(sustain-va)/max(1,vb-va))*(n-tail-attack)
        pos.extend(np.interp(t,[0,attack,hold,n-tail,n],[a,va,sustain,vb,b]))
        keys = items[i]['notes']
        base = np.full(n,float(keys[0]['midi']))
        for key in keys[1:]:
            base[(t+starts[i])*HOP >= key['on']] = key['midi']
        cents = -27*np.exp(-t/6)+5*np.sin(.24*t+i*.72)
        cents += np.clip((t-20)/19,0,1)*16*np.sin(.332*t+i*1.73)
        if i == len(spans)-1:
            cents -= 36*np.exp(-(n-t)/6)
        pitch.extend(base+cents/100)
        strength=np.percentile(energy[a:b],85)
        emphasis=np.clip((.19/max(.03,strength))**.31,.86,1.45)*(1.12 if n<20 else 1)
        gains.extend((.90+.10*np.sin(np.pi*t/n))*(1-.12*i/len(spans))*emphasis)
    pos=np.asarray(pos)
    hz=440*2**((gaussian_filter1d(pitch,1.45)-69)/12)
    hz[np.interp(pos,np.arange(len(f)),voiced.astype(float)) < .45] = 0
    if np.count_nonzero(hz)<len(hz)*.18:
        raise ValueError("no voiced nucleus")
    p = interp1d(np.arange(len(f)),f,axis=0)(pos)
    p = gaussian_filter1d(p,.5,axis=0)
    e = np.interp(pos,np.arange(len(f)),energy)
    env = gaussian_filter1d(np.clip((e/max(.01,np.percentile(energy,90)))**.19,.12,1.22),1.35)*gains
    edge = np.arange(len(env))
    env *= np.minimum(1,np.minimum(edge/3,edge[::-1]/min(10,max(3,len(env)//5))))
    p = np.concatenate([np.tile(rest,(20,1)),p,np.tile(rest,(25,1))]).astype('f')
    hz = np.pad(hz,(20,25))
    z = model._blend(p,.31)
    z = np.where(hz[:,None]>0,z,p*.84+z*.16)
    y = model.render(z,hz,index_rate=0,seed=2046+index,noise_scale=.615)
    y = sosfiltfilt(butter(2,70,fs=40000,btype='high',output='sos'),y)
    y = y[8000:-10000] * np.interp(np.arange(len(env)*400)/400,np.arange(len(env)),env)
    y = resample_poly(y,441,400)
    return starts[0]*HOP,y


def engines():
    store = VOICE/'.hf-cache/hub/models--lexandstuff--mlx-contentvec/snapshots'
    local = str(next(store.glob('*/contentvec_base.safetensors')))
    model = FastYu01(BANK/'models/yu01.pth',BANK/'models/yu01_added_IVF902_Flat_nprobe_4_yu01_v2.index')
    weights=None
    if model._mx is not None:
        try:
            from mlx_contentvec import ContentvecModel
            weights=ContentvecModel.from_pretrained(weights_path=local)
            features(np.zeros(1600,dtype='f'),weights)
        except Exception:
            weights=None
    if weights is None:
        weights=load_file(local)
    with np.load(BANK/'phones.npz') as bank:
        rest = bank['rest']
    return model, weights, rest


def mix_groups(plan, groups, produce, publish):
    # Work in score order across both lanes. No later consonant may reach
    # already published samples, including at overlaps and key changes.
    vocal = np.zeros(plan['end'],dtype='f')
    rendered = {}
    sent = 0
    for i,(items,gain) in enumerate(groups):
        base = items[0]['notes'][0]['on']
        key = tuple((s['lyric'],tuple((n['midi'],round((n['on']-base)/HOP),
                    round((n['off']-base)/HOP)) for n in s['notes'])) for s in items)
        if key not in rendered:
            start,y = produce(items,i)
            peak = np.max(abs(y))
            if not np.isfinite(peak) or peak<.005:
                raise ValueError("silent synthesis")
            # Fixed loudness target per phrase. Never renormalize a prefix
            # after it has been read by the audio callback.
            scale = min(.72/peak, .108/np.sqrt(np.mean(y**2)))
            rendered[key] = (start-base,(y*scale).astype('f'))
        delay,y = rendered[key]
        start = base+delay
        if start<sent or start+len(y)>len(vocal):
            raise ValueError("invalid vocal position")
        vocal[start:start+len(y)] += y*gain
        end = len(vocal) if i+1==len(groups) else groups[i+1][0][0]['notes'][0]['on']-10*HOP
        if end>sent:
            np.clip(vocal[sent:end],-.94,.94,out=vocal[sent:end])
            if publish:
                publish(vocal[sent:end])
            sent = end
    return vocal


def synthesize(plan,folder,publish=None):
    groups = [(g,1.) for g in phrases(plan)]
    if plan.get("counter"):
        groups.extend((g,.78) for g in phrases(dict(plan,syllables=plan['counter'])))
    groups.sort(key=lambda item:item[0][0]['notes'][0]['on'])
    def text(group):
        return ''.join(s['lyric'] for s in group)
    unique = {}
    for g,_ in groups:
        unique.setdefault(text(g),g)
    def progress(stage,n,total):
        (folder/'progress').write_text(f"{stage} {n}/{total}\n")
    progress('prepare',0,len(groups))
    chars = dict.fromkeys(''.join(unique))
    pool = ThreadPoolExecutor(max_workers=3)
    try:
        # OS pronunciation cues overlap inference. Only one neural renderer
        # owns the GPU at a time. Resolve each cue at first use, not all up front.
        cues = {c:pool.submit(landmark,folder/f'cue-{i}.aiff',c) for i,c in enumerate(chars)}
        model,weights,rest = engines()
        refs,analysis,singles,isolated_files = {},{},{},{}
        isolated={c:i for i,c in enumerate(chars,len(unique))}
        with guides(folder,list(unique.values())) as next_guide:
            def single_guide(c):
                if c not in isolated_files:
                    isolated_files[c]=next_guide(isolated[c])
                return isolated_files[c]

            def produce(items,i):
                line = text(items)
                if line not in analysis:
                    progress('guide',len(analysis),len(unique))
                    guide = next_guide(len(analysis))
                    for c in line:
                        if c not in refs:
                            try:
                                cue=cues.pop(c).result(timeout=.1)
                            except CueTimeout:
                                cue=None
                            refs[c] = features(cue,weights) if cue is not None else None
                    analysis[line] = analyze(items,guide,refs,weights)
                progress('render',i+1,len(groups))
                start,y=render_phrase(items,analysis[line],model,rest,i)
                weak=weak_words(items,start,y)
                if weak:
                    repairs={}
                    for j in weak:
                        c=line[j]
                        if c not in singles:
                            single=single_guide(c)
                            try:
                                singles[c]=analyze([items[j]],single,refs,weights) if single else None
                            except ValueError:
                                # A malformed optional reading cannot invalidate
                                # the already verified original phrase.
                                singles[c]=None
                        if singles[c] is not None:
                            repairs[j]=singles[c]
                    if not repairs:
                        return start,y
                    improved=replace_spans(analysis[line],repairs)
                    try:
                        new_start,new_y=render_phrase(items,improved,model,rest,i)
                    except ValueError:
                        return start,y
                    if len(weak_words(items,new_start,new_y))<len(weak):
                        analysis[line]=improved
                        return new_start,new_y
                return start,y
            return mix_groups(plan,groups,produce,publish)
    finally:
        pool.shutdown(wait=True,cancel_futures=True)


def cancel(*args):
    raise SystemExit(2)


def publish(samples):
    sys.stdout.buffer.write(samples.astype('<f4',copy=False).tobytes())
    sys.stdout.buffer.flush()


if __name__=='__main__':
    signal.signal(signal.SIGTERM,cancel)
    plan=json.loads(sys.stdin.buffer.read(196608))
    streaming = sys.argv[1:]==['--stream']
    with tempfile.TemporaryDirectory(prefix='pet-voice-') as path:
        try:
            output=synthesize(plan,Path(path),publish if streaming else None)
        except Exception as error:
            # Keep traceback locations only. Never log the arguments, source,
            # generated files, input paths or exception text.
            import traceback
            where=[f"{Path(f.filename).name}:{f.lineno}" for f in traceback.extract_tb(error.__traceback__)]
            status=Path(path)/'progress'
            stage=status.read_text().strip() if status.is_file() else 'init'
            (ROOT/'work'/'voice-failure.log').write_text(
                f"{stage} {type(error).__name__} {' '.join(where)}\n")
            raise
    if not streaming:
        publish(output)

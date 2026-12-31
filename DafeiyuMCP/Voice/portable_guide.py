"""Experimental Fishy V2 independent singing guide (no legacy bank).
Validated DSP from PortableGuide V2; stdout YU57 stable f32 guide PCM.
No private data, model downloads, automatic pitch transposition or playback.
"""
import base64,json,math,os,sys,subprocess
from pathlib import Path
import numpy as np
from scipy import signal
from scipy.io import wavfile
from scipy.ndimage import gaussian_filter1d,median_filter
HERE=Path(__file__).resolve().parent
ROOT=HERE.parents[1]
FS=22050;RATE=44100
VOICES={"yuyujiang","yuyujie"}
GUIDE_VERSION="fishy-v2-psola-energy-gate-r1"
ENGINE="seed-vc-svc-v1-50-score-anchor-51383ef-portable-guide-v2-r1"
def validate(plan):
    if not isinstance(plan,dict) or plan.get("voice") not in VOICES or plan.get("rate")!=RATE:
        raise ValueError("bad portable guide plan")
    end=plan.get("end")
    if type(end) is not int or not RATE//2<=end<=RATE*120 or plan.get("counter"):
        raise ValueError("experimental guide supports monophonic scores up to 120 seconds; no counter vocal")
    words=plan.get("syllables")
    if not isinstance(words,list) or not 1<=len(words)<=256:
        raise ValueError("experimental guide supports 1–256 syllables")
    previous=0
    for w in words:
        if not isinstance(w,dict) or not isinstance(w.get("lyric"),str) or not 1<=len(w["lyric"])<=8:
            raise ValueError("bad lyric unit")
        notes=w.get("notes")
        if not isinstance(notes,list) or not 1<=len(notes)<=32:raise ValueError("bad note count")
        for n in notes:
            if not isinstance(n,dict) or any(type(n.get(k)) is not int for k in ("on","off","midi")):raise ValueError("bad note")
            if not previous<=n["on"]<n["off"]<=end or not 48<=n["midi"]<=79 or n["off"]-n["on"]<RATE*.07:
                raise ValueError("experimental note range/duration/overlap unsupported")
            previous=n["off"]
    return plan

class Speech:
    def __init__(self,voice):
        self.voice=voice
        self.p=subprocess.Popen([str(ROOT/"Fishy/.venv/bin/python"),"-IB",str(ROOT/"Fishy/units.py"),voice],
                                stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL)
    def unit(self,word):
        self.p.stdin.write((json.dumps(word,ensure_ascii=False)+"\n").encode("utf8")); self.p.stdin.flush()
        ans=self.p.stdout.readline()
        if not ans: raise RuntimeError("Fishy unit failed")
        x=np.frombuffer(base64.b64decode(ans.strip(),validate=True),dtype="<f4").astype(float)
        if len(x)<FS*.07 or not np.isfinite(x).all():raise ValueError("invalid speech unit")
        return x
    def close(self):
        self.p.terminate()
        try:self.p.wait(timeout=4)
        except subprocess.TimeoutExpired:self.p.kill();self.p.wait()

def track(x,sr,hop=.010):
    # Independent of Seed's RMVPE: normalized autocorrelation, first strong peak.
    hop_n=max(1,round(sr*hop)); n=round(.045*sr)
    pad=np.pad(x,(n//2,n//2))
    frames=np.lib.stride_tricks.sliding_window_view(pad,n)[::hop_n]
    low=max(2,round(sr/850)); high=min(n-2,round(sr/85)); result=[]; quality=[]; rms=[]
    for frame in frames:
        a=frame-frame.mean(); rms.append(np.sqrt(np.mean(a*a)))
        ac=signal.correlate(a,a,mode="full",method="fft")[n-1:]
        ac=ac/max(ac[0],1e-9); pk=signal.find_peaks(ac[low:high+1])[0]+low
        if not len(pk):result.append(0);quality.append(0);continue
        best=pk[np.argmax(ac[pk])]; eligible=pk[ac[pk]>.86*ac[best]]
        i=eligible[0] if len(eligible) else best
        q=float(ac[i]); quality.append(q)
        if q<.36:result.append(0);continue
        z=ac[i-1]-2*ac[i]+ac[i+1]
        f=i+.5*(ac[i-1]-ac[i+1])/z if z<-.0001 else float(i)
        result.append(sr/f)
    f=np.array(result); q=np.array(quality);r=np.array(rms)
    f[r<max(.001,np.max(r)*.055)]=0
    return np.arange(len(f))*hop_n/sr,f,q,r

def voiced_core(x):
    t,f,q,r=track(x,FS,hop=.005)
    active=(f>0)&(q>.5)&(r>np.max(r)*.12)
    # Longest contiguous voiced core; allow isolated missed frames in a vowel.
    closed=signal.convolve(active.astype(int),np.ones(3,int),mode="same")>=2
    edges=np.flatnonzero(np.diff(np.pad(closed.astype(int),(1,1))))
    spans=[(a,b) for a,b in zip(edges[::2],edges[1::2]) if b-a>=5]
    if not spans:raise ValueError("Fishy vowel has no confidently voiced core")
    a,b=max(spans,key=lambda s:(s[1]-s[0])*np.mean(r[s[0]:s[1]]))
    good=np.flatnonzero((f>0)&(np.arange(len(f))>=a)&(np.arange(len(f))<b))
    pitch=np.interp(t,t[good],f[good]);pitch=median_filter(pitch,3)
    return int(t[a]*FS),min(len(x)-1,int(t[b-1]*FS)),pitch,t,float(np.median(f[good]))

def marks(x,a,b,pitch,t):
    at=float(a); result=[]
    while at<=b:
        period=FS/float(np.interp(at/FS,t,pitch))
        radius=max(2,int(period*.19));lo=max(a,int(at)-radius);hi=min(b+1,int(at)+radius+1)
        if hi<=lo:break
        peak=lo+int(np.argmax(x[lo:hi]))
        result.append(peak); at=max(at+period*.55,peak+period)
    return np.array(result,dtype=int)

def render_word(x,notes,cycle_fallback=False):
    # Trim only leading/trailing silence, retain actual voiced cycles and consonants.
    active=np.flatnonzero(np.abs(x)>max(.0007,np.max(np.abs(x))*.018))
    if len(active)<25:raise ValueError("empty Fishy unit")
    x=x[max(0,active[0]-round(.018*FS)):min(len(x),active[-1]+round(.022*FS))]
    a,b,pitch,src_t,med=voiced_core(x)
    srcmarks=marks(x,a,b,pitch,src_t)
    if len(srcmarks)<5:raise ValueError("short voiced Fishy vowel")
    start=notes[0]["on"];end=notes[-1]["off"];length=end-start
    n=round(length*FS/RATE); ts=np.arange(n)/FS
    # Consonants retain duration (time scale only if necessary).
    lead=min(round(n*.24),a,round(FS*.12));tail=min(round(n*.13),len(x)-1-b,round(FS*.09))
    lead=max(1,lead);tail=max(1,tail)
    mapped=np.interp(np.arange(n),[0,lead,n-tail-1,n-1],[0,a,b,len(x)-1])
    dry=np.interp(mapped,np.arange(len(x)),x)
    desired=np.zeros(n)
    for note in notes:
        m=(ts>=(note["on"]-start)/RATE)&(ts<(note["off"]-start)/RATE)
        desired[m]=440*2**((note["midi"]-69)/12)
    # Subtle expressive pitch arc only; avoids inheriting spoken lexical F0.
    desired*=2**((.045*np.sin(2*np.pi*5.0*ts)*np.clip((ts-.18)*3,0,1)-.08*np.exp(-ts/.045))/12)
    accum=np.zeros(n); weight=np.zeros(n)
    pos=float(lead)
    while pos<n-tail:
        k=int(pos);hz=desired[k]
        if hz<1:pos+=10;continue
        destperiod=FS/hz
        srcmark=srcmarks[np.argmin(np.abs(srcmarks-mapped[k]))]
        srcperiod=FS/float(np.interp(srcmark/FS,src_t,pitch))
        radius=max(8,int(max(srcperiod,destperiod)*1.1))
        o=np.arange(-radius,radius+1);d=k+o;s=srcmark+o
        ok=(d>=0)&(d<n)&(s>=0)&(s<len(x))
        win=.5+.5*np.cos(np.pi*o[ok]/radius)
        accum[d[ok]]+=x[s[ok]]*win;weight[d[ok]]+=win
        pos+=destperiod
    wet=np.divide(accum,weight,out=np.zeros_like(accum),where=weight>1e-7)
    if cycle_fallback:
        # For a large upward pitch change, PSOLA can cancel overlapping waveform
        # cycles. Resample the actual selected Fishy cycles directly as a bounded
        # fallback. This changes formants, so Seed-VC must restore the timbre;
        # it is not itself suitable as an accepted final vocal.
        wet=np.zeros(n);weight=np.zeros(n);pos=float(lead)
        periods=np.diff(srcmarks)
        while pos<n-tail:
            k=int(pos);hz=desired[k]
            if hz<1:pos+=10;continue
            stop=min(n-tail,max(k+1,int(pos+FS/hz)));count=stop-k
            i=int(np.clip(np.searchsorted(srcmarks,mapped[k]),0,len(srcmarks)-2))
            src=x[srcmarks[i]:srcmarks[i+1]+1]
            if len(src)<6:
                pos+=FS/hz;continue
            wet[k:stop]=np.interp(np.linspace(0,len(src)-1,count,endpoint=False),np.arange(len(src)),src)
            weight[k:stop]=1
            pos+=FS/hz
    mask=(np.arange(n)>=lead)&(np.arange(n)<n-tail)&(desired>0)&(weight>.02)
    blend=gaussian_filter1d(mask.astype(float),max(1,FS*.003))
    out=blend*wet+(1-blend)*dry
    note_mask=(desired>0);out*=gaussian_filter1d(note_mask.astype(float),max(1,FS*.002))
    out=signal.resample_poly(out,2,1);out=np.pad(out[:length],(0,max(0,length-len(out))))
    fade=min(round(.009*RATE),len(out)//4)
    out[:fade]*=np.linspace(0,1,fade);out[-fade:]*=np.linspace(1,0,fade)
    rms=max(.001,np.sqrt(np.mean(out*out))); peak=max(.001,np.max(np.abs(out)))
    out*=min(6,.09/rms,.70/peak)
    return out.astype(np.float32),{"source_median_hz":round(med,2),"source_voiced_ms":round(1000*(b-a)/FS),"source_pitch_marks":len(srcmarks),"mode":"cycle" if cycle_fallback else "psola"}

def save_wav(path,x):
    wavfile.write(path,RATE,(np.clip(x,-.95,.95)*32767).astype(np.int16))

def metrics(x,plan):
    t,f,q,r=track(x,RATE,.01); result=[]
    for w in plan["syllables"]:
        for note in w["notes"]:
            a=note["on"]/RATE;b=note["off"]/RATE
            interior=(t>=a+.1*(b-a))&(t<b-.15*(b-a));good=interior&(f>0)&(q>.4)
            target=440*2**((note["midi"]-69)/12)
            cents=1200*np.log2(f[good]/target)
            result.append({"word":w["lyric"],"midi":note["midi"],"target_hz":round(target,2),
                           "median_hz":round(float(np.median(f[good])),2) if len(cents) else None,
                           "median_abs_cents":round(float(np.median(np.abs(cents))),2) if len(cents) else None,
                           "voiced_coverage":round(good.sum()/max(1,interior.sum()),3),
                           "within_50c":round(float(np.mean(np.abs(cents)<=50)),3) if len(cents) else 0})
    return {"samples":len(x),"duration_s":round(len(x)/RATE,6),"peak":float(np.max(np.abs(x))),
            "rms":float(np.sqrt(np.mean(x*x))),"notes":result}

def voiced_energy(x,plan):
    """Per-note level is a guide quality criterion, not a target singer volume."""
    t,f,q,r=track(x,RATE,.01); result=[]
    for w in plan["syllables"]:
        for n in w["notes"]:
            a=n["on"]/RATE;b=n["off"]/RATE
            m=(t>=a+.20*(b-a))&(t<b-.20*(b-a))
            if not np.any(m):raise ValueError("no vowel measurement window")
            result.append({"median_rms":round(float(np.median(r[m])),4),
                           "p10_rms":round(float(np.percentile(r[m],10)),4),
                           "median_periodicity":round(float(np.median(q[m])),3)})
    return result

def stabilize_vowel(x):
    # Only amplify reliably periodic vowel regions, keeping consonants and
    # pauses intact. Avoid weak, nearly cancelled PSOLA cycles reaching RMVPE.
    t,f,q,r=track(x,RATE,.005);sample_t=np.arange(len(x))/RATE
    periodic=(f>0)&(q>.50)
    if np.count_nonzero(periodic)<4:return x
    target=.080
    g=np.where(periodic,np.clip(target/np.maximum(r,.006),.70,4.5),1.)
    g=gaussian_filter1d(g,2.2)
    gain=np.interp(sample_t,t,g);out=x*gain
    peak=np.max(np.abs(out))
    if peak>.70:out*=.70/peak
    return out.astype(np.float32)

def choose_word(source,word):
    # Explicitly retain every attempt's quality, rather than declaring all
    # generated syllables passed. If no attempt passes fail before VC.
    note=word["notes"];start=note[0]["on"];stop=note[-1]["off"]
    mini={"syllables":[dict(word,notes=[dict(n,on=n["on"]-start,off=n["off"]-start) for n in note])]}
    attempts=[]
    # Fishy can return an empty or too-short isolated Mandarin syllable;
    # a failed source draw is part of the test evidence and must not skip retries.
    # If isolated draws fail, try a repeated copy of the same syllable, with
    # acoustically separated halves. No unrelated words or private audio.
    for i in range(5):
        source_mode="isolated" if i<3 else "repeated"
        try:
            lyric=word["lyric"]
            if i<3:x=source.unit(lyric)
            else:
                if len(lyric)!=1:break
                repeated=source.unit(lyric*2)
                _,_,_,energy=track(repeated,FS,hop=.005)
                a=max(1,int(len(energy)*.35));b=min(len(energy)-1,int(len(energy)*.65))
                if b<=a:raise ValueError("cannot segment repeated syllable")
                boundary=int((a+np.argmin(energy[a:b]))*FS*.005)
                if boundary<FS*.07 or len(repeated)-boundary<FS*.07:raise ValueError("repeated syllables too short")
                # Reject boundaries without a real low-energy separator.
                if np.min(energy[a:b])>np.max(energy)*.35:raise ValueError("repeated syllables overlap")
                x=repeated[:boundary] if i==3 else repeated[boundary:]
        except ValueError as e:
            attempts.append({"source_draw":i,"source_mode":source_mode,"error":str(e),"passed":False})
            continue
        for mode in (False,True):
            try:
                y,m=render_word(x,note,cycle_fallback=mode)
                e0=voiced_energy(y,mini)
                y=stabilize_vowel(y)
                ms=metrics(y,mini)["notes"];e1=voiced_energy(y,mini)
                ok=all(n["voiced_coverage"]>=.84 and n["median_abs_cents"] is not None and n["median_abs_cents"]<=35 and n["within_50c"]>=.84 for n in ms)
                ok=ok and all(e["median_rms"]>=.045 and e["p10_rms"]>=.02 and e["median_periodicity"]>=.66 for e in e1)
                attempts.append({"source_draw":i,"source_mode":source_mode,"analysis":m,"notes":ms,"raw_energy":e0,"stabilized_energy":e1,"passed":ok})
                if ok:return y,{**m,"attempts":attempts}
            except ValueError as e:
                attempts.append({"source_draw":i,"source_mode":source_mode,"mode":"cycle" if mode else "psola","error":str(e),"passed":False})
    raise ValueError("portable guide voiced pitch gate failed")


def perform(plan,sink):
    # Same per-word rendering and assignment as the validated V2 test. Since
    # plan intervals cannot overlap, emit immutable gaps and word blocks in
    # exact plan sample order; a failed word never produces DONE.
    plan=validate(plan);source=Speech(plan["voice"]);pos=0
    try:
        for word in plan["syllables"]:
            y,_=choose_word(source,word);a=word["notes"][0]["on"];b=word["notes"][-1]["off"]
            if len(y)!=b-a or not np.isfinite(y).all():raise ValueError("guide invalid")
            if a>pos:sink.write(np.zeros(a-pos,dtype="<f4").tobytes())
            sink.write(np.ascontiguousarray(y,dtype="<f4").tobytes());sink.flush();pos=b
        if pos<plan["end"]:sink.write(np.zeros(plan["end"]-pos,dtype="<f4").tobytes())
        sink.flush()
    finally:source.close()

def main():
    os.umask(0o077)
    # Native model logs cannot contaminate the raw YU57 audio channel.
    with os.fdopen(os.dup(1),"wb") as sink:
        os.dup2(2,1)
        try:
            raw=sys.stdin.buffer.readline(196610)
            if not raw or len(raw)>196609 or not raw.endswith(b"\n"):raise ValueError("oversize or missing plan")
            plan=validate(json.loads(raw))
            sink.write(b"YU57");sink.flush()
            perform(plan,sink)
            sink.write(b"DONE");sink.flush()
        except Exception as exc:
            # Do not persist or expose user lyrics in diagnostic logs.
            print("portable guide failed: "+type(exc).__name__,file=sys.stderr)
            return 1
    return 0
if __name__=="__main__":raise SystemExit(main())

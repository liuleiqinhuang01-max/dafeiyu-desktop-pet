# Local singing adapter: WORLD pitch/time transformation of Fishy speech units.
# No song lookup, reference music, or other vocal identity.
import sys,os,json,base64,subprocess,math
from pathlib import Path
import numpy as np
import importlib.util, glob, sysconfig
_pw=glob.glob(sysconfig.get_paths()["purelib"]+"/pyworld/pyworld.*.so")[0]
_spec=importlib.util.spec_from_file_location("pyworld",_pw)
pw=importlib.util.module_from_spec(_spec);_spec.loader.exec_module(pw)
from scipy.signal import resample_poly, butter, sosfiltfilt
from scipy.fft import dct
from scipy.spatial.distance import cdist
from scipy.ndimage import gaussian_filter1d
from scipy.io import wavfile
ROOT=Path(__file__).resolve().parents[2]
FS=22050; HOP=5.; RATE=44100
class Voice:
    def __init__(self,voice):
        assert voice in ("yuyujiang","yuyujie")
        self.voice=voice;self.cache={}
        self.p=subprocess.Popen([str(ROOT/"Fishy/.venv/bin/python"),"-IB",str(ROOT/"Fishy/units.py"),voice],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL)
    def close(self):
        self.p.terminate();self.p.wait(timeout=5)
    def speech(self,text):
        self.p.stdin.write((json.dumps(text,ensure_ascii=False)+"\n").encode());self.p.stdin.flush()
        return np.frombuffer(base64.b64decode(self.p.stdout.readline().strip(),validate=True),dtype="<f4").astype(np.float64)
    def unit(self,word):
        if word not in self.cache:self.cache[word]=self.analyze(self.speech(word))
        return self.cache[word]
    def analyze(self,x):
        if len(x)<FS//20:raise ValueError("short unit")
        active=np.flatnonzero(np.abs(x)>.011*np.max(np.abs(x)))
        x=np.ascontiguousarray(x[max(0,active[0]-220):min(len(x),active[-1]+220)])
        f,t=pw.harvest(x,FS,f0_floor=90,f0_ceil=800,frame_period=HOP)
        f=pw.stonemask(x,f,t,FS)
        if np.count_nonzero(f)>0 and np.count_nonzero(f)<3 or not np.any(f):
            f,t=pw.dio(x,FS,f0_floor=80,f0_ceil=800,frame_period=HOP);f=pw.stonemask(x,f,t,FS)
        sp=pw.cheaptrick(x,f,t,FS);ap=pw.d4c(x,f,t,FS)
        voiced=np.flatnonzero(f>0)
        if len(voiced)<3:
            # Keep the same speaker spectrum even where pitch tracking misses the vowel.
            energy=np.sum(sp,axis=1); peak=int(np.argmax(energy)); voiced=np.arange(max(0,peak-2),min(len(f),peak+3));f[voiced]=220.
        return f,sp,ap,voiced,x,t
    def render(self,word,notes,rate=RATE,prepared=None):
        f,sp,ap,v,x,source_t=prepared if prepared is not None else self.unit(word)
        start=notes[0]["on"];end=notes[-1]["off"];ns=end-start
        n=max(3,math.ceil(ns/rate*1000/HOP)+1); d=np.arange(n)*HOP/1000
        # Preserve brief consonant/release and sustain stable vowel center.
        lead=min(n//4,max(1,int(v[0])));tail=min(n//5,max(1,len(f)-1-int(v[-1])))
        xs=np.interp(np.arange(n),[0,lead,max(lead+1,n-tail-1),n-1],[0,int(v[0]),int(v[-1]),len(f)-1]);idx=np.clip(np.rint(xs).astype(int),0,len(f)-1)
        freq=np.zeros(n)
        for note in notes:
            mask=(d>=(note["on"]-start)/rate)&(d<(note["off"]-start)/rate)
            freq[mask]=440*2**((note["midi"]-69)/12)
        freq[(np.arange(n)<lead)&(f[idx]==0)]=0
        freq[(np.arange(n)>=n-tail)&(f[idx]==0)]=0
        # Pitch-synchronous overlap-add preserves the actual Fishy vocal cycles
        # and avoids WORLD resynthesis of breath/noise on most spoken units.
        src_idx=np.arange(len(x));src_pitch=np.interp(src_idx/FS,source_t,np.where(f>0,f,np.median(f[v])))
        first=max(0,int(source_t[v[0]]*FS));last=min(len(x)-1,int(source_t[v[-1]]*FS))
        marks=[];at=first
        while at<last:
            period=max(20,int(FS/max(80,src_pitch[min(len(x)-1,at)])))
            radius=max(2,period//5);lo=max(0,at-radius);hi=min(len(x),at+radius+1)
            if hi<=lo:break
            peak=lo+int(np.argmax(x[lo:hi]));marks.append(peak)
            at=max(at+period//2,peak+period)
        m=max(1,int(round(ns*FS/rate)));target_t=np.arange(m)/FS
        target_hz=np.interp(target_t,d,freq)
        # Preserve a small amount of natural intonation instead of a rigid grid.
        original=np.interp(np.clip(np.interp(target_t,d,xs)*HOP/1000,0,source_t[-1]),source_t,np.where(f>0,f,np.median(f[v])))
        center_pitch=max(80,float(np.median(f[v])));relative=np.clip(np.log2(original/center_pitch),-.4,.4)
        target_hz*=2**(relative*.16+.012*np.sin(2*np.pi*5.1*target_t)*np.minimum(1,np.maximum(0,(target_t-.16)*4)))
        # Suppress sharp pitch discontinuities at the start of each voiced vowel.
        target_hz*=1-.035*np.exp(-target_t/.035)
        map_src=np.clip(np.interp(target_t,d,xs)*FS*HOP/1000,0,len(x)-1)
        dry=np.interp(map_src,src_idx,x);sum_y=np.zeros(m);weights=np.zeros(m)
        voiced_idx=np.flatnonzero(target_hz>75)
        if len(marks)>=3 and len(voiced_idx):
            marks=np.asarray(marks);center=float(voiced_idx[0]);last_out=voiced_idx[-1]
            while center<=last_out:
                k=int(center);hz=max(80,target_hz[k]);dest_period=FS/hz
                j=int(np.argmin(np.abs(marks-map_src[k])));src=int(marks[j]);src_period=FS/max(80,src_pitch[src]);radius=int(max(src_period,dest_period)*1.10)
                offs=np.arange(-radius,radius+1);dst=k+offs;origin=src+offs;ok=(dst>=0)&(dst<m)&(origin>=0)&(origin<len(x));offs=offs[ok];dst=dst[ok];origin=origin[ok]
                win=.5+.5*np.cos(np.pi*offs/max(1,radius));sum_y[dst]+=x[origin]*win;weights[dst]+=win;center+=dest_period
            wet=np.divide(sum_y,weights,out=np.zeros_like(sum_y),where=weights>1e-5)
            mix=gaussian_filter1d(((target_hz>75)&(weights>.05)).astype(float),FS*.004)
            y=mix*wet+(1-mix)*dry
        else:
            # Speaker-specific spectral fallback for very short consonants;
            # do not introduce a different voice or synthetic noise bed.
            smooth=np.minimum(np.ascontiguousarray(ap[idx]),.55)
            y=pw.synthesize(np.ascontiguousarray(freq),np.ascontiguousarray(sp[idx]),smooth,FS,frame_period=HOP)
        y=sosfiltfilt(butter(2,6200,fs=FS,output="sos"),y) if len(y)>64 else y
        y=resample_poly(y,rate//math.gcd(rate,FS),FS//math.gcd(rate,FS))[:ns]
        y=np.pad(y,(0,max(0,ns-len(y))))
        fade=min(len(y)//3,int(rate*.012));y[:fade]*=np.linspace(0,1,fade);y[-fade:]*=np.linspace(1,0,fade)
        y*=min(18,.105/max(.001,np.sqrt(np.mean(y*y))),.68/max(.001,np.max(np.abs(y))))
        return np.clip(y,-.72,.72).astype("<f4")
    @staticmethod
    def features(x):
        # Coarse log-spectral cepstrum for matching isolated references to the
        # continuous Fishy utterance. Analysis only; never synthesize from it.
        hop=220;size=512;x=np.pad(x,(size//2,size//2));frames=np.lib.stride_tricks.sliding_window_view(x,size)[::hop]
        spec=np.abs(np.fft.rfft(frames*np.hanning(size)))**2
        bands=np.stack([np.mean(spec[:,a:b],axis=1) for a,b in zip(np.geomspace(1,256,25).astype(int),np.maximum(np.geomspace(1,256,25).astype(int)[1:],np.geomspace(1,256,25).astype(int)[:-1]+1))],axis=1)
        return dct(np.log(np.maximum(bands,1e-8)),axis=1,norm="ortho")[:,1:13]
    def phrase_units(self,words):
        if len(words)<2:return [self.unit(words[0])]
        units=[self.unit(w) for w in words];ref=[self.features(u[4]) for u in units];nref=np.cumsum([len(r) for r in ref]);a=np.concatenate(ref)
        phrase=self.speech("".join(words));b=self.features(phrase)
        if len(a)<4 or len(b)<4:return units
        scale=np.maximum(np.std(np.concatenate([a,b]),axis=0),.5);cost=cdist(a/scale,b/scale,metric="sqeuclidean");dp=np.full((len(a)+1,len(b)+1),np.inf);dp[0,0]=0.;back=np.zeros(cost.shape,dtype=np.uint8)
        for i in range(1,len(a)+1):
            for j in range(1,len(b)+1):
                opts=(dp[i-1,j-1],dp[i-1,j]+.5,dp[i,j-1]+.5);k=int(np.argmin(opts));dp[i,j]=opts[k]+cost[i-1,j-1];back[i-1,j-1]=k
        i,j=len(a),len(b);path=[]
        while i>0 and j>0:
            path.append((i-1,j-1));k=back[i-1,j-1];i-=k!=2;j-=k!=1
        bounds=[0]
        for cut in nref[:-1]:
            js=[j for i,j in path if i>=cut];bounds.append(int(min(js)*220) if js else bounds[-1])
        bounds.append(len(phrase));out=[]
        for k,u in enumerate(units):
            lo,hi=bounds[k],bounds[k+1]
            if hi-lo<FS*.07:out.append(u);continue
            try:out.append(self.analyze(phrase[lo:hi]))
            except Exception:out.append(u)
        return out
    def perform(self,plan,sink):
        end=plan["end"];out=np.zeros(end,dtype="<f4");pos=0
        primary=plan["syllables"];groups=[];group=[]
        pitches=[n["midi"] for word in primary for n in word["notes"]]
        # Keep written piano pitches; choose a single comfortable vocal octave for the whole supplied score.
        octave=-12 if np.median(pitches)>69 and min(pitches)-12>=45 else 0
        def vocal_notes(notes):return [dict(n,midi=n["midi"]+octave) for n in notes]
        for w in primary:
            if group and (len(group)>=6 or w["notes"][0]["on"]-group[-1]["notes"][-1]["off"]>RATE*.18):groups.append(group);group=[]
            group.append(w)
        if group:groups.append(group)
        counter=plan.get("counter",[])
        # Render counter words first so overlaps are retained; main phrases stream.
        for w in counter:
            n=w["notes"];out[n[0]["on"]:n[-1]["off"]]+=.32*self.render(w["lyric"],vocal_notes(n))
        for group in groups:
            prepared=self.phrase_units([w["lyric"] for w in group])
            for w,unit in zip(group,prepared):
                notes=w["notes"];start=notes[0]["on"];stop=notes[-1]["off"]
                if start>pos:sink.write(np.clip(out[pos:start],-.9,.9).tobytes());sink.flush();pos=start
                out[start:stop]+=self.render(w["lyric"],vocal_notes(notes),prepared=unit)
        sink.write(np.clip(out[pos:],-.9,.9).tobytes());sink.flush()
if __name__=="__main__":
    if len(sys.argv)>1 and sys.argv[1]=="--bank":
        folder=ROOT/"Fishy/hum-bank";folder.mkdir(exist_ok=True,mode=0o700)
        for name in ("yuyujiang","yuyujie"):
            v=Voice(name)
            try:
                for midi in (55,59,63,67,71,75):
                    hz=440*2**((midi-69)/12);rate=48000
                    y=v.render("嗯",[{"on":0,"off":rate,"midi":midi}],rate)
                    # Extract a clean central voiced region, integer-period loop.
                    length=round(40*rate/hz);start=rate//3
                    segment=y[start:start+length].copy();n=min(256,len(segment)//8)
                    segment[:n]=segment[:n]*np.linspace(0,1,n)+segment[-n:]*np.linspace(1,0,n)
                    segment*=min(16,.13/max(.001,np.sqrt(np.mean(segment*segment))),.65/max(.001,np.max(np.abs(segment))))
                    wavfile.write(folder/f"ah-{name}-{midi}.wav",rate,np.asarray(segment*32767,dtype=np.int16))
            finally:v.close()
    else:
        voice=None
        with os.fdopen(os.dup(1),"wb") as sink:
            os.dup2(2,1)
            try:
                for line in sys.stdin.buffer:
                    plan=json.loads(line);name=plan["voice"]
                    if voice is None or voice.voice!=name:
                        if voice:voice.close()
                        voice=Voice(name)
                    sink.write(b"YU57");sink.flush();voice.perform(plan,sink);sink.write(b"DONE");sink.flush()
            except Exception as error:
                import traceback
                frames=traceback.extract_tb(error.__traceback__)
                (ROOT/"work/fishy-singer-error.log").write_text(type(error).__name__+" "+" ".join(f"{Path(f.filename).name}:{f.lineno}" for f in frames))
                raise
            finally:
                if voice:voice.close()

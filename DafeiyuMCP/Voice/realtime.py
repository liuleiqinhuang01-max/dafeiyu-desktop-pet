"""Local yu01 singer. One already validated 44.1 kHz vocal plan per input line.
No speech service, network requests or song files are used by the live worker.
"""
import os
import sys
import json
from pathlib import Path

os.umask(0o077)
os.environ.update(HF_HUB_OFFLINE="1",TRANSFORMERS_OFFLINE="1",OMP_NUM_THREADS="1")
HERE=Path(__file__).resolve().parent
ROOT=HERE.parents[1]
sys.path[:0]=[str(HERE),str(ROOT/'Tune')]
import numpy as np
from scipy.ndimage import gaussian_filter1d
from scipy.signal import butter, sosfiltfilt, resample_poly
from mandarin import romanize, parts
from yu01 import _verified,_weights,PTH_SIZE,PTH_SHA,INDEX_SHA
from fast_decoder import FastYu01
from sing import RATE,HOP,phrases

BANK=ROOT/'音色调试/yu01'
UNITS=ROOT/'work/实时声库/units-v1.npz'


class Singer(FastYu01):
    """The speaker index was already applied to the units during preparation."""
    def __init__(self):
        self._configure(_weights(_verified(BANK/'models/yu01.pth',PTH_SIZE,PTH_SHA)))
        self._setup_backend()


class Articulation:
    def __init__(self,key,frames,edges):
        a,center,b=map(int,edges)
        if not 0<=a<=center<=b<len(frames):
            raise ValueError("invalid articulation")
        self.voice=frames[:,:768]
        self.level=frames[:,768]
        self.mask=frames[:,769]
        self.consonant,self.final=parts(key)
        self.a,self.center,self.b=a,center,b
        self.nasal=key.endswith(('n','ng','er'))
        sibilant=self.consonant in ('ch','sh','zh','s','z','c','x','q','j','h','f')
        self.lead=min(8,max(2,round(a*.81)+(2 if sibilant else 1)))
        self.peak=max(.01,np.percentile(self.level,90))

    def stretch(self,n,attack):
        # Allocate consonant and release in absolute time. Sustain the stable
        # vowel rather than the trailing breath or the nasal consonant.
        tail=min(max(2,round((len(self.level)-self.b)*.9)+(2 if self.nasal else 0)),n//3)
        length=max(1,n-tail-attack)
        early=max(self.a,self.center-.38*(self.center-self.a))
        late=min(self.b,self.center+(.32 if self.nasal else .55)*(self.b-self.center))
        t=np.arange(n)
        pos=np.interp(t,[0,attack,attack+.23*length,attack+.77*length,n-tail,n],
                      [0,self.a,early,late,self.b,len(self.level)-1])
        lo=np.floor(pos).astype('i')
        hi=np.minimum(len(self.level)-1,lo+1)
        alpha=(pos-lo).astype('f')
        phone=self.voice[lo]+(self.voice[hi]-self.voice[lo])*alpha[:,None]
        env=(self.level[lo]*(1-alpha)+self.level[hi]*alpha)/self.peak
        periodic=(self.mask[lo]*(1-alpha)+self.mask[hi]*alpha)>.4
        # Close short holes in the voiced interior without pitching fricatives.
        periodic[attack:n-tail]=True
        gain=np.clip(env,.02,1.45)**.22
        gain*=.92+.08*np.sin(np.pi*t/n)
        return phone,periodic,gain


def open_bank():
    with np.load(UNITS,allow_pickle=False) as z:
        if int(z['format'])!=1 or str(z['model'])!=PTH_SHA or str(z['index'])!=INDEX_SHA:
            raise ValueError("wrong voice bank")
        keys,frames,offsets,edges=z['keys'],z['frames'],z['offsets'],z['edges']
        if (frames.ndim!=2 or frames.shape[1]!=770 or not np.isfinite(frames).all()
            or len(offsets)!=len(keys)+1 or offsets[0]!=0 or offsets[-1]!=len(frames)
            or np.min(np.diff(offsets))<5 or edges.shape!=(len(keys),3)):
            raise ValueError("incomplete voice bank")
        return {str(key):Articulation(key,frames[offsets[i]:offsets[i+1]],edges[i])
                for i,key in enumerate(keys)}


def groups(plan,bank):
    # Resolve polyphonic characters before cutting the acoustic segments.
    if not plan.get('syllables') or len(plan.get('counter',[]))>16:
        raise ValueError("invalid lanes")
    blocks=[]
    for lane,level in (('syllables',1.),('counter',.78)):
        if not plan.get(lane): continue
        words=plan[lane]
        phones=romanize(''.join(w['lyric'] for w in words))
        if not set(phones)<=bank.keys():
            raise ValueError("missing Mandarin unit")
        i=0
        for phrase in phrases(dict(plan,syllables=words)):
            chunk=[]
            for w in phrase:
                now=w['notes'][0]['on']
                if chunk and (now>chunk[-1]['notes'][-1]['off'] or
                              now-chunk[0]['notes'][0]['on']>=3.5*RATE):
                    blocks.append((chunk,level))
                    chunk=[]
                chunk.append(dict(w,phone=phones[i]))
                i+=1
            if chunk: blocks.append((chunk,level))
    return sorted(blocks,key=lambda pair:pair[0][0]['notes'][0]['on'])


class Engine:
    def __init__(self):
        self.bank=open_bank()
        self.singer=Singer()
        with np.load(BANK/'phones.npz',allow_pickle=False) as z:
            self.rest=z['rest'].reshape(1,768).astype('f')
        self.sos=butter(2,72,fs=40000,btype='high',output='sos')
        # Warm the matrix kernels on a silent feature tensor. No sung phrase.
        self.singer.render_features(np.tile(self.rest,(48,1)),np.zeros(48))

    def phrase(self,words,index):
        units=[self.bank[w['phone']] for w in words]
        onset=[round(w['notes'][0]['on']/HOP) for w in words]
        starts=[]
        for j,unit in enumerate(units):
            lead=unit.lead
            if j: lead=min(lead,(onset[j]-onset[j-1])//3)
            starts.append(onset[j]-lead)
        starts.append(round(words[-1]['notes'][-1]['off']/HOP))
        phones,voiced,levels,pitches=[],[],[],[]
        for j,(word,unit) in enumerate(zip(words,units)):
            begin=starts[j]
            n=starts[j+1]-begin
            if n<4: raise ValueError('impossible phonetic alignment')
            attack=min(max(1,onset[j]-begin),n//3)
            phone,mask,gain=unit.stretch(n,attack)
            t=np.arange(n)
            notes=word['notes']
            midi=np.full(n,float(notes[0]['midi']))
            for note in notes[1:]:
                midi[(begin+t)*HOP>=note['on']]=note['midi']
            # Approach the first attack and introduce vibrato only on held
            # vowels. Tied pitch changes use absolute frame positions.
            cents=-(23 if j==0 else 10)*np.exp(-t/5)
            cents+=np.clip((t-17)/20,0,1)*15*np.sin(.326*(t+begin))
            if j==len(words)-1:
                cents-=(37 if word['breath'] else 21)*np.exp(-(n-t)/5)
            pitches.append(midi+cents*.01)
            phones.append(phone)
            voiced.append(mask)
            levels.append(gain*(1-.11*j/len(words))*(1.09 if n<21 else 1))
        hz=440*2**((gaussian_filter1d(np.concatenate(pitches),1.35)-69)/12)
        hz[~np.concatenate(voiced)]=0
        v=gaussian_filter1d(np.concatenate(phones),.52,axis=0)
        env=gaussian_filter1d(np.concatenate(levels),1.05)
        edge=np.arange(len(env))
        release=7 if words[-1]['breath'] else 3
        env*=np.minimum(1,np.minimum(edge/2,edge[::-1]/min(release,max(2,len(env)//5))))
        # Context on both sides is discarded before delivery.
        pre,post=13,16
        x=np.concatenate([np.tile(self.rest,(pre,1)),v,np.tile(self.rest,(post,1))])
        y=self.singer.render(x,np.pad(hz,(pre,post)),index_rate=0,seed=7211+index,noise_scale=.53)
        y=sosfiltfilt(self.sos,y)[pre*400:-post*400]
        y*=np.interp(np.arange(len(y))/400,edge,env)
        # Gentle word-level leveling with smooth boundaries; do not amplify
        # silence. Output retains expression and attack transients.
        bounds=(np.array(starts)-starts[0])*400
        rms=np.array([np.sqrt(np.mean(y[a:b]**2)) for a,b in zip(bounds,bounds[1:])])
        if not np.isfinite(rms).all() or np.min(rms)<1e-5:
            raise ValueError('invalid voice output')
        trim=np.clip((np.median(rms)/rms)**.58,.72,2.6)
        y*=np.interp(np.arange(len(y)),(bounds[:-1]+bounds[1:])*.5,trim)
        y=resample_poly(y,441,400)
        y*=min(.73/max(.001,np.max(abs(y))),.108/max(.001,np.sqrt(np.mean(y*y))))
        return starts[0]*HOP,y.astype('<f4')

    def perform(self,plan,emit):
        blocks=groups(plan,self.bank)
        # Prefix mixer. Hold only overlap plus the current block. A subsequent
        # consonant can precede its attack by at most eight 10 ms frames.
        done=0
        tail=np.zeros(0,'f')
        for i,(words,gain) in enumerate(blocks):
            start,y=self.phrase(words,i)
            end=plan['end'] if i+1==len(blocks) else blocks[i+1][0][0]['notes'][0]['on']-10*HOP
            if start<done or start+len(y)>plan['end'] or end<done:
                raise ValueError('invalid stream alignment')
            out=np.zeros(max(len(tail),start+len(y)-done,end-done),'<f4')
            out[:len(tail)]=tail
            out[start-done:start-done+len(y)]+=gain*y
            if end>done:
                emit(np.clip(out[:end-done],-.94,.94))
            tail=out[end-done:].copy()
            done=end
        if done!=plan['end'] or len(tail):
            raise ValueError("truncated plan")


def serve(source,sink):
    engine=Engine()
    def emit(block):
        sink.write(memoryview(block).cast('B'))
        sink.flush()
    while True:
        raw=source.readline(196609)
        if not raw: break
        if len(raw)>196608 or not raw.endswith(b'\n'):
            raise ValueError('invalid plan size')
        plan=json.loads(raw)
        sink.write(b'YU57')
        engine.perform(plan,emit)
        sink.write(b'DONE')
        sink.flush()
        del raw,plan


if __name__=='__main__':
    # Native libraries must never inject progress text into the PCM stream.
    with os.fdopen(os.dup(sys.stdout.fileno()),'wb') as sink:
        os.dup2(sys.stderr.fileno(),sys.stdout.fileno())
        try:
            serve(sys.stdin.buffer,sink)
        except Exception as error:
            import traceback
            frames=traceback.extract_tb(error.__traceback__)
            (ROOT/'work'/'voice-realtime-failure.log').write_text(
                type(error).__name__+' '+' '.join(f'{Path(f.filename).name}:{f.lineno}' for f in frames)+'\n')
            raise

"""Prepare an offline, pitch-independent Mandarin feature bank for local evaluation.
This tool accepts no music or lyrics. Its only input is a generic syllable inventory.
"""
import hashlib
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
os.umask(0o077)
HERE=Path(__file__).resolve().parent
sys.path.insert(0,str(HERE))
from mandarin import inventory,parts
import sing
import numpy as np
import soundfile as sf
from scipy.signal import resample_poly
from yu01 import PTH_SHA, INDEX_SHA

STORE=sing.ROOT/'work/实时声库'
TARGET=STORE/'units-v1.npz'

def analyze(x,model,weights):
    z=sing.features(x,weights)
    voiced,energy=sing.voicing(x,len(z))
    audible=np.flatnonzero((energy>max(.055,.13*energy.max())) & voiced)
    if len(audible)<4 or len(z)>180:
        raise ValueError('short or unvoiced nucleus')
    a,b=int(audible[0]),int(audible[-1])
    # Preserve nasal tails but keep the sustain inside the strong vowel.
    body=energy[a:b+1]
    good=np.flatnonzero((body>.55*body.max()) & voiced[a:b+1])
    sustain=int(a+np.median(good)) if len(good) else (a+b)//2
    # Map the spectral identity once. No pitch or duration is baked in.
    y=model._blend(np.ascontiguousarray(z),.31)
    z=np.where(voiced[:,None],y,z*.84+y*.16)
    output=np.column_stack([z,energy,voiced]).astype('<f4')
    if not np.isfinite(output).all():
        raise ValueError('invalid features')
    return output,(a,sustain,b)

def read_wav(path):
    x,rate=sf.read(path,dtype='float32')
    if x.ndim!=1 or x.size<800 or x.size>5*rate or not np.isfinite(x).all() or max(abs(x))<.001:
        raise ValueError("missing cue")
    g=np.gcd(rate,16000)
    return sing.trimmed(resample_poly(x,16000//g,rate//g)*(.99/np.max(abs(x))))

def main():
    start=time.monotonic()
    vocab=inventory()
    STORE.mkdir(mode=0o700,parents=True,exist_ok=True)
    model,weights,_=sing.engines()
    if not callable(weights):
        raise RuntimeError('Metal feature extractor not available for bank preparation')
    print('preparing',len(vocab),'Mandarin units',flush=True)
    bank={}
    with tempfile.TemporaryDirectory(dir=STORE) as folder:
        with subprocess.Popen([str(STORE/'pronounce'),folder],stdin=subprocess.PIPE,
                              stdout=subprocess.PIPE,stderr=subprocess.DEVNULL) as proc:
            i=0
            try:
                for k in range(3):
                    batch=[unit for unit in vocab if unit not in bank]
                    if not batch:break
                    for unit in batch:
                        options=vocab[unit]
                        proc.stdin.write((options[k%len(options)]+'\n').encode())
                    proc.stdin.flush()
                    for unit in batch:
                        message=proc.stdout.readline()
                        if not message:raise RuntimeError('speech service stopped')
                        path=Path(folder)/f'{i}.wav'
                        if message==f'ok {i}\n'.encode():
                            try:
                                bank[unit]=analyze(read_wav(path),model,weights)
                            except (ValueError,OSError,sf.LibsndfileError):
                                pass
                        i+=1
                        if i%40==0:print('accepted',len(bank),'elapsed',round(time.monotonic()-start,2),flush=True)
                    if not bank:raise RuntimeError('no pronunciation guides')
            finally:
                proc.stdin.close()
                if proc.poll() is None and not bank:
                    proc.terminate()
    missed=set(vocab)-bank.keys()
    print('accepted',len(bank),'missing',sorted(missed),flush=True)
    if len(bank)<375:
        raise RuntimeError('incomplete unit inventory')
    keys=sorted(bank)
    offsets=np.cumsum([0]+[len(bank[key][0]) for key in keys])
    frames=np.concatenate([bank[key][0] for key in keys])
    edges=np.asarray([bank[key][1] for key in keys],dtype=np.int32)
    temp=TARGET.with_suffix('.tmp')
    with temp.open('wb') as f:
        np.savez(f,keys=np.asarray(keys),offsets=offsets,frames=frames,edges=edges,
                 model=PTH_SHA,index=INDEX_SHA,format=1)
    os.replace(temp,TARGET)
    print('verified features',frames.shape,len(set(parts(k)[0] for k in keys)),'onsets,',
          len(set(parts(k)[1] for k in keys)),'finals',round(time.monotonic()-start,2),'seconds',flush=True)

if __name__=='__main__':
    main()

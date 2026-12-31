"""Fit the 224 output coefficients only. Targets are designed for a single wordless hum.
The base model and index stay read-only. No training audio or exported model required by Swift.
"""
import json
from pathlib import Path
import numpy as np
from scipy import signal
import soundfile as sf
from whale import FixedVowel, windows, ROOT, BASE_SHA
from render import BANK, TRAIN, hz, features, work

profiles=['soft','light']
def targets(y):
    # A warm closed-mouth resonance versus a more open, brighter alternative.
    freq=np.fft.rfftfreq(len(y),1/48000)
    spec=np.fft.rfft(y)
    anchor=[0,70,160,300,440,610,840,1150,1650,2350,3100,4100,6000,11000,24000]
    curves=[[-40,-20,1,2,1,-2.5,-6,-10,-8,-4,-4,-8,-14,-20,-24],
            [-40,-20,-2,-2,-1,1,2.5,2,2,3,3,1,-5,-14,-22]]
    return np.stack([np.fft.irfft(spec*10**(np.interp(freq,anchor,db)/20),n=len(y))
                     for db in curves],axis=1)

def data(n):
    x=features(n)
    X=np.ascontiguousarray(windows(x,7)).reshape(len(x),224)
    # Fit in the final convolution's pre-tanh space. Ignore edge frames.
    crop=slice(6000,-6000)
    return X[crop].astype(float)

def fit(base):
    gram=np.zeros((224,224))
    response=np.zeros((224,2))
    for n in TRAIN:
        X=data(n)
        nasal=np.load(work/f'mm-{n}.npy',allow_pickle=False)
        N=np.ascontiguousarray(windows(nasal,7)[6000:-6000]).reshape(-1,224).astype(float)
        for block in [X,N]:
            ref=block@base
            gram+=block.T@block
            response+=block.T@(targets(ref)-ref[:,None])
    # Ridge penalty on distance to the released weights rather than to zero.
    reg=np.trace(gram)*.017/224
    update=np.linalg.solve(gram+reg*np.eye(224),response)
    return (base[:,None]+update).astype('f')

def cycle(y,n):
    # Wrap an integer number of fundamental cycles in a pitch-synchronous crossfade.
    # Control residual hiss outside the vocal range and slow gain drift only.
    y=signal.sosfiltfilt(signal.butter(3,[85,8000],fs=48000,btype='bandpass',output='sos'),y)
    w=signal.windows.hann(4801)
    env=np.sqrt(np.maximum(1e-8,signal.fftconvolve(y*y,w/w.sum(),mode='same')))
    y=y*(env+env.mean()*.15)**(-.62)
    # Speech v1 loses periodicity above B4. Render that register from a
    # separately seeded stable B4, then raise it four semitones for the top sample.
    if n>71:
        y=signal.resample(y,round(len(y)*hz(71)/hz(n)))
    duration=(1.10 if n>71 else 1.31) if len(y)>51000 else (.47 if n>71 else .60)
    count=round(round(duration*hz(n))*48000/hz(n))
    overlap=3840
    start=(len(y)-count-overlap)//2
    x=y[start:start+count+overlap].copy()
    blend=(1-np.cos(np.linspace(0,np.pi,overlap)))*.5
    x[:overlap]=blend*x[:overlap]+(1-blend)*x[count:]
    x=x[:count]
    x-=x.mean()
    return x*(.149/x.std())

def main():
    base=FixedVowel().head
    output=ROOT/'Tune/weights'
    output.mkdir(exist_ok=True)
    fitted=fit(base)
    for i,key in enumerate(profiles):
        np.save(work/(key+'.npy'),fitted[:,i].reshape(1,32,7),allow_pickle=False)
        fitted[:,i]=np.load(work/(key+'.npy'),allow_pickle=False).reshape(-1)
    err=np.zeros((2,2))
    rows=[]
    prepared=[]
    for n in BANK:
        X=data(n)
        nasal=np.load(work/f'mm-{n}.npy',allow_pickle=False)
        N=np.ascontiguousarray(windows(nasal,7)[6000:-6000]).reshape(-1,224).astype(float)
        for j,key in enumerate(profiles):
            block=N if key=='soft' else X
            initial=block@base
            target=targets(initial)[:,j]
            changed=block@fitted[:,j]
            err[:,j]+=np.array([np.sum((x-target)**2) for x in (initial,changed)])
            wave=cycle(np.tanh(changed),n)
            fs=48000
            lag=round(fs/hz(n))
            res=np.std(wave-np.roll(wave,lag))/wave.std()
            peak=abs(wave).max()
            freq=np.fft.rfftfreq(len(wave),1/fs)
            power=abs(np.fft.rfft(wave))**2
            centroid=float(np.average(freq,weights=power))
            fundamental=float(power[abs(freq-hz(n))<25].sum()/power.sum())
            boundary=abs(wave[0]-wave[-1])
            print(n,key,'peak/residual/centroid/fundamental/wrap',np.round([peak,res,centroid,fundamental,boundary],4))
            assert np.isfinite(wave).all() and peak<.66 and boundary<.12 and res<.31
            rows.append(dict(midi=n,profile=key,peak=float(peak),periodResidual=float(res),centroidHz=centroid,
                             fundamentalPower=fundamental,boundaryStep=float(boundary)))
            prepared.append((ROOT/'Assets'/f'ah-{key}-{n}.wav',wave))
    result=dict(baseSHA256=BASE_SHA,layer='dec.conv_post.weight',count=224,trainMIDI=TRAIN,
                heldOutMIDI=BANK,highestRenderedMIDI=71,profiles=profiles,relativeWeightChange=(np.linalg.norm(fitted-base[:,None],axis=0)/np.linalg.norm(base)).tolist(),
                targetRMSEratio=np.sqrt(err[1]/err[0]).tolist(),checks=rows)
    print('Held-out RMSE vs original, lower is closer to designed spectrum',result['targetRMSEratio'])
    print('Relative weight changes',result['relativeWeightChange'])
    assert all(r<1 for r in result['targetRMSEratio'])
    for key in profiles: (work/(key+'.npy')).replace(output/(key+'.npy'))
    for path,wave in prepared: sf.write(path,wave,48000,subtype='PCM_16')
    (output/'fit.json').write_text(json.dumps(result,indent=2)+'\n')

if __name__=='__main__':
    main()

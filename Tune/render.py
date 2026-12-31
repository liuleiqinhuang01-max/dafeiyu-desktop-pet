"""Cache pre-output activations from one sustained, wordless vowel per pitch."""
from whale import FixedVowel, ROOT, vowel_features, windows
import numpy as np
import soundfile as sf
import time

work=ROOT/'work/tune'
TRAIN=[53,56,58,62,65,66,70]
BANK=[55,59,63,67,71,75]

def hz(n):
    return 440*2**((n-69)/12)

def features(n):
    return np.load(work/f'hidden-{n}.npy',allow_pickle=False)

if __name__=='__main__':
    model=FixedVowel()
    for field,keys in [('content.npy',BANK),('content55.npy',TRAIN)]:
        p=np.load(work/field,allow_pickle=False)
        p=vowel_features(p,.25)
        # Suppress boundary artefacts from framing; maintain gentle variation in the sustained vowel.
        p=p[5:-5]
        p=p*.6+.4*p.mean(axis=0)
        for n in keys:
            start=time.time()
            x=model.render_features(np.repeat(p,2,axis=0),hz(min(n,71)),seed=120+n)
            assert np.isfinite(x).all()
            np.save(work/f'hidden-{n}.npy',x,allow_pickle=False)
            y=np.tanh(windows(x,7).reshape(len(x),224)@model.head)
            sf.write(work/f'raw-{n}.wav',y,48000)
            s=y[6000:-6000]
            pitch_lag=round(48000/hz(min(n,71)))
            print(n,'rms/peak',round(s.std(),4),round(abs(s).max(),4),'residual',round(np.std(s[pitch_lag:]-s[:-pitch_lag])/s.std(),3),'time',round(time.time()-start,2),flush=True)

"""Render the closed-mouth articulation with short nasal features from local synthetic speech.
Only isolated vowels reach the application. No words or source audio are packaged.
"""
import numpy as np
from pathlib import Path
from scipy.interpolate import PchipInterpolator
from whale import FixedVowel, ROOT, windows, vowel_features
from render import work, BANK, TRAIN, hz
import content
import argparse

def nasal_features(source):
    ckpt=next((content.VOICE/'.hf-cache/hub/models--lexandstuff--mlx-contentvec/snapshots').glob('*/contentvec_base.safetensors'))
    y=content.get_input(source,content.VOICE/'bin/ffmpeg')
    p=content.encode(y,content.load_file(str(ckpt)))
    if len(p)<129: raise ValueError('Missing nasal reference')
    # Short fragments at the boundaries of lian/ni, kan and ping.
    return np.stack([p[a:b].mean(axis=0) for a,b in [(21,25),(47,52),(116,120),(123,129)]])

if __name__=='__main__':
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--extract',action='store_true')
    args=ap.parse_args()
    path=ROOT/'Tune/weights/nasal-features.npy'
    if args.extract:
        np.save(path,nasal_features(ROOT/'work/mix-narration.wav'),allow_pickle=False)
    nasal=np.load(path,allow_pickle=False)
    ah=np.load(work/'content.npy',allow_pickle=False)[5:-5].mean(axis=0)
    n,an,i,ng,a=vowel_features(np.vstack((nasal,ah)),.25)
    # Different degrees of closure, with a slightly brighter middle and rounded release.
    control=np.stack([n,.7*n+.3*ng,.58*an+.24*ng+.18*a,.56*an+.24*i+.20*a,
                      .44*ng+.47*an+.09*a,.67*n+.33*ng,n])
    phone=PchipInterpolator([0,.13,.32,.50,.65,.84,1],control,axis=0)(np.linspace(0,1,178)).astype('f')
    model=FixedVowel()
    for note in TRAIN+BANK:
        # The training vowels use a separate, less closed articulation.
        opened=.36 if note in TRAIN else np.interp(np.linspace(0,1,len(phone)),
                   [0,.17,.36,.51,.70,.86,1],[.25,.30,.54,.51,.36,.22,.25]).astype("f")[:,None]
        phone_n=phone*(1-opened)+opened*a
        x=model.render_features(phone_n,hz(min(note,71)),seed=600+note)
        assert np.isfinite(x).all()
        np.save(work/f'mm-{note}.npy',x,allow_pickle=False)
        print('Nasal features',note,flush=True)

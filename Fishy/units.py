# Private local Fishy speech unit service. Only the selected installed model.
import os,sys,json,base64
from pathlib import Path
import numpy as np
import sherpa_onnx as sherpa
root=Path(__file__).resolve().parent
voice=sys.argv[1]
assert voice in ("yuyujiang","yuyujie")
os.chdir(root/"models"/f"dsh-vits-{voice}-v2")
config=sherpa.OfflineTtsConfig(model=sherpa.OfflineTtsModelConfig(vits=sherpa.OfflineTtsVitsModelConfig(model="model.onnx",lexicon="lexicon.txt",tokens="tokens.txt"),num_threads=2,provider="cpu"),rule_fsts="phone.fst,date.fst,number.fst")
assert config.validate()
with os.fdopen(os.dup(1),"w",buffering=1) as out:
    os.dup2(2,1)
    tts=sherpa.OfflineTts(config)
    for line in sys.stdin:
        word=json.loads(line)
        if not isinstance(word,str) or not 1<=len(word)<=16: raise ValueError("one character only")
        a=tts.generate(word,sid=0,speed=1.0)
        x=np.asarray(a.samples,dtype="<f4")
        if a.sample_rate!=22050 or not len(x) or not np.isfinite(x).all():raise ValueError("bad unit")
        out.write(base64.b64encode(x.tobytes()).decode()+"\n")

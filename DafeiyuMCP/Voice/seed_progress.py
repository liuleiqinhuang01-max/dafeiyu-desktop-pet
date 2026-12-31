"""P0 local progress transport. No audio, lyrics, paths, or private score data."""
from __future__ import annotations
import json,math,re,time
PREFIX="DFY_PROGRESS_V1 "
CHILD_PREFIX="DFY_CHILD_V1 "
PHASES=("cache_miss","guide","reference","model_load","features","convert","unavailable","finalize","done","cache_hit","cancelled","failed")
TERMINAL={"done","cache_hit","cancelled","failed"}
FEATURES=("semantic","reference","mel","pitch","regulation")
RATE=44100
MAX_TOTAL=RATE*362
class ProgressEmitter:
    def __init__(self,job,total,sink,clock=time.monotonic):
        if not isinstance(job,str) or not re.fullmatch(r"[A-Za-z0-9_-]{1,80}",job):raise ValueError("invalid opaque job")
        if type(total) is not int or not 1<=total<=MAX_TOTAL:raise ValueError("invalid total")
        self.job=job;self.total=total;self.sink=sink;self.clock=clock;self.start=clock()
        self.seq=0;self.last_phase=None;self.guide=0;self.converted=0;self.playable=0
        self.block=0;self.blocks=0;self.rtfs=[];self.feature=None;self.feature_index=0;self.feature_count=0
    def emit(self,phase,*,guide=None,converted=None,playable=None,block=None,blocks=None,last_block_ms=None,last_block_frames=None,feature=None,feature_index=None,feature_count=None):
        if phase not in PHASES or self.last_phase in TERMINAL:raise ValueError("invalid event lifecycle")
        normal=PHASES[:9]
        if self.last_phase in normal and phase in normal and normal.index(phase)<normal.index(self.last_phase):raise ValueError("phase regression")
        nxt=[]
        for old,new in [(self.guide,guide),(self.converted,converted),(self.playable,playable)]:
            v=old if new is None else new
            if type(v) is not int or not old<=v<=self.total:raise ValueError("nonmonotone progress")
            nxt.append(v)
        old_converted=self.converted
        new_guide,new_converted,new_playable=nxt
        new_blocks=self.blocks if blocks is None else blocks
        new_block=self.block if block is None else block
        if type(new_blocks) is not int or not 0<=new_blocks<=256 or (self.blocks and self.blocks!=new_blocks):raise ValueError("bad block count")
        if type(new_block) is not int or not self.block<=new_block<=new_blocks:raise ValueError("bad block ordinal")
        if new_playable>new_converted:raise ValueError("unconverted PCM")
        if phase in ("done","cache_hit") and (new_playable!=self.total or new_converted!=self.total):raise ValueError("premature ready")
        if phase=="cache_hit" and self.last_phase is not None:raise ValueError("late cache hit")
        new_feature=self.feature;new_fi=self.feature_index;new_fc=self.feature_count
        if feature is not None:
            if phase!="features" or feature not in FEATURES:raise ValueError("bad feature phase")
            if self.feature is not None and FEATURES.index(feature)<FEATURES.index(self.feature):raise ValueError("feature regression")
            if feature!=self.feature:new_fi=0;new_fc=0
            new_feature=feature
        if feature_index is not None or feature_count is not None:
            if phase!="features" or new_feature!="semantic":raise ValueError("unexpected feature counter")
            fi=new_fi if feature_index is None else feature_index
            fc=new_fc if feature_count is None else feature_count
            if type(fi) is not int or type(fc) is not int or not new_fi<=fi<=fc<=256 or fc<1 or new_fc not in (0,fc):raise ValueError("bad feature counter")
            new_fi,new_fc=fi,fc
        measurement=None
        if last_block_ms is not None:
            samples=new_converted-old_converted if last_block_frames is None else last_block_frames
            if phase!="convert" or type(last_block_ms) is not int or last_block_ms<=0 or type(samples) is not int or not 0<samples<=RATE*32:raise ValueError("unmeasured RTF")
            measurement=last_block_ms/1000/(samples/RATE)
        # All fields validated; commit atomically before publishing.
        self.guide,self.converted,self.playable=new_guide,new_converted,new_playable
        self.block,self.blocks=new_block,new_blocks
        self.feature,self.feature_index,self.feature_count=new_feature,new_fi,new_fc
        if measurement is not None:self.rtfs.append(measurement)
        eta=None
        if phase=="convert" and len(self.rtfs)>=2 and self.converted<self.total:
            # Conservative measured conversion work remaining; not a promise,
            # not a model-load estimate or a claim the audio is playable.
            eta=round((self.total-self.converted)/RATE*max(self.rtfs[-3:])*1.35*1000)
        self.seq+=1;self.last_phase=phase
        record={"v":1,"job":self.job,"seq":self.seq,"phase":phase,
            "elapsed_ms":max(0,round((self.clock()-self.start)*1000)),
            "total_frames":self.total,"guide_frames":self.guide,"converted_frames":self.converted,
            "playable_frames":self.playable,"block":self.block,"blocks":self.blocks,
            "feature":self.feature,"feature_index":self.feature_index,"feature_count":self.feature_count,
            "conversion_eta_ms":eta,
            "rtf_upper":round(max(self.rtfs[-3:])*1.35,3) if self.rtfs else None}
        self.sink.write(PREFIX+json.dumps(record,separators=(",",":"))+"\n");self.sink.flush()
        return record

def parse_child(line):
    """Only allow fixed child telemetry, never forward raw model logs to UI."""
    if not isinstance(line,str) or not line.startswith(CHILD_PREFIX) or len(line)>2048:return None
    try:r=json.loads(line[len(CHILD_PREFIX):])
    except (ValueError,TypeError):return None
    if not isinstance(r,dict) or set(r)-{"phase","converted","block","blocks","last_block_ms","feature","feature_index","feature_count"}:return None
    if r.get("phase") not in ("model_load","features","convert","unavailable","finalize"):return None
    for k in ("converted","block","blocks","last_block_ms","feature_index","feature_count"):
        if k in r and (type(r[k]) is not int or r[k]<0):return None
    if "feature" in r and r["feature"] not in FEATURES:return None
    return r

def relay(emitter,event):
    # Actual inference sample lengths align to hop frames and may extend a
    # little beyond the exact score length. Display only bounded stable prefix;
    # final raw-length check in the bridge still decides success.
    e=dict(event)
    if "converted" in e:
        e["converted"]=min(emitter.total,e["converted"])
        if e["converted"]==emitter.converted:e.pop("last_block_ms",None)
    return emitter.emit(**e)

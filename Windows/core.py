"""Portable piano score validation, library and event clock."""
import hashlib, json, math, os, random, re, time
from pathlib import Path

MAX_BYTES=384*1024
def integer(value, lo, hi):
    if type(value) is not int or not lo<=value<=hi:
        raise ValueError("integer out of range")
    return value
def finite(value,lo,hi):
    if type(value) not in (int,float) or not math.isfinite(value) or not lo<=value<=hi:
        raise ValueError("number out of range")
    return float(value)
def normalized(score, private=True):
    if not isinstance(score,dict) or len(json.dumps(score,ensure_ascii=False,allow_nan=False).encode())>MAX_BYTES:
        raise ValueError("invalid score or size")
    title=score.get("title","未命名")
    if not isinstance(title,str) or not 1<=len(title)<=64 or any(ord(c)<32 for c in title):
        raise ValueError("invalid title")
    notes=score.get("notes")
    if not isinstance(notes,list) or not 1<=len(notes)<=4096: raise ValueError("invalid notes")
    result=[]
    counts={}
    if private:
        if score.get("version")!=3 or not re.fullmatch("[a-f0-9]{64}",str(score.get("source_sha256",""))):
            raise ValueError("only piano v3 is supported")
        unit=60/integer(score.get("bpm"),20,300)/integer(score.get("ppq"),1,9600)
        length=integer(score.get("length_ticks"),1,int(600/unit))*unit
    else:
        minimum=score.get("minimumDuration")
        length=finite(0 if minimum is None else minimum,0,600)
    for n in notes:
        if not isinstance(n,dict):raise ValueError("invalid note")
        if private:
            start=integer(n.get("at"),0,score["length_ticks"])*unit
            duration=integer(n.get("ticks"),1,score["length_ticks"])*unit
            pitch=integer(n.get("midi"),21,108)
            if start+duration>length+1e-8 or n.get("hand") not in (None,"left","right"):
                raise ValueError("invalid duration/hand")
        else:
            start=finite(n.get("time"),0,600)
            duration=finite(n.get("duration"),0.00001,600)
            pitch=integer(n.get("pitch"),21,108)
            length=max(length,start+duration)
        counts[start]=counts.get(start,0)+1
        if counts[start]>32 or length>600: raise ValueError("polyphony or length")
        velocity=integer(n.get("velocity",80),1,127)
        result.append((start,duration,pitch,velocity))
    return title,sorted(result),length

class Library:
    def __init__(self, folder):
        self.folder=Path(folder); self.folder.mkdir(parents=True,exist_ok=True)
    def save(self,score):
        normalized(score)
        raw=json.dumps(score,ensure_ascii=False,sort_keys=True,separators=(",",":"),allow_nan=False).encode()
        key=hashlib.sha256(raw).hexdigest()
        target=self.folder/(key+".json")
        tmp=self.folder/(key+".tmp")
        tmp.write_bytes(raw); os.replace(tmp,target)
        return key
    def get(self,key):
        if not isinstance(key,str) or not re.fullmatch("[a-f0-9]{64}",key): raise ValueError("invalid library_id")
        path=self.folder/(key+".json")
        if path.is_symlink():raise ValueError("invalid library path")
        if path.stat().st_size>MAX_BYTES: raise ValueError("oversized score")
        score=json.loads(path.read_text(encoding="utf8")); normalized(score); return score
    def list(self):
        out=[]
        for path in sorted(self.folder.glob("*.json")):
            try:
                score=self.get(path.stem)
                out.append({"library_id":path.stem,"title":score.get("title","未命名"),"mode":"piano"})
            except (ValueError,OSError,TypeError,KeyError): pass
        return out
    def delete(self,key):
        self.get(key); (self.folder/(key+".json")).unlink()

class Player:
    def __init__(self,output,clock=time.monotonic):
        self.output=output; self.clock=clock; self.active={}; self.events=[]; self.index=0
        self.current=None; self.started=0; self.length=0; self.random=False; self.last=None
    def play(self,key,score,private=False):
        title,notes,length=normalized(score,private); self.stop(keep_show=True)
        self.current=(key,title); self.started=self.clock(); self.length=length+.75; self.index=0
        self.events=sorted([(s,1,p,v,i) for i,(s,d,p,v) in enumerate(notes)]+
                           [(s+d,0,p,0,i) for i,(s,d,p,v) in enumerate(notes)])
        self.last=key
    def tick(self):
        if self.current is None:return False
        elapsed=self.clock()-self.started
        while self.index<len(self.events) and self.events[self.index][0]<=elapsed:
            _,on,p,v,i=self.events[self.index]; self.index+=1
            if on:
                self.active.setdefault(p,set()).add(i); self.output.note(p,v)
            else:
                held=self.active.get(p,set()); held.discard(i)
                if not held: self.active.pop(p,None); self.output.note(p,0)
        if elapsed>=self.length:
            self.stop(keep_show=True); return True
        return False
    def stop(self,keep_show=False):
        self.output.stop(); self.active.clear(); self.events=[]; self.current=None
        if not keep_show:self.random=False
    def choose(self,keys):
        keys=list(keys)
        if len(keys)>1:keys=[x for x in keys if x!=self.last]
        return random.choice(keys) if keys else None

"""Pure, deterministic desktop geometry/state logic. No OS access here."""
from dataclasses import dataclass
import random

@dataclass(frozen=True)
class Rect:
    x:int; y:int; w:int; h:int
    @property
    def right(self): return self.x+self.w
    @property
    def bottom(self): return self.y+self.h
    def inside(self, outer):
        return (outer.x<=self.x and outer.y<=self.y and self.right<=outer.right
                and self.bottom<=outer.bottom)
    def intersects(self, other):
        return self.x<other.right and self.right>other.x and self.y<other.bottom and self.bottom>other.y
    def expanded(self,p):
        return Rect(self.x-p,self.y-p,self.w+2*p,self.h+2*p)
    def swept(self,other):
        x,y=min(self.x,other.x),min(self.y,other.y)
        return Rect(x,y,max(self.right,other.right)-x,max(self.bottom,other.bottom)-y)
    def distance(self,other): return abs(self.x-other.x)+abs(self.y-other.y)

@dataclass(frozen=True)
class Desktop:
    work:Rect
    obstacles:tuple
    idle:float
    known:bool=True

PET=(310,280)
TAB=(22,70)
PEEK=(116,125)

def safe(rect,desktop):
    return desktop.known and rect.inside(desktop.work) and not any(rect.intersects(r) for r in desktop.obstacles)

def fitting_positions(lo,hi,step):
    if hi<lo:return []
    return sorted({lo,hi,(lo+hi)//2,*range(lo,hi+1,step)})

def dock(work,obstacles,preferred=None):
    """At least a small, clickable edge tab, even with a maximized window.
    Prefer a non-overlapping slot; if impossible the tab is the sole overlay.
    """
    w,h=min(TAB[0],work.w),min(TAB[1],work.h)
    if w<=0 or h<=0:return Rect(work.x,work.y,1,1),"left"
    slots=[(Rect(x,y,w,h),side) for x,side in ((work.x,"left"),(work.right-w,"right"))
           for y in fitting_positions(work.y,work.bottom-h,56)]
    def overlap(a,b):return max(0,min(a.right,b.right)-max(a.x,b.x))*max(0,min(a.bottom,b.bottom)-max(a.y,b.y))
    return min(slots,key=lambda pair:(sum(overlap(pair[0],o) for o in obstacles),
           pair[0].distance(preferred) if preferred else abs(pair[0].y-(work.y+work.h//2)),pair[1]!="right"))

def full_at(tab,side,work):
    w,h=PET
    return Rect(work.x if side=="left" else work.right-w,
        max(work.y,min(tab.y+(tab.h-h)//2,work.bottom-h)),w,h)

def peek_at(tab,side,work):
    w,h=min(PEEK[0],work.w),min(PEEK[1],work.h)
    return Rect(work.x if side=="left" else work.right-w,
        max(work.y,min(tab.y+(tab.h-h)//2,work.bottom-h)),w,h)

def routes(start,end,desktop):
    if not safe(start,desktop) or not safe(end,desktop):return []
    result=[]
    for via in (Rect(end.x,start.y,start.w,start.h),Rect(start.x,end.y,start.w,start.h)):
        path=[start]
        if via!=start and via!=end:path.append(via)
        if end!=start:path.append(end)
        if len(path)>1 and all(safe(a.swept(b),desktop) for a,b in zip(path,path[1:])) and path not in result:
            result.append(path)
    return result

def plan(desktop,tab,side,rng):
    work=desktop.work; start=full_at(tab,side,work)
    if not safe(start,desktop) or not safe(peek_at(tab,side,work),desktop):return None
    choices=[]
    for x in fitting_positions(work.x,work.right-PET[0],110):
        for y in fitting_positions(work.y,work.bottom-PET[1],95):
            dest=Rect(x,y,*PET)
            if start.distance(dest)<90:continue
            choices.extend(routes(start,dest,desktop))
    return rng.choice(choices) if choices else None

def recall(desktop,tab,side):
    """Explicit user recall may cover a window (never used autonomously)."""
    work=desktop.work; start=full_at(tab,side,work)
    candidates=[Rect(x,y,*PET) for x in fitting_positions(work.x,work.right-PET[0],100)
                for y in fitting_positions(work.y,work.bottom-PET[1],100)]
    candidates=[r for r in candidates if safe(r,desktop)]
    if candidates:return min(candidates,key=lambda r:r.distance(start))
    w,h=min(PET[0],work.w),min(PET[1],work.h)
    return Rect(max(work.x,min(start.x,work.right-w)),max(work.y,min(start.y,work.bottom-h)),w,h)

def step(a,b,amount):
    # Axis-aligned route only. A swept rectangle therefore describes all
    # intermediate points, not just endpoint safety.
    def toward(x,y):return min(y,x+amount) if x<y else max(y,x-amount)
    return Rect(toward(a.x,b.x),toward(a.y,b.y),a.w,a.h)

class Motion:
    """Hidden -> peek -> stroll -> pause -> retreat -> hidden.
    Explicit interactive view and performance take priority. No autonomous
    movement while the user is active or the snapshot is uncertain.
    """
    def __init__(self,rng=None,idle_gate=12.0):
        self.rng=rng or random.Random(); self.idle_gate=idle_gate
        self.state="hidden";self.tab=None;self.side="right";self.work=None
        self.rect=None;self.deadline=0.;self.path=[];self.index=0
        self.last=0.;self.enabled=True
    def hide(self,desktop,now):
        self.tab,self.side=dock(desktop.work,desktop.obstacles,self.tab or self.rect)
        self.work=desktop.work;self.rect=self.tab;self.state="hidden";self.path=[];self.index=0
        self.deadline=now+self.rng.uniform(30,80);self.last=now
        return "tab",self.rect,self.side
    def expose(self,desktop,now):
        self.tab,self.side=dock(desktop.work,desktop.obstacles,self.tab)
        self.work=desktop.work;self.rect=recall(desktop,self.tab,self.side)
        self.state="manual";self.deadline=now+20;self.path=[];self.last=now
        return "full",self.rect,self.side
    def hold(self,now):
        if self.state=="manual":self.deadline=now+20
    def manual_at(self,rect,desktop,now):
        self.state="manual";self.work=desktop.work;self.rect=rect;self.deadline=now+20;self.path=[];self.last=now
    def tick(self,desktop,now,busy=False,interacting=False):
        if self.tab is None:return self.hide(desktop,now)
        dt=max(0,min(.25,now-self.last));self.last=now
        if self.state=="manual":
            if busy or interacting:self.hold(now);return None
            if self.work!=desktop.work or (now>=self.deadline and self.enabled):
                return self.hide(desktop,now)
            return None
        if self.state=="hidden":
            if self.work!=desktop.work or not self.tab.inside(desktop.work):
                return self.hide(desktop,now)
            if busy or interacting or not self.enabled or not desktop.known or desktop.idle<self.idle_gate or now<self.deadline:return None
            # Re-evaluate edge occupancy before every excursion.
            self.tab,self.side=dock(desktop.work,desktop.obstacles,self.tab)
            self.path=plan(desktop,self.tab,self.side,self.rng)
            if not self.path:return self.hide(desktop,now)
            self.state="peeking";self.rect=peek_at(self.tab,self.side,desktop.work)
            self.deadline=now+self.rng.uniform(.8,1.5)
            return "peek",self.rect,self.side
        if (busy or interacting or not self.enabled or not desktop.known or desktop.idle<self.idle_gate or
            self.work!=desktop.work or not safe(self.rect,desktop)):
            return self.hide(desktop,now)
        if self.state=="peeking":
            if now<self.deadline:return None
            start=self.path[0]
            if not safe(start,desktop) or not all(safe(a.swept(b),desktop) for a,b in zip(self.path,self.path[1:])):return self.hide(desktop,now)
            self.rect=start;self.state="strolling";self.index=1
            return "full",self.rect,self.side
        if self.state=="resting":
            if now<self.deadline:return None
            self.path=list(reversed(self.path));self.index=1;self.state="retreating"
        if self.state in ("strolling","retreating"):
            target=self.path[self.index]
            # Check the whole remaining axis-aligned segment before moving.
            if not safe(self.rect.swept(target),desktop):return self.hide(desktop,now)
            self.rect=step(self.rect,target,max(1,round(dt*210)))
            if self.rect==target:
                self.index+=1
                if self.index==len(self.path):
                    if self.state=="retreating":return self.hide(desktop,now)
                    self.state="resting";self.deadline=now+self.rng.uniform(1,2)
            return "full",self.rect,self.side
        return None

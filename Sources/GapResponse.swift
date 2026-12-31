import Foundation

/// Arm only after classified singing. Retain pitch decisions (no audio) long
/// enough to align them with the centre of the classifier's 720 ms window.
struct GapResponse {
    private var lastTick:Double?, lastSound:Double?, lastVoice:Double?
    private var lastSung:Double?, start:Double?
    private var music=0.0, voiced=0.0, peak=0.0, salient=0.0
    private var recent=[(time:Double,key:Int)]()
    private var phrase:Int?, stamp = -100.0
    private var tones=Set<Int>()
    private var answered=false
    private var lastStart = -100.0
    private var humming:Int?
    private var ending=false
    private var duration=1.0, amplitude=0.0

    private mutating func alignedPitch(_ t:Double) -> Int? {
        let centre=t-0.36
        let window=recent.filter{abs($0.time-centre)<=0.090}
        guard window.count>=3 else{return nil}
        let counts=Dictionary(grouping:window,by:{$0.key})
        guard let best=counts.max(by:{$0.value.count<$1.value.count}),
              best.value.count*2>window.count,
              let first=best.value.first,let last=best.value.last,last.time-first.time>=0.065 else{return nil}
        var a=best.key
        while a<55 {a+=12}
        while a>71 {a-=12}
        return a
    }
    mutating func push(_ t:Double, audible:Bool, presence:Double, pitch:Int?, accent:Double,
                       enabled:Bool=true, singing:Double?=nil) -> (key:Int?,strength:Double) {
        let none:(Int?,Double)=(nil,0)
        guard enabled,t.isFinite else {self=GapResponse();return none}
        if let prev=lastTick,t<prev || t-prev>0.45 {self=GapResponse()}
        let silentFor=t-(lastSound ?? t)
        if audible && silentFor>=1.18 {self=GapResponse()}
        let dt=min(0.08,max(0,t-(lastTick ?? t)))
        lastTick=t
        let probability=singing ?? presence
        let human=audible && (presence>=0.18 || probability>=0.18)
        recent.removeAll{t-$0.time>0.55}
        if audible {
            lastSound=t;music+=dt
            if let k=pitch,(43...82).contains(k) {recent.append((t,k))}
            if human {lastVoice=t}
            if probability>=0.18 {
                if let last=lastSung,t-last>1.1 {
                    start=nil;voiced=0;phrase=nil;peak=0;salient=0;tones.removeAll()
                }
                if start==nil {start=t}
                lastSung=t
                voiced+=dt
                peak=max(peak,probability)
                salient=max(salient,min(1,max(0,accent)))
                if let a=alignedPitch(t) {phrase=a;stamp=t;tones.insert(a)}
                if voiced>=0.58 {answered=false}
            }
        }
        // Speech and uncertain foreground voices may veto a reply. They
        // cannot supply its pitch or arm it in the absence of singing.
        if human || (ending && audible) {
            humming=nil
            return none
        }
        if let key=humming {
            let age=t-lastStart
            if age>=duration {humming=nil;return none}
            return (key,amplitude*min(1,age/0.12,(duration-age)/0.24))
        }
        guard let phrase,let lastSung,let lastVoice,let start,
              !answered,music>=3.975,voiced>=0.58,peak>=0.30,
              t-lastSung<10,lastSung-stamp<1.1 else {return none}
        let sustained=voiced>=1.975
        // Sparse evidence from a quiet mixed voice needs a wider gap.
        let gap=sustained ? 0.94:2.68
        let finished = !audible && silentFor>=1.18
        // For a short detection require melodic motion, not a single sustained tone.
        let rest = audible && t-lastVoice>=gap && (sustained || (lastSung-start>=0.55 && tones.count>=2))
        guard rest || finished else {return none}
        if t-lastStart < (finished ? 5.0:9.0) {answered=true;return none}
        humming=phrase;lastStart=t;answered=true;ending=finished
        duration=finished ? 1.16:0.86+0.15*salient
        amplitude=finished ? 0.86:0.63+0.12*salient
        return (phrase,0)
    }
}

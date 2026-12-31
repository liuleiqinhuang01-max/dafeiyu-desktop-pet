import AppKit

enum Keys {
    static let range = 36...84
    static let whites = range.filter { !black($0) }
    static let blacks = range.filter { black($0) }
    static func name(_ m:Int)->String { ["C","C♯","D","D♯","E","F","F♯","G","G♯","A","A♯","B"][m%12]+String(m/12-1) }
    static func black(_ m:Int)->Bool { [1,3,6,8,10].contains(m%12) }
    // Audience view. The performer's right hand appears on the left.
    static let scale=0.90
    static let top=389.0
    static func layoutPoint(_ point:P)->P {
        pt(point.x/scale,top+(point.y-top)/scale)
    }
    static func x(_ m:Int)->Double { layoutX(m)*scale }
    static func layoutX(_ m:Int)->Double{
        let pos=[0.0,0.4,1,1.6,2,3,3.4,4,4.5,5,5.6,6][m%12]
        return -20 * (Double(m/12*7-35)+pos)
    }
    static func target(_ m:Int)->P {pt(x(m),black(m) ? 451 : 431)}
    static func hit(_ stagePoint:P)->Int? {
        let p=layoutPoint(stagePoint)
        guard (403...489).contains(p.y),abs(p.x)<290 else{return nil}
        if p.y>=441, let k=blacks.first(where:{abs(layoutX($0)-p.x)<6.3}) {return k}
        return whites.first(where:{abs(layoutX($0)-p.x)<=10})
    }
}
struct HandPose: Equatable {
    let right:Bool
    var center:Double
    var lift:Double
    var tips:[P]
    var sign:Double {right ? -1 : 1}
    var palm:P {pt(center,FingerRig.palmY+lift)}
    init(_ r:Bool,_ center:Double,_ choice:FingerChoice?,_ n:Int?){
        right=r
        let s=r ? -1.0 : 1.0
        self.center=center
        lift=0
        let offsets=FingerRig.rest
        var active:Int?
        if let choice, let n, choice.right==r {
            active=choice.finger-1
            self.center=Keys.x(n)-s*offsets[choice.finger-1]
            lift=Keys.black(n) ? 22 : 4
        }
        tips=[]
        for i in 0..<5 {
            let xp = self.center+s*offsets[i]
            if active==i,let n {tips.append(Keys.target(n))}
            else {
                let yp = FingerRig.palmY+lift+FingerRig.restDepth[i]
                tips.append(pt(xp,yp))
            }
        }
    }
    mutating func raise(_ amount:Double) {
        lift-=amount
        for i in tips.indices { tips[i].y-=amount }
    }
    mutating func shift(_ amount:Double) {center+=amount;for i in 0..<5 {tips[i].x+=amount}}
    func towards(_ target:HandPose,_ f:Double)->HandPose {
        if f>=1 {return target}
        var h=self
        let arch = sin(.pi*f)*min(21,abs(center-target.center)*0.11+3)
        h.center=mix(center,target.center,f)
        h.lift=mix(lift,target.lift,f)-arch
        for i in 0..<5 {
            let a=tips[i],b=target.tips[i]
            h.tips[i]=pt(mix(a.x,b.x,f),mix(a.y,b.y,f)-arch)
        }
        return h
    }
}
struct Hands {
    var right=HandPose(true,-76,nil,nil)
    var left=HandPose(false,76,nil,nil)
    func towards(_ b:Hands,_ f:Double)->Hands {
        Hands(right:right.towards(b.right,f),left:left.towards(b.left,f))
    }
}
final class Stage {
    private struct HandFrame: Equatable {
        let pose: HandPose, pressed: [Int: Int], active: Int?, pick: FingerChoice?
    }
    private let keyboard = StageBitmap<KeyboardFace>()
    private let rightHand = StageBitmap<HandFrame>(), leftHand = StageBitmap<HandFrame>()

    let planner=Fingering()
    var note:Int?
    // Event intervals describe the acoustic score, not physical key contact:
    // a finger may leave a long note to move, or a wide chord may exceed reach.
    var soundingScoreKeys:Set<Int>=[]
    var scoreKeys:Set<Int> {
        guard scorePose != nil else {return []}
        return Set(rightPresses.values).union(leftPresses.values)
    }
    var scoreMouth:Double?
    var scorePose:Hands?
    var rightPresses=[Int:Int](), leftPresses=[Int:Int]()
    var scoreImpact=0.0
    var breathing: Double?
    var heartbeat = 0.0
    var rightAbove=false
    var finger:FingerChoice?
    private var start = Hands()
    private var end = Hands()
    private var changed = -10.0
    private var duration = 0.04
    private var struck = -10.0
    var status="跟弹", detail="", listening=false, busy=false, showFingers=true, meter=0.0
    var chibi=false, output=0.0
    var keysOn=true, voiceOn=true, intensity=0.0
    var closedHum=false
    var bpm:Int?
    var lastBeat = -10.0
    var forceBlink = -2.0
    var expression="neutral"
    func reset(_ now:Double){
        planner.reset()
        start=scorePose ?? hands(now);end=Hands();changed=now;duration=0.19
        scorePose=nil;scoreMouth=nil;rightPresses=[:];leftPresses=[:];scoreImpact=0;rightAbove=false
        note=nil;finger=nil;soundingScoreKeys=[];struck = -10
    }
    func hands(_ now:Double)->Hands {start.towards(end,smooth((now-changed)/duration))}
    func contact(_ now:Double)->Int? { now >= changed+duration ? note : nil }
    func play(_ value:Int?,_ now:Double, rhythmic:Bool=false) {
        guard note != value else{return}
        start=hands(now)
        if now-changed>1.25 && note==nil {planner.reset()}
        changed=now
        note=value
        if let m=value {
            let pick=planner.next(m)
            finger=pick
            if pick.right {end.right=HandPose(true,0,pick,m)}
            else {end.left=HandPose(false,0,pick,m)}
            var away=pick.right ? end.left : end.right
            let sign=away.sign
            let base=pick.right ? end.right.center : end.left.center
            away=HandPose(!pick.right,mix(away.center,sign*91,0.44),nil,nil)
            let dist=max(0,96-(away.center-base)*sign)
            away.shift(dist*sign)
            away=HandPose(!pick.right,away.center,nil,nil)
            if pick.right {end.left=away} else {end.right=away}
            let delta=abs(pick.right ? start.right.center-end.right.center : start.left.center-end.left.center)
            duration=min(0.072,0.027+delta*0.00024)
            if rhythmic { duration=min(0.022,0.012+delta*0.00007) }
            struck=now+duration
        } else {
            duration=0.06
            finger=nil
            end=Hands(right:HandPose(true,end.right.center,nil,nil),left:HandPose(false,end.left.center,nil,nil))
        }
    }
    func blinkAmount(_ now: Double) -> Double {
        let cyc=now.truncatingRemainder(dividingBy:8192).truncatingRemainder(dividingBy:5.84)
        return max(0,1-abs(cyc-2.3)*9,1-abs(cyc-5.55)*11,1-abs(now-forceBlink-0.095)*10.5)
    }
    func draw(_ p:Pen,_ now:Double) {
        let active=scorePose == nil ? contact(now) : nil
        let delta=now-struck
        let beatAge=now-lastBeat
        let pulse=bpm != nil && beatAge>=0 ? max(0,1-beatAge/0.20):0
        let strike=scorePose != nil ? scoreImpact : (delta<0 ? 0:exp(-7*delta)*cos(14*delta))
        let bounce=strike*(1 + 0.20*heartbeat) + pulse*(1.3-max(0,strike))
        let pose=scorePose ?? hands(now)
        let gaze=clamp((pose.left.center+pose.right.center)/256,-1,1)
        let t=now.truncatingRemainder(dividingBy:8192)
        let since=now-changed
        let tilt=note==nil && scorePose==nil ? clamp(1-since*1.5,0,1):1
        let look=gaze*tilt
        let blink=blinkAmount(now)
        p.bubbles(t,bounce)
        p.tail(t,bounce)
        let singing=scoreMouth ?? (voiceOn ? intensity:0)
        let open=scoreMouth ?? (closedHum ? 0 : singing*(0.65+0.21*sin(t*12)+0.14*bounce))
        let lean=pose.lean
        let closed=expression=="eyes_closed" || expression=="happy"
        let smile=expression=="happy" && scoreMouth==nil ? max(open,0.42):open
        p.group(lean,0){p.singer(t,look,closed ? 1:blink,bounce,singing,smile,chibi,breathing:breathing)}
        let far=rightAbove ? pose.left:pose.right
        let near=rightAbove ? pose.right:pose.left
        p.sleeve(far,t,lean:lean,breathing:breathing)
        p.sleeve(near,t,lean:lean,breathing:breathing)
        p.keyboard(active:active,status:status,detail:detail,listening:listening,busy:busy,level:meter,time:t,keysOn:keysOn,voiceOn:voiceOn,singing:singing,output:output,pulse:pulse,show:showFingers ? finger:nil,scoreKeys:scoreKeys,cache:keyboard,heartbeat:heartbeat)
        for h in [far,near] {
            let image = h.right ? rightHand : leftHand
            let frame = HandFrame(pose: h, pressed: h.right ? rightPresses : leftPresses,
                                  active: active, pick: finger)
            var bounds = R(x: h.palm.x - 36, y: h.palm.y - 55, width: 72, height: 75)
            for tip in h.tips {
                bounds = bounds.union(R(x: tip.x - 22, y: tip.y - 20, width: 44, height: 44))
            }
            image.draw(on: p, key: frame, in: bounds, whenStill: true) {
                $0.hand(h, active: active, pick: finger, pressed: frame.pressed)
            }
        }
        if let m=active, delta<0.36 {
            let u=delta/0.36, x=Keys.x(m)
            p.fade(1-u){p.glint(x+13+u*8,Keys.target(m).y-8-u*40,6,0xffed93)}
        }
    }
}

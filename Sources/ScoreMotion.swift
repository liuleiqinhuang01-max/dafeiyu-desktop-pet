import AppKit

/// Bind fingers to the same note IDs and sample frames consumed by Grand.
/// The planner runs before playback. Sampling a pose is independent of UI history.
struct ScoreMotion {
    typealias Strike = ScoreTimeline.Strike
    static let rate = Double(ScoreTimeline.rate)
    struct Cue {
        let begin:Int, approach:Int, contact:Int
        let pose:HandPose
        let fingers:[Int:Strike] // 1 (thumb) ... 5
        let speed:Double
        var lastOff:Int { fingers.values.map(\.off).max() ?? contact }
        var presses:[Int:Int] { fingers.mapValues(\.key) }
    }
    struct Frame {
        var pose:HandPose
        var presses=[Int:Int]()
        var airborne=1.0
    }
    struct Pair {
        var right:Frame, left:Frame
        var rightAbove:Bool
        var hands:Hands {Hands(right:right.pose,left:left.pose)}
    }
    let timeline:ScoreTimeline
    let right:[Cue], left:[Cue]
    private let initial:Hands

    // A fit moves the entire palm; it cannot scale the hand or any finger.
    private struct Fit {
        let pose:HandPose
        let fingers:[Int:Strike]
        let cost:Double
    }
    private static let combinations:[[Int]] = (1..<32).map { mask in
        (0..<5).filter { mask & (1 << $0) != 0 }
    }

    private static func fit(_ notes:[Strike], right:Bool, previous:HandPose, busy:Int)->[Fit] {
        if notes.isEmpty {return [Fit(pose:previous,fingers:[:],cost:0)]}
        let sign=right ? -1.0:1.0
        let pitches=right ? notes : Array(notes.reversed())
        let xs=pitches.map { Keys.x($0.key) }
        var options=[Fit]()
        var most=0
        // Keep alternate wrist positions for narrow chords shared by two hands.
        for count in stride(from:min(5,notes.count),through:1,by:-1) {
            for first in 0...(notes.count-count) {
                let last=first+count-1
                let span=abs(xs[last]-xs[first])
                if span>126.01 {continue}
                // The centres of two black keys can be out of reach even
                // within an octave. Move the wrist towards the keys and land
                // on their facing edges, inside both depressed key surfaces.
                let blackSpan=span>85 && Keys.black(pitches[first].key) && Keys.black(pitches[last].key)
                    && (pitches[first].hand != nil || pitches[last].hand != nil)
                let wide=span>97 || blackSpan
                func target(_ k:Int)->P {
                    var point=Keys.target(pitches[k].key)
                    if wide {
                        let sharp=Keys.black(pitches[k].key)
                        let inset=sharp ? (blackSpan && span>120 ? Keys.scale*6.18:3.8) : 6.3
                        point.y=sharp ? (blackSpan ? 444.5:448):427
                        if k==first {point.x+=sign*inset}
                        if k==last {point.x-=sign*inset}
                    }
                    return point
                }
                let black=pitches[first...last].contains { Keys.black($0.key) }
                for ids in combinations where ids.count==count {
                    var low=right ? -274.0 : -164.0, high=right ? 164.0 : 274.0
                    var preferred=0.0
                    let lift=blackSpan ? 23.0 : wide ? (black ? 16.0:12.0) : (black ? 18.0:3.0)
                    for (j,i) in ids.enumerated() {
                        let x=target(first+j).x, root=FingerRig.bases[i]
                        let length=FingerRig.lengths[i].reduce(0,+)-0.55
                        let dy=target(first+j).y-FingerRig.palmY-lift-root.y
                        let lateral=sqrt(max(0,length*length-dy*dy))
                        let lo=root.x+max(-lateral,FingerRig.lateral[i].lowerBound)
                        let hi=root.x+min(lateral,FingerRig.lateral[i].upperBound)
                        low=max(low,x-max(sign*lo,sign*hi))
                        high=min(high,x-min(sign*lo,sign*hi))
                        preferred+=x-sign*FingerRig.rest[i]
                    }
                    guard low<=high else {continue}
                    let center=clamp(preferred/Double(count),low,high)
                    var hand=HandPose(right,center,nil,nil)
                    hand.raise(-lift)
                    var fingers=[Int:Strike]()
                    var strain=0.0
                    for (j,i) in ids.enumerated() {
                        let s=pitches[first+j]
                        fingers[i+1]=s
                        hand.tips[i]=target(first+j)
                        strain+=abs((hand.tips[i].x-center)*sign-FingerRig.rest[i])
                    }
                    // Curl free fingers into the available space in anatomical order.
                    for i in 0..<5 where fingers[i+1]==nil {
                        let lower=i==0 ? -65:(hand.tips[i-1].x-center)*sign+8
                        let next=ids.first { $0>i }
                        let upper=next.map { (hand.tips[$0].x-center)*sign-Double($0-i)*8 } ?? 51
                        // Open the unused fingers a little with a wide chord, without
                        // pulling them sideways independently of the knuckles.
                        var neutral=FingerRig.rest[i]
                        if let left=ids.last(where:{$0<i}),let right=next {
                            let ratio=Double(i-left)/Double(right-left)
                            let between=(mix(hand.tips[left].x,hand.tips[right].x,ratio)-center)*sign
                            neutral+=clamp((between-neutral)*0.47,-6,6)
                        }
                        hand.tips[i].x=center+sign*clamp(neutral,lower,upper)
                        // The other fingertips curl back as the wrist reaches for a black key.
                        let clearance=min(8,max(0,lift-4)*0.50)
                        hand.tips[i].y-=min(clearance,FingerRig.restDepth[i]-FingerRig.bases[i].y-8)
                    }
                    guard FingerRig.canReach(hand) else {continue}
                    let travel=abs(center-previous.center)
                    let reach=max(0,abs(center-sign*82)-124)
                    let held=clamp(Double(busy)/rate,0,0.38)*1150
                    let fingerBias=count==1 ? [13.0,4,0,5,17][ids[0]]:0
                    let extensionCost=wide && count>=3 ? 90.0 : 0.0
                    let cost=travel*0.70+reach*0.95+strain*2.5+held+fingerBias+extensionCost
                    options.append(Fit(pose:hand,fingers:fingers,cost:cost))
                    most=count
                }
            }
            if most>0 {break}
        }
        if options.isEmpty {return [Fit(pose:previous,fingers:[:],cost:0)]}
        return options.sorted{$0.cost<$1.cost}
    }

    private static func cue(_ fit:Fit,_ previous:Cue?,_ start:HandPose,_ frame:Int)->Cue {
        let from=previous?.pose ?? start
        let travel=abs(fit.pose.center-from.center)
        // Start earlier for a jump. With less time, shorten the dwell and
        // compress the trajectory. No speed or distance limit delays contact.
        let lead=previous==nil ? 0.40:0.145
        let normal=Int(rate*min(0.54,lead+travel/720))
        let interval=frame-(previous?.contact ?? 0)
        // Reserve one display frame at the previous contact when feasible.
        let visible=min(ScoreTimeline.rate/60,interval/2)
        let dwell=previous==nil ? 0:min(Int(rate*0.066),max(visible,interval/4))
        let window=min(normal,max(1,interval-dwell))
        let onset=frame-window
        let approach=onset+window*2/3
        return Cue(begin:onset,approach:approach,contact:frame,pose:fit.pose,
                   fingers:fit.fingers,speed:Double(normal)/Double(window))
    }

    init(_ timeline:ScoreTimeline, initial:Hands=Hands()) {
        self.timeline=timeline
        self.initial=initial
        var r=[Cue](),l=[Cue]()
        let strikes=timeline.strikes
        var i=0
        while i<strikes.count {
            let t=strikes[i].contact
            var j=i+1
            while j<strikes.count && strikes[j].contact==t {j+=1}
            // Group by displayed key only after exact frame grouping. Sound
            // always retains all voices, including octave folds and unisons.
            var unique=[Int:Strike]()
            for s in strikes[i..<j] {
                // One physical key can only be struck once at this instant.
                // Prefer a specified hand over an automatic duplicate.
                if let existing=unique[s.key], existing.hand != nil || s.hand==nil {continue}
                unique[s.key]=s
            }
            let group=unique.values.sorted{$0.key<$1.key}
            let fixedRight=group.filter{$0.hand=="right"}, fixedLeft=group.filter{$0.hand=="left"}
            let automatic=group.filter{$0.hand==nil}
            let specified=group.count-automatic.count
            let r0=r.last?.pose ?? initial.right, l0=l.last?.pose ?? initial.left
            let rHeld=(r.last?.lastOff ?? 0)-t, lHeld=(l.last?.lastOff ?? 0)-t
            var best:(Fit,Fit,Double)?
            // Only split unassigned pitches by register. Explicit voices may
            // interleave or cross and must never be swapped to reduce travel.
            for split in 0...automatic.count {
                let low=Array(automatic.prefix(split)),high=Array(automatic.dropFirst(split))
                for swapped in [false,true] where !swapped || !automatic.isEmpty {
                    var rn=swapped ? low:high, ln=swapped ? high:low
                    if !fixedRight.isEmpty {rn=(rn+fixedRight).sorted{$0.key<$1.key}}
                    if !fixedLeft.isEmpty {ln=(ln+fixedLeft).sorted{$0.key<$1.key}}
                    var rs=Self.fit(rn,right:true,previous:r0,busy:rHeld)
                    var ls=Self.fit(ln,right:false,previous:l0,busy:lHeld)
                    if specified>0 {
                        // When a written shape cannot fit, retain reachable
                        // contacts instead of stretching, swapping or losing both hands.
                        if rn.count>fixedRight.count && !fixedRight.isEmpty {
                            rs+=Self.fit(fixedRight,right:true,previous:r0,busy:rHeld)
                        }
                        if ln.count>fixedLeft.count && !fixedLeft.isEmpty {
                            ls+=Self.fit(fixedLeft,right:false,previous:l0,busy:lHeld)
                        }
                        if !rn.isEmpty {rs.append(Fit(pose:r0,fingers:[:],cost:0))}
                        if !ln.isEmpty {ls.append(Fit(pose:l0,fingers:[:],cost:0))}
                    }
                    for a in rs {
                        for b in ls {
                            let ra = !a.fingers.isEmpty, la = !b.fingers.isEmpty
                            let gap=abs(a.pose.center-b.pose.center)
                            let shared=(ra || rHeld>0) && (la || lHeld>0)
                            if ra && la && gap<67 {continue}
                            if a.pose.center-b.pose.center>244 {continue}
                            let crowd=shared ? max(0,76-gap)*22:0
                            let cross=a.pose.center>b.pose.center ? 18+max(0,gap-100)*3:0
                            let misses=group.count-a.fingers.count-b.fingers.count
                            var cost=a.cost+b.cost+Double(misses)*1500+crowd+cross+(ra && la ? 8:0)
                            if specified>0 && misses>0 {
                                let played=a.fingers.values.filter{$0.hand != nil}.count
                                    + b.fingers.values.filter{$0.hand != nil}.count
                                cost+=Double(specified-played)*1500
                            }
                            if best==nil || cost<best!.2 {best=(a,b,cost)}
                        }
                    }
                }
            }
            if let (a,b,_)=best {
                if !a.fingers.isEmpty { r.append(Self.cue(a,r.last,initial.right,t)) }
                if !b.fingers.isEmpty { l.append(Self.cue(b,l.last,initial.left,t)) }
            }
            i=j
        }
        right=r; left=l
    }

    /// Independent releases. If a later attack requires the hand earlier,
    /// lift for the transfer while the scheduled voice continues ringing.
    private static func held(_ cue:Cue?,_ initial:HandPose,_ frame:Int)->Frame {
        guard let cue else {
            // Let go of a manually played note or the previous song before
            // the first approach. Keep the initial wrist position continuous.
            let rest=HandPose(initial.right,initial.center,nil,nil)
            let f=smooth(Double(frame)/(rate*0.055))
            return Frame(pose:initial.towards(rest,f),airborne:f)
        }
        var pose=cue.pose
        let relaxed=HandPose(pose.right,pose.center,nil,nil)
        var keys=[Int:Int]()
        let settle=smooth(Double(frame-cue.lastOff)/(rate*0.12))
        pose.lift=mix(pose.lift,0,settle)
        for i in 0..<5 {
            let finger=cue.fingers[i+1]
            if let s=finger, frame<s.off {keys[i+1]=s.key}
            let release=finger?.off ?? cue.lastOff
            let f=smooth(Double(frame-release)/(rate*0.12))
            let a=cue.pose.tips[i], b=relaxed.tips[i]
            // Keep lateral spacing until the whole chord is released.
            pose.tips[i]=pt(mix(a.x,b.x,settle),pose.lift+mix(a.y-cue.pose.lift,b.y,f))
        }
        return Frame(pose:pose,presses:keys,airborne:settle)
    }

    private static func sample(_ track:[Cue],_ initial:HandPose,_ t:Int)->Frame {
        var lo=0,hi=track.count
        while lo<hi {
            let mid=(lo+hi)/2
            if track[mid].contact<=t {lo=mid+1} else {hi=mid}
        }
        let previous=lo>0 ? track[lo-1]:nil
        guard lo<track.count, t>track[lo].begin else {return held(previous,initial,t)}
        let next=track[lo]
        let departure=held(previous,initial,next.begin)
        let origin=departure.pose
        let u=Double(t-next.begin)/Double(next.contact-next.begin)
        let f=smooth(u/0.91)
        // Translate the entire articulated hand. All fingertip offsets use
        // the same interpolation as the palm, preserving the reach constraints.
        var hand=origin.towards(next.pose,f)
        let arc=sin(.pi*u)
        let height=min(29,14+abs(next.pose.center-origin.center)*0.045)
        hand.raise(height*arc)
        let descent=smooth(Double(t-next.approach)/Double(next.contact-next.approach))
        for k in next.fingers.keys {
            let i=k-1
            let rest=FingerRig.palmY+hand.lift+FingerRig.restDepth[i]
            let flex=smooth(u*4)*(1-descent)
            hand.tips[i].y=mix(hand.tips[i].y,rest,flex*0.66)
        }
        let clearance=max(departure.airborne*(1-smooth(u)),smooth(arc*1.45))
        return Frame(pose:hand,airborne:clearance)
    }

    func at(_ frame:Int)->Pair {
        var r=Self.sample(right,initial.right,frame)
        var l=Self.sample(left,initial.left,frame)
        let gap=abs(r.pose.center-l.pose.center)
        // One hand passes above the other. Weight continuously from lift-off
        // to landing so a change of the last pressed finger cannot cause a pop.
        let clearance=40*smooth((86-gap)/52)
        let top=r.airborne
        let bottom=l.airborne
        let rLift=top*(1-bottom)
        let lLift=bottom
        if clearance>0 {
            r.pose.raise(clearance*rLift)
            l.pose.raise(clearance*lLift)
        }
        let above=gap<80 ? r.pose.lift<l.pose.lift : r.pose.center>l.pose.center
        return Pair(right:r,left:l,rightAbove:above)
    }
}

/// Track notated sounding intervals by note ID, separately from contact poses.
/// Skipped UI ticks never drop note-offs and never send audio commands.
/// Keyboard highlights derive from the sampled hands' actual contacts.
struct ScoreCursor {
    let motion:ScoreMotion
    private(set) var frame=0
    private var next=0
    private var held=[Int:Int]()
    private var lastHit:Int?
    init(_ motion:ScoreMotion) {self.motion=motion}

    // A quiet interval may skip a decorative frame. Always request a draw
    // for a new audio event or a changed hand, without advancing this cursor.
    func needsMotionFrame(_ sample: Int, on stage: Stage) -> Bool {
        guard sample > frame else { return false }
        let events = motion.timeline.events
        if next < events.count && events[next].frame <= sample { return true }
        let pair = motion.at(sample)
        return stage.scorePose?.right != pair.right.pose || stage.scorePose?.left != pair.left.pose
            || stage.rightAbove != pair.rightAbove
            || stage.rightPresses != pair.right.presses || stage.leftPresses != pair.left.presses
    }

    mutating func present(_ sample:Int,on stage:Stage) {
        frame=max(frame,sample)
        let events=motion.timeline.events
        while next<events.count && events[next].frame<=frame {
            let e=events[next]
            if e.on {held[e.id]=ScoreSong.displayKey(e.pitch);lastHit=e.frame}
            else {held[e.id]=nil}
            next+=1
        }
        let pair=motion.at(frame)
        stage.soundingScoreKeys=Set(held.values)
        stage.scorePose=pair.hands
        stage.rightAbove=pair.rightAbove
        stage.rightPresses=pair.right.presses
        stage.leftPresses=pair.left.presses
        let age=Double(frame-(lastHit ?? -ScoreTimeline.rate))/ScoreMotion.rate
        stage.scoreImpact=exp(-8*age)*cos(age*14)
    }
}

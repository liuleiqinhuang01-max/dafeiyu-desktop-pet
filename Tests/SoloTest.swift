import AppKit
import simd
import AVFAudio

@main enum SoloTest {
    static func check(_ pass:Bool,_ msg:@autoclosure ()->String="",line:Int=#line) {
        if !pass {print("FAIL at SoloTest.swift line",line,msg());fflush(stdout);exit(1)}
    }
    static func fixture(_ id:String, _ notes:[(Double,Int,Double)])->ScoreSong {
        ScoreSong(id:id,title:id,composer:"",source:"",edition:"",excerpt:true,
                  notes:notes.map {ScoreNote(time:$0.0,duration:$0.2,pitch:$0.1,velocity:66)})
    }
    static func still(_ motion:ScoreMotion,_ frame:Int,_ file:String,mini:Bool=false) throws {
        let stage=Stage()
        stage.chibi=mini
        stage.status=frame<ScoreTimeline.countIn ? "预备":"演奏"
        var cursor=ScoreCursor(motion)
        cursor.present(frame,on:stage)
        let ctx=CGContext(data:nil,width:720,height:540,bitsPerComponent:8,bytesPerRow:720*4,space:srgb,
                          bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.translateBy(x:360,y:540);ctx.scaleBy(x:1,y:-1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current=NSGraphicsContext(cgContext:ctx,flipped:true)
        let p=Pen(ctx)
        p.gradient(p.rect(-360,0,720,540,0),[0xf1fbff,0xc9e4fc],0,540)
        stage.draw(p,Double(frame)/ScoreMotion.rate)
        NSGraphicsContext.restoreGraphicsState()
        let data=NSBitmapImageRep(cgImage:ctx.makeImage()!).representation(using:.png,properties:[:])!
        let directory=ProcessInfo.processInfo.environment["SOLO_STILLS"] ?? "曲库开发/完整版/验证"
        try data.write(to:URL(fileURLWithPath:directory).appendingPathComponent(file+".png"))
    }

    static func main() throws {
        check(Keys.scale==0.90 && Keys.x(36)==252 && Keys.x(84) == -252 && FingerRig.scale==1.15)
        for i in 0..<5 {
            for j in FingerRig.lengths[i].indices {
                check(abs(FingerRig.lengths[i][j]/FingerRig.baseline[i][j]/FingerRig.scale-1.1)<1e-10)
            }
        }
        for m in Keys.range {check(Keys.hit(Keys.target(m))==m)}
        let scores=ScoreLibrary.load(URL(fileURLWithPath:"Assets/Scores"))
        check(scores.map(\.id)==ScoreLibrary.ids)
        let held=fixture("cross",[(0,60,1.4),(0.5,70,0.35),(1.1,50,0.3)])
        let sides=fixture("sides",[(0,67,0.35),(0,72,0.35),(0,77,0.35),(0,84,0.35),
                                   (1,36,0.35),(1,40,0.35),(1,45,0.35),(1,48,0.35)])
        let fast=fixture("leaps",[(0,36,0.07),(0.10,52,0.07),(0.20,36,0.07),(0.30,53,0.07)])
        let repeatKeys=fixture("repeats",[(0,48,0.045),(0.05,48,0.075),(0.13,48,0.115),(0.25,48,0.18)])
        let unison=fixture("unison",[(0,64,0.3),(0.005,64,0.12),(0,57,0.9)])
        let split=fixture("split",[(0,72,0.2),(0,76,0.5)])
        var candidates=scores+[sides,held,fast,repeatKeys,unison,split]
        if CommandLine.arguments.count>1 {
            check(CommandLine.arguments.count==3 && CommandLine.arguments[1]=="--piano")
            let input=try Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[2]))
            let raw=try JSONSerialization.jsonObject(with:input)
            let command=try PetCommand(name:"import_score",arguments:["score":raw])
            guard let score=command.score, score.pianoOnly else{fatalError("Requires v3 piano score")}
            candidates=[score.song("private-piano")]
        }
        let renderer=Grand(preferInstalled:false,bank:URL(fileURLWithPath:"Assets/Salamander"),allowInstalled:false)!
        var sequence=100
        for song in candidates {
            let start=Date()
            let timeline=ScoreTimeline(song)
            let motion=ScoreMotion(timeline)
            let ms=Date().timeIntervalSince(start)*1000
            let stage=Stage()
            var cursor=ScoreCursor(motion)
            var assigned=Set<Int>(), same=Set<Int>(), crossed=Set<Int>()
            var minLead=Double.infinity, maxSpeed=1.0, maxTip=0.0, maxBone=0.0, maxArm=0.0
            var maxJump=0.0, jumpAt=0, lateralError=0.0
            let groups=Set(timeline.strikes.map(\.contact)).sorted()
            check(timeline.events.first!.frame>=ScoreTimeline.countIn)
            for (track,right) in [(motion.right,true),(motion.left,false)] {
                for c in track {
                    check(c.begin>=0 && c.begin<c.approach && c.approach<c.contact)
                    minLead=min(minLead,Double(c.contact-c.begin)/44.1)
                    maxSpeed=max(maxSpeed,c.speed)
                    let at=motion.at(c.contact)
                    let hand=right ? at.right:at.left
                    let approach=motion.at(c.approach)
                    let prior=right ? approach.right:approach.left
                    let justBefore=motion.at(c.contact-1)
                    let before=right ? justBefore.right:justBefore.left
                    check(hand.presses==c.presses)
                    for (f,n) in c.fingers {
                        check(n.contact==c.contact && assigned.insert(n.id).inserted)
                        check(n.hand==nil || n.hand==(right ? "right":"left"))
                        let target=c.pose.tips[f-1]
                        check(hand.pose.tips[f-1]==target && Keys.hit(target)==n.key)
                        check(prior.pose.tips[f-1].y<target.y-3 && before.pose.tips[f-1].y<target.y)
                    }
                }
            }
            for t in groups {
                cursor.present(t,on:stage)
                let pair=motion.at(t)
                let expected=Set(timeline.strikes.filter{$0.contact<=t && $0.off>t}.map(\.key))
                check(stage.soundingScoreKeys==expected)
                check(stage.scoreKeys==Set(stage.rightPresses.values).union(stage.leftPresses.values))
                if !pair.left.presses.isEmpty && !pair.right.presses.isEmpty {
                    if pair.left.pose.center*pair.right.pose.center>0 {same.insert(t)}
                    if pair.right.pose.center>pair.left.pose.center {crossed.insert(t)}
                }
                if ["sides","cross","leaps","repeats"].contains(song.id) {
                    print("  ",song.id,t,pair.right.pose.center,pair.left.pose.center,pair.right.presses,pair.left.presses)
                }
            }
            cursor.present(timeline.end,on:stage)
            check(stage.soundingScoreKeys.isEmpty && stage.scoreKeys.isEmpty && stage.rightPresses.isEmpty && stage.leftPresses.isEmpty)
            var last=motion.at(0).hands
            for frame in stride(from:0,through:timeline.end,by:184) { // ≈240 Hz
                let pair=motion.at(frame)
                let pose=pair.hands
                for (h,prior) in [(pose.right,last.right),(pose.left,last.left)] {
                    check(FingerRig.canReach(h),"unreachable \(song.id) \(frame) \(h)")
                    let rig=ArmRig(h,lean:pose.lean,t:Double(frame)/ScoreMotion.rate)
                    maxArm=max(maxArm,hypot(rig.shoulder.x-rig.elbow.x,rig.shoulder.y-rig.elbow.y),
                               hypot(rig.elbow.x-rig.wrist.x,rig.elbow.y-rig.wrist.y))
                    for i in 0..<5 {
                        let bones=FingerRig(h,i).joints
                        for (j,len) in FingerRig.lengths[i].enumerated() {
                            maxBone=max(maxBone,abs(simd_distance(bones[j],bones[j+1])-len))
                        }
                        let tip=bones.last!
                        let axis=tip-bones[0]
                        for joint in bones.dropFirst().dropLast() {
                            let v=joint-bones[0]
                            let side=abs(v.x*axis.y-v.y*axis.x)/hypot(axis.x,axis.y)
                            lateralError=max(lateralError,side)
                        }
                        let loc=h.tips[i]
                        check(abs(loc.x)<351 && loc.y<490 && tip.x.isFinite && tip.y.isFinite)
                        maxTip=max(maxTip,hypot(tip.x-loc.x,tip.y-loc.y))
                        let jump=hypot(loc.x-prior.tips[i].x,loc.y-prior.tips[i].y)
                        if jump>maxJump {maxJump=jump;jumpAt=frame}
                    }
                }
                last=pose
            }
            check(lateralError<0.00001 && maxBone<0.00001 && maxTip<0.00001 && maxArm<=119.001,"arm \(maxArm) tip \(maxTip) side \(lateralError)")
            print(String(format:"%@ %d/%d, same=%d crossed=%d plan=%.1fms minLead=%.1fms speed=%.2fx boneError=%.2g tipError=%.2g side=%.2g arm=%.2f maxStep=%.1f at %d",
                         song.id,assigned.count,song.notes.count,same.count,crossed.count,ms,minLead,maxSpeed,maxBone,maxTip,lateralError,maxArm,maxJump,jumpAt))
            fflush(stdout)
            if song.id=="sides" {
                check(same.count==2 && assigned.count==8)
                try still(motion,groups[0],"high")
                try still(motion,groups[1],"low",mini:true)
            }
            if song.id=="cross" {
                check(!crossed.isEmpty)
                let between=(groups[0]...groups[1]).min { a,b in
                    let p=motion.at(a), q=motion.at(b)
                    return abs(p.left.pose.center-p.right.pose.center)<abs(q.left.pose.center-q.right.pose.center)
                }!
                let pair=motion.at(between)
                check(abs(pair.right.pose.lift-pair.left.pose.lift)>45)
                try still(motion,between,"over")
                try still(motion,groups[1],"cross") }
            if song.id=="canon" {
                check(!song.excerpt && song.duration>240 && song.duration<242)
                check(song.notes.count>1900 && groups.count>850)
                // Compare adaptive drawing against a 60 Hz reference through
                // the entire piece, including releases between repeated notes.
                var adaptive=ScoreCursor(motion), reference=ScoreCursor(motion)
                let held=Stage(), full=Stage()
                var skipped=0, ticks=0, event=0
                let step=ScoreTimeline.rate/60
                for t in stride(from:0,through:timeline.end,by:step) {
                    ticks+=1
                    reference.present(t,on:full)
                    let nextEvent=event<timeline.events.count && timeline.events[event].frame<=t
                    let before=adaptive.frame
                    let changed=adaptive.needsMotionFrame(t,on:held)
                    check(before==adaptive.frame && (!nextEvent || changed))
                    while event<timeline.events.count && timeline.events[event].frame<=t {event+=1}
                    if t==0 || t-before>=3*step || changed {adaptive.present(t,on:held)}
                    else {skipped+=1}
                    check(held.scorePose?.left==full.scorePose?.left && held.scorePose?.right==full.scorePose?.right)
                    check(held.scoreKeys==full.scoreKeys && held.soundingScoreKeys==full.soundingScoreKeys && held.rightAbove==full.rightAbove)
                    check(held.leftPresses==full.leftPresses && held.rightPresses==full.rightPresses)
                }
                check(skipped>0)
                print("PASS adaptive refresh: \(skipped)/\(ticks) static frames skipped, all hand poses and key events match")
                let byContact=Dictionary(grouping:timeline.strikes,by:{$0.contact})
                check(byContact.values.allSatisfy{$0.contains{assigned.contains($0.id)}})
                // Sample independent display phases, then deliberately skip over multiple attacks.
                for offset in stride(from:0,to:735,by:49) {
                    var screen=ScoreCursor(motion)
                    for t in groups {
                        let sample=((t+734-offset)/735)*735+offset
                        screen.present(sample,on:stage)
                        let sounding=Set(timeline.strikes.filter{$0.contact<=sample && sample<$0.off}.map(\.key))
                        let observed=Set(stage.rightPresses.values).union(stage.leftPresses.values)
                        let planned=Set(byContact[t]!.filter{assigned.contains($0.id)}.map(\.key))
                        check(sounding==stage.soundingScoreKeys && stage.scoreKeys==observed && planned.isSubset(of:observed) && observed.isSubset(of:sounding) && !planned.isEmpty,"contact \(t), sample \(sample), \(planned) → \(observed)")
                        check(sample-t<735)
                    }
                }
                var delayed=ScoreCursor(motion)
                for t in stride(from:0,through:timeline.end,by:81113) {
                    delayed.present(t,on:stage)
                    let expected=Set(timeline.strikes.filter{$0.contact<=t && t<$0.off}.map(\.key))
                    check(stage.soundingScoreKeys==expected)
                    check(stage.scoreKeys==Set(stage.rightPresses.values).union(stage.leftPresses.values))
                }
                delayed.present(timeline.end,on:stage)
                check(stage.soundingScoreKeys.isEmpty && stage.scoreKeys.isEmpty)
                try still(motion,groups[0]-3500,"prepare")
                try still(motion,groups[0],"first")
                try still(motion,groups[16],"duet")
                try still(motion,groups.last!,"final",mini:true)
            }
            if song.id=="repeats" || song.id=="leaps" {
                check(assigned.count==song.notes.count && maxSpeed>1)
            }
            if song.id=="split" {
                var c=ScoreCursor(motion)
                c.present(groups[0]+13230,on:stage)
                check(Set(stage.rightPresses.values).union(stage.leftPresses.values)==[76])
            }
            if song.id=="unison" {check(groups.count==2 && timeline.events.count==6)}
            // Compare a fixed buffer with nonuniform buffer sizes, with zero UI callbacks.
            let regular=renderer.testScore(song,serial:sequence)
            let variable=renderer.testScore(song,blocks:[17,128,513,31,2048,255],serial:sequence+1)
            check(regular==variable)
            sequence+=2
        }
        let stamp=Grand.Position(ticket:3,start:44100,count:512,host:mach_absolute_time(),timed:true)
        check(stamp.presented(2,now:stamp.host,latency:0)==nil)
        check(stamp.presented(3,now:stamp.host,latency:0.02)==44100)
        print("PASS contact, releases, acoustic event identity, silent count-in, variable buffers and stale ticket")
    }
}

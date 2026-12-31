import AppKit
import simd

/// Offline-only. No audio device, pet process or window is opened.
@main enum PianoMotion {
    static func note(_ time:Double, _ pitch:Int, _ hand:String?, _ length:Double=0.16)->ScoreNote {
        ScoreNote(time:time,duration:length,pitch:pitch,velocity:72,hand:hand)
    }
    static func song(_ notes:[ScoreNote], _ end:Double? = nil)->ScoreSong {
        ScoreSong(id:"motion",title:"",composer:"",source:"",edition:"",excerpt:true,
                  notes:notes,minimumDuration:end)
    }
    static func check(_ ok:Bool,_ detail:String="",line:Int=#line) {
        guard ok else {print("FAIL PianoMotion line",line,detail); exit(1)}
    }
    static func main() throws {
        let scores=ScoreLibrary.load(URL(fileURLWithPath:"Assets/Scores"))
        check(scores.count==22 && scores.allSatisfy {
            $0.minimumDuration==nil && $0.notes.allSatisfy{$0.hand==nil}
        })
        let json=#"{"id":"","title":"","composer":"","source":"","edition":"","excerpt":true,"notes":[{"time":0,"duration":0.1,"pitch":70,"velocity":72,"hand":"left"}],"minimumDuration":1}"#
        let decoded=try JSONDecoder().decode(ScoreSong.self,from:Data(json.utf8))
        check(decoded.valid && decoded.duration==1)
        check(ScoreMotion(ScoreTimeline(decoded)).left.first?.fingers.values.first?.hand=="left")
        check(!song([note(0,60,"unknown")]).valid)
        check(!song([note(0,60,nil)],-1).valid)
        check(!song([note(0,60,nil)],1801).valid)
        let short=song([note(0,60,nil,1)],0.5)
        check(short.duration==1 && ScoreTimeline(short).end==ScoreTimeline.countIn+44100+33075)

        let l="left", r="right"
        let notes=[note(0,48,l,0.94),note(0,52,l,0.34),note(0,55,l,0.75),
                   note(0,60,r),note(0,64,r),note(0,67,r),
                   note(0.5,65,r),note(0.6,69,r),note(0.7,72,r),
                   note(1.3,54,r),note(1.3,67,l), // crossed hands
                   note(1.8,62,l),note(1.8,72,r), // both in the treble
                   note(2.4,21,l),note(2.4,108,r)] // full acoustic range
        let piece=song(notes,3.5)
        let timeline=ScoreTimeline(piece), start=ScoreTimeline.countIn
        check(piece.valid && piece.duration==3.5 && timeline.end==start+154350+33075)
        check(timeline.events.count==notes.count*2)
        let motion=ScoreMotion(timeline)
        var assigned=Set<Int>()
        for (track,hand) in [(motion.left,l),(motion.right,r)] {
            for cue in track {
                check(cue.begin<cue.approach && cue.approach<cue.contact)
                let contact=motion.at(cue.contact)
                let actual=hand==l ? contact.left:contact.right
                for (finger,s) in cue.fingers {
                    check(assigned.insert(s.id).inserted && s.hand==hand && notes[s.id].hand==hand)
                    check(actual.presses[finger]==s.key && Keys.hit(actual.pose.tips[finger-1])==s.key)
                    check(s.contact==cue.contact && s.pitch==notes[s.id].pitch)
                }
            }
        }
        check(assigned.count==notes.count,"missing IDs \(Set(notes.indices).subtracting(assigned))")
        check(motion.right.contains{$0.speed>1})
        let stage=Stage()
        var cursor=ScoreCursor(motion)
        cursor.present(start,on:stage)
        check(Set(stage.leftPresses.values)==[48,52,55] && Set(stage.rightPresses.values)==[60,64,67])
        cursor.present(start+22050,on:stage)
        check(Set(stage.leftPresses.values)==[48,55] && Set(stage.rightPresses.values)==[65])
        cursor.present(start+57330,on:stage)
        check(Set(stage.leftPresses.values)==[67] && Set(stage.rightPresses.values)==[54])
        cursor.present(start+105840,on:stage)
        check(stage.scoreKeys==[45,84] && timeline.strikes.suffix(2).map(\.pitch)==[21,108])
        cursor.present(start+132300,on:stage)
        check(stage.scoreKeys.isEmpty && stage.leftPresses.isEmpty && stage.rightPresses.isEmpty)
        for frame in stride(from:0,through:timeline.end,by:184) {
            let pair=motion.at(frame).hands
            for pose in [pair.left,pair.right] {
                check(FingerRig.canReach(pose),"unreachable at \(frame)")
                let arm=ArmRig(pose,lean:pair.lean,t:Double(frame)/ScoreMotion.rate)
                check(hypot(arm.wrist.x-arm.elbow.x,arm.wrist.y-arm.elbow.y)<=119.001)
                check(hypot(arm.shoulder.x-arm.elbow.x,arm.shoulder.y-arm.elbow.y)<=119.001)
                for i in 0..<5 {
                    let joints=FingerRig(pose,i).joints
                    for (j,length) in FingerRig.lengths[i].enumerated() {
                        check(abs(simd_distance(joints[j],joints[j+1])-length)<0.00001)
                    }
                }
            }
        }
        let mixed=ScoreMotion(ScoreTimeline(song([note(0,65,nil),note(0,65,l),note(0,49,nil)])))
        check(mixed.timeline.events.count==6)
        check(Set(mixed.at(start).left.presses.values)==[65])
        check(Set(mixed.at(start).right.presses.values)==[49])
        let wide=ScoreMotion(ScoreTimeline(song([note(0,36,l),note(0,60,l),note(0,77,r)])))
        check(wide.timeline.strikes.count==3 && wide.at(start).left.presses.count==1)
        check(Set(wide.at(start).right.presses.values)==[77])
        for hand in [l,r] {
            for keys in [[49,58],[51,63],[61,73],[66,78]] {
                let m=ScoreMotion(ScoreTimeline(song(keys.map{note(0,$0,hand)})))
                let at=m.at(start)
                let played=hand==l ? at.left:at.right
                check(Set(played.presses.values)==Set(keys) && FingerRig.canReach(played.pose))
                for (i,key) in played.presses {check(Keys.hit(played.pose.tips[i-1])==key)}
            }
        }
        print("PASS written wide black-key intervals in either hand")
        print("PASS 22 legacy scores, \(assigned.count)/\(notes.count) contacts, independent releases, rests, overlap, crossing, full piano range, fixed bones")
    }
}

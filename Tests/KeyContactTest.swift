import AppKit

@main enum KeyContactTest {
    static func check(_ ok:Bool,_ message:String) {
        if !ok { print("FAIL:",message);exit(1) }
    }
    static func song(_ notes:[ScoreNote])->ScoreSong {
        ScoreSong(id:"contact-test",title:"Contact test",composer:"",source:"",edition:"",excerpt:true,notes:notes)
    }
    static func note(_ time:Double,_ duration:Double,_ pitch:Int,_ hand:String="right")->ScoreNote {
        ScoreNote(time:time,duration:duration,pitch:pitch,velocity:65,hand:hand)
    }
    static func keys(_ stage:Stage)->Set<Int> {
        Set(stage.rightPresses.values).union(stage.leftPresses.values)
    }
    static func verify(_ stage:Stage,_ timeline:ScoreTimeline,_ sample:Int) {
        let sounding=Set(timeline.strikes.filter{$0.contact<=sample && $0.off>sample}.map(\.key))
        check(stage.soundingScoreKeys==sounding,"acoustic event intervals preserved at \(sample)")
        check(stage.scoreKeys==keys(stage),"keyboard reflects only current fingertip contact at \(sample)")
        check(keys(stage).isSubset(of:sounding),"contacts must be valid current notes")
        if let pair=stage.scorePose {
            for (pose,presses) in [(pair.right,stage.rightPresses),(pair.left,stage.leftPresses)] {
                for (finger,key) in presses {
                    check(Keys.hit(pose.tips[finger-1])==key,"finger actually reaches displayed key")
                }
            }
        }
    }
    static func keyPixel(_ stage:Stage,_ key:Int,_ time:Double)->[Double] {
        // Sample low on the key face, away from the fingertip, using the real
        // Stage.draw and its persistent cached keyboard bitmap.
        let ctx=CGContext(data:nil,width:720,height:540,bitsPerComponent:8,bytesPerRow:720*4,
                          space:srgb,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.translateBy(x:360,y:540);ctx.scaleBy(x:1,y:-1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current=NSGraphicsContext(cgContext:ctx,flipped:true)
        stage.draw(Pen(ctx),time)
        NSGraphicsContext.restoreGraphicsState()
        let image=NSBitmapImageRep(cgImage:ctx.makeImage()!)
        let color=image.colorAt(x:Int(Keys.x(key)+360),y:Int(Keys.top+(478-Keys.top)*Keys.scale))!.usingColorSpace(.deviceRGB)!
        return [color.redComponent,color.greenComponent,color.blueComponent]
    }
    static func main() {
        // Long first note continues sounding while the same hand lifts to a
        // different key. The old key must release visually before note-off.
        let timeline=ScoreTimeline(song([note(0,1.5,60),note(0.8,0.2,77)]))
        let motion=ScoreMotion(timeline)
        check(motion.right.count==2,"two same-hand contacts needed")
        let next=motion.right[1]
        let sample=(next.begin+next.contact)/2
        let stage=Stage();var cursor=ScoreCursor(motion)
        cursor.present(0,on:stage)
        let idle=keyPixel(stage,60,0)
        cursor.present(motion.right[0].contact,on:stage)
        check(stage.scoreKeys==[60],"first attack visibly contacted")
        let down=keyPixel(stage,60,0.6)
        check(zip(idle,down).map{abs($0.0-$0.1)}.reduce(0,+)>0.15,"rendered key face changes on contact")
        check(cursor.needsMotionFrame(sample,on:stage),"lifting hand redraws without audio event")
        cursor.present(sample,on:stage)
        check(stage.soundingScoreKeys==[60] && keys(stage).isEmpty && stage.scoreKeys.isEmpty,
              "hand in pre-attack flight, no stale or predicted light")
        verify(stage,timeline,sample)
        let released=keyPixel(stage,60,Double(sample)/ScoreMotion.rate)
        check(zip(idle,released).map{abs($0.0-$0.1)}.reduce(0,+)<0.04,
              "cached key face returns to untouched color while note still sounds: idle=\(idle), released=\(released)")
        cursor.present(next.contact,on:stage)
        check(stage.scoreKeys==[77] && stage.soundingScoreKeys==[60,77],"old audio note preserved without light")
        verify(stage,timeline,next.contact)
        cursor.present(timeline.end,on:stage);verify(stage,timeline,timeline.end)
        check(stage.scoreKeys.isEmpty,"natural completion releases every visual key")
        print("PASS transfer, early release, pre-motion, final silence")

        // Seven explicitly right-hand notes cannot all be struck by five fingers.
        let wide=ScoreTimeline(song([36,44,52,60,68,76,84].map{note(0,0.9,$0)}))
        let wideMotion=ScoreMotion(wide)
        var c=ScoreCursor(wideMotion);c.present(ScoreTimeline.countIn,on:stage)
        verify(stage,wide,ScoreTimeline.countIn)
        check(stage.soundingScoreKeys.count==7 && (1...5).contains(stage.scoreKeys.count),
              "unreachable notes remain musical events, not unpressed visual keys")
        print("PASS oversized chord preserves all audio events, visual keys=\(stage.scoreKeys.sorted())")

        // Folded octaves are one physical key, but two distinct event IDs.
        let folded=ScoreTimeline(song([note(0,0.2,24,"left"),note(0,0.9,36,"left")]))
        var fold=ScoreCursor(ScoreMotion(folded))
        fold.present(ScoreTimeline.countIn,on:stage)
        check(stage.scoreKeys==[36] && folded.strikes.count==2,"two events, one contact")
        let foldedRelease=folded.strikes[0].off+1
        fold.present(foldedRelease,on:stage)
        verify(stage,folded,foldedRelease)
        check(stage.soundingScoreKeys==[36] && stage.scoreKeys.isEmpty,"released unison does not inherit another sounding ID's light")
        print("PASS octave-fold overlap keeps interval identity and separates contact")

        // Skipped/occluded frames and rapid switch/reset never inherit old state.
        for t in [0,motion.right[0].contact,sample,next.contact,next.contact+8821,timeline.end] {
            var jump=ScoreCursor(motion)
            jump.present(t,on:stage);verify(stage,timeline,t)
            stage.reset(Double(t)/ScoreMotion.rate)
            check(stage.scoreKeys.isEmpty && stage.soundingScoreKeys.isEmpty && keys(stage).isEmpty && stage.contact(100)==nil,
                  "reset immediately clears visual and score state")
        }
        var fresh=ScoreCursor(wideMotion);fresh.present(0,on:stage)
        check(stage.scoreKeys.isEmpty && stage.soundingScoreKeys.isEmpty && keys(stage).isEmpty,
              "new-song count-in starts without retained key")
        fresh.present(ScoreTimeline.countIn,on:stage);stage.reset(1)
        stage.play(60,2);check(stage.contact(2)==nil,"manual/follow hand still approaching")
        check(stage.contact(2.08)==60 && stage.scoreKeys.isEmpty,"manual/follow contact belongs to its own visual path")
        stage.play(62,2.10);check(stage.contact(2.10)==nil,"glissando releases preceding contact during movement")
        check(stage.contact(2.18)==62,"glissando lands on requested key")
        stage.play(nil,2.2);check(stage.contact(2.2)==nil && stage.scoreKeys.isEmpty,"manual release")
        stage.play(64,2.3,rhythmic:true);check(stage.contact(2.3)==nil && stage.contact(2.33)==64,"automatic follow lands before light")
        stage.reset(3);check(stage.contact(3.2)==nil,"stop clears live contact")
        print("PASS skip, reset, new score, manual glissando and follow contact")
    }
}

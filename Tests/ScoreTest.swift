import Foundation
@main enum ScoreTest {
    static func main(){
        let folder=URL(fileURLWithPath:CommandLine.arguments[1])
        let bank=URL(fileURLWithPath:CommandLine.arguments[2])
        let songs=ScoreLibrary.load(folder)
        precondition(songs.map(\.id)==ScoreLibrary.ids && Set(ScoreLibrary.ids).count==songs.count)
        precondition(songs.count==30 && songs.allSatisfy{!$0.excerpt && !$0.edition.isEmpty && !$0.source.isEmpty})
        // A quiet held note must survive a 31-key chord change. Keep the
        // comparison window well past the short release of all other keys.
        let held=ScoreNote(time:0,duration:1.5,pitch:48,velocity:20)
        let chords=[0.0,0.15].flatMap { time in
            (51...81).map { ScoreNote(time:time,duration:0.15,pitch:$0,velocity:110) }
        }
        let piano=Grand(preferInstalled:false,bank:bank,allowInstalled:false)!
        func tailEnergy(_ notes:[ScoreNote],_ serial:Int)->Double {
            let song=ScoreSong(id:"limit",title:"",composer:"",source:"",edition:"",excerpt:true,notes:notes)
            var frame=0, energy=0.0
            _=piano.testScore(song,serial:serial){l,r in
                for i in l.indices {
                    if (ScoreTimeline.rate*17/10..<ScoreTimeline.rate*2).contains(frame) {
                        energy+=Double(l[i]*l[i]+r[i]*r[i])
                    }
                    frame+=1
                }
            }
            return energy
        }
        let reference=tailEnergy([held],1), dense=tailEnergy([held]+chords,2)
        precondition(reference>0 && abs(dense/reference-1)<0.002)
        print("PASS quiet held note retained through two 32-voice chords")
        for song in songs {
            precondition(song.events.count==song.notes.count*2)
            let g=Grand(preferInstalled:false,bank:bank,allowInstalled:false)!
            var stereo=[Float]()
            let export=song.id=="canon" && CommandLine.arguments.count==4
            if export {stereo.reserveCapacity(2*ScoreTimeline(song).end)}
            let result=g.testScore(song) { left,right in
                guard export else{return}
                for i in left.indices {
                    stereo.append(left[i]*0.92)
                    stereo.append(right[i]*0.92)
                }
            }
            if export {
                precondition(stereo.count==2*result.2 && stereo.allSatisfy{$0.isFinite && abs($0)<=1})
                try! stereo.withUnsafeBytes { try Data($0).write(to:URL(fileURLWithPath:CommandLine.arguments[3]),options:.atomic) }
            }
            precondition(result.0>0.001 && result.1>0.005 && result.1<=1)
            print("\(song.id) \(song.notes.count) notes \(String(format:"%.2f",song.duration))s RMS=\(String(format:"%.5f",result.0)) peak=\(String(format:"%.4f",result.1)) frames=\(result.2)", terminator:"\n")
            fflush(stdout)
        }
    }
}

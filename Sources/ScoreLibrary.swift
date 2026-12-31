import Foundation

struct ScoreNote: Decodable, Sendable {
    let time:Double, duration:Double, pitch:Int, velocity:Int
    /// Performer's hand. Legacy and unassigned notes use automatic fingering.
    let hand:String?
    init(time:Double, duration:Double, pitch:Int, velocity:Int, hand:String? = nil) {
        self.time=time; self.duration=duration; self.pitch=pitch; self.velocity=velocity
        self.hand=hand
    }
}
struct ScoreEvent: Sendable, Equatable {
    let frame:Int, id:Int, pitch:Int, velocity:Int, on:Bool
}

/// The only seconds -> sample conversion. Unisons and overlapping releases retain
/// their identities. The renderer and the motion planner consume the same contacts.
struct ScoreTimeline: Sendable {
    static let rate = 44_100
    static let countIn = rate * 3 / 5
    struct Strike: Sendable {
        let id:Int, pitch:Int, velocity:Int, contact:Int, off:Int
        private(set) var hand:String? = nil
        var key:Int { ScoreSong.displayKey(pitch) }
    }
    let strikes:[Strike]
    let events:[ScoreEvent]
    let end:Int
    init(_ song:ScoreSong) {
        let attacks = song.notes.enumerated().map { id,n -> Strike in
            let start = Self.countIn + Int((n.time * Double(Self.rate)).rounded())
            let stop = Self.countIn + Int(((n.time+n.duration) * Double(Self.rate)).rounded())
            return Strike(id:id, pitch:n.pitch, velocity:n.velocity, contact:start, off:max(start+1,stop), hand:n.hand)
        }
        strikes = attacks.sorted { ($0.contact,$0.pitch,$0.id) < ($1.contact,$1.pitch,$1.id) }
        var result = [ScoreEvent]()
        result.reserveCapacity(attacks.count * 2)
        for s in strikes {
            result.append(ScoreEvent(frame:s.contact,id:s.id,pitch:s.pitch,velocity:s.velocity,on:true))
            result.append(ScoreEvent(frame:s.off,id:s.id,pitch:s.pitch,velocity:s.velocity,on:false))
        }
        result.sort { a,b in
            if a.frame != b.frame {return a.frame < b.frame}
            if a.on != b.on {return !a.on}
            return a.id < b.id
        }
        events=result
        let notatedEnd=song.minimumDuration.map {Self.countIn + Int(($0 * Double(Self.rate)).rounded())}
        end=max(events.last?.frame ?? 0, notatedEnd ?? 0) + Self.rate * 3 / 4
    }
}

struct ScoreSong: Decodable, Sendable {
    let id:String,title:String,composer:String,source:String,edition:String
    let excerpt:Bool
    let notes:[ScoreNote]
    /// Notated end in seconds, including trailing rests but excluding count-in and release.
    let minimumDuration:Double?
    init(id:String, title:String, composer:String, source:String, edition:String, excerpt:Bool,
         notes:[ScoreNote], minimumDuration:Double? = nil) {
        self.id=id; self.title=title; self.composer=composer; self.source=source
        self.edition=edition; self.excerpt=excerpt; self.notes=notes
        self.minimumDuration=minimumDuration
    }
    var duration:Double {max(minimumDuration ?? 0, notes.map{$0.time+$0.duration}.max() ?? 0)}
    var menuTitle:String {
        let seconds=Int(duration.rounded())
        return title+" · "+composer+"    "+String(format:"%d:%02d",seconds/60,seconds%60)
    }
    var events:[ScoreEvent] { ScoreTimeline(self).events }
    var valid:Bool {
        !notes.isEmpty && notes.count<=30000 && (0...1800).contains(minimumDuration ?? 0) && duration<=1800 &&
        notes.allSatisfy {
            $0.time.isFinite && $0.duration.isFinite && $0.time>=0 && $0.duration>0 &&
            (21...108).contains($0.pitch) && (1...127).contains($0.velocity) &&
            ($0.hand==nil || $0.hand=="left" || $0.hand=="right")
        }
    }
    static func displayKey(_ note:Int)->Int {
        var key=note
        while key<36 {key+=12}
        while key>84 {key-=12}
        return key
    }
}
enum ScoreLibrary {
    // First group stays one click away. Lookup never relies on an item's index
    // or on a particular number of files being present in the bundle.
    static let groups:[(name:String,ids:[String])]=[
        ("",["canon","elise","clair"]),
        ("巴洛克与古典",["bach847","bach848","bach849","bach850","bach854","bach855","handel585","mozart2","woo55","pathetique2"]),
        ("舒曼与舒伯特",["reverie","foreign","kinderszenen5","moment3","impromptu3","impromptu2"]),
        ("肖邦与勃拉姆斯",["chopin284","waterfall","blackkeys","revolution","brahms10"]),
        ("印象派与北欧",["arabesque1","ases"]),
        ("拉格泰姆",["entertainer","maple","pineapple","searchlight"])
    ]
    static let ids=groups.flatMap{$0.ids}
    static func load(_ folder:URL?=Bundle.main.resourceURL?.appendingPathComponent("Scores"))->[ScoreSong] {
        guard let folder else{return []}
        return ids.compactMap { id in
            guard let d=try? Data(contentsOf:folder.appendingPathComponent(id+".json")),
                  let song=try? JSONDecoder().decode(ScoreSong.self,from:d), song.id==id,song.valid else{return nil}
            return song
        }
    }
}

import Foundation

// Parser-only checks with invented test data. No app, model, or sound device.
@main enum ScoreFormat {
    static func main() throws {
        func note(_ pitch: Int, _ ticks: Int, _ lyric: String, _ breath: Bool = false) -> PetJSON {
            ["midi": pitch, "ticks": ticks, "lyric": lyric, "breath": breath]
        }
        let rest: PetJSON = ["midi": 0, "ticks": 24]
        let a = note(48, 12, "甲")
        let b = note(79, 12, "乙")
        let tied = note(79, 6, "")
        let turn = note(56, 18, "", true)
        let hash = String(repeating: "f0", count: 32)
        let input: PetJSON = [
            "version": 1, "source_sha256": hash, "meter": "2/4", "bpm": 97, "key": "F#m",
            "bars": [[rest, a, b], [tied, turn, rest], [a, a]]
        ]
        func changed(_ args: PetJSON) -> PetJSON { input.merging(args) { _, value in value } }
        func parsed(_ obj: PetJSON) throws -> PetScore {
            let bytes = try JSONSerialization.data(withJSONObject: obj)
            return try PetScore(JSONSerialization.jsonObject(with: bytes) as! PetJSON)
        }
        var rejected = 0
        func reject(_ obj: PetJSON, at bar: Int? = nil, line: Int = #line) {
            do {
                _ = try PetScore(obj)
                fatalError("Expected validation failure at line \(line)")
            } catch {
                let text = error.localizedDescription
                precondition(!text.isEmpty && !text.contains("甲") && !text.contains("乙") && !text.contains(hash))
                if let bar { precondition(text.contains("第\(bar)小节"), "Unexpected diagnostic at line \(line)") }
                rejected += 1
            }
        }
        precondition(JSONSerialization.isValidJSONObject(PetScore.schema))
        let score = try parsed(input)
        let song = score.song("fixture")
        let timeline = ScoreTimeline(song)
        precondition(score.bars == 3 && score.notes == 5 && song.valid && song.excerpt)
        precondition(song.id == "fixture" && song.source == hash)
        precondition(timeline.strikes.map(\.pitch) == [48, 79, 56, 48, 48])
        let words = score.vocalPlan["syllables"] as! [PetJSON]
        precondition(score.vocalPlan["rate"] as? Int == 44_100 && score.vocalPlan["end"] as? Int == timeline.end)
        precondition(words.map { $0["lyric"] as! String } == ["甲", "乙", "甲", "甲"])
        precondition(words.map { $0["breath"] as! Bool } == [false, true, false, false])
        let groups = words.map { $0["notes"] as! [[String: Int]] }
        precondition(groups.map(\.count) == [1, 2, 1, 1])
        for (entry, strike) in zip(groups.flatMap({ $0 }), timeline.strikes) {
            precondition(entry == ["on": strike.contact, "off": strike.off, "midi": strike.pitch])
        }
        func contact(_ tick: Int) -> Int {
            ScoreTimeline.countIn + Int((Double(tick * 44_100 * 60) / (24 * 97)).rounded())
        }
        precondition(timeline.strikes.map(\.contact) == [24, 36, 54, 96, 108].map(contact))
        precondition(timeline.strikes.map(\.off) == [36, 54, 72, 108, 120].map(contact))
        print("PASS pickup, cross-bar tie, melisma, repeated pitch, breath and frame-exact vocal alignment")

        let one = note(61, 24, "甲")
        let bar = [one, one]
        let limit = try parsed(changed(["bpm": 80, "bars": Array(repeating: bar, count: 16)]))
        precondition(limit.notes == 32 && limit.song("max").duration == 24)
        let triplet = [note(60, 8, "甲"), note(61, 8, ""), note(62, 8, "")]
        let triple = try parsed(changed(["meter": "3/4", "bars": [triplet + triplet + triplet, bar]]))
        precondition(triple.notes == 11)
        let whole = try parsed(changed(["meter": "4/4", "bars": [[note(54, 96, "甲")]]]))
        precondition(whole.notes == 1)
        let many = [note(65, 4, "乙")] + Array(repeating: note(65, 4, ""), count: 11)
        let full = try parsed(changed(["bars": Array(repeating: many, count: 8)]))
        precondition(full.notes == 8)
        print("PASS 2/4, 3/4, 4/4, partial final bar, exact 32 syllable / 16 bar / 24 s and 96 event limits")

        for wrong: Any in [true, 1.0, "1", 3, NSNull()] { reject(changed(["version": wrong])) }
        for wrong: Any in [39, 201, false, 90.0, 90.5, "120", NSNull()] { reject(changed(["bpm": wrong])) }
        for wrong in ["", "Z", "A\n", "G♭", "CD", "b"] { reject(changed(["key": wrong])) }
        for wrong in [hash.uppercased(), "bad", hash + "1"] { reject(changed(["source_sha256": wrong])) }
        reject(changed(["source_sha256": NSNull()]))
        reject(changed(["meter": "5/8"]))
        reject(changed(["title": "x\ny"]))
        reject(changed(["title": String(repeating: "a", count: 65)]))
        reject(changed(["unknown": false]))
        reject(changed(["bars": []]))
        reject(changed(["bars": [[rest, rest]]]))
        reject(changed(["bars": [bar, [one], bar]]), at: 2)
        reject(changed(["bars": [bar, bar + [one]]]), at: 2)
        reject(changed(["bars": Array(repeating: bar, count: 17)]))
        reject(changed(["bars": Array(repeating: bar, count: 16), "bpm": 79]), at: 16)
        reject(changed(["bars": Array(repeating: many, count: 9)]), at: 9)
        reject(changed(["bars": Array(repeating: [a, a, a, a], count: 9)]), at: 9)
        for bad in [note(47, 12, "甲"), note(80, 12, "甲"), note(50, 3, "甲"), note(0, 12, "甲"),
                    note(50, 12, "甲乙"), note(50, 12, "a"), note(50, 12, " "), tied] {
            reject(changed(["bars": [[bad]]]), at: 1)
        }
        reject(changed(["bars": [[a, rest, tied]]]), at: 1)
        reject(changed(["bars": [[note(48, 12, "甲", true), tied]]]), at: 1)
        for patch: PetJSON in [["breath": 1], ["midi": 48.0], ["ticks": true], ["ticks": 0],
                               ["lyric": NSNull()], ["extra": "甲"]] {
            let bad = a.merging(patch) { _, new in new }
            reject(changed(["bars": [[bad]]]), at: 1)
        }
        print("PASS \(rejected) malformed or out-of-range values rejected, diagnostics omit lyrics and source hash")
        let pad:PetJSON=["midi":60,"ticks":24,"lyric":NSNull()]
        let tiedPad:PetJSON=["midi":60,"ticks":24,"lyric":""]
        let layers:PetJSON=["midi":62,"ticks":24,"lyric":"甲",
                            "overlay":[["midi":71,"ticks":12],["midi":69,"ticks":12]]]
        let part:PetJSON=["at":12,"midi":67,"ticks":12,"lyric":"乙"]
        let expanded=changed(["version":2,"bars":[[pad,tiedPad],[layers,rest]],"counter":[part]])
        let multi=try parsed(expanded)
        let time=ScoreTimeline(multi.song("test"))
        let mainWords=multi.vocalPlan["syllables"] as! [PetJSON]
        let counter=multi.vocalPlan["counter"] as! [PetJSON]
        precondition(time.strikes.count==5 && multi.notes==5 && mainWords.count==1 && counter.count==1)
        let primaryNotes=mainWords[0]["notes"] as! [[String:Int]]
        precondition(primaryNotes.count==1 && primaryNotes[0]["midi"]==62)
        precondition(primaryNotes[0]["on"]==time.strikes.first(where:{$0.pitch==62})?.contact)
        let fullBars=Array(repeating:[one,one],count:169)
        let page=try parsed(changed(["version":2,"bpm":88,"bars":fullBars]))
        precondition(page.bars==169 && page.notes==338)
        reject(changed(["version":2,"bars":Array(repeating:bar,count:257)]))
        reject(changed(["version":2,"bars":fullBars,"bpm":40]))
        reject(changed(["version":2,"bars":[[pad,tiedPad]]]))
        reject(changed(["version":2,"counter":[part,part]]))
        reject(changed(["version":2,"counter":[["at":-1,"ticks":10,"midi":68,"lyric":"甲"]]]))
        reject(changed(["version":2,"bars":[[layers.merging(["overlay":[["midi":54,"ticks":25]]]){_,v in v},rest]]]))
        print("PASS v2 full length, instrumental tie, overlap, counterpoint, duration and malformed data")
    }
}

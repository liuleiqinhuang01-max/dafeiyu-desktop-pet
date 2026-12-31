import Foundation

/// Original timing fixtures. No app, external score, model or audio device.
@main enum PianoFormat {
    static func main() throws {
        let hash = String(repeating: "ba", count: 32)
        // Out of order, overlapping repeated pitch, two hands and a right-hand chord.
        let events: [PetJSON] = [
            ["at": 960, "ticks": 240, "midi": 64, "velocity": 127],
            ["at": 240, "ticks": 960, "midi": 21, "hand": "left", "velocity": 1],
            ["at": 240, "ticks": 240, "midi": 108, "hand": "right"],
            ["at": 240, "ticks": 720, "midi": 104, "hand": "right"],
            ["at": 720, "ticks": 480, "midi": 104, "hand": "left"]
        ]
        let raw: PetJSON = ["version": 3, "bpm": 120, "ppq": 480, "length_ticks": 1920,
                            "source_sha256": hash, "notes": events]
        func changed(_ patch: PetJSON) -> PetJSON { raw.merging(patch) { _, new in new } }
        var rejected = 0
        func reject(_ obj: PetJSON, line: Int = #line) {
            do {
                _ = try PetScore(obj)
                fatalError("Expected invalid score at line \(line)")
            } catch {
                precondition(!error.localizedDescription.contains(hash))
                rejected += 1
            }
        }
        let listing = PetCommand.tools.first { $0["name"] as? String == "import_score" }!
        let schema = listing["inputSchema"] as! PetJSON
        let scoreSchema = (schema["properties"] as! PetJSON)["score"] as! PetJSON
        let fields = scoreSchema["properties"] as! PetJSON
        precondition(JSONSerialization.isValidJSONObject(listing))
        precondition((fields["version"] as! PetJSON)["enum"] as! [Int] == [1, 2, 3])
        let variants = scoreSchema["oneOf"] as! [PetJSON]
        precondition(variants.count == 3)
        precondition(Set(variants[2]["required"] as! [String]) == Set(raw.keys))
        precondition(fields["bars"] != nil && fields["notes"] != nil)
        let command = try PetCommand(name: "import_score", arguments: ["score": raw])
        let bytes = try JSONSerialization.data(withJSONObject: command.wire)
        let replay = try PetCommand(wire: JSONSerialization.jsonObject(with: bytes) as! PetJSON)
        let score = replay.score!
        precondition(replay.value == command.value && score.pianoOnly && score.vocalPlan.isEmpty)
        precondition(score.bars == 0 && score.notes == events.count)
        let song = score.song("fixture")
        precondition(song.valid && song.source == hash && song.duration == 2 && song.id == "fixture")
        let timeline = ScoreTimeline(song)
        func frame(_ tick: Int) -> Int {
            ScoreTimeline.countIn + Int((Double(ScoreTimeline.rate * tick) / 960).rounded())
        }
        let strikes = timeline.strikes
        precondition(strikes.map(\.pitch) == [21, 104, 108, 104, 64])
        precondition(strikes.map(\.velocity) == [1, 80, 80, 80, 127])
        precondition(strikes.map(\.hand) == ["left", "right", "right", "left", nil])
        precondition(strikes.map(\.contact) == [240, 240, 240, 720, 960].map(frame))
        precondition(strikes.map(\.off) == [1200, 960, 480, 1200, 1200].map(frame))
        precondition(timeline.end == frame(1920) + ScoreTimeline.rate * 3 / 4)
        precondition(timeline.events.filter { $0.frame == frame(960) }.map(\.on) == [false, true])
        precondition(timeline.events.filter { $0.pitch == 104 }.map(\.id) == [3, 4, 3, 4])
        print("PASS v3 MCP schema and wire, hands, chords, overlapping unisons, 88-key limits, rests, no vocal plan")

        let many: [PetJSON] = (0..<4096).map {
            ["at": $0 * 120, "ticks": 120, "midi": 64, "velocity": 127, "hand": "right"]
        }
        let big = changed(["notes": many, "length_ticks": 576000])
        let large = try PetCommand(name: "import_score", arguments: ["score": big])
        let encoded = try JSONSerialization.data(withJSONObject: large.wire)
        precondition(encoded.count > 64 * 1024 && encoded.count <= PetCommand.requestLimit)
        let decoded = try PetCommand(wire: JSONSerialization.jsonObject(with: encoded) as! PetJSON)
        let full = decoded.score!
        precondition(decoded.value == large.value)
        precondition(full.notes == 4096 && full.song("limit").duration == 600)
        reject(changed(["notes": many + [many[0]], "length_ticks": 576000]))
        let first: PetJSON = ["at": 0, "ticks": 1, "midi": 55]
        let next: PetJSON = ["at": 1, "ticks": 1, "midi": 55]
        let burst = Array(repeating: first, count: 32) + Array(repeating: next, count: 32)
        let dense = try PetScore(changed(["ppq": 1, "bpm": 20, "length_ticks": 2, "notes": burst]))
        precondition(dense.notes == 64 && dense.song("dense").duration == 6)
        reject(changed(["notes": burst + [next]]))
        // At 48,000 ticks/s, ticks 6 and 7 both round to sample 6.
        let pair: [PetJSON] = [["at": 6, "ticks": 1, "midi": 60], ["at": 7, "ticks": 1, "midi": 62]]
        let high = changed(["ppq": 9600, "bpm": 300, "length_ticks": 28_800_000, "notes": pair])
        let fast = try PetScore(high)
        precondition(fast.song("high").duration == 600)
        reject(high.merging(["notes": Array(repeating: pair[0], count: 32) + [pair[1]]]) { _, new in new })
        print("PASS 600 seconds, 4096 notes (\(encoded.count) wire bytes), 32 simultaneous voices, exact release/reattack and sub-sample collision guard")

        for key in raw.keys { reject(raw.filter { $0.key != key }) }
        for key in ["at", "ticks", "midi"] {
            reject(changed(["notes": [first.filter { $0.key != key }]]))
        }
        for patch: PetJSON in [
            ["version": 1], ["version": 2], ["version": 3.0], ["version": 4], ["bars": []], ["counter": []],
            ["path": "x"], ["key": "C"], ["meter": "2/4"], ["source_sha256": hash.uppercased()],
            ["title": " "], ["title": "a\nb"], ["title": String(repeating: "甲", count: 65)],
            ["bpm": 19], ["bpm": 301], ["bpm": 80.0], ["bpm": Int.max], ["ppq": 0], ["ppq": 9601],
            ["ppq": true], ["ppq": Int.max], ["length_ticks": 0], ["length_ticks": 576001],
            ["length_ticks": Int.max], ["length_ticks": NSNull()], ["notes": []], ["notes": [NSNull()]]
        ] { reject(changed(patch)) }
        for patch: PetJSON in [
            ["at": -1], ["at": false], ["at": 1920], ["at": Int.min], ["at": Int.max],
            ["ticks": 0], ["ticks": 1.0], ["ticks": 1921], ["ticks": Int.max, "at": 100],
            ["midi": 0], ["midi": 20], ["midi": 109], ["midi": "60"],
            ["hand": "Left"], ["hand": NSNull()], ["hand": 1],
            ["velocity": 0], ["velocity": true], ["velocity": 128], ["velocity": NSNull()],
            ["lyric": ""], ["breath": false], ["file": "x"]
        ] { reject(changed(["notes": [first.merging(patch) { _, new in new }]])) }
        print("PASS \(rejected) invalid scores rejected, including overflows and cross-version fields")
    }
}

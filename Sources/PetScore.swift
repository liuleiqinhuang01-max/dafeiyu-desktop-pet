import Foundation
import CoreFoundation

/// Temporary vocal (v1/v2) or polyphonic piano (v3) score. Repeats are already expanded.
/// Piano, motion and any lyrics take their sample positions from ScoreTimeline.
struct PetScore {
    let bars: Int
    let notes: Int
    let pianoOnly: Bool
    let vocalPlan: PetJSON
    private let template: ScoreSong

    func song(_ id: String) -> ScoreSong {
        ScoreSong(id: id, title: template.title, composer: template.composer,
                  source: template.source, edition: template.edition, excerpt: true, notes: template.notes,
                  minimumDuration: template.minimumDuration)
    }

    private static let meters = ["2/4": 48, "3/4": 72, "4/4": 96]
    private static let headerKeys: Set<String> = ["version", "title", "source_sha256", "key", "meter", "bpm", "bars"]
    private static let eventKeys: Set<String> = ["midi", "ticks", "lyric", "breath"]
    private static let pianoKeys: Set<String> = ["version", "title", "source_sha256", "bpm", "ppq", "length_ticks", "notes"]
    private static let noteKeys: Set<String> = ["at", "ticks", "midi", "velocity", "hand"]
    private static let pianoLimit = 4096
    private static let polyphony = 32
    private static let keyPattern = "^[A-G][#b]?m?$"
    static var schema: PetJSON {
        let event: PetJSON = [
            "type": "object", "additionalProperties": false, "required": ["midi", "ticks"],
            "properties": [
                "midi": ["type": "integer", "description": "绝对音高 48 至 79，0 为休止"],
                "ticks": ["type": "integer", "minimum": 1, "maximum": 96],
                "lyric": ["type": ["string","null"], "maxLength": 1, "description": "有声事件必填。单个汉字，空串延音，v2 的 null 为器乐。休止可省略"],
                "overlay": ["type":"array","description":"v2 同时弹奏的附加琴音，依次排列于主音时值内","maxItems":8,
                    "items":["type":"object","required":["midi","ticks"],"additionalProperties":false,
                    "properties":["midi":["type":"integer"],"ticks":["type":"integer"]]] as PetJSON],
                "breath": ["type": "boolean", "description": "本字唱完后换气"]
            ] as PetJSON
        ]
        let bar: PetJSON = ["type": "array", "items": event, "minItems": 1, "maxItems": 1024]
        let note: PetJSON = [
            "type": "object", "additionalProperties": false, "required": ["at", "ticks", "midi"],
            "properties": [
                "at": ["type": "integer", "minimum": 0, "description": "从谱首算起的绝对 tick，同起点组成和弦"],
                "ticks": ["type": "integer", "minimum": 1, "description": "含延音的持续时值。at + ticks 不得超出 length_ticks"],
                "midi": ["type": "integer", "minimum": 21, "maximum": 108],
                "velocity": ["type": "integer", "minimum": 1, "maximum": 127, "default": 80],
                "hand": ["type": "string", "enum": ["left", "right"], "description": "演奏者左手或右手，省略时自动分配"]
            ] as PetJSON
        ]
        // Keep the field list visible to clients that discover arguments through properties.
        // Each branch further restricts the allowed keys for that version.
        func format(_ version: Int, _ keys: Set<String>, _ required: Set<String>) -> PetJSON {
            var fields: PetJSON = Dictionary(uniqueKeysWithValues: keys.map { ($0, PetJSON()) })
            fields["version"] = ["enum": [version]]
            if version != 3 { fields["bpm"] = ["minimum": 40, "maximum": 200] }
            return ["type": "object", "required": required.subtracting(["title"]).sorted(),
                    "properties": fields, "additionalProperties": false]
        }
        return [
            "type": "object", "additionalProperties": false,
            "description": "v3 纯钢琴独奏使用 ppq、length_ticks 和 notes，最多 600 秒、32 音同时发声。v1/v2 弹唱使用 key、meter 和 bars，速度 40 至 200，每四分音符 24 ticks。仅末小节可省尾休止。v1 最多 24 秒、32 字、96 项，v2 最多 360 秒、512 字、1024 项，每音至少 80 毫秒。",
            "required": ["version", "source_sha256", "bpm"],
            "oneOf": [format(1, headerKeys, headerKeys), format(2, headerKeys.union(["counter"]), headerKeys),
                      format(3, pianoKeys, pianoKeys)],
            "properties": [
                "counter": ["type":"array","maxItems":16,"description":"v2 短叠唱，at 为绝对起始 tick",
                    "items":["type":"object","required":["at","midi","ticks","lyric"],"additionalProperties":false,
                    "properties":["at":["type":"integer"],"midi":["type":"integer"],"ticks":["type":"integer"],"lyric":["type":"string","maxLength":1]] ] as PetJSON] as PetJSON,
                "version": ["type": "integer", "enum": [1,2,3]],
                "title": ["type": "string", "minLength": 1, "maxLength": 64],
                "source_sha256": ["type": "string", "pattern": "^[0-9a-f]{64}$"],
                "key": ["type": "string", "pattern": keyPattern],
                "meter": ["type": "string", "enum": meters.keys.sorted()],
                "bpm": ["type": "integer", "minimum": 20, "maximum": 300],
                "ppq": ["type": "integer", "minimum": 1, "maximum": 9600, "description": "v3 每四分音符的 tick 数"],
                "length_ticks": ["type": "integer", "minimum": 1, "description": "v3 全谱时值，含首尾休止。休止用空出的时间表示"],
                "notes": ["type": "array", "items": note, "minItems": 1, "maxItems": pianoLimit] as PetJSON,
                "bars": ["type": "array", "items": bar, "minItems": 1, "maxItems": 256]
            ] as PetJSON
        ]
    }

    private struct Invalid: LocalizedError {
        let errorDescription: String?
        init(_ message: String, _ bar: Int? = nil) {
            errorDescription = (bar.map { "第\($0)小节，" } ?? "") + message
        }
    }

    // NSNumber bridges booleans and exact-valued doubles to Int. Reject both.
    private static func integer(_ value: Any?) -> Int? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
              !["f", "d"].contains(String(cString: n.objCType)) else { return nil }
        return n as? Int
    }

    private struct Attack {
        let midi: Int, start: Int, bar: Int
        var end: Int
    }
    private struct Syllable {
        let lyric: String, first: Int
        var breath: Bool
        var stop: Int
    }

    private static func readPiano(_ raw: PetJSON, title: String, hash: String) throws -> ScoreSong {
        guard let bpm = integer(raw["bpm"]), (20...300).contains(bpm),
              let ppq = integer(raw["ppq"]), (1...9600).contains(ppq) else {
            throw Invalid("独奏 bpm 须为 20 至 300、ppq 须为 1 至 9600 的整数")
        }
        let ticksPerMinute = bpm * ppq
        guard let length = integer(raw["length_ticks"]), (1...10 * ticksPerMinute).contains(length) else {
            throw Invalid("独奏 length_ticks 须为正整数，含休止不超过 600 秒")
        }
        guard let input = raw["notes"] as? [Any], (1...pianoLimit).contains(input.count) else {
            throw Invalid("独奏 notes 须含 1 至 \(pianoLimit) 个音符")
        }

        func time(_ tick: Int) -> Double { Double(tick * 60) / Double(ticksPerMinute) }
        var piano = [ScoreNote]()
        var changes = [Int: Int]()
        piano.reserveCapacity(input.count)
        for (index, item) in input.enumerated() {
            guard let note = item as? PetJSON, noteKeys.isSuperset(of: note.keys),
                  let at = integer(note["at"]), (0..<length).contains(at),
                  let ticks = integer(note["ticks"]), ticks > 0, ticks <= length - at,
                  let pitch = integer(note["midi"]), (21...108).contains(pitch),
                  let velocity = integer(note["velocity"] ?? 80), (1...127).contains(velocity) else {
                throw Invalid("独奏第\(index + 1)个音符字段、起止位置、音高或力度无效")
            }
            let hand = note["hand"] as? String
            guard note["hand"] == nil || hand == "left" || hand == "right" else {
                throw Invalid("独奏第\(index + 1)个音符的 hand 只能为 left 或 right")
            }
            // Bound both operands before adding. Absolute positions avoid drift between hands.
            let end = at + ticks
            let start = time(at)
            piano.append(ScoreNote(time: start, duration: time(end) - start,
                                   pitch: pitch, velocity: velocity, hand: hand))
            changes[at, default: 0] += 1
            changes[end, default: 0] -= 1
        }
        // Half-open intervals permit releases and reattacks at the same tick.
        var active = 0
        for tick in changes.keys.sorted() {
            active += changes[tick]!
            guard active <= polyphony else { throw Invalid("独奏同时发声不能超过 \(polyphony) 音") }
        }
        let song = ScoreSong(id: "", title: title, composer: "外部乐谱", source: hash,
                             edition: "双手钢琴 · \(bpm) BPM", excerpt: true, notes: piano,
                             minimumDuration: time(length))
        // At very high resolutions two adjacent ticks can map to a single audio frame.
        // ScoreTimeline guarantees a minimum of one frame per note, so check that limit too.
        if ticksPerMinute > ScoreTimeline.rate * 60 {
            for event in ScoreTimeline(song).events {
                active += event.on ? 1 : -1
                guard active <= polyphony else { throw Invalid("独奏在同一采样帧内超出 \(polyphony) 音") }
            }
        }
        return song
    }

    init(_ raw: PetJSON) throws {
        guard let version = Self.integer(raw["version"]), (1...3).contains(version) else {
            throw Invalid("仅接受谱面版本 1、2 或 3")
        }
        pianoOnly = version == 3
        let full = version == 2
        let keys = pianoOnly ? Self.pianoKeys : (full ? Self.headerKeys.union(["counter"]) : Self.headerKeys)
        guard keys.isSuperset(of: raw.keys) else { throw Invalid("谱面包含当前版本未定义的字段") }
        guard let title = (raw["title"] ?? (pianoOnly ? "临时独奏" : "临时弹唱")) as? String,
              (1...64).contains(title.unicodeScalars.count),
              title.rangeOfCharacter(from: .controlCharacters) == nil,
              !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Invalid("标题须为 1 至 64 个可显示字符")
        }
        guard let hash = raw["source_sha256"] as? String, hash.utf8.count == 64,
              hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw Invalid("谱源 SHA-256 须为 64 位小写十六进制")
        }
        if pianoOnly {
            let piece = try Self.readPiano(raw, title: title, hash: hash)
            template = piece
            bars = 0
            notes = piece.notes.count
            vocalPlan = [:]
            return
        }
        let maxBars=full ? 256:16, maxWords=full ? 512:32, maxEvents=full ? 1024:96, seconds=full ? 360:24
        let allowed=full ? Self.eventKeys.union(["overlay"]):Self.eventKeys
        guard let key = raw["key"] as? String, key.utf8.count <= 3,
              key.range(of: Self.keyPattern, options: .regularExpression) == key.startIndex..<key.endIndex else {
            throw Invalid("调号应为 A 至 G，可带 #、b 或小调标记 m")
        }
        guard let meter = raw["meter"] as? String, let capacity = Self.meters[meter],
              let bpm = Self.integer(raw["bpm"]), (40...200).contains(bpm) else {
            throw Invalid("拍号限 2/4、3/4、4/4，速度须为 40 至 200 的整数")
        }
        guard let measures = raw["bars"] as? [Any], (1...maxBars).contains(measures.count) else {
            throw Invalid("小节数量不符合本版本限制")
        }

        var attacks = [Attack](), words = [Syllable](), extra = [Attack]()
        var clock = 0, events = 0
        let ticksPerMinute = 24 * bpm
        for (index, measure) in measures.enumerated() {
            let bar = index + 1
            guard let entries = measure as? [Any], !entries.isEmpty, entries.count <= maxEvents - events else {
                throw Invalid("小节不能为空，整段不得超出事件数限制", bar)
            }
            events += entries.count
            let limit = clock + capacity
            for item in entries {
                guard let e = item as? PetJSON, allowed.isSuperset(of: e.keys),
                      let midi = Self.integer(e["midi"]), midi == 0 || (48...79).contains(midi),
                      let ticks = Self.integer(e["ticks"]), (1...capacity).contains(ticks) else {
                    throw Invalid("事件字段无效。MIDI 限 0 或 48 至 79，ticks 须为小节内的正整数", bar)
                }
                let start = clock
                clock += ticks
                guard clock <= limit else { throw Invalid("时值超过拍号规定", bar) }
                guard clock * 60 <= seconds * ticksPerMinute else { throw Invalid("超过谱面时长限制", bar) }
                let flag = e["breath"] ?? false
                guard CFGetTypeID(flag as CFTypeRef) == CFBooleanGetTypeID(), let breath = flag as? Bool else {
                    throw Invalid("换气标记须为布尔值", bar)
                }
                if let value=e["overlay"] {
                    guard let line=value as? [PetJSON],(1...8).contains(line.count),midi>0,
                          events+line.count<=maxEvents else{throw Invalid("无效的附加琴音",bar)}
                    events+=line.count
                    var time=start
                    for part in line {
                        guard part.count==2,let pitch=Self.integer(part["midi"]),(48...79).contains(pitch),
                              let dur=Self.integer(part["ticks"]),(1...ticks).contains(dur),time+dur<=clock else{
                            throw Invalid("附加琴音的音高或时值不合法",bar)
                        }
                        extra.append(Attack(midi:pitch,start:time,bar:bar,end:time+dur))
                        time+=dur
                    }
                }
                if midi == 0 {
                    guard !breath, e["lyric"] == nil || e["lyric"] as? String == "" else {
                        throw Invalid("休止不能带唱词或换气标记", bar)
                    }
                    continue
                }
                if full && e["lyric"] is NSNull && !breath {
                    attacks.append(Attack(midi:midi,start:start,bar:bar,end:clock))
                    continue
                }
                guard let text = e["lyric"] as? String else { throw Invalid("音符缺少歌词字段", bar) }
                if text.isEmpty {
                    if full,words.last?.stop != attacks.count,let prev=attacks.last,
                       prev.end==start,prev.midi==midi,!breath {
                        attacks[attacks.count-1].end=clock
                        continue
                    }
                    guard let previous = attacks.last, previous.end == start,
                          words.last?.stop==attacks.count, words.last?.breath == false else {
                        throw Invalid("连唱须紧接一个未换气的唱字", bar)
                    }
                    words[words.count - 1].breath = breath
                    if previous.midi == midi {
                        attacks[attacks.count - 1].end = clock
                        continue
                    }
                } else {
                    guard text.unicodeScalars.count == 1, text.unicodeScalars.first?.properties.isUnifiedIdeograph == true else {
                        throw Invalid("每个新唱字须为单个汉字", bar)
                    }
                    guard words.count < maxWords else { throw Invalid("唱字数超过版本限制", bar) }
                    words.append(Syllable(lyric: text, first: attacks.count, breath: breath,stop:attacks.count+1))
                }
                words[words.count-1].stop=attacks.count+1
                attacks.append(Attack(midi: midi, start: start, bar: bar, end: clock))
            }
            guard clock == limit || bar == measures.count else {
                throw Invalid("拍数不足，请补齐至 \(capacity) ticks", bar)
            }
        }
        guard !attacks.isEmpty,!words.isEmpty else { throw Invalid("整段只有休止，缺少可唱音符") }
        var backing=[(Int,String)]()
        if let incoming=raw["counter"] {
            guard let line=incoming as? [PetJSON],(1...16).contains(line.count),
                  words.count+line.count<=maxWords,events+line.count<=maxEvents else {throw Invalid("叠唱长度无效")}
            var end=0
            for item in line {
                guard item.count==4,let at=Self.integer(item["at"]),(end..<clock).contains(at),
                      let dur=Self.integer(item["ticks"]),(1...capacity).contains(dur),at+dur<=clock,
                      let pitch=Self.integer(item["midi"]),(48...79).contains(pitch),
                      let text=item["lyric"] as? String,text.unicodeScalars.count==1,
                      text.unicodeScalars.first?.properties.isUnifiedIdeograph==true else{throw Invalid("叠唱事件无效")}
                backing.append((attacks.count+extra.count,text))
                end=at+dur
                extra.append(Attack(midi:pitch,start:at,bar:at/capacity+1,end:end))
            }
        }
        // Convert absolute start and end ticks independently so ties and triplets do not drift.
        let piano = try (attacks+extra).map { attack -> ScoreNote in
            guard (attack.end - attack.start) * 60_000 >= 80 * ticksPerMinute else {
                throw Invalid("单音须至少 80 毫秒", attack.bar)
            }
            let start = Double(attack.start * 60) / Double(ticksPerMinute)
            let end = Double(attack.end * 60) / Double(ticksPerMinute)
            let velocity = attack.start % capacity == 0 ? 67 : attack.start % 24 == 0 ? 61 : 55
            return ScoreNote(time: start, duration: end - start, pitch: attack.midi, velocity: velocity)
        }
        let piece = ScoreSong(id: "", title: title, composer: "外部乐谱", source: hash, edition: "\(key) \(meter) · \(bpm) BPM",
                              excerpt: true, notes: piano)
        let timeline = ScoreTimeline(piece)
        let primary=timeline.strikes.sorted{$0.id<$1.id}
        let syllables: [PetJSON] = words.map { word in
            let group = primary[word.first..<word.stop].map {
                ["on": $0.contact, "off": $0.off, "midi": $0.pitch]
            }
            return ["lyric": word.lyric, "breath": word.breath, "notes": group]
        }
        template = piece
        bars = measures.count
        notes = piano.count
        let counter:[PetJSON]=backing.map { part in
            let x=primary[part.0]
            return ["lyric":part.1,"breath":false,"notes":[["on":x.contact,"off":x.off,"midi":x.pitch]]]
        }
        vocalPlan = ["rate": ScoreTimeline.rate, "end": timeline.end, "syllables": syllables,"counter":counter]
    }
}

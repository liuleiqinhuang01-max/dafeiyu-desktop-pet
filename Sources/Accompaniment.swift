import Foundation

struct PianoEvent {
    let midi: Int
    let velocity: Int
    let duration: Double
}

/// One call per 12 ms analysis hop. Percussion can establish a pulse without
/// a MIDI note. A piano strike still needs a credible, contemporaneous pitch.
final class Accompaniment {
    private struct Attack {
        let tick: Int
        var level: Double
        let contrast: Double
    }
    private var history: [Attack] = []
    private var candidate: Attack?
    private var tick = 0, quiet = 0, stable = 0
    private var lastAttack = -100, lastPlay = -500
    private var note: Int?
    private var floor = 0.0, smooth = 0.0, support = 0.0, fluxFloor = 0.0
    private var period = 0.0, phase = 0

    /// No clock-generated pulses. True for just the hop containing a real,
    /// in-phase attack after at least three consistent intervals.
    private(set) var onBeat = false
    var bpm: Int? { period > 0 ? Int((5000 / period).rounded()) : nil }

    func reset() {
        history.removeAll(keepingCapacity: true)
        candidate = nil
        tick = 0; quiet = 0; stable = 0
        lastAttack = -100; lastPlay = -500
        note = nil; floor = 0; smooth = 0; support = 0; fluxFloor = 0
        period = 0; phase = 0; onBeat = false
    }

    func push(_ frame: PitchFrame, voice: Double) -> PianoEvent? {
        tick += 1
        onBeat = false
        let level = frame.level.isFinite ? min(2, max(0, frame.level)) : 0
        let vocal = voice.isFinite ? min(1, max(0, voice)) : 0
        let before = smooth
        smooth += (level - smooth) * (level > smooth ? 0.56 : 0.18)
        let rise = smooth / max(0.001, before)
        let contrast = smooth / max(0.001, floor)
        floor += (smooth - floor) * 0.043
        let flux = frame.flux.isFinite ? min(1, max(0, frame.flux)) : 0
        let edge = flux > max(0.062, 2.0 * fluxFloor + 0.014)
        fluxFloor += (flux - fluxFloor) * 0.07
        quiet = level < 0.0009 ? quiet + 1 : 0
        if quiet >= 95 { reset(); return nil }
        if quiet >= 3 { candidate = nil }
        if period > 0 && Double(tick - phase) > 2.5 * period {
            period = 0
            // Keep recent off-grid attacks to let a new tempo take over.
            // Discard the old phase completely when the input was steady.
            if tick - lastAttack > 90 {
                history.removeAll(keepingCapacity: true)
            } else {
                history = Array(history.suffix(3))
            }
        }

        let valid = frame.confidence >= 0.38 && level > 0.001 && frame.midi != nil
        if valid {
            if frame.midi == note {
                stable += 1
                support += (frame.confidence - support) / Double(min(8, stable))
            } else {
                note = frame.midi
                stable = 1
                support = frame.confidence
            }
        } else {
            note = nil; stable = 0; support = 0
        }

        // Detect attacks independently of pitch. Give each onset one vote
        // even if RMS, spectral change and pitch settle on different hops.
        let swell = rise > 1.105 && contrast > 1.085 || rise > 1.09 && contrast > 1.38
        if level > 0.0018, tick - lastAttack >= 13, swell || edge {
            let attack = Attack(tick: tick, level: max(level, smooth), contrast: min(4, contrast))
            lastAttack = tick
            candidate = attack
            history.removeAll { tick - $0.tick > 660 }
            history.append(attack)
            trackPulse()
        }
        guard var attack = candidate else { return nil }
        let age = tick - attack.tick
        if age > 10 { candidate = nil; return nil }
        if age <= 2 && level > attack.level {
            attack.level = level
            candidate = attack
            history[history.count - 1] = attack
        }

        // The pitch tracker has its own two-hop debounce. On a known beat,
        // a clear new pitch needs one less confirmation. When a pitch predates
        // the attack, allow the analysis window to replace the old note first.
        let clear = period > 0 && support >= 0.75 && vocal < 0.45
        guard age >= 2, stable <= age + 1 || age >= (clear ? 3 : 5),
              stable >= (clear ? 2 : 3), support >= 0.44, let key = note else { return nil }
        candidate = nil
        guard tick >= 90, history.count >= 4 else { return nil }
        let levels = history.dropLast().map(\.level).sorted()
        let typical = levels[levels.count / 2]
        let relative = attack.level / max(0.001, typical)
        let beat = period
        let gap = Double(tick - lastPlay)
        let hasAccents = (levels.last ?? typical) > 1.22 * typical
        let prominent = relative >= 1.12 || attack.contrast >= 1.65
        let soft = attack.level < 0.011
        var offbeat = false
        if beat > 0 {
            let cycles = Double(attack.tick - phase) / beat
            let error = abs(cycles - cycles.rounded())
            offbeat = error > 0.35
            if error <= 0.15 {
                // Quiet regular beats can earn a soft response. Keep space
                // between strikes, especially under a prominent voice.
                if hasAccents && relative < 1.12 && history.count <= 4 { return nil }
                let spacing = hasAccents && relative < 1.12 && vocal > 0.55 ? 3.66 : 1.76 + 0.85 * vocal
                guard gap >= max(48, spacing * beat),
                      prominent || (relative >= 0.83 && gap >= 2.7 * beat) else { return nil }
            } else {
                guard offbeat, !soft, relative > 1.22, vocal < 0.45,
                      gap >= max(65, 2.30 * beat), support > 0.6 else { return nil }
            }
        } else {
            // No dependable meter. Restrict responses to pronounced phrase
            // accents, without filling speech or faint background noise.
            guard gap >= 145, vocal < 0.45, support >= 0.65, stable >= 3, relative > 1.22,
                  attack.contrast > 1.4, attack.level >= 0.003 else { return nil }
        }
        lastPlay = tick
        var bass = key - 12
        while bass < 43 { bass += 12 }
        while bass > 60 { bass -= 12 }
        let intensity = min(1.6, relative) * 14 + min(2, attack.contrast) * 6
        let velocity = Int((33 + intensity - 12 * vocal - (offbeat || soft ? 8 : 0)).rounded())
        let length = beat > 0 ? beat * 0.012 * (offbeat ? 0.46 : 0.78) : 0.36
        return PianoEvent(midi: bass, velocity: min(76, max(29, velocity)),
                          duration: min(0.58, max(0.16, length * (1 - 0.25 * vocal))))
    }

    private func trackPulse() {
        guard history.count >= 4 else { return }
        let recent = history.suffix(12)
        let intervals = zip(recent, recent.dropFirst()).map { Double($1.tick - $0.tick) }
        var best = 0.0, lag = 0.0
        // Fit the mean length of matching intervals to avoid the 1-hop
        // rounding error of choosing a single pair of detected attacks.
        for interval in intervals {
            for p in [interval, interval * 2, interval / 2] where (25...84).contains(p) {
                var score = 0.0, beats = 0.0, span = 0.0, matches = 0
                for step in intervals {
                    let fraction = step / p
                    if abs(fraction - 1) < 0.11 { score += 1; beats += 1 }
                    else if abs(fraction - 0.5) < 0.05 { score += 0.78; beats += 0.5 }
                    else if abs(fraction - 2) < 0.16 { score += 0.68; beats += 2 }
                    else { continue }
                    span += step
                    matches += 1
                }
                guard matches >= 3, Double(matches) >= Double(intervals.count) * 0.66 else { continue }
                if period > 0 && abs(p - period) < 0.1 * p { score *= 1.09 }
                if score > best { best = score; lag = span / beats }
            }
        }
        // A sustained tempo change should not have to outvote the entire
        // previous phrase before it can take over.
        let tail = intervals.suffix(3)
        let mean = tail.reduce(0,+) / 3
        let direct = mean < 25 ? mean * 2 : mean
        if (25...84).contains(direct), tail.allSatisfy({ abs($0 - mean) <= max(1.5, 0.06 * mean) }),
           lag == 0 || abs(direct - lag) > 0.12 * lag {
            lag = direct
        }
        guard lag > 0 else { return }
        if period == 0 || abs(lag - period) > 0.12 * period {
            // Matching the interval histogram is insufficient for speech:
            // the recent attacks must also fall on one grid.
            let aligned = recent.suffix(4).allSatisfy { a in
                let subdivisions = 2 * Double(tick - a.tick) / lag
                return abs(subdivisions - subdivisions.rounded()) <= 0.19
            }
            guard aligned else { return }
            period = lag
            // A strong attack in the new phrase selects the beat, even when
            // the stream also contains half-beat subdivisions.
            phase = recent.suffix(4).max(by: { $0.level < $1.level })!.tick
        } else {
            period += 0.35 * (lag - period)
        }
        let cycles = Double(tick - phase) / period
        if abs(cycles - cycles.rounded()) <= 0.15 {
            onBeat = true
            phase = tick
        }
    }
}

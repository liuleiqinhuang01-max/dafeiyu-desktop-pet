import Foundation

/// Causal estimate of a sustained musical lift, for animation only. Feed every
/// 12 ms PitchFrame, including unvoiced ones, on the same queue as MelodyTracker.
final class ClimaxTracker {
    private struct Block {
        let db: Double
        let pitch: Double?
    }
    private var history: [Block] = []
    private var hops = 0, silence = 0, audible = 0, voiced = 0
    private var power = 0.0, pitchSum = 0.0
    private var support = 0, dips = 0
    private var active = false
    private var target = 0.0, envelope = 0.0

    func reset() {
        history.removeAll(keepingCapacity: true)
        clearBlock()
        silence = 0
        support = 0
        dips = 0
        active = false
        target = 0
        envelope = 0
    }

    private func clearBlock() {
        hops = 0
        audible = 0
        voiced = 0
        power = 0
        pitchSum = 0
    }

    func push(_ frame: PitchFrame) -> Double {
        if frame.level.isFinite, frame.level > 0.00065 {
            silence = 0
            audible += 1
            let level = min(frame.level, 4)
            power += level * level
            if let key = frame.midi, frame.confidence >= 0.35 {
                voiced += 1
                pitchSum += Double(key)
            }
        } else {
            silence += 1
            if silence == 14 { active = false; support = 0; target = 0 }
            if silence >= 100 { reset(); return 0 }
        }
        hops += 1
        if hops == 10 {
            evaluate()
            clearBlock()
        }
        // Frame-rate-independent from rendering. The analysis hop is fixed.
        let factor = envelope < target ? 0.105 : (silence >= 14 ? 0.16 : 0.055)
        envelope += factor * (target - envelope)
        if envelope < 0.001 && target == 0 { envelope = 0 }
        return envelope
    }

    private func evaluate() {
        let db = 10 * log10(max(power / 10, 1e-10))
        let pitch = voiced >= 5 ? pitchSum / Double(voiced) : nil
        let block = Block(db: db, pitch: pitch)
        defer {
            // Keep 18 s of history, including quiet gaps to age out old audio.
            history.append(block)
            if history.count > 150 { history.removeFirst() }
        }

        // Exclude the most recent second so a rising phrase cannot immediately
        // raise its own threshold. No absolute loudness or singer range assumed.
        let reference = history.dropLast(8)
        let levels = reference.map(\.db).filter { $0 > -63 }.sorted()
        let pitches = reference.compactMap(\.pitch).sorted()
        guard levels.count >= 16, audible >= 7, let pitch else {
            update(0)
            return
        }

        // Enter above the upper quintile and stay on while the phrase remains
        // elevated compared with the lower two thirds of the recent track.
        let percentile = active ? 65 : 80
        let median = levels[levels.count / 2]
        let upper = levels[levels.count * percentile / 100]
        let volumeRise = unit((db - max(median + 0.6, upper - 0.7)) / 4)
        var pitchRise = 0.0
        if pitches.count >= 10 {
            let typical = pitches[pitches.count / 2]
            let high = pitches[pitches.count * percentile / 100]
            // A melodic lift still works on heavily compressed recordings.
            let audibleLift = unit((db - median + 5) / 4)
            pitchRise = unit((pitch - max(typical + 1.2, high - 0.5)) / 4.2) * audibleLift
        }
        let combined = max(volumeRise, pitchRise) + 0.45 * min(volumeRise, pitchRise)
        update(unit(combined))
    }

    private func unit(_ value: Double) -> Double { min(1, max(0, value)) }

    private func update(_ strength: Double) {
        if !active {
            // Eight 120 ms blocks are required. A brief alert or a single
            // accented syllable cannot turn on singing by itself.
            if strength >= 0.66 { support += 1 }
            else { support = max(0, support - (strength < 0.25 ? 3 : 1)) }
            guard support >= 8 else { return }
            active = true
            dips = 0
        }
        if strength >= 0.25 {
            dips = 0
            target = 0.50 + 0.50 * strength
        } else {
            dips += 1
            if dips >= 5 {
                active = false
                support = 0
                target = 0
            }
        }
    }
}

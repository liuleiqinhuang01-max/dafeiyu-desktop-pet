// Monophonic and causal. Only the note that actually sounds advances the planner.
struct FingerChoice: Equatable {
    let right: Bool
    let finger: Int // 1 = thumb, 5 = little finger on both hands
}

final class Fingering {
    private struct Strike {
        let midi: Int
        let choice: FingerChoice
    }
    private var recent: [Strike] = []
    private var runStart = 0
    private var runSteps = 0
    private var direction = 0
    private var semitones = 0
    private var nextCross = 3

    func reset() {
        recent.removeAll(keepingCapacity: true)
        clearRun()
    }

    private func clearRun() {
        runStart = 0
        runSteps = 0
        direction = 0
        semitones = 0
        nextCross = 3
    }

    func next(_ midi: Int) -> FingerChoice {
        let note = min(84, max(36, midi))
        let last = recent.last
        if let old = last, old.midi == note { return old.choice }

        // Local movement around middle C stays in one hand. Wide leaps
        // across middle C can use the free hand immediately.
        var right = note >= 60
        if let old = last, (56...63).contains(note), abs(note - old.midi) < 7 {
            right = old.choice.right
        }

        let finger: Int
        if let old = last, old.choice.right == right {
            finger = move(from: old, to: note)
        } else {
            reset()
            finger = startFinger(note, right)
        }
        let answer = FingerChoice(right: right, finger: finger)
        if recent.count == 8 { recent.removeFirst() }
        recent.append(Strike(midi: note, choice: answer))
        return answer
    }

    private func startFinger(_ note: Int, _ right: Bool) -> Int {
        // Bias initial placement toward a C-major hand position. The
        // first note alone cannot tell us the key or direction.
        if right {
            if note == 72 || note == 84 { return 5 }
            return [1, 2, 2, 3, 3, 1, 2, 2, 3, 3, 4, 4][note % 12]
        }
        if note == 60 { return 1 }
        return [5, 4, 4, 3, 3, 2, 2, 1, 3, 3, 2, 2][note % 12]
    }

    private func position(_ note: Int) -> Double {
        // Horizontal key centres, measured in white key widths.
        let x = [0.0, 0.4, 1, 1.6, 2, 3, 3.4, 4, 4.5, 5, 5.6, 6]
        return Double(note / 12 * 7) + x[note % 12]
    }

    private func move(from old: Strike, to note: Int) -> Int {
        let right = old.choice.right
        let finger = old.choice.finger
        let delta = (note - old.midi) * (right ? 1 : -1)
        let sign = delta.signum() // positive moves toward the little finger
        let gap = abs(position(note) - position(old.midi))
        let black = [1, 3, 6, 8, 10].contains(note % 12)
        let outer = right ? note == 84 : note == 36

        if abs(delta) > 2 {
            clearRun()
        } else {
            if sign != direction {
                clearRun()
                runStart = old.midi
                direction = sign
            }
            runSteps += 1
            semitones = abs(delta) == 1 ? semitones + 1 : 0
        }

        // Retrace a trill or a short broken chord with the same fingers.
        if runSteps < 2 {
            for i in recent.indices.dropFirst().reversed() where recent[i].midi == old.midi
                    && recent[i].choice == old.choice && recent[i - 1].midi == note {
                return recent[i - 1].choice.finger
            }
        }

        if gap > 7 { return startFinger(note, right) }
        if sign > 0 && outer && (finger < 5 || gap >= 5) { return 5 }

        // Chromatic runs alternate thumb and middle finger, using the
        // index at adjacent white keys. Avoid treating E–F alone as such a run.
        if semitones >= 2 || (abs(delta) == 1 && black && finger <= 2) {
            if black { return finger == 3 ? (sign > 0 ? 4 : 2) : 3 }
            let needsIndex = (right ? [0, 5] : [4, 11]).contains(note % 12)
            if finger == 1 { return 2 }
            return needsIndex && finger != 2 ? 2 : 1
        }

        if runSteps > 0 {
            if sign > 0 {
                if finger == 4 && abs(note - runStart) == 12 {
                    nextCross = 3
                    return 5
                }
                let shouldCross = (finger == nextCross && (runSteps >= 3 || abs(delta) == 1))
                               || (finger == 4 && runSteps >= 2)
                if !black && shouldCross {
                    nextCross = finger == 3 ? 4 : 3
                    return 1
                }
                if finger < 5 { return finger + 1 }
            } else {
                if finger == 1 {
                    let over = nextCross
                    nextCross = over == 3 ? 4 : 3
                    return over
                }
                if finger > 2 || !black { return finger - 1 }
            }
        }

        // Leave room for the outer notes of a broken triad or its inversions.
        if delta == -5 && finger == 5 { return 3 }
        if let start = recent.dropLast().last,
           (7...9).contains((note - start.midi) * (note - old.midi).signum()),
           (3...4).contains(abs(delta)) {
            if start.choice.finger == 1 && sign > 0 && finger == 2 { return 3 }
            if start.choice.finger == 5 && sign < 0 && finger == 3 { return 2 }
        }

        // Rank reachable pairs by relaxed span. A thumb can stretch
        // farther than the other digits. An exhausted hand lifts and
        // repositions instead of crossing two non-thumb fingers.
        var best = startFinger(note, right)
        var cost = Double.infinity
        for candidate in 1...5 where candidate != finger {
            let advance = (candidate - finger) * sign
            let thumb = min(finger, candidate) == 1
            var score: Double
            if advance > 0 {
                let relaxed = Double(advance) + (thumb ? (advance == 1 ? 0.5 : 0.8) : 0)
                let stretch = max(0, gap - Double(advance) - (thumb ? 2.3 : 0.85))
                score = abs(gap - relaxed) + 1.8 * stretch
            } else {
                // Reposition after a release, leaving space in the direction of travel.
                let target = sign > 0 ? 2 : 4
                score = 3.1 + 0.5 * Double(abs(candidate - target))
                if thumb && (2...4).contains(max(finger, candidate)) && gap < 3.5 {
                    score = 2.4 + 0.25 * Double(abs(max(finger, candidate) - 3))
                }
            }
            if black && candidate == 1 { score += 3.2 }
            if black && candidate == 5 { score += 1.7 }
            if score < cost { cost = score; best = candidate }
        }
        return best
    }
}

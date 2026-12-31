import Foundation

@main enum PianoCharacterTest {
    static func settled(_ style: PianoCharacter.Style, cpu: Double?, memory: Double?) -> PianoCharacter {
        var character = PianoCharacter(style)
        for i in 0...450 {
            let t = Double(i) / 10
            if i % 20 == 0 { character.observe(cpu: cpu, memory: memory, at: t) }
            character.advance(at: t, scoreFrame: i * (ScoreTimeline.rate / 10))
        }
        return character
    }

    static func main() {
        let still = settled(.lively, cpu: 0, memory: 0).touch
        let busy = settled(.lively, cpu: 1, memory: 0).touch
        let full = settled(.lively, cpu: 0, memory: 1).touch
        precondition(busy.heartBPM > still.heartBPM + 51 && busy.breathsPerMinute == still.breathsPerMinute)
        precondition(full.breathsPerMinute > still.breathsPerMinute + 11 && full.heartBPM == still.heartBPM)
        precondition(still.breathPhase == busy.breathPhase && still.heartPhase == full.heartPhase)
        print("PASS independent modulation, default heart", still.heartBPM, busy.heartBPM,
              "breathing", still.breathsPerMinute, full.breathsPerMinute)

        let gentle = settled(.gentle, cpu: 0.2, memory: 0.4).touch
        let bold = settled(.bold, cpu: 0.2, memory: 0.4).touch
        let written = settled(.written, cpu: 1, memory: 1)
        precondition(!written.touch.enabled && !written.cpuLinked && !written.memoryLinked)
        var quietSum = 0, boldSum = 0
        for i in 0..<600 {
            let frame = gentle.anchor + i * 2205
            quietSum += gentle.velocity(70, at: frame)
            boldSum += bold.velocity(70, at: frame)
            precondition(gentle.release(0.99977, at: frame) > bold.release(0.99977, at: frame))
            precondition(written.touch.release(0.99977, at: frame) == 0.99977)
            for profile in [gentle, bold, still, busy, full, written.touch] {
                let wave = profile.breath(at: frame), heart = profile.heartbeat(at: frame)
                precondition((-1.0...1.0).contains(wave) && (0.0...1.0).contains(heart))
                var previous = 0
                for strength in 1...127 {
                    let next = profile.velocity(strength, at: frame)
                    precondition((1...127).contains(next) && next >= previous)
                    if !profile.enabled { precondition(next == strength) }
                    previous = next
                }
            }
        }
        precondition(quietSum + 600 * 6 < boldSum)
        print("PASS profiles, chord ordering, velocity bounds, original dynamics and tail")

        var model = PianoCharacter()
        model.advance(at: 0, scoreFrame: 0)
        model.observe(cpu: 1, memory: 1, at: 0)
        model.advance(at: 0.1, scoreFrame: 4410)
        let ramp = model.touch
        precondition(ramp.heartBPM > 69 && ramp.heartBPM < 73)
        precondition(ramp.breathsPerMinute > 13 && ramp.breathsPerMinute < 14)
        precondition(abs(ramp.heartPhase - 0.115) < 1e-10)
        precondition(abs(ramp.heartbeat(at: 4410) - stillBeat(4410)) < 1e-10)
        model.advance(at: 1.5, scoreFrame: 4410)
        precondition(model.touch.heartPhase == ramp.heartPhase && model.touch.breathPhase == ramp.breathPhase)
        model.select(.bold)
        model.advance(at: 1.5, scoreFrame: 4410)
        precondition(model.touch.heartPhase == ramp.heartPhase && model.touch.breathPhase == ramp.breathPhase)
        model.advance(at: 1.6, scoreFrame: 0)
        precondition(model.touch.heartPhase == ramp.heartPhase)
        model.advance(at: 8, scoreFrame: nil)
        precondition(!model.cpuLinked && !model.memoryLinked)
        model.observe(cpu: .nan, memory: .infinity, at: 9)
        for i in 9...80 { model.advance(at: Double(i), scoreFrame: nil) }
        precondition(!model.cpuLinked && !model.memoryLinked)
        precondition(abs(model.touch.heartBPM - 80) < 0.01 && abs(model.touch.breathsPerMinute - 15) < 0.01)
        model.select(.written)
        precondition(!model.touch.enabled && model.touch.velocity(60, at: 0) == 60)
        print("PASS smooth onset, sample extrapolation, stall, style change, restart, stale and invalid readings")
    }

    private static func stillBeat(_ frame: Int) -> Double {
        var base = PianoCharacter()
        base.advance(at: 0, scoreFrame: 0)
        return base.touch.heartbeat(at: frame)
    }
}

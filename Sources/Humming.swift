import AVFAudio
import Foundation
import os

/// Live wordless voice. Its only inputs are the current note and expression.
/// No microphone or scheduled melody. Default vowels are read from the bundle.
final class Humming {
    private struct Control: Sendable {
        var hz = 0.0
        var level = 0.0
    }
    private let target = OSAllocatedUnfairLock(initialState: Control())
    private var node: AVAudioSourceNode?

    func update(midi: Int?, intensity: Double) {
        let request: Control
        if let midi, intensity.isFinite {
            var pitch = min(127, max(0, midi))
            while pitch < 48 { pitch += 12 }
            while pitch > 84 { pitch -= 12 }
            request = Control(hz: 440 * exp2(Double(pitch - 69) / 12),
                              level: min(1, max(0, intensity)))
        } else {
            request = Control()
        }
        target.withLock { $0 = request }
    }

    /// The source always renders mono at 48 kHz. The mixer converts to the
    /// engine output format and applies the same master volume as the piano.
    func attach(to engine: AVAudioEngine) {
        guard node == nil else { return }
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let voice = Voice()
        let control = target
        let source = AVAudioSourceNode(format: format) { silent, _, frames, buffers in
            let out = UnsafeMutableAudioBufferListPointer(buffers)
            guard let buffer = out.first, let data = buffer.mData else { return noErr }
            if let next = control.withLockIfAvailable({ $0 }) { voice.set(next) }
            let samples = UnsafeMutableBufferPointer(start: data.assumingMemoryBound(to: Float.self),
                                                    count: Int(frames))
            silent.pointee = ObjCBool(voice.render(samples))
            return noErr
        }
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: format)
        node = source
    }

    /// One phase-continuous glottal oscillator. Formant weights move from a
    /// closed nasal hum toward a rounded open vowel as intensity increases.
    private final class Voice: @unchecked Sendable {
        private var control = Control()
        private let timbre=Timbre.current
        private let bank: VowelBank?
        private let style: HumStyle
        #if LOCAL_YU01
        private let single:Yu01Voice?
        #endif
        init(style: HumStyle = .current) {
            #if LOCAL_YU01
            single = style == .yu01 && UserDefaults.whale.data(forKey:Timbre.settingsKey)==nil ? Yu01Voice() : nil
            #endif
            bank=VowelBank(style:style)
            self.style=style
        }
        private var hz = 0.0, gain = 0.0, age = 0.0
        private var phase = 0.0, vibrato = 0.0, drift = 0.0
        private var seed: UInt32 = 0x4a5f9b2d
        private var low = 0.0, high = 0.0
        private var inflection = 0.0
        private var weights = [Double](repeating: 0, count: 20)
        private var tick = 0
        private let step = 2.0 * Double.pi / 48_000

        func set(_ next: Control) {
            #if LOCAL_YU01
            if let single {single.set(hz:next.hz,level:next.level);return}
            #endif
            if next.level > 0 && gain == 0 {
                hz = next.hz * (style == .soft ? 0.976 : 0.983)
                age = 0
                inflection = 0
                if style == .soft {
                    bank?.restart()
                    phase=0;vibrato=0;drift=0
                }
                tick = 0
            }
            if next.level>0 { bank?.select(next.hz) }
            control = next
        }

        private func shape() {
            let openness = style == .soft ? 0 : min(1, age * 5) * (0.3 + 0.7 * gain)
            let f1 = 340 + 255 * openness + min(210, max(0, hz - 430) * 0.5)
            let f2 = 1010 + 180 * openness
            var power = 0.0
            for i in weights.indices {
                let n = Double(i + 1)
                let f = n * hz
                let a = (f - f1) / 142
                let b = (f - f2) / 155
                let c = (f - 2730) / 305
                let d = (f - 3650) / 420
                let mouth = 1.65 / (1 + a*a) + 0.86 / (1 + b*b)
                let air = 0.42 / (1 + c*c) + 0.17 / (1 + d*d)
                let glottis = (0.12 + mouth + air) / (n * (1 + 0.036 * n))
                let baseline=glottis + (i == 0 ? 0.39 : 0.0)
                var w = f < 16_000 ? baseline:0
                if let timbre, f<16000 {
                    let vowel=timbre.amplitude(f) / pow(n,0.82)
                    w=0.32*baseline+0.68*vowel*(0.85+0.42*mouth)
                }
                weights[i] = w
                power += w * w
            }
            // Amplitude normalized per harmonic spectrum before the monitor gain.
            let scale = 0.0283 / sqrt(max(1e-8, power))
            for i in weights.indices { weights[i] *= scale }
        }

        // Called serially by AVAudioSourceNode. Returns true for a silent block.
        func render(_ out: UnsafeMutableBufferPointer<Float>) -> Bool {
            #if LOCAL_YU01
            if let single {return single.render(out)}
            #endif
            guard bank != nil else {out.update(repeating:0);return true}
            if control.level == 0 && gain < 0.0001 {
                gain = 0
                out.update(repeating: 0)
                return true
            }
            let targetHz = control.level > 0 ? control.hz : hz
            let speed = abs(targetHz - hz) > hz * 0.22 ? 0.0022 : 0.00118
            for i in out.indices {
                let attack = style == .soft ? 0.00066 : 0.00091
                gain += (control.level - gain) * (control.level > gain ? attack : 0.00054)
                hz += (targetHz - hz) * speed
                age += 1 / 48_000.0
                if tick == 0 { shape() }
                tick = (tick + 1) & 31

                // A delayed, slightly irregular light vibrato. All partials
                // share a single phase so transitions never restart a wave.
                drift += step * 0.81
                vibrato += step * (5.32 + 0.19 * sin(drift))
                let swell = min(1, max(0, (age - 0.09) * 4.4))
                var wobble = swell * ((style == .soft ? 0.0036 : 0.0063) * sin(vibrato) + 0.0014 * sin(drift))
                if style == .soft {
                    // A tiny scoop into the note and relaxed release. Stay on
                    // the one detected note, including through the loop point.
                    let lift = max(0,1-age/0.235)
                    let fall = age>0.35 ? max(0,1-control.level/0.59):0
                    inflection += (fall-inflection)*0.00036
                    wobble += -0.135*lift*lift + 0.018*sin(min(1,age/0.46)*Double.pi) - 0.119*inflection
                    wobble += 0.0045*sin(13*age) + 0.0011*sin(54*age)
                }
                phase += step * hz * (1 + wobble)
                if phase >= 2 * .pi { phase -= 2 * .pi }
                var previous = 0.0, current = sin(phase), tone = 0.0
                let twiceCos = 2 * cos(phase)
                for weight in weights {
                    tone += current * weight
                    let next = twiceCos * current - previous
                    previous = current
                    current = next
                }

                // Quiet band-limited breath at the onset and between vowels.
                seed ^= seed << 13
                seed ^= seed >> 17
                seed ^= seed << 5
                let noise = Double(Int32(bitPattern: seed)) / 2_147_483_648
                low += 0.16 * (noise - low)
                high += 0.53 * (noise - high)
                let breath = (high - low) * (0.004 + 0.008 * max(0, 1 - age * 8))
                let base=(tone * (1 + 0.022 * sin(vibrato + 0.7)) + breath) * 4.6
                if let bank {
                    let vowel=bank.sample(hz*(1+wobble))
                    if style == .soft {
                        // The sampled hum carries the nasal resonance. Fade in a
                        // little breath at the lips without opening into "ah".
                        let air=(high-low)*(0.004+0.023*exp(-age*11)+0.011*inflection)
                        let swell=1+0.065*sin(11*age)+0.018*sin(29*age)-0.10*min(1,age)
                        out[i]=Float((vowel*0.51*swell+base*0.16+air)*gain)
                    } else {
                        out[i]=Float(vowel*0.60*gain)
                    }
                } else {out[i]=Float(base*gain)}
            }
            return false
        }
    }
}

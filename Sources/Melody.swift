import Foundation
import Accelerate

struct PitchFrame {
    let midi: Int?
    /// Tonal support in [0, 1], not a calibrated probability.
    let confidence: Double
    /// Linear RMS over the last hop, before any spectral weighting.
    let level: Double
    /// Positive change in band amplitudes, relative to the full spectrum.
    /// Available even for unpitched sounds such as drum attacks.
    var flux: Double = 0
}

/// Monophonic, causal estimate of the most prominent harmonic voice in a mix.
/// Feed mono PCM on one serial worker queue. There is no look-ahead or disk I/O.
final class MelodyTracker {
    var measure: ((Double, [Float], Double, Double) -> Void)?
    private struct Peak {
        let hz: Double
        let power: Double
        let strength: Double
    }

    private let fft = vDSP_create_fftsetup(15, FFTRadix(kFFTRadix2))
    private var rate = 0.0
    private var hop = 0, length = 0, bits = 0
    private var samples = [Float](), window = [Float]()
    private var real = [Float](), imag = [Float](), powers = [Float]()
    private var powerScale = 0.0
    private var edges = [Int](), bands = [Double]()
    private var flux = 0.0
    private var held: Int?, pending: Int?
    private var votes = 0

    deinit {
        if let fft { vDSP_destroy_fftsetup(fft) }
    }

    func reset() {
        rate = 0
        samples.removeAll(keepingCapacity: true)
        held = nil
        pending = nil
        votes = 0
        flux = 0
    }

    private func configure(_ sampleRate: Double) {
        reset()
        rate = sampleRate
        hop = Int((rate * 0.012).rounded())
        length = Int((rate * 0.064).rounded())
        bits = Int(ceil(log2(Double(length * 2))))
        let n = 1 << bits
        samples = .init(repeating: 0, count: length - hop)
        real = .init(repeating: 0, count: n)
        imag = real
        powers = .init(repeating: 0, count: n / 2)
        edges = [40, 160, 400, 1100, 3000, 7500, 12000].map {
            min(n/2, Int(($0 * Double(n) / rate).rounded()))
        }
        bands = .init(repeating: 0, count: edges.count - 1)
        window = .init(repeating: 0, count: length)
        vDSP_hann_window(&window, vDSP_Length(length), Int32(vDSP_HANN_DENORM))
        let sum = window.reduce(0, +)
        let squares = window.reduce(0) { $0 + $1 * $1 }
        // For Hann-windowed sinusoidal input, peak power times this factor
        // approximates the energy of the entire sinusoid in the time window.
        powerScale = 2.0 * Double(squares) / Double(sum * sum)
    }

    func push(_ samples: [Float], sampleRate: Double) -> [PitchFrame] {
        guard (8_000...192_000).contains(sampleRate), fft != nil else {
            reset()
            return []
        }
        if sampleRate != rate { configure(sampleRate) }
        for value in samples { self.samples.append(value.isFinite ? value : 0) }
        var frames = [PitchFrame]()
        var i = 0
        while i + length <= self.samples.count {
            let frame = self.samples.withUnsafeBufferPointer { data in
                analyze(data.baseAddress!.advanced(by: i))
            }
            frames.append(frame)
            i += hop
        }
        if i > 0 { self.samples.removeFirst(i) }
        return frames
    }

    private func analyze(_ input: UnsafePointer<Float>) -> PitchFrame {
        flux = 0
        var rms: Float = 0
        vDSP_rmsqv(input + (length - hop), 1, &rms, vDSP_Length(hop))
        guard rms.isFinite else { return stabilize(nil, 0, 0) }
        guard rms > 0.00065 else { return stabilize(nil, 0, Double(rms)) }

        var mean: Float = 0
        vDSP_meanv(input, 1, &mean, vDSP_Length(length))
        var energy: Float = 0
        let n = real.count
        real.withUnsafeMutableBufferPointer { r in
            imag.withUnsafeMutableBufferPointer { q in
                let x = r.baseAddress!, y = q.baseAddress!
                var dc = -mean
                vDSP_vsadd(input, 1, &dc, x, 1, vDSP_Length(length))
                vDSP_vmul(x, 1, window, 1, x, 1, vDSP_Length(length))
                vDSP_svesq(x, 1, &energy, vDSP_Length(length))
                vDSP_vclr(x + length, 1, vDSP_Length(n - length))
                vDSP_vclr(y, 1, vDSP_Length(n))
                var z = DSPSplitComplex(realp: x, imagp: y)
                vDSP_fft_zip(fft!, &z, 1, vDSP_Length(bits), FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&z, 1, &powers, 1, vDSP_Length(n / 2))
            }
        }
        let level = Double(rms)
        guard energy.isFinite, energy > 1e-8 else { return stabilize(nil, 0, level) }
        let step = rate / Double(n)
        let low = max(1, Int(50 / step))
        let high = min(powers.count - 2, Int(4200 / step))
        let total = Double(energy) / powerScale

        // Reuse the pitch FFT. A soft percussion hit above a steady lead may
        // hardly change broadband RMS, yet energy rises in the upper bands.
        // Wide bins reduce spurious onsets from vibrato and spectral leakage.
        var change = 0.0, power = 0.0
        for i in bands.indices {
            var sum = 0.0
            for j in edges[i]..<edges[i + 1] { sum += Double(powers[j]) }
            let magnitude = sqrt(sum)
            let delta = max(0, magnitude - bands[i])
            change += delta * delta
            power += sum
            bands[i] = magnitude
        }
        if power > 0 { flux = sqrt(change / power) }

        // Fit each isolated spectral maximum between FFT bins in log power.
        // Keep at most 32 peaks so broadband noise has a bounded CPU cost.
        var peaks = [Peak]()
        for j in low...high {
            let value = powers[j]
            guard Double(value) > total * 0.0015,
                  value > powers[j - 1], value >= powers[j + 1] else { continue }
            let a = log(max(1e-20, Double(powers[j - 1])))
            let b = log(Double(value))
            let c = log(max(1e-20, Double(powers[j + 1])))
            let delta = 0.5 * (a - c) / min(-1e-12, a - 2 * b + c)
            let hz = (Double(j) + delta) * step
            let power = exp(b - 0.25 * (a - c) * delta) / total
            peaks.append(Peak(hz: hz, power: power, strength: pow(power, 0.40)))
        }
        peaks.sort { $0.power > $1.power }
        if peaks.count > 32 { peaks.removeLast(peaks.count - 32) }

        // Every strong partial may be the fundamental or one of its overtones.
        // Reward a coherent harmonic series, including an absent fundamental.
        let weights = [0.0, 1.0, 0.82, 0.70, 0.59, 0.51, 0.45, 0.40, 0.36, 0.32, 0.28]
        var best = 0.0, frequency = 0.0, coverage = 0.0
        for seed in peaks.prefix(14) {
            for divisor in 1...5 {
                let f = seed.hz / Double(divisor)
                guard f >= 63, f <= 1080 else { continue }
                var fit = 0.0, support = 0.0, sum = 0.0, mass = 0.0
                var fundamental = false, odd = false
                var used = 0
                for peak in peaks {
                    let k = Int((peak.hz / f).rounded())
                    guard k > 0, k < weights.count, used & (1 << k) == 0 else { continue }
                    let d = abs(peak.hz - f * Double(k)) / max(6, 0.021 * peak.hz)
                    guard d < 1 else { continue }
                    let closeness = 1 - d * d
                    let weight = peak.strength * closeness
                    fit += weight * weights[k]
                    support += closeness * peak.power
                    sum += weight * peak.hz / Double(k)
                    mass += weight
                    used |= 1 << k
                    if k == 1 { fundamental = true }
                    if k & 1 == 1 { odd = true }
                }
                guard odd, mass > 0 else { continue }
                if !fundamental { fit *= 0.88 }
                // Reduce the tendency to track bass drums or low bass lines.
                let attenuation = min(0.58, max(0, (150 - f) / 120))
                let richness = min(1, Double(max(0, used.nonzeroBitCount - 2)) / 3)
                fit *= 1 - attenuation * (1 - 0.92 * richness)
                if let previous = held {
                    let interval = abs(69 + 12 * log2(f / 440) - Double(previous))
                    if interval < 0.65 { fit *= 1.11 }
                    else if interval < 5 { fit *= 1.04 }
                }
                if fit > best {
                    best = fit
                    frequency = sum / mass
                    coverage = support
                }
            }
        }
        guard coverage >= 0.125, frequency > 0 else { return stabilize(nil, 0, level) }
        if coverage>0.57 && level>0.008 { measure?(frequency,powers,step,total) }
        let semitone = 69 + 12 * log2(frequency / 440)
        var midi = Int(semitone.rounded())
        if let previous = held, abs(semitone - Double(previous)) < 0.65 { midi = previous }
        guard (36...84).contains(midi) else { return stabilize(nil, 0, level) }
        return stabilize(midi, min(1, sqrt(coverage)), level)
    }

    /// Debounce attacks, briefly bridge gaps and release promptly on true silence.
    private func stabilize(_ note: Int?, _ confidence: Double, _ level: Double) -> PitchFrame {
        if note == pending { votes = min(4, votes + 1) }
        else { pending = note; votes = 1 }
        let needed = note == nil && level > 0.00065 ? 3 : 2
        if votes >= needed { held = pending }
        return PitchFrame(midi: held, confidence: held == note ? confidence : 0, level: level, flux: flux)
    }
}

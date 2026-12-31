import AVFAudio
import CoreMedia
import Foundation
import SoundAnalysis
import os

/// Voice evidence from the Mac's built-in sound classifier. Does not transcribe,
/// record, isolate, or upload audio. Call push from a single analysis queue.
final class VocalGate {
    private let queue = DispatchQueue(label: "whale.piano.vocal", qos: .userInitiated)
    private var session: Session?

    var singing:Double {
        guard let session else{return 0}
        return session.state.withLock { state in
            guard !state.failed, state.position-state.lastResult<Int(session.rate*0.65) else{return 0}
            return state.singing
        }
    }

    func push(_ samples: [Float], sampleRate: Double) -> Double {
        guard sampleRate.isFinite, (8000...192000).contains(sampleRate) else { return 0 }
        if session?.rate != sampleRate { session = Session(rate: sampleRate) }
        guard let current = session else { return 0 }
        // SoundAnalysis may block while loading its model. Cap the amount of
        // queued input and never wait for inference on the pitch analysis path.
        let result = current.state.withLock { state -> (Double, Bool) in
            state.position += samples.count
            let fresh = state.position - state.lastResult < Int(sampleRate * 0.65)
            let score = fresh ? state.score : 0
            if samples.isEmpty || state.pending >= Int(sampleRate * 0.35) { return (score, false) }
            state.pending += samples.count
            return (score, true)
        }
        if result.1 {
            queue.async { [weak current] in
                guard let current else { return }
                autoreleasepool { current.feed(samples) }
                current.state.withLock { $0.pending -= samples.count }
            }
        }
        return result.0
    }

    private final class Session: NSObject, SNResultsObserving, @unchecked Sendable {
        struct State: Sendable {
            var score = 0.0, singing = 0.0
            var position = 0, pending = 0, lastResult = 0
            var failed = false
        }
        let rate: Double
        let state = OSAllocatedUnfairLock(initialState: State())
        private var analyzer: SNAudioStreamAnalyzer?
        private var format: AVAudioFormat?
        private var cursor: AVAudioFramePosition = 0
        private var fallback = Voicing()
        private static let vocal: Set<String> = [
            "singing", "choir_singing", "humming", "speech",
            "rapping", "yodeling", "whispering", "human_voice", "voice"
        ]

        init(rate: Double) { self.rate = rate }

        private func prepare() {
            guard let fmt = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else {
                state.withLock { $0.failed = true }
                return
            }
            do {
                let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
                request.windowDuration = CMTime(seconds: 0.72, preferredTimescale: 48_000)
                request.overlapFactor = 0.75
                let stream = SNAudioStreamAnalyzer(format: fmt)
                try stream.add(request, withObserver: self)
                format = fmt
                analyzer = stream
            } catch {
                state.withLock { $0.failed = true }
            }
        }

        func feed(_ input: [Float]) {
            if analyzer == nil && !state.withLock({ $0.failed }) { prepare() }
            if !state.withLock({ $0.failed }), let analyzer, let format,
               let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(input.count)),
               let channel = buffer.floatChannelData?[0] {
                buffer.frameLength = buffer.frameCapacity
                input.withUnsafeBufferPointer { src in
                    if let base = src.baseAddress { channel.update(from: base, count: src.count) }
                }
                analyzer.analyze(buffer, atAudioFramePosition: cursor)
                cursor += AVAudioFramePosition(input.count)
            } else if let score = fallback.push(input, rate: rate) {
                publish(score)
            }
        }

        private func publish(_ value: Double, singing:Double=0) {
            state.withLock {
                $0.score = max(0, min(value, 1))
                $0.singing = singing
                $0.lastResult = $0.position
            }
        }

        func request(_ request: SNRequest, didProduce result: SNResult) {
            guard let result = result as? SNClassificationResult else { return }
            // Apple sorts classifications by confidence. Exact names avoid
            // matching e.g. "singing_bowl" and non-human vocalizations.
            let items=result.classifications
            let voice=items.first{Self.vocal.contains($0.identifier)}?.confidence ?? 0
            let music=items.first{["singing","choir_singing","humming","yodeling"].contains($0.identifier)}?.confidence ?? 0
            let speech=items.first{["speech","whispering","rapping"].contains($0.identifier)}?.confidence ?? 0
            publish(voice,singing:music>speech*1.18 ? music:0)
        }

        func request(_ request: SNRequest, didFailWithError error: Error) {
            state.withLock { $0.failed = true; $0.score = 0 }
        }
    }

    /// Conservative periodicity and harmonic-content estimate for machines
    /// where the native model failed. Instruments can also meet this test.
    private struct Voicing {
        var data = [Double]()
        var total = 0.0, count = 0

        mutating func push(_ samples: [Float], rate: Double) -> Double? {
            let stride = max(1, Int((rate / 8000).rounded()))
            let fs = rate / Double(stride)
            var last: Double?
            for sample in samples {
                total += Double(sample)
                count += 1
                if count < stride { continue }
                data.append(total / Double(count))
                count = 0
                total = 0
                guard data.count == 480 else { continue }
                last = estimate(fs)
                data.removeAll(keepingCapacity: true)
            }
            return last
        }

        private func estimate(_ fs: Double) -> Double {
            let power = data.reduce(0) { $0 + $1 * $1 }
            guard power > 0.003 else { return 0 }
            var best = 0.0, period = 0
            for lag in Int(fs / 950)...Int(fs / 95) {
                var energy = 0.0, sum = 0.0
                for i in lag..<data.count {
                    let a = data[i], b = data[i - lag]
                    sum += a * b
                    energy += a * a + b * b
                }
                let correlation = 2 * sum / max(energy, 1e-10)
                if correlation > best + 0.025 { best = correlation; period = lag }
            }
            guard best > 0.56, period > 0 else { return 0 }
            // A pure oscillator nearly satisfies this second-order recurrence.
            let factor = 2 * cos(2 * .pi / Double(period))
            var residual = 0.0
            for i in 2..<data.count {
                let d = data[i] - factor * data[i-1] + data[i-2]
                residual += d * d
            }
            let ratio = residual / power
            guard ratio > 0.002, ratio < 0.65 else { return 0 }
            return min(0.48, (best - 0.56) * 1.3)
        }
    }
}

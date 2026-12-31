#if LOCAL_YU01
import AVFAudio
import Foundation

/// Each answer uses one entire recording, with a fixed playback rate. An
/// exhausted recording stays silent until the next note-on.
final class Yu01Voice {
    static let notes = [55,59,63,67,71,75]
    static let available = Yu01Voice().waves.allSatisfy { !$0.isEmpty }
    private let waves: [[Float]]
    private var index = 0, position = 0.0, step = 1.0
    private var target = 0.0, gain = 0.0, held = 0.0
    private var playing = false

    init(waves: [[Float]]) {
        precondition(waves.count == Self.notes.count)
        self.waves = waves
    }

    convenience init(directory: URL? = Bundle.main.resourceURL) {
        self.init(waves: Self.notes.map { note -> [Float] in
            guard let url = directory?.appendingPathComponent("ah-yu01-\(note).wav"),
                  let audio = try? AVAudioFile(forReading:url,commonFormat:.pcmFormatFloat32,interleaved:false),
                  audio.processingFormat.sampleRate == 48000, audio.processingFormat.channelCount == 1,
                  (256...144000).contains(audio.length),
                  let buffer = AVAudioPCMBuffer(pcmFormat:audio.processingFormat, frameCapacity:AVAudioFrameCount(audio.length)),
                  (try? audio.read(into:buffer)) != nil, buffer.frameLength == audio.length,
                  let data = buffer.floatChannelData?[0] else { return [] }
            return Array(UnsafeBufferPointer(start:data,count:Int(buffer.frameLength)))
        })
    }

    func set(hz: Double, level: Double) {
        guard hz > 0, level > 0 else { target = 0; held = 0; return }
        target = level
        if held == hz { return }
        held = hz
        let midi = 69 + 12 * log2(hz / 440)
        index = min(5,max(0,Int(((midi - 55) / 4).rounded())))
        step = exp2((midi - Double(Self.notes[index])) / 12)
        position = 0
        gain = 0
        playing = !waves[index].isEmpty
    }

    func render(_ out: UnsafeMutableBufferPointer<Float>) -> Bool {
        out.update(repeating:0)
        guard playing else { return true }
        let data = waves[index]
        for i in out.indices {
            let j = Int(position)
            if j >= data.count || (target == 0 && gain < 0.0001) {
                playing = false
                return i == 0
            }
            let frac = Float(position - Double(j))
            let sample = data[j] + frac * (data[min(j + 1, data.count - 1)] - data[j])
            gain += (target - gain) * (target == 0 ? 0.0015 : 0.0035)
            // Match the old voice at the menu audition level, including the attack and release.
            let tail = min(1, (Double(data.count) - position) / (240 * step))
            out[i] = sample * Float(0.428 * gain * tail)
            position += step
        }
        return false
    }
}

#endif

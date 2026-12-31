import AVFoundation
import Foundation
import os

/// One explicitly initiated microphone recording. The caller chooses whether
/// to send the returned WAV. No speech recognizer, disk or network access here.
final class PetRecording {
    enum Failure: LocalizedError {
        case denied, input, interrupted, silence, timeout, format
        var errorDescription: String? {
            switch self {
            case .denied: return "请在系统设置的「隐私与安全性 → 麦克风」中允许鲸鱼娘录音。"
            case .input: return "麦克风不可用，请检查系统声音输入设备。"
            case .interrupted: return "录音中断，本次没有发送。请检查麦克风后重试。"
            case .silence: return "没有听到清晰的声音，本次没有发送。"
            case .timeout: return "等待麦克风授权超时，请再试一次。"
            case .format: return "此输入格式不支持录音，请选用 44.1 或 48 kHz 的麦克风。"
            }
        }
    }

    protocol Source: AnyObject {
        func permission(_ reply: @escaping (Bool) -> Void)
        func listen(_ clip: Clip, end: @escaping () -> Void) throws
        func stop()
    }

    struct Limits {
        var permission: TimeInterval = 60
        var duration: TimeInterval = 12
        var waitForVoice: TimeInterval?
    }

    private final class Session {
        let clip: Clip
        let source: Source
        let completion: (Result<Data, Error>) -> Void
        var listening = false
        var timer: DispatchWorkItem?
        var silenceTimer: DispatchWorkItem?

        init(_ source: Source, _ waitForVoice: TimeInterval?, _ completion: @escaping (Result<Data, Error>) -> Void) {
            self.source = source
            clip = Clip(waitForVoice: waitForVoice)
            self.completion = completion
        }

        func stop() {
            timer?.cancel()
            silenceTimer?.cancel()
            source.stop()
            clip.clear()
        }
    }

    private let limits: Limits
    private let makeSource: () -> Source
    private var current: Session?
    var active: Bool { current != nil }

    convenience init(wake: Bool = false) {
        self.init(limits: Limits(waitForVoice: wake ? 5 : nil), makeSource: Microphone.init)
    }
    init(limits: Limits, makeSource: @escaping () -> Source) {
        self.limits = limits
        self.makeSource = makeSource
    }
    deinit { current?.stop() }

    func start(update: @escaping (String) -> Void, completion: @escaping (Result<Data, Error>) -> Void) {
        precondition(Thread.isMainThread)
        cancel()
        let session = Session(makeSource(), limits.waitForVoice, completion)
        current = session
        update("正在检查麦克风权限…")
        guard current === session else { return }
        let timeout = DispatchWorkItem { [weak self, weak session] in
            guard let self, let session, self.current === session, !session.listening else { return }
            self.complete(.failure(Failure.timeout))
        }
        session.timer = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + limits.permission, execute: timeout)
        session.source.permission { [weak self, weak session] granted in
            DispatchQueue.main.async {
                guard let self, let session, self.current === session, !session.listening else { return }
                session.timer?.cancel()
                guard granted else { return self.complete(.failure(Failure.denied)) }
                do {
                    try session.source.listen(session.clip) { [weak self, weak session] in
                        DispatchQueue.main.async {
                            guard let self, let session, self.current === session else { return }
                            self.finish()
                        }
                    }
                } catch {
                    return self.complete(.failure(error as? Failure ?? .input))
                }
                session.listening = true
                let finish = DispatchWorkItem { [weak self, weak session] in
                    guard let self, let session, self.current === session else { return }
                    self.finish()
                }
                session.timer = finish
                DispatchQueue.main.asyncAfter(deadline: .now() + min(12, self.limits.duration), execute: finish)
                if let wait = self.limits.waitForVoice {
                    // Also stop if the device is stalled and supplies no audio buffers.
                    let silence = DispatchWorkItem { [weak self, weak session] in
                        guard let self, let session, self.current === session,
                              session.clip.closeIfSilent() else { return }
                        self.finish()
                    }
                    session.silenceTimer = silence
                    DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: silence)
                    update("我在听，5 秒内没有声音就会结束。")
                } else {
                    update("正在录音，停顿后自动结束，最长 12 秒。")
                }
            }
        }
    }

    func finish() {
        precondition(Thread.isMainThread)
        guard let session = current else { return }
        complete(Result { try session.clip.wav() })
    }

    func cancel() {
        precondition(Thread.isMainThread)
        let session = current
        current = nil
        session?.stop()
    }

    private func complete(_ result: Result<Data, Error>) {
        let callback = current?.completion
        cancel()
        callback?(result)
    }

    // One writer (AVAudioEngine tap). Manual stop and device changes may race it.
    // Allocate once before installing the tap, and serialize the WAV off the tap.
    final class Clip {
        private struct PCM {
            var inputRate = 0, rate = 0, factor = 1
            var silenceLimit = Int.max
            var samples = [Int16]()
            var sum: Float = 0
            var count = 0
            var energy: Float = 0
            var recent: UInt8 = 0
            var first = 0, last = 0
            var closed = false, interrupted = false

            mutating func append(_ sample: Float) -> Bool {
                // For common high-rate interfaces average whole groups, carrying
                // incomplete groups across buffers to keep the correct duration.
                sum += sample.isFinite ? min(1, max(-1, sample)) : 0
                count += 1
                guard count == factor else { return false }
                let x = sum / Float(factor)
                sum = 0
                count = 0
                samples.append(Int16(clamping: Int((x * 32768).rounded())))
                energy += x * x
                let window = rate / 50
                if samples.count.isMultiple(of: window) {
                    // Require 80 ms of signal in six 20 ms frames before accepting
                    // a clip. A single click should not start a paid transcription.
                    let audible = energy > Float(window) * 0.005 * 0.005
                    energy = 0
                    recent = ((recent << 1) | (audible ? 1 : 0)) & 63
                    if last == 0 && recent.nonzeroBitCount >= 4 {
                        first = max(0, samples.count - 20 * window)
                        last = samples.count
                    }
                    if last > 0 && audible { last = samples.count }
                    if last > 0 && samples.count - last >= 70 * window { return true }
                }
                return samples.count >= rate * 12 || (last == 0 && samples.count >= silenceLimit)
            }
        }

        private let state = OSAllocatedUnfairLock(initialState: PCM())
        private let waitForVoice: TimeInterval?

        init(waitForVoice: TimeInterval? = nil) { self.waitForVoice = waitForVoice }

        func closeIfSilent() -> Bool {
            state.withLock { pcm in
                guard !pcm.closed, pcm.last == 0 else { return false }
                pcm.closed = true
                return true
            }
        }

        func prepare(_ format: AVAudioFormat) throws {
            let hz = format.sampleRate
            guard format.channelCount > 0, format.commonFormat == .pcmFormatFloat32,
                  hz.isFinite, (8000...384000).contains(hz), hz.rounded() == hz,
                  let rate = [48000, 44100, 32000, 24000, 22050, 16000, 8000].first(where: { Int(hz) % $0 == 0 })
            else { throw Failure.format }
            state.withLock {
                $0.inputRate = Int(hz)
                $0.rate = rate
                if let waitForVoice { $0.silenceLimit = Int(waitForVoice * Double(rate)) }
                $0.factor = Int(hz) / rate
                $0.samples.reserveCapacity(rate * 12)
            }
        }

        /// True only for the first end-of-utterance or unexpected format change.
        func receive(_ buffer: AVAudioPCMBuffer?) -> Bool {
            state.withLockUnchecked { pcm in
                guard !pcm.closed else { return false }
                guard let buffer, pcm.rate > 0, buffer.format.sampleRate == Double(pcm.inputRate),
                      let channel = buffer.floatChannelData?[0] else {
                    pcm.interrupted = true
                    pcm.closed = true
                    return true
                }
                let stride = buffer.stride
                for i in 0..<Int(buffer.frameLength) {
                    if pcm.append(channel[i * stride]) {
                        pcm.closed = true
                        return true
                    }
                }
                return false
            }
        }

        func clear() {
            state.withLock { $0 = PCM(closed: true) }
        }

        func wav() throws -> Data {
            let pcm = state.withLock { state in
                state.closed = true
                return state
            }
            guard !pcm.interrupted else { throw Failure.interrupted }
            guard pcm.last > 0 else { throw Failure.silence }
            // Keep a short margin to avoid clipping soft consonants.
            let end = min(pcm.samples.count, pcm.last + pcm.rate / 4)
            let bytes = (end - pcm.first) * 2
            var data = Data(capacity: 44 + bytes)
            func value<T: FixedWidthInteger>(_ n: T) {
                withUnsafeBytes(of: n.littleEndian) { data.append(contentsOf: $0) }
            }
            data.append(contentsOf: "RIFF".utf8)
            value(UInt32(36 + bytes))
            data.append(contentsOf: "WAVEfmt ".utf8)
            value(UInt32(16))
            value(UInt16(1))
            value(UInt16(1))
            value(UInt32(pcm.rate))
            value(UInt32(pcm.rate * 2))
            value(UInt16(2))
            value(UInt16(16))
            data.append(contentsOf: "data".utf8)
            value(UInt32(bytes))
            // Both macOS architectures are little endian.
            pcm.samples.withUnsafeBytes { data.append(contentsOf: $0[(pcm.first * 2)..<(end * 2)]) }
            return data
        }
    }

    private final class Microphone: Source {
        private var engine: AVAudioEngine?
        private var observer: NSObjectProtocol?

        func permission(_ reply: @escaping (Bool) -> Void) {
            guard Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil
            else { return reply(false) }
            let status = AVCaptureDevice.authorizationStatus(for: .audio)
            if status == .notDetermined {
                AVCaptureDevice.requestAccess(for: .audio, completionHandler: reply)
            } else { reply(status == .authorized) }
        }

        func listen(_ clip: Clip, end: @escaping () -> Void) throws {
            guard AVCaptureDevice.default(for: .audio) != nil else { throw Failure.input }
            let engine = AVAudioEngine()
            let input = engine.inputNode
            let hardware = input.inputFormat(forBus: 0)
            guard hardware.sampleRate > 0, hardware.channelCount > 0 else { throw Failure.input }
            try clip.prepare(input.outputFormat(forBus: 0))
            self.engine = engine
            input.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in
                if clip.receive(buffer) { end() }
            }
            try engine.start()
            observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
                                                               object: engine, queue: nil) { _ in
                if clip.receive(nil) { end() }
            }
        }

        func stop() {
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            engine?.stop()
            engine?.inputNode.removeTap(onBus: 0)
            engine = nil
        }
    }
}

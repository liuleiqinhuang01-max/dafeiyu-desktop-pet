import AVFoundation
import Foundation
import Speech
import os

/// One local utterance per explicit click. Only the final result may become a
/// command. Initiate and cancel from the pet's UI on the main thread.
final class PetVoiceInput {
    enum Failure: LocalizedError {
        case speechPermission, microphonePermission, unsupported, noInput, interrupted, empty, timedOut
        var errorDescription: String? {
            switch self {
            case .speechPermission: return "请在系统设置的「隐私与安全性 → 语音识别」中允许鲸鱼娘。"
            case .microphonePermission: return "请在系统设置的「隐私与安全性 → 麦克风」中允许鲸鱼娘。"
            case .unsupported: return "本机简体中文语音识别不可用。请检查中文听写资源，或改用文字。"
            case .noInput: return "无法开启麦克风。请检查系统设置中的声音输入设备。"
            case .interrupted: return "本机语音识别中断，请检查输入设备后重试。"
            case .empty: return "没听清，请再说一次。"
            case .timedOut: return "语音输入超时，请重试。"
            }
        }
    }

    protocol Source: AnyObject {
        func speechAccess(_ reply: @escaping (Bool) -> Void)
        func microphoneAccess(_ reply: @escaping (Result<Void, Failure>) -> Void)
        func listen(_ receive: @escaping (Result<String, Failure>, Bool) -> Void) throws
        func endAudio()
        func stop()
    }

    struct Limits {
        var permission: TimeInterval = 60
        var listening: TimeInterval = 18
        var pause: TimeInterval = 3.0
        var finalizing: TimeInterval = 5
    }

    private enum Stage { case speech, microphone, listening, finalizing }
    private final class Session {
        let source: Source
        let update: (String) -> Void
        let completion: (Result<String, Error>) -> Void
        var stage = Stage.speech
        var deadline: DispatchWorkItem?
        var pause: DispatchWorkItem?
        var partial = ""

        init(_ source: Source, _ update: @escaping (String) -> Void,
             _ completion: @escaping (Result<String, Error>) -> Void) {
            self.source = source
            self.update = update
            self.completion = completion
        }

        func stop() {
            deadline?.cancel()
            pause?.cancel()
            source.stop()
        }
    }

    private let limits: Limits
    private let makeSource: () -> Source
    private var current: Session?
    var wakeTimeout:TimeInterval?
    var active: Bool { current != nil }

    convenience init() { self.init(limits: Limits(), makeSource: LocalDictation.init) }
    init(limits: Limits, makeSource: @escaping () -> Source) {
        self.limits = limits
        self.makeSource = makeSource
    }

    deinit { current?.stop() }

    func start(update: @escaping (String) -> Void, completion: @escaping (Result<String, Error>) -> Void) {
        precondition(Thread.isMainThread)
        cancel()
        let session = Session(makeSource(), update, completion)
        current = session
        setDeadline(session, limits.permission)
        update("正在检查语音识别权限…")
        guard current === session else { return }
        session.source.speechAccess { [weak self, weak session] allowed in
            DispatchQueue.main.async {
                guard let self, let session, self.current === session, session.stage == .speech else { return }
                guard allowed else { return self.complete(.failure(Failure.speechPermission)) }
                self.checkMicrophone(session)
            }
        }
    }

    private func checkMicrophone(_ session: Session) {
        session.stage = .microphone
        session.update("正在检查麦克风权限…")
        guard current === session else { return }
        session.source.microphoneAccess { [weak self, weak session] result in
            DispatchQueue.main.async {
                guard let self, let session, self.current === session, session.stage == .microphone else { return }
                do {
                    try result.get()
                    try self.listen(session)
                } catch {
                    self.complete(.failure(error))
                }
            }
        }
    }

    private func listen(_ session: Session) throws {
        try session.source.listen { [weak self, weak session] result, isFinal in
            DispatchQueue.main.async {
                guard let self, let session, self.current === session else { return }
                switch result {
                case .failure(let error): self.complete(.failure(error))
                case .success(let text):
                    let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if isFinal {
                        self.complete(words.isEmpty ? .failure(Failure.empty) : .success(words))
                    } else if session.stage == .listening, !words.isEmpty, words != session.partial {
                        session.partial = words
                        session.pause?.cancel()
                        session.pause = self.after(self.limits.pause, session) { $0.finish() }
                        session.update(words)
                    }
                }
            }
        }
        session.stage = .listening
        setDeadline(session, limits.listening)
        if let timeout=wakeTimeout {
            session.pause = after(timeout, session) {
                if $0.current?.partial.isEmpty==true && $0.current?.stage == .listening { $0.complete(.failure(Failure.empty)) }
            }
        }
        session.update("正在听，请说话…")
    }

    /// Stop capturing now. Wait only for the recognizer's final transcript.
    func finish() {
        precondition(Thread.isMainThread)
        guard let session = current, session.stage != .finalizing else { return }
        guard session.stage == .listening else { return complete(.failure(Failure.empty)) }
        session.stage = .finalizing
        session.pause?.cancel()
        session.source.endAudio()
        setDeadline(session, limits.finalizing)
        session.update("正在确认识别结果…")
    }

    func cancel() {
        precondition(Thread.isMainThread)
        let session = current
        current = nil
        session?.stop()
    }

    private func complete(_ result: Result<String, Error>) {
        let completion = current?.completion
        cancel()
        completion?(result)
    }

    private func setDeadline(_ session: Session, _ delay: TimeInterval) {
        session.deadline?.cancel()
        session.deadline = after(delay, session) { input in
            if input.current?.stage == .listening { input.finish() }
            else { input.complete(.failure(Failure.timedOut)) }
        }
    }

    private func after(_ delay: TimeInterval, _ session: Session,
                       _ action: @escaping (PetVoiceInput) -> Void) -> DispatchWorkItem {
        let item = DispatchWorkItem { [weak self, weak session] in
            guard let self, let session, self.current === session else { return }
            action(self)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        return item
    }
}

/// A fresh engine per utterance. This source never shares a tap with the
/// system audio accompaniment and never loads an online speech recognizer.
private final class LocalDictation: PetVoiceInput.Source {
    typealias Failure = PetVoiceInput.Failure
    private var recognizer: SFSpeechRecognizer?
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var observer: NSObjectProtocol?
    private let accepting = OSAllocatedUnfairLock(initialState: true)

    func speechAccess(_ reply: @escaping (Bool) -> Void) {
        guard Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") != nil else {
            return reply(false)
        }
        let status = SFSpeechRecognizer.authorizationStatus()
        if status == .notDetermined {
            SFSpeechRecognizer.requestAuthorization { reply($0 == .authorized) }
        } else { reply(status == .authorized) }
    }

    func microphoneAccess(_ reply: @escaping (Result<Void, Failure>) -> Void) {
        guard Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil else {
            return reply(.failure(.microphonePermission))
        }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")),
              recognizer.locale.language.languageCode == "zh", recognizer.locale.region == "CN",
              recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else {
            return reply(.failure(.unsupported))
        }
        self.recognizer = recognizer
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        if status == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { reply($0 ? .success(()) : .failure(.microphonePermission)) }
        } else { reply(status == .authorized ? .success(()) : .failure(.microphonePermission)) }
    }

    func listen(_ receive: @escaping (Result<String, Failure>, Bool) -> Void) throws {
        guard let recognizer, recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else {
            throw Failure.unsupported
        }
        guard AVCaptureDevice.default(for: .audio) != nil else { throw Failure.noInput }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        for format in [input.inputFormat(forBus: 0), input.outputFormat(forBus: 0)] {
            guard format.sampleRate.isFinite, format.sampleRate > 0, format.channelCount > 0 else {
                throw Failure.noInput
            }
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        request.contextualStrings = ["大肥鱼", "鱼鱼酱", "鱼鱼姐", "弹琴", "演奏", "唱歌", "聊天", "接着弹", "卡农", "致爱丽丝", "下一首", "停止"]
        self.request = request
        self.engine = engine
        task = recognizer.recognitionTask(with: request) { result, error in
            if let result {
                receive(.success(result.bestTranscription.formattedString), result.isFinal)
                if result.isFinal { return }
            }
            if let error = error as NSError? {
                receive(.failure(error.code == 1110 ? .empty : .interrupted), true)
            }
        }
        input.installTap(onBus: 0, bufferSize: 2048, format: nil) { [accepting] buffer, _ in
            accepting.withLockUnchecked { if $0 { request.append(buffer) } }
        }
        do { try engine.start() }
        catch { throw Failure.noInput }
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
                                                          object: engine, queue: nil) { [accepting] _ in
            if accepting.withLock({ $0 }) { receive(.failure(.interrupted), true) }
        }
    }

    func endAudio() {
        guard let engine else { return }
        accepting.withLock { $0 = false }
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        self.engine = nil
        request?.endAudio()
        request = nil
    }

    func stop() {
        endAudio()
        task?.cancel()
        task = nil
        recognizer = nil
    }
}

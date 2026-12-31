import AppKit
import AVFoundation
import Speech
import os

/// Explicitly armed, local, one-shot keyword detection. No audio or transcript
/// leaves the source. The owner decides if and when to rearm after a hit.
final class PetWake {
    enum Failure: String, Error {
        case speech = "请在「隐私与安全性 → 语音识别」中允许鲸鱼娘。"
        case microphone = "请在「隐私与安全性 → 麦克风」中允许鲸鱼娘。"
        case unavailable = "请先在本机启用简体中文听写并确认离线识别可用。"
        case input = "唤醒麦克风不可用，请检查系统声音输入设备后重新开启。"
        case recognition = "本机唤醒识别中断，请重新开启。"
        case timeout = "等待唤醒授权超时，请重新开启。"
    }
    enum Event: Equatable {
        case hit, end, retry, failed(Failure)
        case keyword(String, Bool)
    }
    protocol Source: AnyObject {
        func authorize(_ reply: @escaping (Result<Void, Failure>) -> Void)
        func listen(_ receive: @escaping (Event) -> Void) throws
        func endRecognition()
        func finishAudio()
        func stop()
    }
    struct Timing {
        var permission: TimeInterval = 60
        var rotation: TimeInterval = 43
        var restart: TimeInterval = 0.15
        var wake: TimeInterval = 0.8
        var commandWait: TimeInterval = 3.0
        var commandPause: TimeInterval = 2.6
        var commandLimit: TimeInterval = 18
        var finalizing: TimeInterval = 4
    }

    // Search only recent characters of this partial result. Never concatenate
    // unrelated conversations or retain a growing transcript between requests.
    // Only suffix after the most recent wake word is allowed outside the ASR
    // callback; nothing before it is stored, sent or displayed.
    static func commandSuffix(_ words: String) -> String? {
        let chars = Array(words)
        var state = 0
        var end: Int?
        for i in max(0, chars.count - 512)..<chars.count {
            let char = chars[i]
            if char.isWhitespace { continue }
            if state == 2 && ["鱼","魚","渔","漁"].contains(char) {
                end = i + 1
                state = 0
                continue
            }
            if char == "大" { state = 1 }
            else if state == 1 && ["肥","飞","飛"].contains(char) { state = 2 }
            else { state = 0 }
        }
        guard let end, chars.count - end <= 256 else { return nil }
        return String(chars[end...]).trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
    }

    static func matches(_ words: String) -> Bool { commandSuffix(String(words.suffix(64))) != nil }

    static func classify(_ error: NSError) -> Event {
        switch (error.domain, error.code) {
        case ("kAFAssistantErrorDomain", 1110), (NSURLErrorDomain, NSURLErrorTimedOut): return .end
        case ("kLSRErrorDomain", 102), ("kLSRErrorDomain", 201): return .failed(.unavailable)
        case ("kAFAssistantErrorDomain", 1700): return .failed(.speech)
        default: return .retry
        }
    }

    private final class Session {
        let ready: () -> Void, hit: () -> Void, failure: (String) -> Void
        let command: ((String) -> Void)?
        let heard: ((String) -> Void)?
        var commandStarted: Date?
        var phrase = ""
        var finalizing = false
        var source: Source?
        var epoch = UUID()
        var timer: DispatchWorkItem?
        var notified = false
        var failures = 0

        init(_ ready: @escaping () -> Void, _ hit: @escaping () -> Void, _ failure: @escaping (String) -> Void,
             _ command: ((String) -> Void)?, _ heard: ((String) -> Void)?) {
            self.ready = ready
            self.hit = hit
            self.failure = failure
            self.command = command
            self.heard = heard
        }
        func invalidate() {
            epoch = UUID()
            timer?.cancel()
            timer = nil
        }
        func releaseInput() {
            invalidate()
            source?.stop()
            source = nil
        }
    }

    private let timing: Timing
    private let center: NotificationCenter
    private let makeSource: () -> Source
    private var observers = [NSObjectProtocol]()
    private var suspended = Set<Notification.Name>()
    private var current: Session?
    var active: Bool { current != nil }

    convenience init() {
        self.init(timing: Timing(), center: NSWorkspace.shared.notificationCenter, makeSource: Microphone.init)
    }

    init(timing: Timing, center: NotificationCenter, makeSource: @escaping () -> Source) {
        self.timing = timing
        self.center = center
        self.makeSource = makeSource
        let pairs = [
            (NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification),
            (NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification),
            (NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification)
        ]
        for (pause, resume) in pairs {
            observers.append(center.addObserver(forName: pause, object: nil, queue: .main) { [weak self] _ in
                guard let self, self.suspended.insert(pause).inserted else { return }
                self.current?.releaseInput()
            })
            observers.append(center.addObserver(forName: resume, object: nil, queue: .main) { [weak self] _ in
                guard let self, self.suspended.remove(pause) != nil, self.suspended.isEmpty,
                      let session = self.current else { return }
                self.schedule(session, after: self.timing.wake) { $0.arm($1) }
            })
        }
    }

    deinit {
        for token in observers { center.removeObserver(token) }
        current?.releaseInput()
    }

    func start(ready: @escaping () -> Void, hit: @escaping () -> Void, failure: @escaping (String) -> Void,
               command: ((String) -> Void)? = nil, heard: ((String) -> Void)? = nil) {
        precondition(Thread.isMainThread)
        stop()
        let session = Session(ready, hit, failure, command, heard)
        current = session
        if suspended.isEmpty { arm(session) }
    }

    func stop() {
        precondition(Thread.isMainThread)
        let old = current
        current = nil
        old?.releaseInput()
    }

    private func fail(_ reason: Failure) {
        let reply = current?.failure
        stop()
        reply?(reason.rawValue)
    }

    private func schedule(_ session: Session, after delay: TimeInterval,
                          _ run: @escaping (PetWake, Session) -> Void) {
        let epoch = session.epoch
        let timer = DispatchWorkItem { [weak self, weak session] in
            guard let self, let session, self.current === session, session.epoch == epoch else { return }
            run(self, session)
        }
        session.timer?.cancel()
        session.timer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: timer)
    }

    private func arm(_ session: Session) {
        session.invalidate()
        let source = makeSource()
        session.source = source
        session.failures = 0
        let epoch = session.epoch
        schedule(session, after: timing.permission) { owner, _ in owner.fail(.timeout) }
        source.authorize { [weak self, weak session] result in
            DispatchQueue.main.async {
                guard let self, let session, self.current === session, session.epoch == epoch else { return }
                switch result {
                case .success: self.listen(session)
                case .failure(let reason): self.fail(reason)
                }
            }
        }
    }

    private func listen(_ session: Session) {
        guard let source = session.source else { return }
        session.invalidate()
        session.commandStarted = nil
        session.phrase = ""
        session.finalizing = false
        let epoch = session.epoch
        do {
            try source.listen { [weak self, weak session] event in
                DispatchQueue.main.async {
                    guard let self, let session, self.current === session, session.epoch == epoch else { return }
                    switch event {
                    case .hit:
                        self.stop() // Stop the tap before the owner's command recorder can start.
                        session.hit()
                    case .failed(let reason): self.fail(reason)
                    case .keyword(let phrase, let final):
                        self.acceptCommand(session, phrase: phrase, final: final)
                    case .end:
                        if session.commandStarted != nil { self.finishWake(session, phrase: nil) }
                        else { self.rotate(session, delay: self.timing.restart) }
                    case .retry:
                        if session.commandStarted != nil { self.finishWake(session, phrase: nil) }
                        else { self.retry(session) }
                    }
                }
            }
        } catch {
            let reason = (error as? Failure) ?? .input
            if reason == .recognition { retry(session) } else { fail(reason) }
            return
        }
        schedule(session, after: timing.rotation) { $0.rotate($1, delay: 0) }
        if !session.notified {
            session.notified = true
            session.ready()
        }
    }

    private func finishWake(_ session: Session, phrase: String?) {
        stop()
        if let phrase, !phrase.isEmpty, let command = session.command { command(phrase) }
        else { session.hit() }
    }

    private func acceptCommand(_ session: Session, phrase: String, final: Bool) {
        guard session.command != nil else { finishWake(session, phrase: nil); return }
        if final { finishWake(session, phrase: phrase); return }
        guard !session.finalizing else { return }
        let first = session.commandStarted == nil
        if first { session.commandStarted = Date() }
        guard first || phrase != session.phrase else { return }
        session.phrase = phrase
        session.heard?(phrase)
        let remaining = max(0, timing.commandLimit - Date().timeIntervalSince(session.commandStarted!))
        schedule(session, after: min(remaining, phrase.isEmpty ? timing.commandWait : timing.commandPause)) { owner, item in
            // Ask for a final transcript without replacing the mic/recognizer.
            // Never execute an unfinished partial, particularly stop/play actions.
            item.finalizing = true
            item.source?.finishAudio()
            owner.schedule(item, after: owner.timing.finalizing) { $0.finishWake($1, phrase: nil) }
        }
    }

    private func rotate(_ session: Session, delay: TimeInterval) {
        session.invalidate()
        session.source?.endRecognition()
        session.failures = 0
        if delay == 0 { listen(session) }
        else { schedule(session, after: delay) { $0.listen($1) } }
    }

    private func retry(_ session: Session) {
        session.failures += 1
        guard session.failures <= 3 else { return fail(.recognition) }
        session.invalidate()
        session.source?.endRecognition()
        schedule(session, after: timing.restart * Double(1 << session.failures)) { $0.listen($1) }
    }

    /// One input tap per arm, with a new on-device request each cycle. No
    /// buffering across rotations, file writes or fallback to network ASR.
    private final class Microphone: Source {
        private var closed = false
        private var recognizer: SFSpeechRecognizer?
        private var engine: AVAudioEngine?
        private var task: SFSpeechRecognitionTask?
        private var observer: NSObjectProtocol?
        private let pipe = OSAllocatedUnfairLock(uncheckedState: Optional<SFSpeechAudioBufferRecognitionRequest>.none)

        func authorize(_ reply: @escaping (Result<Void, Failure>) -> Void) {
            guard Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") != nil else {
                return reply(.failure(.speech))
            }
            let next: (SFSpeechRecognizerAuthorizationStatus) -> Void = { [weak self] status in
                DispatchQueue.main.async {
                    guard let self, !self.closed else { return }
                    guard status == .authorized else { return reply(.failure(.speech)) }
                    self.authorizeInput(reply)
                }
            }
            let status = SFSpeechRecognizer.authorizationStatus()
            if status == .notDetermined { SFSpeechRecognizer.requestAuthorization(next) }
            else { next(status) }
        }

        private func authorizeInput(_ reply: @escaping (Result<Void, Failure>) -> Void) {
            guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")),
                  recognizer.locale.language.languageCode == "zh", recognizer.locale.region == "CN",
                  recognizer.supportsOnDeviceRecognition else { return reply(.failure(.unavailable)) }
            self.recognizer = recognizer
            guard Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil else {
                return reply(.failure(.microphone))
            }
            let status = AVCaptureDevice.authorizationStatus(for: .audio)
            if status == .notDetermined {
                AVCaptureDevice.requestAccess(for: .audio) { reply($0 ? .success(()) : .failure(.microphone)) }
            } else { reply(status == .authorized ? .success(()) : .failure(.microphone)) }
        }

        func listen(_ receive: @escaping (Event) -> Void) throws {
            guard SFSpeechRecognizer.authorizationStatus() == .authorized else { throw Failure.speech }
            guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { throw Failure.microphone }
            guard let recognizer, recognizer.supportsOnDeviceRecognition else { throw Failure.unavailable }
            guard recognizer.isAvailable else { throw Failure.recognition }
            if engine == nil {
                guard AVCaptureDevice.default(for: .audio) != nil else { throw Failure.input }
                let audio = AVAudioEngine()
                let input = audio.inputNode
                for format in [input.inputFormat(forBus: 0), input.outputFormat(forBus: 0)] {
                    guard format.sampleRate.isFinite, format.sampleRate > 0, format.channelCount > 0 else {
                        throw Failure.input
                    }
                }
                input.installTap(onBus: 0, bufferSize: 2048, format: nil) { [pipe] buffer, _ in
                    pipe.withLockUnchecked { $0?.append(buffer) }
                }
                engine = audio
                try audio.start()
            }
            guard let engine, engine.isRunning else { throw Failure.input }
            observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
                                                               object: engine, queue: nil) { _ in receive(.failed(.input)) }
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.requiresOnDeviceRecognition = true
            request.shouldReportPartialResults = true
            request.taskHint = .dictation
            request.contextualStrings = ["大肥鱼", "大肥渔", "大肥魚", "大肥漁", "鱼鱼酱", "鱼鱼姐", "弹琴", "唱歌", "聊天", "下一首", "暂停"]
            task = recognizer.recognitionTask(with: request) { result, error in
                if let result, let phrase = PetWake.commandSuffix(result.bestTranscription.formattedString) {
                    receive(.keyword(phrase, result.isFinal))
                    if result.isFinal { return }
                } else if let result, result.isFinal { receive(.end); return }
                if let error { receive(PetWake.classify(error as NSError)) }
            }
            pipe.withLockUnchecked { $0 = request }
        }

        func finishAudio() {
            let request = pipe.withLockUnchecked { value in defer { value = nil }; return value }
            request?.endAudio()
        }

        func endRecognition() {
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            let request = pipe.withLockUnchecked { value in defer { value = nil }; return value }
            request?.endAudio()
            task?.cancel()
            task = nil
        }

        func stop() {
            closed = true
            endRecognition()
            engine?.stop()
            engine?.inputNode.removeTap(onBus: 0)
            engine = nil
            recognizer = nil
        }
    }
}

extension PetWake.Source { func finishAudio() { endRecognition() } }

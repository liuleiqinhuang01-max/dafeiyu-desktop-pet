// swiftc -swift-version 5 -parse-as-library Sources/PetVoiceInput.swift Tests/VoiceInput.swift -o /tmp/PetVoiceInputTest
// /tmp/PetVoiceInputTest
// The fake source has no recognizer, audio engine, microphone or authorization request.
import Foundation

@main
enum VoiceInputTest {
    typealias Failure = PetVoiceInput.Failure
    final class Fake: PetVoiceInput.Source {
        var speech: ((Bool) -> Void)?
        var mic: ((Result<Void, Failure>) -> Void)?
        var event: ((Result<String, Failure>, Bool) -> Void)?
        var startupFailure: Failure?
        var ended = 0, stopped = 0

        func speechAccess(_ reply: @escaping (Bool) -> Void) { speech = reply }
        func microphoneAccess(_ reply: @escaping (Result<Void, Failure>) -> Void) { mic = reply }
        func listen(_ receive: @escaping (Result<String, Failure>, Bool) -> Void) throws {
            event = receive
            if let startupFailure { throw startupFailure }
        }
        func endAudio() { ended += 1 }
        func stop() { stopped += 1 }
    }

    static func waitFor(_ condition: () -> Bool) {
        let deadline = Date(timeIntervalSinceNow: 2)
        while !condition() {
            precondition(Date() < deadline)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
        }
    }

    static func drain() {
        var done = false
        DispatchQueue.main.async { done = true }
        waitFor { done }
    }

    static func main() {
        var sources = [Fake](), states = [String](), words = [String](), failures = [Failure]()
        let input = PetVoiceInput(limits: .init(permission: 0.25, listening: 0.25, pause: 0.06, finalizing: 0.1)) {
            let source = Fake()
            sources.append(source)
            return source
        }
        func start() -> Fake {
            input.start(update: {
                precondition(Thread.isMainThread && input.active)
                states.append($0)
            }, completion: { result in
                precondition(Thread.isMainThread && !input.active)
                switch result {
                case .success(let text): words.append(text)
                case .failure(let error): failures.append(error as! Failure)
                }
            })
            precondition(input.active)
            return sources.last!
        }
        func grantedSpeech() -> Fake {
            let f = start()
            f.speech?(true)
            waitFor { f.mic != nil }
            return f
        }
        func listening() -> Fake {
            let f = grantedSpeech()
            f.mic?(.success(()))
            waitFor { f.event != nil }
            return f
        }
        precondition(!input.active && sources.isEmpty)
        input.finish()
        input.cancel()
        let first = start()
        input.cancel()
        first.speech?(true)
        drain()
        precondition(first.mic == nil && first.stopped == 1 && !input.active)
        let waiting = grantedSpeech()
        input.finish()
        waiting.mic?(.success(()))
        drain()
        precondition(waiting.event == nil && failures == [.empty])
        failures.removeAll()
        let noSpeech = start()
        noSpeech.speech?(false)
        drain()
        precondition(noSpeech.mic == nil && !input.active)
        for reason in [Failure.microphonePermission, .unsupported] {
            let f = grantedSpeech()
            f.mic?(.failure(reason))
            drain()
            precondition(f.event == nil && !input.active)
        }
        let missing = grantedSpeech()
        missing.startupFailure = .noInput
        missing.mic?(.success(()))
        drain()
        precondition(missing.stopped == 1 && failures == [.speechPermission, .microphonePermission, .unsupported, .noInput])
        print("PASS no implicit access, cancellation during permission prompts, denial, unavailable dictation, no microphone")

        let old = listening()
        old.event?(.success("丢弃"), false)
        old.event?(.success("旧指令"), true)
        let fresh = listening()
        precondition(old.stopped == 1 && words.isEmpty && !states.contains("丢弃"))
        old.event?(.failure(.interrupted), true)
        fresh.event?(.success("弹"), false)
        drain()
        precondition(input.active && states.last == "弹" && words.isEmpty)
        input.finish()
        input.finish()
        precondition(input.active && fresh.ended == 1)
        fresh.event?(.success("  弹卡农  "), true)
        fresh.event?(.failure(.interrupted), true)
        drain()
        precondition(words == ["弹卡农"] && !input.active && fresh.stopped == 1 && failures.count == 4)
        let cancelled = listening()
        let count = states.count
        input.cancel()
        input.cancel()
        cancelled.event?(.success("取消"), false)
        cancelled.event?(.success("取消后"), true)
        drain()
        precondition(!input.active && states.count == count && words == ["弹卡农"])
        print("PASS restart, stale callbacks, duplicate finish/cancel, display-only partials, single final transcript")

        failures.removeAll()
        let silent = listening()
        silent.event?(.success("  "), true)
        drain()
        let lost = listening()
        lost.event?(.failure(.interrupted), true)
        drain()
        let stalled = listening()
        stalled.event?(.success("弹"), false)
        waitFor { stalled.ended == 1 }
        precondition(input.active)
        waitFor { !input.active }
        stalled.event?(.success("迟到"), true)
        let limit = listening()
        waitFor { limit.ended == 1 }
        limit.event?(.success("下一首"), true)
        drain()
        let never = start()
        waitFor { !input.active }
        never.speech?(true)
        drain()
        precondition(never.mic == nil && words == ["弹卡农", "下一首"])
        precondition(failures == [.empty, .interrupted, .timedOut, .timedOut])
        print("PASS silence, input loss, inactivity, bounded listening, finalization and permission timeouts")

        input.start(update: { _ in input.cancel() }, completion: { _ in preconditionFailure() })
        precondition(!input.active && sources.last?.speech == nil)
        var transient: PetVoiceInput? = PetVoiceInput(limits: .init()) {
            let f = Fake()
            sources.append(f)
            return f
        }
        transient?.start(update: { _ in }, completion: { _ in preconditionFailure() })
        transient = nil
        precondition(sources.allSatisfy { $0.stopped == 1 })
        print("PASS synchronous cancellation from update, deinit, all fake sessions released exactly once")
    }
}

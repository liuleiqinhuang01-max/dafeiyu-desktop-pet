// swiftc -swift-version 5 -parse-as-library Sources/PetWake.swift Tests/Wake.swift -o /tmp/PetWakeTest
// /tmp/PetWakeTest
// Synthetic events only. Never accesses user authorization, devices or the real workspace center.
import AppKit
import Foundation

@main
enum WakeTest {
    typealias Failure = PetWake.Failure
    typealias Event = PetWake.Event

    final class Fake: PetWake.Source {
        var authorization: ((Result<Void, Failure>) -> Void)?
        var tasks = [(Event) -> Void]()
        var startingError: Failure?
        var tapped = false, listening = false
        var releases = 0, rotations = 0, finishes = 0

        func authorize(_ reply: @escaping (Result<Void, Failure>) -> Void) { authorization = reply }
        func listen(_ receive: @escaping (Event) -> Void) throws {
            precondition(releases == 0 && !listening)
            if let startingError { throw startingError }
            tasks.append(receive)
            tapped = true
            listening = true
        }
        func endRecognition() {
            if listening { rotations += 1 }
            listening = false
        }
        func finishAudio() { finishes += 1 }
        func stop() {
            releases += 1
            tapped = false
            endRecognition()
        }
    }

    static func wait(_ condition: () -> Bool) {
        let deadline = Date(timeIntervalSinceNow: 2)
        while !condition() {
            precondition(Date() < deadline)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.003))
        }
    }

    static func drain() {
        var done = false
        DispatchQueue.main.async { done = true }
        wait { done }
    }

    static func main() {
        for words in ["大肥鱼", "大肥渔", "大肥魚", "大肥漁", "大 肥 鱼", " 大　肥\t鱼 ",
                      "你好，大肥鱼。", String(repeating: "无", count: 200) + "大肥鱼"] {
            precondition(PetWake.matches(words))
        }
        for words in ["", "大肥", "大大鱼", "肥鱼", "大。肥鱼", "大鲸鱼", "大肥那条鱼", "大肥鱼" + String(repeating: "无", count: 64)] {
            precondition(!PetWake.matches(words))
        }
        precondition(PetWake.classify(NSError(domain: "kAFAssistantErrorDomain", code: 1110)) == .end)
        precondition(PetWake.classify(NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)) == .end)
        precondition(PetWake.classify(NSError(domain: "kLSRErrorDomain", code: 102)) == .failed(.unavailable))
        precondition(PetWake.classify(NSError(domain: "kAFAssistantErrorDomain", code: 1700)) == .failed(.speech))
        print("PASS wake word, variants, spacing, bounded recent text, silence and authorization errors")

        let center = NotificationCenter()
        var sources = [Fake]()
        let timing = PetWake.Timing(permission: 0.15, rotation: 0.12, restart: 0.008, wake: 0.01)
        let wake = PetWake(timing: timing, center: center) {
            let f = Fake()
            sources.append(f)
            return f
        }
        var ready = 0, hits = 0, errors = [String]()
        func start() {
            wake.start(ready: {
                precondition(Thread.isMainThread && wake.active && sources.last!.tapped)
                ready += 1
            }, hit: {
                precondition(Thread.isMainThread && !wake.active && sources.allSatisfy { !$0.tapped })
                hits += 1
            }, failure: {
                precondition(Thread.isMainThread && !wake.active && sources.allSatisfy { !$0.tapped })
                errors.append($0)
            })
        }
        func arm() -> Fake {
            start()
            let source = sources.last!
            source.authorization?(.success(()))
            wait { source.listening }
            return source
        }
        precondition(!wake.active && sources.isEmpty)
        start()
        let old = sources.last!
        wake.stop()
        wake.stop()
        old.authorization?(.success(()))
        drain()
        precondition(old.tasks.isEmpty && old.releases == 1)
        for why in [Failure.speech, .microphone, .unavailable] {
            start()
            sources.last!.authorization?(.failure(why))
            wait { !wake.active }
            precondition(errors.last == why.rawValue)
        }
        start()
        sources.last!.startingError = .input
        sources.last!.authorization?(.success(()))
        wait { !wake.active }
        precondition(errors.last == Failure.input.rawValue)
        start()
        wait { !wake.active }
        precondition(errors.last == Failure.timeout.rawValue && ready == 0 && hits == 0)
        print("PASS no implicit access, cancellation during authorization, denial, missing resources, device and permission timeout")
        errors.removeAll()

        let first = arm()
        let stale = first.tasks.last!
        stale(.hit)
        let live = arm()
        precondition(!first.tapped && hits == 0 && ready == 2)
        stale(.failed(.input))
        let initial = live.tasks.last!
        initial(.end)
        initial(.hit)
        wait { live.tasks.count == 2 }
        precondition(live.tapped && hits == 0)
        for _ in 0..<12 {
            let count = live.tasks.count
            live.tasks.last?(.end)
            wait { live.tasks.count > count }
            precondition(wake.active && live.tapped)
        }
        let before = live.rotations
        wait { live.rotations > before }
        precondition(live.listening && ready == 2 && errors.isEmpty)
        let finish = live.tasks.last!
        finish(.hit)
        finish(.hit)
        finish(.failed(.input))
        wait { !wake.active }
        drain()
        precondition(hits == 1 && errors.isEmpty && live.releases == 1 && sources.last === live)
        print("PASS stale callbacks, silence cycles, timed rotation, single hit after tap release with no automatic rearm")

        let interrupted = arm()
        for _ in 0..<3 {
            let count = interrupted.tasks.count
            interrupted.tasks.last?(.retry)
            wait { interrupted.tasks.count > count }
        }
        interrupted.tasks.last?(.retry)
        wait { !wake.active }
        precondition(errors == [Failure.recognition.rawValue])
        let lost = arm()
        lost.tasks.last?(.failed(.input))
        wait { !wake.active }
        precondition(errors.last == Failure.input.rawValue)
        print("PASS bounded transient retries, hard error release")

        let sleep = arm()
        let notifications = ready
        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        center.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        center.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        sleep.tasks.last?(.hit)
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        center.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.035))
        precondition(wake.active && !sleep.tapped && sources.last === sleep && hits == 1)
        center.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        wait { sources.last !== sleep }
        let resumed = sources.last!
        resumed.authorization?(.success(()))
        wait { resumed.listening }
        precondition(ready == notifications)
        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        wake.stop()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.045))
        precondition(sources.last === resumed && !wake.active && hits == 1)
        precondition(sources.allSatisfy { $0.releases == 1 && !$0.tapped })
        print("PASS nested system, screen and user sleep, stale wake suppression, stop during resume")
        precondition(PetWake.commandSuffix("无关内容。大肥鱼，今天怎么样？") == "今天怎么样")
        precondition(PetWake.commandSuffix("大肥鱼") == "")
        precondition(PetWake.commandSuffix("大飞鱼，今天聊聊天") == "今天聊聊天")
        precondition(PetWake.commandSuffix("没有唤醒词") == nil)
        var phrases=[String](), partials=[String]()
        let fast=PetWake(timing:.init(permission:0.15,rotation:1,restart:0.01,wake:0.01,
                                      commandWait:0.08,commandPause:0.06,commandLimit:0.2,finalizing:0.1),
                         center:NotificationCenter()) {
            let f=Fake();sources.append(f);return f
        }
        func sameArm()->Fake {
            fast.start(ready:{},hit:{hits+=1},failure:{errors.append($0)},command:{phrases.append($0)},heard:{partials.append($0)})
            let f=sources.last!
            f.authorization?(.success(()));wait{f.listening};return f
        }
        let f=sameArm()
        let emit=f.tasks.last!
        emit(.keyword("",false))
        emit(.keyword("今",false))
        emit(.keyword("今天怎么样",false))
        wait{f.finishes==1}
        precondition(fast.active && phrases.isEmpty && partials.last=="今天怎么样")
        emit(.keyword("今天怎么样",true))
        wait{!fast.active}
        precondition(phrases==["今天怎么样"] && !f.tapped)
        emit(.keyword("重复",true));drain()
        precondition(phrases.count==1)
        let separate=sameArm()
        separate.tasks.last?(.keyword("",true));wait{!fast.active}
        precondition(hits==2 && phrases.count==1)
        let incomplete=sameArm()
        incomplete.tasks.last?(.keyword("可能误识别",false))
        wait{incomplete.finishes==1}
        wait{!fast.active}
        precondition(phrases.count==1 && hits==3)
        print("PASS same-utterance wake plus command, final-only, separate wake fallback, no partial execution")

    }
}

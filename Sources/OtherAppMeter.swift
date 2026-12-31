import AppKit
import Darwin

/// Local, aggregate inputs only. No app metadata or process history leaves the sampler.
final class OtherAppMeter {
    struct Reading: Sendable {
        let cpu: Double?, memory: Double?
    }

    struct Counter {
        let birth: UInt64, ticks: UInt64, footprint: UInt64
    }

    // Lives on the utility queue. A missing process drops out of the baseline
    // immediately, so its return cannot charge multiple intervals to one beat.
    struct History {
        private var previous = [pid_t: Counter]()
        private var last: UInt64?

        mutating func read(_ values: [pid_t: Counter], at now: UInt64,
                           ticksPerSecond: Double, cores: Int, ram: UInt64) -> Reading {
            defer { previous = values; last = now }
            let elapsed = last.flatMap { now > $0 ? Double(now - $0) : nil } ?? 0
            let seconds = elapsed / ticksPerSecond
            var bytes = 0.0, busy = 0.0, matched = false
            for (pid, current) in values {
                bytes += Double(current.footprint)
                guard let old = previous[pid], old.birth == current.birth,
                      current.ticks >= old.ticks else { continue }
                busy += Double(current.ticks - old.ticks)
                matched = true
            }
            // Both proc_pid_rusage and mach_continuous_time use Mach ticks.
            // The continuous clock includes sleep. Rebase after long gaps.
            let valid = matched && cores > 0 && (0.5...6.0).contains(seconds)
            return Reading(cpu: valid ? min(1, busy / elapsed / Double(cores)) : nil,
                           memory: ram > 0 && !values.isEmpty ? min(1, bytes / Double(ram)) : nil)
        }
    }

    static func otherProcesses(apps: Set<pid_t>, excluded: Set<pid_t>,
                               children: (pid_t) -> [pid_t]) -> Set<pid_t> {
        func tree(_ roots: Set<pid_t>, skipping: Set<pid_t>) -> Set<pid_t> {
            var seen = roots.subtracting(skipping).filter { $0 > 1 }
            var pending = Array(seen)
            while let parent = pending.popLast() {
                for child in children(parent) where child > 1 && !skipping.contains(child) {
                    if seen.insert(child).inserted { pending.append(child) }
                }
            }
            return seen
        }
        // A helper may itself be registered with Launch Services.
        return tree(apps, skipping: tree(excluded, skipping: []))
    }

    private static func counters() -> [pid_t: Counter] {
        var apps = Set<pid_t>(), excluded: Set<pid_t> = [getpid()]
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
            if app.bundleIdentifier == "local.tide.whalepiano.desktop" {
                excluded.insert(app.processIdentifier)
            } else if app.activationPolicy == .regular || app.activationPolicy == .accessory {
                apps.insert(app.processIdentifier)
            }
        }
        var buffer = [pid_t](repeating: 0, count: 128)
        let pids = otherProcesses(apps: apps, excluded: excluded) { parent in
            while true {
                let count = buffer.withUnsafeMutableBytes {
                    Int(proc_listchildpids(parent, $0.baseAddress, Int32($0.count)))
                }
                if count <= 0 { return [] }
                if count < buffer.count || buffer.count >= 4096 { return Array(buffer.prefix(count)) }
                buffer = [pid_t](repeating: 0, count: buffer.count * 2)
            }
        }
        var values = [pid_t: Counter]()
        values.reserveCapacity(pids.count)
        for pid in pids {
            var item = rusage_info_v0()
            let result = withUnsafeMutablePointer(to: &item) { pointer in
                pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V0, $0)
                }
            }
            guard result == 0, item.ri_proc_exit_abstime == 0 else { continue }
            values[pid] = Counter(birth: item.ri_proc_start_abstime,
                                  ticks: item.ri_user_time + item.ri_system_time,
                                  footprint: item.ri_phys_footprint)
        }
        return values
    }

    private let queue = DispatchQueue(label: "whale.piano.app-load", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var epoch: UInt64 = 0
    deinit { timer?.cancel() }

    func start(_ update: @escaping (Reading) -> Void) {
        precondition(Thread.isMainThread)
        stop()
        let session = epoch
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let ticksPerSecond = 1e9 * Double(timebase.denom) / Double(timebase.numer)
        var history = History()
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now(), repeating: .seconds(2), leeway: .milliseconds(200))
        source.setEventHandler { [weak self] in
            let data = autoreleasepool { Self.counters() }
            let now = mach_continuous_time()
            let system = ProcessInfo.processInfo
            let result = history.read(data, at: now, ticksPerSecond: ticksPerSecond,
                                      cores: system.activeProcessorCount, ram: system.physicalMemory)
            DispatchQueue.main.async { [weak self] in
                guard self?.epoch == session,
                      Double(mach_continuous_time() - now) < 4 * ticksPerSecond else { return }
                update(result)
            }
        }
        timer = source
        source.resume()
    }

    func stop() {
        precondition(Thread.isMainThread)
        epoch &+= 1
        timer?.cancel()
        timer = nil
    }
}

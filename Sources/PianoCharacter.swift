import Foundation

/// Lives on the app's control thread. Sensor changes move rate and depth,
/// never reset a phase, and never change the score's sample clock.
struct PianoCharacter {
    enum Style: String, CaseIterable {
        case gentle, lively, bold, written

        var title: String {
            switch self {
            case .gentle: return "温柔"
            case .lively: return "灵动"
            case .bold: return "热烈"
            case .written: return "原谱"
            }
        }
        var description: String {
            switch self {
            case .gentle: return "轻触，余音舒展"
            case .lively: return "轻快，重音有弹性"
            case .bold: return "有力，收音利落"
            case .written: return "关闭感应，按原力度演奏"
            }
        }
        fileprivate var profile: (heart: Double, lungs: Double, bias: Double, accent: Double,
                                   swell: Double, damping: Double) {
            switch self {
            // Keep the soft and bright tails distinct even at opposite
            // breathing phases (the full damping modulation spans 0.36).
            case .gentle: return (58, 11, -7, 5, 5, 0.82)
            case .lively: return (69, 13, 0, 8, 4, 1.00)
            case .bold: return (80, 15, 5, 10, 3, 1.23)
            case .written: return (0, 0, 0, 0, 0, 1)
            }
        }
    }

    static let settingsKey = "pianoCharacter"
    private(set) var style: Style
    private(set) var touch = PianoTouch()
    private var cpu: Double?, memory: Double?
    private var observed = -Double.infinity
    private var lastUpdate: Double?, lastFrame: Int?
    private var activity = 0.0, pressure = 0.0
    var cpuLinked: Bool { cpu != nil }
    var memoryLinked: Bool { memory != nil }

    init(_ initial: Style = .lively) { style = initial }

    mutating func select(_ value: Style) {
        style = value
        if value == .written { self = PianoCharacter(.written) }
    }

    mutating func observe(cpu: Double?, memory: Double?, at now: Double) {
        guard style != .written, now.isFinite else { return }
        func valid(_ sample: Double?) -> Double? {
            guard let sample, sample.isFinite else { return nil }
            return min(1, max(0, sample))
        }
        self.cpu = valid(cpu)
        self.memory = valid(memory)
        observed = now
    }

    mutating func advance(at now: Double, scoreFrame: Int?) {
        guard style != .written, now.isFinite else { return }
        if now - observed > 6 || now < observed { cpu = nil; memory = nil }
        let wall = max(0, min(1, now - (lastUpdate ?? now)))
        let elapsed: Double
        if let frame = scoreFrame, let previous = lastFrame {
            // During a duet underrun there is no progression of the phrase.
            elapsed = Double(max(0, frame - previous)) / Double(ScoreTimeline.rate)
        } else {
            elapsed = wall
        }
        lastUpdate = now
        lastFrame = scoreFrame
        func approach(_ current: Double, _ target: Double, rise: Double, fall: Double) -> Double {
            let tau = target > current ? rise : fall
            return current + (target - current) * (1 - exp(-wall / tau))
        }
        // Normalized across all cores. Make ordinary desktop activity audible
        // without pinning the heart at its maximum during a one-core burst.
        let target = (1 - exp(-3.5 * (cpu ?? 0))) / (1 - exp(-3.5))
        activity = approach(activity, target, rise: 1.6, fall: 5)
        pressure = approach(pressure, min(1, (memory ?? 0) / 0.8), rise: 4, fall: 7)
        let profile = style.profile
        let heart = profile.heart + 52 * activity
        let lungs = profile.lungs + 12 * pressure
        func advancePhase(_ phase: Double, _ rate: Double) -> Double {
            let cycles = phase + elapsed * rate / 60
            return cycles - floor(cycles)
        }
        // Integrate the previous rates to this anchor. The audio callback
        // extrapolates from here up to the sample of each strike or release.
        touch = PianoTouch(
            anchor: scoreFrame ?? 0, heartBPM: heart, breathsPerMinute: lungs,
            heartPhase: advancePhase(touch.heartPhase, touch.heartBPM),
            breathPhase: advancePhase(touch.breathPhase, touch.breathsPerMinute),
            bias: profile.bias + 3 * activity,
            accent: profile.accent * (0.75 + 0.85 * activity),
            swell: profile.swell * (1 + 0.7 * pressure),
            damping: profile.damping + 0.12 * pressure)
    }
}

import Foundation
import QuartzCore
import ZeroKitCore
#if canImport(os)
import os
#endif
#if os(macOS)
import AppKit
import ZeroKitMac
#endif

/// Frame pacing of one canvas, written to the log while Settings › Appearance › Show frame rate is on: one line per
/// second in which the canvas handed at least one frame to the GPU (`ZeroKitPacingSummary.line`), none while it is idle.
/// While the setting is off nothing is recorded and the calls return at once.
///
/// A frame is seen at three points: the display link's step (its target time and when the step ran), the scroll
/// events handled before the frame, and the frame being handed to the GPU (`didCommitFrame`).
@MainActor final class ZeroKitPacingRecorder {
    enum Kind: Int {
        case chat = 0
        case viewer = 1
    }

    private static var canvasCount = 0

    /// A number for this canvas, unique in the process.
    let id: Int
    let kind: Kind
    /// Recording: the setting was on at the last step.
    private(set) var isOn = false
    private var aggregator = ZeroKitPacingAggregator()
    private let seconds: ZeroKitPacingSeconds
    private let schedulesFlush: Bool
    /// The clock the display link's times are on.
    var clock: () -> Double = { CACurrentMediaTime() }
    /// Where the lines go.
    var write: (String) -> Void = ZeroKitPacingLog.write
    /// The canvas the last frame was drawn in: its frame timing ring counts the late presentations.
    weak var host: (any ZeroKitCanvasHost)?
    private var nominalPeriod = 1.0 / 60.0
    private var presentedGapBase: Int?

    /// `seconds`: the process's count of canvases per second unless given.
    init(kind: Kind, seconds: ZeroKitPacingSeconds? = nil, schedulesFlush: Bool = true) {
        Self.canvasCount += 1
        id = Self.canvasCount
        self.kind = kind
        self.seconds = seconds ?? .shared
        self.schedulesFlush = schedulesFlush
    }

    /// The display link's step for the frame shown at `target` begins; `momentum` is true while a glide's events
    /// arrive. `enabled` is the setting.
    func stepBegan(enabled: Bool, target: Double, momentum: Bool) {
        guard enabled else {
            if isOn { turnOff() }
            return
        }
        if !isOn { turnOn() }
        aggregator.stepBegan(target: target, called: clock(), momentum: momentum)
    }

    /// The step ends; `active` (returned unchanged) is whether it asks for another frame.
    func stepEnded(_ active: Bool) -> Bool {
        if isOn { aggregator.stepEnded(active: active) }
        return active
    }

    /// A scroll event was handled: fingers on the trackpad, a wheel, or (`momentum`) a glide's event.
    func scrollEvent(momentum: Bool) {
        if isOn { aggregator.scrollEvent(momentum: momentum) }
    }

    /// A frame was handed to the GPU showing scroll position `offset`. `stepMs` and `buildMs` are the step's and the
    /// scene build's time, `drawableWaitMs` the wait for a drawable, `drainSkips` and `lateSkips` the canvas's counts
    /// of skipped frames so far (`ZeroKitDrawablePacing`); `nominalPeriod` (seconds) is read when the frame starts a
    /// second.
    func frame(offset: Float, fingersOn: Bool, stepMs: Double, buildMs: Double, drawableWaitMs: Double, drainSkips: Int,
               lateSkips: Int, key: Bool, visible: Bool, nominalPeriod: @autoclosure () -> Double) {
        guard isOn else { return }
        let now = clock()
        // A frame without a step is placed by its own time, up to a refresh before the step frames' target times.
        let second = max(aggregator.second(ofFrameAt: now), aggregator.second ?? .min)
        if let current = aggregator.second, current != second {
            writeLine()
        }
        if aggregator.second == nil {
            seconds.drew(in: second)
            self.nominalPeriod = nominalPeriod()
            if presentedGapBase == nil { presentedGapBase = host?.compositor.timingRing.summary().droppedFrames }
            scheduleFlush(second: second, now: now)
        }
        aggregator.frame(second: second, called: now, offset: offset, fingersOn: fingersOn, stepMs: stepMs,
                         buildMs: buildMs, drawableWaitMs: drawableWaitMs, drainSkips: drainSkips, lateSkips: lateSkips,
                         key: key, visible: visible)
    }

    /// Writes the line of a second that has ended by `now`.
    func flush(now: Double) {
        guard isOn, let second = aggregator.second, Double(second + 1) <= now else { return }
        writeLine()
    }

    private func turnOn() {
        aggregator = ZeroKitPacingAggregator(capacity: ZeroKitPacingAggregator.capacity)
        presentedGapBase = nil
        isOn = true
    }

    private func turnOff() {
        aggregator = ZeroKitPacingAggregator()
        isOn = false
    }

    private func writeLine() {
        guard let summary = aggregator.finish(nominalPeriod: nominalPeriod) else { return }
        var presentedGaps = 0
        if let total = host?.compositor.timingRing.summary().droppedFrames {
            if let base = presentedGapBase { presentedGaps = max(0, total - base) }
            presentedGapBase = total
        }
        write(summary.line(id: id, kind: kind.rawValue, canvases: seconds.canvases(in: summary.second),
                           presentedGaps: presentedGaps))
    }

    /// The line of `second` is written a quarter second after it ends, unless a later frame wrote it already.
    private func scheduleFlush(second: Int, now: Double) {
        guard schedulesFlush else { return }
        let delay = max(0.05, Double(second + 1) - now + 0.25)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.flush(now: self.clock())
            }
        }
    }
}

/// The app's unified log (subsystem `local.yahui.mac`, category `pacing`), at notice level so the lines are kept.
enum ZeroKitPacingLog {
    #if canImport(os)
    private static let logger = Logger(subsystem: "local.yahui.mac", category: "pacing")
    #endif

    static func write(_ line: String) {
        #if canImport(os)
        logger.notice("\(line, privacy: .public)")
        #endif
    }
}

/// How many canvases of the process drew frames in each of the last few seconds.
@MainActor final class ZeroKitPacingSeconds {
    static let shared = ZeroKitPacingSeconds()

    private var slots: [(second: Int, canvases: Int)] = Array(repeating: (-1, 0), count: 16)

    nonisolated init() {}

    /// A canvas drew its first frame of `second`.
    func drew(in second: Int) {
        let i = second & 15
        if slots[i].second != second { slots[i] = (second, 0) }
        slots[i].canvases += 1
    }

    func canvases(in second: Int) -> Int {
        let i = second & 15
        return slots[i].second == second ? slots[i].canvases : 0
    }
}

/// Up to a fixed number of samples, kept in a buffer made once.
struct ZeroKitPacingSamples {
    private var values: [Double]
    private(set) var count = 0

    init(capacity: Int) {
        values = Array(repeating: 0, count: capacity)
    }

    mutating func add(_ value: Double) {
        guard count < values.count else { return }
        values[count] = value
        count += 1
    }

    /// The samples' maximum, 0 without samples.
    var maximum: Double {
        var m = 0.0
        for i in 0..<count where values[i] > m { m = values[i] }
        return m
    }

    /// Calls `body` with each sample.
    func forEach(_ body: (Double) -> Void) {
        for i in 0..<count { body(values[i]) }
    }

    /// The smallest sample, the samples at 50 % and 95 % of the sorted order (index `round((n − 1) · p)`), and the
    /// largest; all 0 without samples. Sorts the buffer, then empties it.
    mutating func takeSpread() -> ZeroKitPacingSummary.Spread {
        defer { count = 0 }
        guard count > 0 else { return .init() }
        values[0..<count].sort()
        func at(_ p: Double) -> Double { values[min(count - 1, max(0, Int((Double(count - 1) * p).rounded())))] }
        return .init(min: values[0], p50: at(0.5), p95: at(0.95), max: values[count - 1])
    }

    mutating func removeAll() { count = 0 }
}

/// The numbers of one second of one canvas, and its log line.
struct ZeroKitPacingSummary: Equatable {
    struct Spread: Equatable {
        var min = 0.0
        var p50 = 0.0
        var p95 = 0.0
        var max = 0.0
    }

    /// Frames by the scroll events handled before each: none, one, two or more.
    struct EventsPerFrame: Equatable {
        var none = 0
        var one = 0
        var more = 0

        mutating func add(_ events: Int) {
            switch events {
            case 0: none += 1
            case 1: one += 1
            default: more += 1
            }
        }
    }

    /// The keys of a line, in order.
    static let keys = ["id", "vw", "t", "n", "per", "miss", "gx", "lost", "pg", "lat", "wk", "ho", "dw", "nf", "nm", "nn",
                       "fe", "me", "fd", "md", "fu", "mu", "cv", "key", "vis", "sq", "sl"]
    static let prefix = "zk-pacing"

    /// Whole seconds of the display link's clock (since the machine started).
    var second = 0
    var frames = 0
    var periodMs = 0.0
    var missedRefreshes = 0
    var longestGapMs = 0.0
    var lostFrames = 0
    var lateMs = Spread()
    var workMs = Spread()
    var handoffMs = Spread()
    var drawableWaitMs = Spread()
    var fingersFrames = 0
    var momentumFrames = 0
    var stillFrames = 0
    var fingersEvents = EventsPerFrame()
    var momentumEvents = EventsPerFrame()
    var fingersTravel = Spread()
    var momentumTravel = Spread()
    var fingersUnevenness = 0.0
    var momentumUnevenness = 0.0
    var isKey = false
    var isVisible = false
    var drainSkips = 0
    var lateSkips = 0

    /// One line, numbers only:
    ///
    /// `id` the canvas (a number unique in the process), `vw` 0 chat, 1 file viewer, `t` the second (display-link
    /// clock), `n` frames handed to the GPU, `per` the display link's refresh period (ms), `miss` refreshes without a
    /// frame while the canvas asked for frames without pause, `gx` the longest interval between two such frames' target
    /// times (ms; a stalled main thread shows here), `lost` steps that asked for a frame that was not handed to the GPU
    /// (skipped as counted in `sq` `sl`, no drawable, or no free in-flight slot), `pg` presentations later than expected
    /// since the last line (the
    /// library's frame timing ring), `lat` the step's start after the refresh the link fired for (ms), `wk` step and
    /// scene build (ms), `ho` scene build end to the frame handed to the GPU (ms: the drawable, an in-flight slot, the
    /// encode), `dw` the wait for a drawable alone (ms), `nf` `nm` `nn` frames with fingers on the trackpad, in a glide,
    /// neither, `fe` `me` those frames by the scroll events handled before each (0, 1, 2 or more), `fd` `md` their
    /// travel per frame (pt), `fu` `mu` their unevenness, `cv` canvases of the process that drew in this second, `key`
    /// `vis` the window is key, the canvas can be seen (at the second's last frame), `sq` `sl` display-link frames the
    /// canvas skipped because a frame of the same refresh interval was on its way already (one frame per refresh,
    /// `ZeroKitDrawablePacing`): after a frame that had to wait for a refresh to get its drawable (the drawable queue
    /// was full; the skip shortens it), after a frame that got its drawable late (a late display-link callback, or a
    /// frame drawn outside the display link). Three numbers `a/b/c` are p50, p95 and the maximum; for travel the
    /// minimum, the median and the maximum.
    func line(id: Int, kind: Int, canvases: Int, presentedGaps: Int) -> String {
        func f(_ v: Double) -> String { String(format: "%.2f", v.isFinite ? v : 0) }
        func spread(_ s: Spread) -> String { "\(f(s.p50))/\(f(s.p95))/\(f(s.max))" }
        func travel(_ s: Spread) -> String { "\(f(s.min))/\(f(s.p50))/\(f(s.max))" }
        func events(_ e: EventsPerFrame) -> String { "\(e.none)/\(e.one)/\(e.more)" }
        let fields: [String] = [
            "id=\(id)", "vw=\(kind)", "t=\(second)", "n=\(frames)", "per=\(f(periodMs))", "miss=\(missedRefreshes)",
            "gx=\(f(longestGapMs))", "lost=\(lostFrames)", "pg=\(presentedGaps)", "lat=\(spread(lateMs))",
            "wk=\(spread(workMs))", "ho=\(spread(handoffMs))", "dw=\(spread(drawableWaitMs))", "nf=\(fingersFrames)",
            "nm=\(momentumFrames)", "nn=\(stillFrames)", "fe=\(events(fingersEvents))", "me=\(events(momentumEvents))",
            "fd=\(travel(fingersTravel))", "md=\(travel(momentumTravel))", "fu=\(f(fingersUnevenness))",
            "mu=\(f(momentumUnevenness))", "cv=\(canvases)", "key=\(isKey ? 1 : 0)", "vis=\(isVisible ? 1 : 0)",
            "sq=\(drainSkips)", "sl=\(lateSkips)",
        ]
        return Self.prefix + " " + fields.joined(separator: " ")
    }
}

/// The per-frame records of one canvas summed up per second. Pure: every time comes in as an argument.
///
/// - A frame is "asked for without pause" since the frame before it when every display-link step from that frame's
///   step on returned true. Between two such frames, every refresh beyond the first in the interval of their target
///   times is a missed refresh (counted when the interval is over 1.5 periods).
/// - The refresh period is the shortest interval between the target times of two consecutive steps in the second
///   (the link fires at each refresh while it runs); without two steps, the period of the second before, or the
///   screen's.
/// - The phase of a frame: fingers on when a fingers-on event was handled before it or the gesture is on, a glide when
///   a glide was on at its step or a glide's event was handled before it, else neither.
/// - Unevenness: v = travel / frame interval; for three consecutive frames of one phase,
///   |v₂ − (v₁ + v₃) / 2| / (|v₁ + v₂ + v₃| / 3), the largest in the second. Triples whose mean speed is under
///   `minimumSpeed` are left out (the last rounding of a scroll at rest is not motion).
struct ZeroKitPacingAggregator {
    static let capacity = 256
    /// Points per second.
    static let minimumSpeed = 5.0
    /// A frame handed off this long after the open step's start is not that step's.
    static let stepFrameWindow = 0.25

    enum Phase {
        case still, fingers, momentum
    }

    // The open display-link step.
    private var stepOpen = false
    private var stepDone = false
    private var stepActive = false
    private var stepTarget = 0.0
    private var stepCalled = 0.0
    private var stepMomentum = false
    private var lastTickTarget: Double?

    // Since the last frame.
    private var tickMinSinceFrame = Double.infinity
    private var lostSinceFrame = 0
    private var fingerEvents = 0
    private var momentumEvents = 0

    // The last frame.
    /// The canvas's counts of skipped frames at the last frame.
    private var skipsAtLastFrame: (drain: Int, late: Int)?
    private var lastFrameTarget: Double?
    private var asksWithoutPause = false
    private var lastOffset: Float?
    private var lastPhase = Phase.still
    /// The velocities of the frame before the last and of the last frame, while they and it are of one phase.
    private var velocityBefore: Double?
    private var velocityLast: Double?
    private var lastPeriodMs: Double?

    // The second being summed up.
    private(set) var second: Int?
    private var summary = ZeroKitPacingSummary()
    private var tickMinMs = Double.infinity
    private var gapsMs: ZeroKitPacingSamples
    private var lateMs: ZeroKitPacingSamples
    private var workMs: ZeroKitPacingSamples
    private var handoffMs: ZeroKitPacingSamples
    private var waitMs: ZeroKitPacingSamples
    private var fingersTravel: ZeroKitPacingSamples
    private var momentumTravel: ZeroKitPacingSamples

    /// `capacity` samples per second for each spread (0: records nothing until made with a capacity).
    init(capacity: Int = 0) {
        gapsMs = ZeroKitPacingSamples(capacity: capacity)
        lateMs = ZeroKitPacingSamples(capacity: capacity)
        workMs = ZeroKitPacingSamples(capacity: capacity)
        handoffMs = ZeroKitPacingSamples(capacity: capacity)
        waitMs = ZeroKitPacingSamples(capacity: capacity)
        fingersTravel = ZeroKitPacingSamples(capacity: capacity)
        momentumTravel = ZeroKitPacingSamples(capacity: capacity)
    }

    mutating func stepBegan(target: Double, called: Double, momentum: Bool) {
        if stepOpen {
            // The step before made no frame.
            let asked = stepDone && stepActive
            if asked { lostSinceFrame += 1 }
            asksWithoutPause = asksWithoutPause && asked
        }
        if let last = lastTickTarget {
            let d = (target - last) * 1000
            if d > 2 && d < 100 { tickMinSinceFrame = min(tickMinSinceFrame, d) }
        }
        lastTickTarget = target
        stepOpen = true
        stepDone = false
        stepActive = false
        stepTarget = target
        stepCalled = called
        stepMomentum = momentum
    }

    mutating func stepEnded(active: Bool) {
        guard stepOpen else { return }
        stepDone = true
        stepActive = active
    }

    mutating func scrollEvent(momentum: Bool) {
        if momentum { momentumEvents += 1 } else { fingerEvents += 1 }
    }

    private func isStepFrame(called: Double) -> Bool {
        stepOpen && called - stepCalled < Self.stepFrameWindow
    }

    /// The second a frame handed off at `called` belongs to: its step's target time, or `called` without a step.
    func second(ofFrameAt called: Double) -> Int {
        Int((isStepFrame(called: called) ? stepTarget : called).rounded(.down))
    }

    /// A frame handed off at `called`, in `second` (the open second, or the first frame of a new one after `finish`).
    /// `drainSkips` and `lateSkips` are the canvas's counts so far: the frames it skipped since the last frame count in
    /// this frame's second.
    mutating func frame(second: Int, called: Double, offset: Float, fingersOn: Bool, stepMs: Double, buildMs: Double,
                        drawableWaitMs: Double, drainSkips: Int, lateSkips: Int, key: Bool, visible: Bool) {
        if self.second == nil {
            self.second = second
            summary.second = second
        }
        summary.frames += 1
        summary.lostFrames += lostSinceFrame
        lostSinceFrame = 0
        if let last = skipsAtLastFrame {
            summary.drainSkips += max(0, drainSkips - last.drain)
            summary.lateSkips += max(0, lateSkips - last.late)
        }
        skipsAtLastFrame = (drainSkips, lateSkips)
        tickMinMs = min(tickMinMs, tickMinSinceFrame)
        tickMinSinceFrame = .infinity

        let fromStep = isStepFrame(called: called)
        let target: Double? = fromStep ? stepTarget : nil
        let phase: Phase
        if fingerEvents > 0 || fingersOn {
            phase = .fingers
        } else if (fromStep && stepMomentum) || momentumEvents > 0 {
            phase = .momentum
        } else {
            phase = .still
        }

        if let target {
            if asksWithoutPause, let last = lastFrameTarget { gapsMs.add((target - last) * 1000) }
            lateMs.add((stepCalled - target) * 1000)
            workMs.add(stepMs + buildMs)
            handoffMs.add(max(0, (called - stepCalled) * 1000 - stepMs - buildMs))
            waitMs.add(drawableWaitMs)
        }

        let travel = lastOffset.map { Double(offset - $0) }
        switch phase {
        case .fingers:
            summary.fingersFrames += 1
            summary.fingersEvents.add(fingerEvents)
            if let travel { fingersTravel.add(abs(travel)) }
        case .momentum:
            summary.momentumFrames += 1
            summary.momentumEvents.add(momentumEvents)
            if let travel { momentumTravel.add(abs(travel)) }
        case .still:
            summary.stillFrames += 1
        }

        var velocity: Double?
        if phase != .still, phase == lastPhase, let travel, let target, let last = lastFrameTarget {
            let dt = target - last
            if dt > 0.001 && dt <= 0.1 { velocity = travel / dt }
        }
        if let v = velocity, let a = velocityBefore, let b = velocityLast {
            let mean = abs(a + b + v) / 3
            if mean >= Self.minimumSpeed {
                let u = abs(b - (a + v) / 2) / mean
                if phase == .fingers {
                    summary.fingersUnevenness = max(summary.fingersUnevenness, u)
                } else {
                    summary.momentumUnevenness = max(summary.momentumUnevenness, u)
                }
            }
        }
        if let v = velocity {
            velocityBefore = velocityLast
            velocityLast = v
        } else {
            velocityBefore = nil
            velocityLast = nil
        }

        lastOffset = offset
        lastPhase = phase
        lastFrameTarget = target
        asksWithoutPause = fromStep && stepDone && stepActive
        if fromStep { stepOpen = false }
        fingerEvents = 0
        momentumEvents = 0
        summary.isKey = key
        summary.isVisible = visible
    }

    /// Ends the open second: its numbers, or nil when it has no frame. `nominalPeriod` (seconds) is the period when the
    /// link's could not be seen.
    mutating func finish(nominalPeriod: Double) -> ZeroKitPacingSummary? {
        defer {
            second = nil
            summary = ZeroKitPacingSummary()
            tickMinMs = .infinity
            gapsMs.removeAll()
        }
        guard second != nil, summary.frames > 0 else { return nil }
        var out = summary
        let period: Double
        if tickMinMs.isFinite {
            // The link does not fire faster than the screen refreshes: jitter in the target times reads as a shorter
            // interval, so the period is the screen's, or a whole multiple of it for a link at a lower rate.
            let nominalMs = nominalPeriod * 1000
            period = nominalMs > 0 ? nominalMs * max(1, (tickMinMs / nominalMs).rounded()) : tickMinMs
            lastPeriodMs = period
        } else {
            period = lastPeriodMs ?? nominalPeriod * 1000
        }
        out.periodMs = period
        var missed = 0
        gapsMs.forEach { gap in
            if gap > 1.5 * period { missed += max(0, Int((gap / period).rounded()) - 1) }
        }
        out.missedRefreshes = missed
        out.longestGapMs = gapsMs.maximum
        var late = lateMs.takeSpread()
        late.min += period
        late.p50 += period
        late.p95 += period
        late.max += period
        out.lateMs = late
        out.workMs = workMs.takeSpread()
        out.handoffMs = handoffMs.takeSpread()
        out.drawableWaitMs = waitMs.takeSpread()
        out.fingersTravel = fingersTravel.takeSpread()
        out.momentumTravel = momentumTravel.takeSpread()
        return out
    }
}

#if os(macOS)
extension ZeroKitPacingRecorder {
    /// `canvas` handed a frame to the GPU showing scroll position `offset`.
    func frameCommitted(canvas: ZeroKitCanvasView?, offset: Float, fingersOn: Bool) {
        guard isOn, let canvas else { return }
        if host !== canvas { host = canvas }
        frame(offset: offset, fingersOn: fingersOn, stepMs: canvas.lastStepMs, buildMs: canvas.lastSceneBuildMs,
              drawableWaitMs: canvas.compositor.lastMetrics.drawableWaitMs,
              drainSkips: canvas.drawablePacing.drainSkips, lateSkips: canvas.drawablePacing.lateSkips,
              key: canvas.window?.isKeyWindow ?? false, visible: canvas.isOnScreen,
              nominalPeriod: 1.0 / Double(max(1, canvas.window?.screen?.maximumFramesPerSecond ?? 60)))
    }
}

extension ZeroKitChatController {
    public func didCommitFrame(totalAppWorkMs: Double, cpuEncodeMs: Double, gpuExecMs: Double?) {
        pacing.frameCommitted(canvas: canvasView, offset: scroll.offset, fingersOn: isDirectTouchGestureActive)
    }
}
#endif

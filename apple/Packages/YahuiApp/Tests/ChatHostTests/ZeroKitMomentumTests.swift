import CoreGraphics
import Foundation
import Testing
@testable import ChatHost
#if os(macOS)
import AppKit
import ZeroKitCore
import ZeroKitMac
#endif

/// A synthetic glide: the momentum events the system sends after the fingers lift at `start`, their speed decaying
/// exponentially from `v0` (pt/s), one every `1 / rate` s. Each event reaches the app `latency ± jitter` after its
/// timestamp, in order.
struct MomentumGlide {
    struct Event {
        let time: Double
        let arrival: Double
        let travel: Double
    }

    let start: Double
    let v0: Double
    let decay: Double
    let rate: Double
    private(set) var events: [Event] = []

    /// Events until the speed falls to `minSpeed`, or for `duration` s.
    init(start: Double, rate: Double, v0: Double = 3000, decay: Double = 3, latency: Double = 0.002, jitter: Double = 0.002,
         minSpeed: Double = 20, duration: Double? = nil) {
        self.start = start
        self.v0 = v0
        self.decay = decay
        self.rate = rate
        let end = start + (duration ?? log(v0 / minSpeed) / decay)
        var i = 0
        var lastArrival = 0.0
        var before = 0.0
        while start + Double(i + 1) / rate <= end {
            let t = start + Double(i + 1) / rate
            // Whole Float values, so sums compare exactly.
            let travel = Double(Float(travelTo(t) - before))
            before += travel
            let u = sin(Double(i) * 2.399963229728653)
            lastArrival = max(lastArrival, t + latency + jitter * u)
            events.append(Event(time: t, arrival: lastArrival, travel: travel))
            i += 1
        }
    }

    /// Travel from the lift to `t` along the system's curve.
    func travelTo(_ t: Double) -> Double {
        t <= start ? 0 : v0 / decay * -expm1(-decay * (t - start))
    }

    var total: Double { events.reduce(0) { $0 + $1.travel } }
    var lastTime: Double { events.last?.time ?? start }
    /// When the speed falls to `speed` (pt/s).
    func time(atSpeed speed: Double) -> Double { start + log(v0 / speed) / decay }

    /// Frame times (when each frame is shown) from `first` at `hz` until `end`, with frame `dropped` missed.
    static func frames(first: Double, hz: Double, until end: Double, dropped: Int? = nil) -> [Double] {
        var out: [Double] = []
        var k = 0
        while first + Double(k) / hz <= end {
            if k != dropped { out.append(first + Double(k) / hz) }
            k += 1
        }
        return out
    }

    /// The largest change of speed from one frame to the next beyond a steady trend, relative to the speed, over the
    /// frames shown within `window`: |v − (v_before + v_after) / 2| / mean(v_before, v, v_after), v = travel / frame
    /// interval. A steady slow-down scores near 0; frames alternating between two events and none score above 1.
    static func unevenness(_ travel: [Double], frames: [Double], hz: Double, window: ClosedRange<Double>) -> Double {
        let v = frames.indices.map { k in travel[k] / (k == 0 ? 1 / hz : frames[k] - frames[k - 1]) }
        var worst = 0.0
        for k in 1..<max(1, frames.count - 1) where window.contains(frames[k]) {
            let mean = abs(v[k - 1] + v[k] + v[k + 1]) / 3
            guard mean > 0 else { continue }
            worst = max(worst, abs(v[k] - (v[k - 1] + v[k + 1]) / 2) / mean)
        }
        return worst
    }
}

@Suite("ZeroKit momentum resampler")
struct ZeroKitMomentumResamplerTests {
    struct Run {
        var travel: [Double] = []
        var lags: [Double?] = []
        var delivered: [Double] = []
        var target: Double?
    }

    /// The glide through a resampler: each frame is computed one frame interval before it is shown, with the events
    /// that have arrived by then; the lift is marked at the glide's start.
    static func resampled(_ g: MomentumGlide, frames: [Double], hz: Double) -> Run {
        var r = ZeroKitMomentumResampler()
        r.mark(at: g.start)
        var run = Run()
        var next = 0
        var prev = frames[0] - 1 / hz
        var sum = 0.0
        for t in frames {
            let tick = t - 1 / hz
            while next < g.events.count && g.events[next].arrival <= tick {
                r.add(Float(g.events[next].travel), at: g.events[next].time)
                next += 1
            }
            let d = Double(r.take(frameTime: t, frameInterval: t - prev))
            sum += d
            run.travel.append(d)
            run.lags.append(r.lag)
            run.delivered.append(sum)
            prev = t
        }
        run.target = r.targetLag
        return run
    }

    /// The glide applied as each event arrives: a frame shows the events that arrived before it was computed.
    static func direct(_ g: MomentumGlide, frames: [Double], hz: Double) -> [Double] {
        var next = 0
        return frames.map { t in
            var d = 0.0
            while next < g.events.count && g.events[next].arrival <= t - 1 / hz {
                d += g.events[next].travel
                next += 1
            }
            return d
        }
    }

    static let configs: [(eventHz: Double, frameHz: Double)] = [(120, 120), (60, 120), (120, 60), (60, 60)]
    /// The events' clock runs 1.5 % fast against the frames, so their phase drifts through every frame boundary.
    static let drift = 1.015

    @Test func eachFrameTakesItsShareOfTheCurveWithoutAlternation() {
        for (eventHz, frameHz) in Self.configs {
            let label = "events \(eventHz) Hz, frames \(frameHz) Hz"
            let g = MomentumGlide(start: 10, rate: eventHz * Self.drift)
            let frames = MomentumGlide.frames(first: 10.003, hz: frameHz, until: g.lastTime + 0.3,
                                              dropped: Int(frameHz * 0.5))
            let run = Self.resampled(g, frames: frames, hz: frameHz)
            let window = (g.start + 0.06)...g.time(atSpeed: 100)

            // Close to the system's curve over the span of it each frame read.
            var worstError = 0.0
            for k in frames.indices.dropFirst() where window.contains(frames[k]) {
                let ideal = g.travelTo(frames[k] - (run.lags[k] ?? 0)) - g.travelTo(frames[k - 1] - (run.lags[k - 1] ?? 0))
                worstError = max(worstError, abs(run.travel[k] - ideal) / ideal)
            }
            #expect(worstError < 0.03, "\(label): frames differ from the curve by up to \(worstError)")
            // The lag builds up to its target, never past it, and stays.
            let target = run.target ?? 0
            let lags = frames.indices.filter { window.contains(frames[$0]) }.compactMap { run.lags[$0] }
            #expect(zip(lags, lags.dropFirst()).allSatisfy { $1 >= $0 - 1e-9 }, "\(label): the lag only grows")
            #expect((lags.max() ?? 0) <= target + 1e-9 && abs((lags.last ?? 0) - target) < 1e-5,
                    "\(label): the lag ends at \(lags.last ?? 0), target \(target)")

            let uneven = MomentumGlide.unevenness(run.travel, frames: frames, hz: frameHz, window: window)
            #expect(uneven < 0.05, "\(label): unevenness \(uneven)")

            // Every travel at least one event interval plus one frame old is handed out; nothing not yet arrived is.
            for k in frames.indices {
                let computed = frames[k] - 1 / frameHz
                let due = g.events.filter { $0.time <= computed - 1 / g.rate - 1 / frameHz }.reduce(0) { $0 + $1.travel }
                let known = g.events.filter { $0.arrival <= computed }.reduce(0) { $0 + $1.travel }
                #expect(run.delivered[k] >= due - 1e-3 && run.delivered[k] <= known + 1e-3,
                        "\(label): frame \(k) handed out \(run.delivered[k]) of \(due)...\(known)")
            }

            // Everything arrives, nothing is invented.
            #expect(abs((run.delivered.last ?? 0) - g.total) < 0.01, "\(label): \(run.delivered.last ?? 0) of \(g.total)")
            print("momentum resampled \(label): unevenness \(uneven), off the curve \(worstError), lag \(target)")
        }
    }

    /// The same streams applied event by event, as the conversation did before: the unevenness the resampler removes.
    @Test func eventByEventApplicationIsUnevenOnTheSameStreams() {
        for (eventHz, frameHz) in Self.configs {
            let g = MomentumGlide(start: 10, rate: eventHz * Self.drift)
            let frames = MomentumGlide.frames(first: 10.003, hz: frameHz, until: g.lastTime + 0.3,
                                              dropped: Int(frameHz * 0.5))
            let window = (g.start + 0.06)...g.time(atSpeed: 100)
            let direct = MomentumGlide.unevenness(Self.direct(g, frames: frames, hz: frameHz), frames: frames, hz: frameHz,
                                                  window: window)
            let resampled = MomentumGlide.unevenness(Self.resampled(g, frames: frames, hz: frameHz).travel, frames: frames,
                                                     hz: frameHz, window: window)
            #expect(direct > 0.3, "events \(eventHz) Hz, frames \(frameHz) Hz: event by event \(direct)")
            #expect(resampled < 0.05)
            print("momentum events \(eventHz) Hz, frames \(frameHz) Hz: event by event \(direct), resampled \(resampled)")
        }
        // While the fingers are on the trackpad the content follows the events as they arrive: a steady move of
        // 1500 pt/s, events at the same drifting rate.
        for (eventHz, frameHz) in Self.configs {
            let g = MomentumGlide(start: 10, rate: eventHz * Self.drift, v0: 1500, decay: 1e-6, duration: 2.1)
            let frames = MomentumGlide.frames(first: 10.003, hz: frameHz, until: 12.1)
            let direct = MomentumGlide.unevenness(Self.direct(g, frames: frames, hz: frameHz), frames: frames, hz: frameHz,
                                                  window: 10.06...12.0)
            print("momentum touch phase, events \(eventHz) Hz, frames \(frameHz) Hz: event by event \(direct)")
        }
    }

    @Test func aNewTouchDropsTheRestAndAnEndedGlideRunsOut() {
        let g = MomentumGlide(start: 10, rate: 120)
        let frames = MomentumGlide.frames(first: 10.003, hz: 120, until: 10.2)
        var r = ZeroKitMomentumResampler()
        r.mark(at: g.start)
        var next = 0
        var prev = frames[0] - 1.0 / 120
        for t in frames {
            while next < g.events.count && g.events[next].arrival <= t - 1.0 / 120 {
                r.add(Float(g.events[next].travel), at: g.events[next].time)
                next += 1
            }
            _ = r.take(frameTime: t, frameInterval: t - prev)
            prev = t
        }
        #expect(r.isPending && r.pendingTravel > 1)
        r.clear()
        #expect(!r.isPending)
        #expect(r.take(frameTime: prev + 1.0 / 120, frameInterval: 1.0 / 120) == 0)

        // The last events of a glide, then no more: the rest is handed out within the lag, all of it.
        var s = ZeroKitMomentumResampler()
        s.mark(at: 20)
        let last = [Float(12.5), 11.75, 11.0]
        for (i, d) in last.enumerated() { s.add(d, at: 20 + Double(i + 1) / 120) }
        var handed: Float = 0
        var t = 20 + 3.0 / 120 + 1.0 / 120
        var frameCount = 0
        while s.isPending && frameCount < 20 {
            handed += s.take(frameTime: t, frameInterval: 1.0 / 120)
            t += 1.0 / 120
            frameCount += 1
        }
        #expect(!s.isPending)
        #expect(abs(handed - 35.25) < 0.001)
        let runOut: Double = Double(frameCount) / 120
        let bound: Double = (s.lag ?? 0) + 4.0 / 120
        #expect(runOut <= bound, "ran out after \(runOut) s")
    }
}

#if os(macOS)
/// A trackpad glide in the ZeroKit conversation and the file viewer: the glide reaches the frames by time, each frame
/// moving by its share, under the same rules at the ends as before.
@Suite("ZeroKit momentum", .serialized)
struct ZeroKitMomentumTests {
    static let viewport = CGSize(width: 720, height: 420)
    static let point = CGPoint(x: 360, y: 210)
    static let frameHz = 120.0

    struct ScrollEvent {
        let time: Double
        let arrival: Double
        let dy: Float
        let phase: NSEvent.Phase
        let momentumPhase: NSEvent.Phase
    }

    /// Fingers moving at the glide's speed for 0.1 s, lifting at its start, then its momentum events and their end.
    /// With `touchAt`, a finger comes down then: the momentum stops there and a new touch moves `touchDY`.
    static func gesture(_ g: MomentumGlide, sign: Float, touchAt: Double? = nil, touchDY: Float = 0) -> [ScrollEvent] {
        var out: [ScrollEvent] = []
        for i in 0..<12 {
            let t = g.start - Double(12 - i) / 120
            out.append(ScrollEvent(time: t, arrival: t + 0.002, dy: sign * Float(g.v0 / 120), phase: i == 0 ? .began : .changed,
                                   momentumPhase: []))
        }
        out.append(ScrollEvent(time: g.start, arrival: g.start + 0.002, dy: 0, phase: .ended, momentumPhase: []))
        for (j, e) in g.events.enumerated() where touchAt.map({ e.time < $0 }) ?? true {
            out.append(ScrollEvent(time: e.time, arrival: e.arrival, dy: sign * Float(e.travel), phase: [],
                                   momentumPhase: j == 0 ? .began : .changed))
        }
        if let touchAt {
            out.append(ScrollEvent(time: touchAt, arrival: touchAt + 0.002, dy: touchDY, phase: .began, momentumPhase: []))
        } else {
            let t = g.lastTime + 1 / g.rate
            out.append(ScrollEvent(time: t, arrival: t + 0.002, dy: 0, phase: [], momentumPhase: .ended))
        }
        return out
    }

    struct Played {
        var frames: [Double] = []
        var offsets: [Float] = []
        var active: [Bool] = []
        var inMotion: [Bool] = []
        /// The travel of each frame (its offset less the one before).
        var travel: [Double] {
            offsets.indices.map { k in k == 0 ? 0 : Double(offsets[k] - offsets[k - 1]) }
        }
    }

    /// Plays `events` into the canvas between frames at `frameHz`: each frame is computed one frame interval before
    /// it is shown, after the events that have arrived by then.
    @MainActor
    static func play(_ events: [ScrollEvent], from first: Double, until end: Double, canvas: ZeroKitCanvasView,
                     setTime: (Double) -> Void, offset: () -> Float, inMotion: () -> Bool,
                     step: (Float, Double) -> Bool) -> Played {
        let frames = MomentumGlide.frames(first: first, hz: frameHz, until: end, dropped: Int(frameHz * 0.5))
        var played = Played()
        var next = 0
        var prev = first - 1 / frameHz
        for t in frames {
            while next < events.count && events[next].arrival <= t - 1 / frameHz {
                let e = events[next]
                setTime(e.time)
                canvas.processScrollEvent(deltaX: 0, deltaY: e.dy, locationPt: point, isPrecise: true, phase: e.phase,
                                          momentumPhase: e.momentumPhase)
                next += 1
            }
            played.active.append(step(Float(t - prev), t))
            played.frames.append(t)
            played.offsets.append(offset())
            played.inMotion.append(inMotion())
            prev = t
        }
        return played
    }

    /// A long conversation in a canvas, laid out once, not following.
    @MainActor
    static func chat() throws -> (ZeroKitChatController, ZeroKitCanvasView) {
        _ = NSApplication.shared
        let controller = ZeroKitChatController(machineId: "m1", paneId: "p1", model: nil)
        let upserts = (0..<160).map { i in
            #"{"id":"m\#(i)","position":"\#((i + 1) * 100)","revision":"1","kind":"assistant_message","blocks":[{"type":"text","body":{"text":"Message \#(i) with enough words to wrap onto a second line in the column, so the conversation is long."}}]}"#
        }
        controller.applyPush(.apply(headerJSON: #"{"info":{"title":"Glide"}}"#, upserts: upserts, removed: []))
        let canvas = try ZeroKitCanvasView(frame: NSRect(origin: .zero, size: viewport))
        canvas.controller = controller
        controller.canvasView = canvas
        canvas.layoutSubtreeIfNeeded()
        _ = try canvas.captureHeadlessSnapshot(scaleOverride: 2.0)
        controller.isAutoFollow = false
        for i in 0..<120 {
            _ = controller.step(dt: 1 / 120, viewportPt: viewport, now: 30 + Double(i) / 120)
        }
        return (controller, canvas)
    }

    @MainActor
    static func playChat(_ controller: ZeroKitChatController, _ canvas: ZeroKitCanvasView, _ events: [ScrollEvent],
                         from first: Double, until end: Double) -> Played {
        play(events, from: first, until: end, canvas: canvas,
             setTime: { controller.scrollEventTimeForTesting = $0 },
             offset: { controller.scroll.offset },
             inMotion: { controller.isScrollingInMotion },
             step: { dt, now in controller.step(dt: dt, viewportPt: viewport, now: now) })
    }

    /// The frames from the glide's start until `end` (its first frames take the hand-over from the fingers).
    static func glideWindow(_ g: MomentumGlide, until end: Double) -> ClosedRange<Double> {
        (g.start + 0.06)...max(g.start + 0.06, end)
    }

    @MainActor
    @Test func aGlideMovesTheConversationBySmoothFrameStepsAndComesToRest() throws {
        let (controller, canvas) = try Self.chat()
        let start: Float = 3000
        #expect(controller.scroll.maxOffset > start + 1500)
        controller.scroll.snapTo(start)
        let g = MomentumGlide(start: 50, rate: 120 * 1.015)
        let events = Self.gesture(g, sign: 1)
        let played = Self.playChat(controller, canvas, events, from: g.start - 0.12, until: g.lastTime + 1.5)

        let uneven = MomentumGlide.unevenness(played.travel, frames: played.frames, hz: Self.frameHz,
                                              window: Self.glideWindow(g, until: g.time(atSpeed: 100)))
        #expect(uneven < 0.05, "the glide's unevenness is \(uneven)")
        let window = Self.glideWindow(g, until: g.time(atSpeed: 100))
        let still = played.frames.indices.filter { window.contains(played.frames[$0]) && !played.inMotion[$0] }
        #expect(still.isEmpty, "\(still.count) frames of the glide not in motion")
        // All the travel, the conversation at rest (on a device pixel) and no frames asked for.
        let total = Float(g.v0 / 120 * 12 + g.total)
        #expect(abs(played.offsets.last! - (start + total)) <= 0.26, "moved \(played.offsets.last! - start) of \(total)")
        #expect(played.active.last == false)
        let lastActive = try #require(played.active.lastIndex(of: true))
        #expect(played.offsets[(lastActive + 1)...].allSatisfy { $0 == played.offsets.last! })
        #expect(!controller.isScrollingInMotion)
        // The glide continues the fingers' motion: its first frame moves most of a finger frame, and no frame after it
        // falls back.
        let firstArrival = g.events[0].arrival
        let k0 = try #require(played.frames.firstIndex { $0 - 1 / Self.frameHz >= firstArrival })
        #expect(played.travel[k0] >= 0.7 * g.v0 / 120, "the glide's first frame moved \(played.travel[k0])")
        let early = played.frames.indices.filter { $0 > k0 && played.frames[$0] < g.start + 0.3 }
        #expect(early.allSatisfy { played.travel[$0] >= 0.9 * played.travel[$0 - 1] },
                "frames after the lift: \(early.map { played.travel[$0] })")
        let liftOff = played.frames.indices.filter { abs(played.frames[$0] - g.start - 0.02) <= 0.05 }
        print("momentum chat glide unevenness \(uneven); travel per frame around the lift: \(liftOff.map { String(format: "%.2f", played.travel[$0]) })")
    }

    @MainActor
    @Test func aGlideIntoTheBottomSnapsOnceAndFollows() throws {
        let (controller, canvas) = try Self.chat()
        let bottom = controller.scroll.maxOffset
        controller.scroll.snapTo(bottom - 1100)
        let g = MomentumGlide(start: 50, rate: 60 * 1.015)
        let played = Self.playChat(controller, canvas, Self.gesture(g, sign: 1), from: g.start - 0.12, until: g.lastTime + 1.5)

        let reached = try #require(played.offsets.firstIndex { $0 >= bottom })
        #expect(played.offsets.allSatisfy { $0 <= bottom }, "never past the bottom")
        #expect(played.offsets[reached...].allSatisfy { $0 == bottom }, "stays at the bottom once there")
        #expect(played.travel[reached] <= played.travel[reached - 1] * 1.05, "no jump onto the bottom")
        #expect(controller.isAutoFollow, "following the latest after reaching the bottom")
        let uneven = MomentumGlide.unevenness(played.travel, frames: played.frames, hz: Self.frameHz,
                                              window: Self.glideWindow(g, until: played.frames[reached] - 0.02))
        #expect(uneven < 0.05, "the approach's unevenness is \(uneven)")
        #expect(played.active.last == false)
        print("momentum chat into the bottom: approach unevenness \(uneven)")
    }

    @MainActor
    @Test func aGlideIntoTheTopSnapsOnceAndTheRestOutwardIsDropped() throws {
        let (controller, canvas) = try Self.chat()
        controller.scroll.snapTo(1100)
        let g = MomentumGlide(start: 50, rate: 60 * 1.015)
        let played = Self.playChat(controller, canvas, Self.gesture(g, sign: -1), from: g.start - 0.12, until: g.lastTime + 1.5)

        let reached = try #require(played.offsets.firstIndex { $0 <= 0 })
        #expect(played.offsets.allSatisfy { $0 >= 0 }, "never past the top")
        #expect(played.offsets[reached...].allSatisfy { $0 == 0 }, "stays at the top once there")
        #expect(-played.travel[reached] <= -played.travel[reached - 1] * 1.05, "no jump onto the top")
        #expect(!controller.isAutoFollow)
        let uneven = MomentumGlide.unevenness(played.travel, frames: played.frames, hz: Self.frameHz,
                                              window: Self.glideWindow(g, until: played.frames[reached] - 0.02))
        #expect(uneven < 0.05, "the approach's unevenness is \(uneven)")
        #expect(played.active.last == false)
        #expect(!controller.isScrollingInMotion)
        print("momentum chat into the top: approach unevenness \(uneven)")
    }

    @MainActor
    @Test func aTouchDuringAGlideStopsItInTheSameFrame() throws {
        let (controller, canvas) = try Self.chat()
        controller.scroll.snapTo(3000)
        let g = MomentumGlide(start: 50, rate: 120 * 1.015)
        let touchAt = g.start + 0.35
        let played = Self.playChat(controller, canvas, Self.gesture(g, sign: 1, touchAt: touchAt, touchDY: -2),
                                   from: g.start - 0.12, until: touchAt + 0.3)

        let uneven = MomentumGlide.unevenness(played.travel, frames: played.frames, hz: Self.frameHz,
                                              window: Self.glideWindow(g, until: touchAt - 0.02))
        #expect(uneven < 0.05, "the glide's unevenness is \(uneven)")
        // The first frame computed after the touch arrived moves by the touch alone, and nothing moves after it.
        let touched = try #require(played.frames.firstIndex { $0 - 1 / Self.frameHz >= touchAt + 0.002 })
        #expect(abs(played.travel[touched] - -2) < 0.01, "the touch's frame moved \(played.travel[touched])")
        #expect(played.travel[(touched + 1)...].allSatisfy { $0 == 0 }, "the glide's rest is dropped")
        print("momentum chat touch during a glide: glide unevenness \(uneven)")
    }

    @MainActor
    @Test func theViewerGlidesBySmoothFrameStepsAndATouchStopsIt() throws {
        _ = NSApplication.shared
        let ctl = ZeroKitViewerCanvasController()
        let canvas = try ZeroKitCanvasView(frame: NSRect(origin: .zero, size: CGSize(width: 680, height: 480)))
        canvas.controller = ctl
        ctl.canvasView = canvas
        ctl.scroll.updateExtents(content: 20_000, viewport: 480)
        ctl.scroll.snapTo(3000)
        let g = MomentumGlide(start: 50, rate: 120 * 1.015)
        let touchAt = g.start + 0.5
        let events = Self.gesture(g, sign: 1, touchAt: touchAt, touchDY: -2)
        let played = Self.play(events, from: g.start - 0.12, until: touchAt + 0.3, canvas: canvas,
                               setTime: { ctl.scrollEventTimeForTesting = $0 },
                               offset: { ctl.scroll.offset },
                               inMotion: { ctl.isScrollingInMotion },
                               step: { dt, now in ctl.step(dt: dt, viewportPt: CGSize(width: 680, height: 480), now: now) })

        let window = Self.glideWindow(g, until: touchAt - 0.02)
        let uneven = MomentumGlide.unevenness(played.travel, frames: played.frames, hz: Self.frameHz, window: window)
        #expect(uneven < 0.05, "the viewer's glide unevenness is \(uneven)")
        // In motion, so text is drawn at fractions of a pixel.
        let still = played.frames.indices.filter { window.contains(played.frames[$0]) && !played.inMotion[$0] }
        #expect(still.isEmpty, "\(still.count) frames of the glide not in motion")
        let touched = try #require(played.frames.firstIndex { $0 - 1 / Self.frameHz >= touchAt + 0.002 })
        #expect(abs(played.travel[touched] - -2) < 0.01, "the touch's frame moved \(played.travel[touched])")
        #expect(played.travel[(touched + 1)...].allSatisfy { $0 == 0 }, "the glide's rest is dropped")
        print("momentum viewer glide unevenness \(uneven)")
    }
}
#endif

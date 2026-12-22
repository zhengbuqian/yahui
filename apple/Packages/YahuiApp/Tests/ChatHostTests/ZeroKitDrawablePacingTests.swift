import Foundation
import Testing
#if os(macOS)
import ZeroKitMac

/// One canvas's `CAMetalLayer` as frame pacing sees it: presented frames are shown in order, one per refresh, once the
/// GPU has drawn them; the frame on screen keeps its drawable until the next one replaces it and gives it back just
/// after that refresh. Refresh `k` is at `k · period`.
struct DrawableQueueModel {
    static let period = 1.0 / 60
    static let gpu = 0.001
    static let release = 0.0003
    static let drawables = 3

    /// Refreshes at which nothing new of this layer is shown although a frame is ready (the system skipped it).
    var dropped: Set<Int> = []
    /// Refreshes at which a new frame of this layer was shown.
    private(set) var shown: Set<Int> = []
    private var ready: [Double] = []
    private var onScreen = false
    private var releases: [Double] = []
    private var nextRefresh = 1

    init(dropped: Set<Int> = []) {
        self.dropped = dropped
    }

    private func shows(_ k: Int) -> Bool {
        !dropped.contains(k) && (ready.first.map { $0 <= Double(k) * Self.period } ?? false)
    }

    /// The refreshes and the drawables given back up to `t`.
    mutating func advance(to t: Double) {
        while Double(nextRefresh) * Self.period <= t {
            let v = Double(nextRefresh) * Self.period
            if shows(nextRefresh) {
                ready.removeFirst()
                if onScreen { releases.append(v + Self.release) }
                onScreen = true
                shown.insert(nextRefresh)
            }
            nextRefresh += 1
        }
        releases.removeAll { $0 <= t }
    }

    /// `nextDrawable()` asked at `t`: when it returns.
    mutating func nextDrawable(at t: Double) -> Double {
        var t = t
        advance(to: t)
        while ready.count + (onScreen ? 1 : 0) + releases.count >= Self.drawables {
            if let r = releases.min() {
                t = r
            } else {
                var k = nextRefresh
                while !shows(k) { k += 1 }
                t = Double(k) * Self.period + Self.release
            }
            advance(to: t)
        }
        return t
    }

    mutating func present(at t: Double) {
        ready.append(t + Self.gpu)
    }
}

/// Canvases drawing every refresh from display-link callbacks on one main thread, each with its own layer and pacing.
/// A callback for refresh `k` is due `lead` before it and runs when the main thread is free, however late (with the
/// times it was due for); it steps and builds a scene (`work`), takes a drawable, encodes (`encode`) and presents.
struct TwoCanvasMainThread {
    static let lead = 0.0046
    static let work = 0.0008
    static let encode = 0.0003

    struct Canvas {
        var layer: DrawableQueueModel
        var pacing = ZeroKitDrawablePacing()
        /// Each frame's wait for its drawable (ms).
        var waitsMs: [Double] = []
        /// Each callback's start after the refresh before the one it is for (ms).
        var startsMs: [Double] = []
    }

    var canvases: [Canvas]
    /// Before the callbacks due for refresh `k`, the main thread is busy for `busy[k]` seconds from 1 ms before they
    /// are due.
    var busy: [Int: Double] = [:]
    var paced = true

    mutating func run(refreshes: Int) {
        let p = DrawableQueueModel.period
        var free = 0.0
        for k in 1..<refreshes {
            let due = Double(k) * p - Self.lead
            if let d = busy[k] { free = max(free, due - 0.001) + d }
            for i in canvases.indices {
                let refresh = Double(k - 1) * p
                let start = max(due, free)
                canvases[i].startsMs.append((start - refresh) * 1000)
                let asked = start + Self.work
                free = asked
                if paced && !canvases[i].pacing.mayTakeDrawable(at: asked, refresh: refresh, period: p) { continue }
                let got = canvases[i].layer.nextDrawable(at: asked)
                canvases[i].waitsMs.append((got - asked) * 1000)
                if paced { canvases[i].pacing.tookDrawable(asked: asked, got: got, refresh: refresh, period: p) }
                canvases[i].layer.present(at: got + Self.encode)
                free = got + Self.encode
            }
        }
        for i in canvases.indices { canvases[i].layer.advance(to: Double(refreshes) * p) }
    }
}

@Suite("ZeroKit drawable pacing")
struct ZeroKitDrawablePacingTests {
    static let p = 1.0 / 60
    /// Refresh `k` of the display in these tests.
    static func r(_ k: Int) -> Double { 10 + Double(k) * p }

    @Test func theLastRefreshFollowsTheLinksRefreshAndPeriod() {
        #expect(abs(ZeroKitDrawablePacing.refresh(atOrBefore: Self.r(1) + 0.012, refresh: Self.r(1), period: Self.p) - Self.r(1)) < 1e-9)
        #expect(abs(ZeroKitDrawablePacing.refresh(atOrBefore: Self.r(2) + 0.001, refresh: Self.r(1), period: Self.p) - Self.r(2)) < 1e-9,
                "a callback that ran past the refresh it was for")
        #expect(abs(ZeroKitDrawablePacing.refresh(atOrBefore: Self.r(3) + 0.001, refresh: Self.r(1), period: Self.p) - Self.r(3)) < 1e-9)
        #expect(ZeroKitDrawablePacing.refresh(atOrBefore: 20, refresh: Self.r(1), period: 0) == Self.r(1))
    }

    /// A display-link frame for refresh `k` asks for a drawable `atMs` after refresh `k − 1` (12.8 ms: on time) and,
    /// allowed to take one, gets it `waitMs` later. Whether it was allowed.
    static func frame(_ pacing: inout ZeroKitDrawablePacing, for k: Int, atMs: Double = 12.8, waitMs: Double = 0) -> Bool {
        let asked = r(k - 1) + atMs / 1000
        guard pacing.mayTakeDrawable(at: asked, refresh: r(k - 1), period: p) else { return false }
        pacing.tookDrawable(asked: asked, got: asked + waitMs / 1000, refresh: r(k - 1), period: p)
        return true
    }

    /// A callback runs past its refresh; the next one, on time, would put a second frame into the same interval.
    @Test func theFrameAfterALateFrameIsSkippedOnce() {
        var pacing = ZeroKitDrawablePacing()
        let allowed = [
            Self.frame(&pacing, for: 1),
            Self.frame(&pacing, for: 2, atMs: 18.5),
            Self.frame(&pacing, for: 3),
            Self.frame(&pacing, for: 4),
        ]
        #expect(allowed == [true, true, false, true])
        #expect(pacing.lateSkips == 1 && pacing.drainSkips == 0)
    }

    /// The queue is full: a frame waits until just after its refresh for a drawable, so the frame after it is skipped.
    @Test func theFrameAfterAWaitForARefreshIsSkippedToDrainTheQueue() {
        var pacing = ZeroKitDrawablePacing()
        let allowed = [
            Self.frame(&pacing, for: 1),
            Self.frame(&pacing, for: 2, waitMs: 4.2),
            Self.frame(&pacing, for: 3),
            Self.frame(&pacing, for: 4),
        ]
        #expect(allowed == [true, true, false, true])
        #expect(pacing.drainSkips == 1 && pacing.lateSkips == 0)
    }

    /// Frames whose scene takes longer than the callback's lead get their drawable after their refresh, one in each
    /// interval: none is skipped.
    @Test func framesThatAreAllSlowAreNotSkipped() {
        var pacing = ZeroKitDrawablePacing()
        let allowed = (1...30).map { Self.frame(&pacing, for: $0, atMs: 22) }
        #expect(allowed.allSatisfy { $0 })
        #expect(pacing.drainSkips == 0 && pacing.lateSkips == 0)
    }

    /// A frame drawn outside the display link (an immediate redraw on input) takes the interval's place.
    @Test func aFrameDrawnOutsideTheLinkTakesTheIntervalsPlace() {
        var pacing = ZeroKitDrawablePacing()
        pacing.tookDrawable(asked: Self.r(1) + 0.004, got: Self.r(1) + 0.004, refresh: nil, period: 0)
        let allowed = [Self.frame(&pacing, for: 2), Self.frame(&pacing, for: 3)]
        #expect(allowed == [false, true])
        #expect(pacing.lateSkips == 1 && pacing.drainSkips == 0)
    }

    /// Two canvases draw every refresh at 60 Hz. One callback runs late once, and the system skips showing a ready
    /// frame of each canvas a few times, each adding a frame to that canvas's queue for good. Unpaced, the first
    /// canvas's queue fills: every `nextDrawable()` waits for the refresh and the second canvas's callbacks run more
    /// than a refresh late. Paced, each full queue costs one wait and one skipped frame, and every refresh still shows a
    /// new frame of each canvas.
    @Test func withTwoCanvasesAFullQueueIsDrainedAndCallbacksStayOnTime() throws {
        func scene(paced: Bool) -> TwoCanvasMainThread {
            var s = TwoCanvasMainThread(canvases: [
                .init(layer: DrawableQueueModel(dropped: [90, 100, 110])),
                .init(layer: DrawableQueueModel(dropped: [95, 105])),
            ])
            s.busy = [60: 0.006]
            s.paced = paced
            s.run(refreshes: 900)
            return s
        }
        func p(_ xs: ArraySlice<Double>, _ q: Double) -> Double {
            let s = xs.sorted()
            return s[min(s.count - 1, Int((Double(s.count - 1) * q).rounded()))]
        }

        let unpaced = scene(paced: false)
        let a0 = unpaced.canvases[0], b0 = unpaced.canvases[1]
        #expect(p(a0.waitsMs.suffix(300), 0.5) > 3, "unpaced, the full queue makes every frame wait for the refresh")
        #expect(p(b0.startsMs.suffix(300), 0.5) > 1000 * Self.p, "and the other canvas's callbacks run past their refresh")

        let paced = scene(paced: true)
        for c in paced.canvases {
            let waits = c.waitsMs.filter { $0 > 0.1 }
            #expect(waits.count == c.pacing.drainSkips, "one wait for each time the queue filled, then it was drained")
            #expect(c.waitsMs.suffix(600).allSatisfy { $0 < 0.1 })
            #expect(p(c.startsMs.suffix(600), 0.95) < 14, "callbacks start at their time")
            let missing = (300..<899).filter { !c.layer.shown.contains($0) }
            #expect(missing.isEmpty, "every refresh shows a new frame: \(missing.prefix(8))")
        }
        #expect(paced.canvases[0].pacing.drainSkips >= 1)
        #expect(paced.canvases.allSatisfy { $0.pacing.lateSkips >= 1 }, "the late callback's next frame was skipped")
    }
}
#endif

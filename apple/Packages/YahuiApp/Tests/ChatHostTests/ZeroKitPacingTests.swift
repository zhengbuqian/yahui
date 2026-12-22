import Foundation
import Testing
@testable import ChatHost

/// A recorder driven by hand: display-link ticks at 60 Hz, scroll events and frames at chosen times.
@MainActor final class PacingRig {
    static let period = 1.0 / 60.0
    var now = 0.0
    var lines: [String] = []
    let recorder: ZeroKitPacingRecorder

    init(seconds: ZeroKitPacingSeconds = ZeroKitPacingSeconds(), kind: ZeroKitPacingRecorder.Kind = .chat) {
        recorder = ZeroKitPacingRecorder(kind: kind, seconds: seconds, schedulesFlush: false)
        recorder.clock = { [unowned self] in self.now }
        recorder.write = { [unowned self] in self.lines.append($0) }
    }

    /// The link fires for the refresh shown at `target`: the scroll events come first, the step starts `lateMs` after
    /// the refresh before `target` and returns `asks`; with an `offset` a frame showing it is handed off `handoffMs`
    /// after the step (2 ms) and the scene build (1 ms), when the canvas has skipped `skips` frames so far.
    func tick(_ target: Double, lateMs: Double = 1, asks: Bool = true, events: Int = 0, glideEvents: Int = 0,
              glide: Bool = false, fingersOn: Bool = false, offset: Float? = nil, handoffMs: Double = 0.5,
              skips: (drain: Int, late: Int) = (0, 0), enabled: Bool = true) {
        for _ in 0..<events { recorder.scrollEvent(momentum: false) }
        for _ in 0..<glideEvents { recorder.scrollEvent(momentum: true) }
        now = target - Self.period + lateMs / 1000
        recorder.stepBegan(enabled: enabled, target: target, momentum: glide)
        now += 0.002
        _ = recorder.stepEnded(asks)
        guard let offset else { return }
        now += 0.001 + handoffMs / 1000
        recorder.frame(offset: offset, fingersOn: fingersOn, stepMs: 2, buildMs: 1, drawableWaitMs: 0.2,
                       drainSkips: skips.drain, lateSkips: skips.late, key: true, visible: false,
                       nominalPeriod: Self.period)
    }

    static func fields(_ line: String) -> [String: [Double]] {
        var out: [String: [Double]] = [:]
        for token in line.split(separator: " ").dropFirst() {
            let kv = token.split(separator: "=", maxSplits: 1)
            out[String(kv[0])] = kv[1].split(separator: "/").map { Double($0) ?? .nan }
        }
        return out
    }
}

@Suite("ZeroKit pacing log")
@MainActor
struct ZeroKitPacingTests {
    static func close(_ a: [Double]?, _ b: [Double], _ tolerance: Double = 0.011) -> Bool {
        guard let a, a.count == b.count else { return false }
        return zip(a, b).allSatisfy { abs($0 - $1) <= tolerance }
    }

    /// One second of fingers-on scrolling at 60 Hz: a refresh the link never fired for, a frame asked for and not handed
    /// off, a refresh the canvas did not ask for; slow steps and one slow hand-off.
    @Test func aSecondOfFramesGivesItsMissedRefreshesEventsAndSpreads() throws {
        let rig = PacingRig()
        var expected = ZeroKitPacingSummary.EventsPerFrame()
        var pending = 0
        let lateSteps: [Int: Double] = [40: 5, 41: 6, 42: 7, 43: 9]
        for k in 0..<60 {
            // Refresh 10: no callback (a stalled main thread).
            if k == 10 { continue }
            let events = k == 0 ? 0 : (k % 4 == 2 ? 2 : (k % 4 == 3 ? 0 : 1))
            pending += events
            // Refresh 20: asked for, not handed off. Refresh 30: not asked for (frame 29 asked for none).
            let drawn = k != 20 && k != 30
            rig.tick(100 + Double(k) / 60, lateMs: lateSteps[k] ?? 1, asks: k != 29 && k != 30, events: events,
                     fingersOn: true, offset: drawn ? Float(4 * k) : nil, handoffMs: k == 50 ? 8 : 0.5)
            if drawn {
                expected.add(pending)
                pending = 0
            }
        }
        rig.recorder.flush(now: 100.9)
        #expect(rig.lines.isEmpty, "the second has not ended")
        rig.recorder.flush(now: 101.3)
        try #require(rig.lines.count == 1)
        let f = PacingRig.fields(rig.lines[0])
        #expect(f["t"] == [100] && f["vw"] == [0])
        #expect(f["n"] == [57])
        #expect(Self.close(f["per"], [16.67]))
        #expect(f["miss"] == [2], "refresh 10 and refresh 20; refresh 30 was not asked for")
        #expect(Self.close(f["gx"], [33.33]))
        #expect(f["lost"] == [1])
        #expect(Self.close(f["lat"], [1, 5, 9]), "p50 of 53 × 1 ms and 5, 6, 7, 9 ms; p95 is the 54th of 57")
        #expect(Self.close(f["wk"], [3, 3, 3]))
        #expect(Self.close(f["ho"], [0.5, 0.5, 8]))
        #expect(Self.close(f["dw"], [0.2, 0.2, 0.2]))
        #expect(f["nf"] == [57] && f["nm"] == [0] && f["nn"] == [0])
        #expect(f["fe"] == [Double(expected.none), Double(expected.one), Double(expected.more)])
        #expect(expected.one > 0 && expected.more > 0 && expected.none > 0)
        #expect(Self.close(f["fd"], [4, 4, 8]), "8 pt after each refresh without a frame")
        #expect(Self.close(f["fu"], [0]), "the same speed throughout, also across the missing frames")
        #expect(f["me"] == [0, 0, 0] && f["md"] == [0, 0, 0])
        #expect(f["cv"] == [1] && f["key"] == [1] && f["vis"] == [0] && f["pg"] == [0])
        #expect(f["sq"] == [0] && f["sl"] == [0])
    }

    /// The canvas's counts of skipped frames become the skips of each second: those before a second's first frame
    /// count in that second, those before recording began in none.
    @Test func skippedFramesAreCountedPerSecond() throws {
        let rig = PacingRig()
        // Recording begins with 3 + 5 skips counted already.
        rig.tick(100, offset: 0, skips: (3, 5))
        for k in 1..<60 {
            // Frames skipped at refreshes 20 and 21 after late frames, at 40 after a wait for a drawable.
            if k == 20 || k == 21 || k == 40 { continue }
            let drain = k > 40 ? 4 : 3
            let late = k > 21 ? 7 : 5
            rig.tick(100 + Double(k) / 60, offset: Float(k), skips: (drain, late))
        }
        rig.tick(101, offset: 60, skips: (5, 7))
        rig.recorder.flush(now: 102.3)
        try #require(rig.lines.count == 2)
        let a = PacingRig.fields(rig.lines[0]), b = PacingRig.fields(rig.lines[1])
        #expect(a["sl"] == [2] && a["sq"] == [1])
        #expect(b["sl"] == [0] && b["sq"] == [1], "skipped before the next second's first frame")
        #expect(a["n"] == [57])
    }

    /// Target times that jitter around the refresh: the period stays the screen's and no refresh reads as missed.
    @Test func jitterInTheTargetTimesDoesNotShortenThePeriod() throws {
        let rig = PacingRig()
        for k in 0..<60 {
            let jitter = k == 0 ? 0 : (k % 2 == 0 ? 0.002 : -0.002)
            rig.tick(200 + Double(k) / 60 + jitter, fingersOn: true, offset: Float(4 * k))
        }
        rig.recorder.flush(now: 201.3)
        try #require(rig.lines.count == 1)
        let f = PacingRig.fields(rig.lines[0])
        #expect(f["n"] == [60])
        #expect(Self.close(f["per"], [16.67]))
        #expect(f["miss"] == [0])
    }

    /// Unevenness, apart for fingers on and a glide.
    @Test func unevennessIsTheLargestSpeedJumpOfEachPhase() throws {
        let rig = PacingRig()
        var offset: Float = 0
        var k = 0
        // Fingers on: a frame with no event stands still between frames that move 4 pt.
        for travel: Float in [0, 4, 4, 4, 0, 4, 4, 4, 4, 4] {
            offset += travel
            rig.tick(200 + Double(k) / 60, events: travel == 0 && k > 0 ? 0 : 1, fingersOn: true, offset: offset)
            k += 1
        }
        // A glide: one frame takes two frames' travel.
        for (i, travel) in ([4, 4, 4, 8, 4, 4, 4, 4, 4, 4] as [Float]).enumerated() {
            offset += travel
            rig.tick(200 + Double(k) / 60, glideEvents: i == 3 ? 2 : 1, glide: true, offset: offset)
            k += 1
        }
        rig.recorder.flush(now: 201.3)
        try #require(rig.lines.count == 1)
        let f = PacingRig.fields(rig.lines[0])
        // Speeds 240, 0, 240 pt/s: |0 − 240| / 160.
        #expect(Self.close(f["fu"], [1.5]))
        // Speeds 240, 480, 240 pt/s: |480 − 240| / 320.
        #expect(Self.close(f["mu"], [0.75]))
        #expect(f["nf"] == [10] && f["nm"] == [10] && f["nn"] == [0])
        #expect(f["fe"] == [2, 8, 0], "the frame that stands still, and the first: its event came before recording began")
        #expect(f["me"] == [0, 9, 1])
        #expect(Self.close(f["fd"], [0, 4, 4]))
        #expect(Self.close(f["md"], [4, 4, 8]))
        #expect(f["miss"] == [0] && f["lost"] == [0])
    }

    @Test func nothingIsRecordedWithTheSettingOff() {
        let rig = PacingRig()
        for k in 0..<30 {
            rig.tick(100 + Double(k) / 60, events: 1, fingersOn: true, offset: Float(k), enabled: false)
        }
        rig.recorder.flush(now: 105)
        #expect(rig.lines.isEmpty)
        #expect(!rig.recorder.isOn)

        // On for part of a second, then off: that part is dropped.
        for k in 0..<30 { rig.tick(102 + Double(k) / 60, offset: Float(k)) }
        #expect(rig.recorder.isOn)
        rig.tick(102.6, offset: 1, enabled: false)
        #expect(!rig.recorder.isOn)
        rig.recorder.flush(now: 110)
        #expect(rig.lines.isEmpty)
    }

    /// A second with ticks but no frame writes no line; each line counts the canvases that drew in its second.
    @Test func aSecondWithoutFramesWritesNothingAndCanvasesAreCounted() throws {
        let seconds = ZeroKitPacingSeconds()
        let a = PacingRig(seconds: seconds)
        let b = PacingRig(seconds: seconds, kind: .viewer)
        for k in 0..<10 {
            a.tick(100 + Double(k) / 60, offset: Float(k))
            b.tick(100 + Double(k) / 60, offset: Float(k))
        }
        for k in 0..<60 { a.tick(101 + Double(k) / 60, asks: false) }
        b.recorder.flush(now: 101.3)
        for k in 0..<5 { a.tick(102 + Double(k) / 60, offset: Float(k)) }
        a.recorder.flush(now: 103.3)
        a.recorder.flush(now: 104.3)
        try #require(a.lines.count == 2 && b.lines.count == 1)
        let a0 = PacingRig.fields(a.lines[0]), a1 = PacingRig.fields(a.lines[1]), b0 = PacingRig.fields(b.lines[0])
        #expect(a0["t"] == [100] && a0["n"] == [10] && a0["cv"] == [2])
        #expect(a1["t"] == [102] && a1["n"] == [5] && a1["cv"] == [1])
        #expect(b0["t"] == [100] && b0["cv"] == [2] && b0["vw"] == [1])
        #expect(a0["id"] != b0["id"])
    }

    @Test func aLineHasOnlyTheFixedKeysAndNumbers() throws {
        let rig = PacingRig()
        for k in 0..<20 {
            rig.tick(300 + Double(k) / 60, events: k % 2, glideEvents: k > 10 ? 1 : 0, glide: k > 10,
                     fingersOn: k <= 10, offset: Float(k * 3))
        }
        rig.recorder.flush(now: 301.5)
        try #require(rig.lines.count == 1)
        let line = rig.lines[0]
        let tokens = line.split(separator: " ").map(String.init)
        #expect(tokens.first == ZeroKitPacingSummary.prefix)
        let number = try Regex("^-?[0-9]+(\\.[0-9]+)?(/-?[0-9]+(\\.[0-9]+)?)*$")
        var keys: [String] = []
        for token in tokens.dropFirst() {
            let kv = token.split(separator: "=", maxSplits: 1).map(String.init)
            try #require(kv.count == 2, "\(token)")
            keys.append(kv[0])
            #expect(kv[1].wholeMatch(of: number) != nil, "\(token)")
        }
        #expect(keys == ZeroKitPacingSummary.keys)
        #expect(!line.contains("\n"))
    }
}

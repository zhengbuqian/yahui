import Foundation

/// Trackpad momentum handed to the frames by time.
///
/// After the fingers lift, the system sends momentum events on its own clock. Applied as they arrive, some frames get
/// two events and some none, so the glide's slow-down swells and fades instead of easing evenly. Here each event's
/// travel is spread evenly over the interval since the event before it, both read from the events' timestamps (the
/// clock the frames' times are on), and each frame takes the travel that falls in its own span of that time.
///
/// - Frames read the glide at a playhead that moves on by each frame's interval and stays `targetLag` behind the frame
///   time: the frame interval (a frame is computed about one interval before it is shown), plus one event interval
///   (the interval a frame reads is then already known), plus a small margin for events that reach the app a little
///   after their timestamp. The target is set by the first frame of a glide.
/// - At the lift the fingers' events were shown with less lag. The playhead starts at the glide's start and moves up to
///   `slowestRate` slower than the frames until it is `targetLag` behind, so the lag builds up over a few frames
///   instead of a frame that stands still.
/// - The playhead never passes the latest event: a late event makes that frame take what is known, and the lag is
///   longer from then on.
/// - The travel handed out adds up to the events' travel, and the slow-down is the system's own.
/// - `clear()` (a new touch) drops the travel still to come; otherwise it runs out after the last event.
public struct ZeroKitMomentumResampler: Sendable {
    /// Added to the lag: how late after its timestamp an event may reach the app without delaying a frame.
    public static let margin: Double = 0.004
    /// The interval of an event that has no event just before it.
    public static let defaultInterval: Double = 1.0 / 120.0
    /// Events further apart than this belong to different glides.
    public static let gap: Double = 0.05
    /// While the lag is short of its target by `s`, the playhead moves at `1 − s / buildUp` of the frames' pace.
    public static let buildUp: Double = 0.05
    public static let slowestRate: Double = 0.75

    /// An event's travel, spread evenly over `start...end`; `start` moves on as frames take from it.
    private struct Span: Sendable {
        var start: Double
        var end: Double
        var travel: Double
    }

    private var spans: [Span] = []
    /// The time of the latest event, momentum or not.
    private var lastEventTime: Double?
    /// Where in event time the frames have read up to; nil until the first frame of a glide.
    private var playhead: Double?
    /// How far behind the frame time the playhead is to stay; nil until the first frame of a glide.
    public private(set) var targetLag: Double?
    /// How far behind the last frame's time the playhead was after it.
    public private(set) var lag: Double?

    public init() {}

    /// Travel not handed out yet.
    public var isPending: Bool { !spans.isEmpty }

    public var pendingTravel: Double { spans.reduce(0) { $0 + $1.travel } }

    /// An event without momentum travel at `time` (fingers on the trackpad, or their lift): the next momentum event's
    /// interval starts here.
    public mutating func mark(at time: Double) {
        lastEventTime = time
        if spans.isEmpty { endGlide() }
    }

    private mutating func endGlide() {
        playhead = nil
        targetLag = nil
        lag = nil
    }

    /// A momentum event at `time` that moved `travel` points.
    public mutating func add(_ travel: Float, at time: Double) {
        let amount = Double(travel)
        if let last = lastEventTime, time <= last, !spans.isEmpty {
            // At the time of the event before it: that interval takes this travel too.
            spans[spans.count - 1].travel += amount
            return
        }
        defer { lastEventTime = max(time, lastEventTime ?? time) }
        guard amount != 0 else { return }
        if let last = lastEventTime, time > last, time - last <= Self.gap {
            spans.append(Span(start: last, end: time, travel: amount))
        } else {
            if spans.isEmpty { endGlide() }
            spans.append(Span(start: time - Self.defaultInterval, end: time, travel: amount))
        }
    }

    /// The travel that falls in the frame shown at `frameTime`; `frameInterval` is the time since the frame before it.
    public mutating func take(frameTime: Double, frameInterval: Double) -> Float {
        guard !spans.isEmpty else { return 0 }
        let interval = max(0, frameInterval)
        let target: Double
        if let t = targetLag {
            target = t
        } else {
            let newest = spans[spans.count - 1]
            let eventInterval = min(1.0 / 30.0, max(Self.defaultInterval, newest.end - newest.start))
            target = min(1.0 / 30.0, max(1.0 / 240.0, interval)) + eventInterval + Self.margin
            targetLag = target
        }
        // A glide starts where its first event's interval starts, or later when its first frame comes late.
        var at = playhead ?? max(spans[0].start, frameTime - interval - target)
        let short = target - (frameTime - (at + interval))
        at += interval * (short > 0 ? max(Self.slowestRate, 1 - short / Self.buildUp) : 1)
        let playhead = min(at, spans[spans.count - 1].end)
        self.playhead = playhead
        lag = frameTime - playhead
        var out = 0.0
        while let s = spans.first, s.end <= playhead {
            out += s.travel
            spans.removeFirst()
        }
        if var s = spans.first, playhead > s.start {
            let part = s.travel * (playhead - s.start) / (s.end - s.start)
            out += part
            s.travel -= part
            s.start = playhead
            spans[0] = s
        }
        return Float(out)
    }

    /// Drops the travel still to come (a new touch stops the glide).
    public mutating func clear() {
        spans.removeAll()
        endGlide()
    }
}

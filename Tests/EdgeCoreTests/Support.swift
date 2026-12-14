import Testing
@testable import EdgeCore

/// A pad with round numbers: 1 mm is 1/120 of the width and 1/80 of the height.
/// With the default settings the edge strips are 6 mm wide and the corner squares are 14 mm.
let testSurface = SurfaceSize(widthMM: 120, heightMM: 80)

/// The built-in trackpad that was probed on the real machine.
let realSurface = SurfaceSize(widthMM: 121.94, heightMM: 74.08)

/// The Magic Trackpad that was probed on the real machine.
let magicSurface = SurfaceSize(widthMM: 156, heightMM: 110.4)

/// The hardware sends a frame every 8 ms while anything is on the pad.
let frameInterval: Double = 0.008

/// Millimetres across the test pad as a fraction of its width.
func mmX(_ mm: Double, on surface: SurfaceSize = testSurface) -> Double { mm / surface.widthMM }
/// Millimetres up the test pad as a fraction of its height.
func mmY(_ mm: Double, on surface: SurfaceSize = testSurface) -> Double { mm / surface.heightMM }

func finger(_ x: Double, _ y: Double, id: Int32 = 1) -> TouchPoint {
    TouchPoint(id: id, x: x, y: y, isTouching: true, size: 0.44)
}

/// A contact that is on the sensor but not pressed on the glass (hovering, lifting, lingering).
func hover(_ x: Double, _ y: Double, id: Int32 = 1) -> TouchPoint {
    TouchPoint(id: id, x: x, y: y, isTouching: false, size: 0.1)
}

/// A point measured in millimetres inwards from a corner of the pad.
func point(in corner: Corner, fromSideMM: Double, fromEndMM: Double,
           on surface: SurfaceSize = testSurface) -> (x: Double, y: Double) {
    let dx = fromSideMM / surface.widthMM
    let dy = fromEndMM / surface.heightMM
    switch corner {
    case .topLeft: return (dx, 1 - dy)
    case .topRight: return (1 - dx, 1 - dy)
    case .bottomLeft: return (dx, dy)
    case .bottomRight: return (1 - dx, dy)
    }
}

/// Inside the corner square but outside the edge strip (10 mm from the side, 7 mm from the end).
func cornerOnly(_ corner: Corner, on surface: SurfaceSize = testSurface) -> (x: Double, y: Double) {
    point(in: corner, fromSideMM: 10, fromEndMM: 7, on: surface)
}

/// Inside both the corner square and the edge strip (3 mm from the side, 7 mm from the end).
func cornerInStrip(_ corner: Corner, on surface: SurfaceSize = testSurface) -> (x: Double, y: Double) {
    point(in: corner, fromSideMM: 3, fromEndMM: 7, on: surface)
}

func edge(of corner: Corner) -> Edge {
    switch corner {
    case .topLeft, .bottomLeft: return .left
    case .topRight, .bottomRight: return .right
    }
}

/// Every corner armed as a single tap with its own action, both edges armed.
func allSingleCorners() -> Settings {
    var s = Settings()
    s.topLeft = CornerBinding(action: .playPause, tap: .single)
    s.topRight = CornerBinding(action: .mute, tap: .single)
    s.bottomLeft = CornerBinding(action: .nextTrack, tap: .single)
    s.bottomRight = CornerBinding(action: .previousTrack, tap: .single)
    return s
}

/// Every corner armed as a double tap with its own action, both edges armed.
func allDoubleCorners() -> Settings {
    var s = allSingleCorners()
    for corner in Corner.allCases {
        s.setBinding(CornerBinding(action: s.binding(for: corner).action, tap: .double), for: corner)
    }
    return s
}

func edgesOff(_ settings: Settings) -> Settings {
    var s = settings
    s.leftEdge = .none
    s.rightEdge = .none
    return s
}

func deltas(_ events: [GestureEvent]) -> [Double] {
    events.compactMap { if case .slideChanged(_, let delta) = $0 { return delta } else { return nil } }
}

/// The delta of the one `slideChanged` in `events`, or NaN (which is close to nothing) when there is not
/// exactly one, so a wrong number of events fails the expectation instead of crashing the run.
func delta(_ events: [GestureEvent]) -> Double {
    let all = deltas(events)
    return all.count == 1 && events.count == 1 ? all[0] : .nan
}

func isClose(_ a: Double, _ b: Double, tolerance: Double = 1e-9) -> Bool { abs(a - b) <= tolerance }

// MARK: - Grammar

/// Checks an event stream against the legal order written in Contract.swift:
///
///   edgeTouchBegan -> (edgeTouchCancelled | slideBegan -> slideChanged* -> slideEnded)
///   cornerTouchBegan -> (cornerTouchCancelled | cornerTapped)
///
/// with at most one edge sequence and one corner sequence open at a time, the corner cancelled before a
/// slide begins, and the edge cancelled before a tap completes.
struct GrammarChecker {
    enum EdgeSequence: Equatable { case candidate(Edge), sliding(Edge) }

    private(set) var edge: EdgeSequence?
    private(set) var corner: Corner?
    private(set) var violations: [String] = []
    private(set) var counts: [String: Int] = [:]

    var isSliding: Bool { if case .sliding = edge { return true } else { return false } }
    var hasOpenSequence: Bool { edge != nil || corner != nil }

    private mutating func fail(_ event: GestureEvent, _ why: String) {
        if violations.count < 20 {
            violations.append("\(event): \(why) (edge: \(String(describing: edge)), corner: \(String(describing: corner)))")
        }
    }

    private mutating func count(_ name: String) { counts[name, default: 0] += 1 }

    mutating func consume(_ events: [GestureEvent]) { for event in events { consume(event) } }

    mutating func consume(_ event: GestureEvent) {
        switch event {
        case .edgeTouchBegan(let e):
            count("edgeTouchBegan")
            if edge != nil { fail(event, "an edge sequence is already open") }
            if corner != nil { fail(event, "the edge sequence must open before the corner sequence") }
            edge = .candidate(e)
        case .edgeTouchCancelled(let e):
            count("edgeTouchCancelled")
            if edge != .candidate(e) { fail(event, "no edge candidate open on that edge") }
            edge = nil
        case .slideBegan(let e):
            count("slideBegan")
            if edge != .candidate(e) { fail(event, "no edge candidate open on that edge") }
            if corner != nil { fail(event, "the corner sequence must be cancelled before a slide begins") }
            edge = .sliding(e)
        case .slideChanged(let e, let delta):
            count("slideChanged")
            if edge != .sliding(e) { fail(event, "not inside a slide on that edge") }
            if !delta.isFinite { fail(event, "delta is not finite") }
            if delta == 0 { fail(event, "delta is zero") }
        case .slideEnded(let e):
            count("slideEnded")
            if edge != .sliding(e) { fail(event, "not inside a slide on that edge") }
            edge = nil
        case .cornerTouchBegan(let c):
            count("cornerTouchBegan")
            if corner != nil { fail(event, "a corner sequence is already open") }
            if isSliding { fail(event, "a corner sequence cannot open during a slide") }
            corner = c
        case .cornerTouchCancelled(let c):
            count("cornerTouchCancelled")
            if corner != c { fail(event, "no sequence open on that corner") }
            corner = nil
        case .cornerTapped(let c, _):
            count("cornerTapped")
            if corner != c { fail(event, "no sequence open on that corner") }
            if edge != nil { fail(event, "the edge sequence must be cancelled before a tap completes") }
            corner = nil
        }
    }
}

// MARK: - Scripted input

/// Drives a recognizer with scripted frames. Every event it produces is also run through the grammar
/// checker, and `isSliding` is compared with the stream after every call, so each test checks the grammar
/// for free.
struct Sim {
    var recognizer: GestureRecognizer
    /// Timestamp of the last frame sent.
    var time: Double = 50
    /// The size every frame carries from now on, as frames from a real trackpad do. nil carries none.
    var carried: SurfaceSize?
    private(set) var grammar = GrammarChecker()

    init(_ settings: Settings = Settings(), surface: SurfaceSize = testSurface) {
        recognizer = GestureRecognizer(settings: settings, surface: surface)
    }

    private mutating func record(_ events: [GestureEvent]) -> [GestureEvent] {
        grammar.consume(events)
        #expect(grammar.violations.isEmpty, "grammar violations: \(grammar.violations)")
        #expect(recognizer.isSliding == grammar.isSliding, "isSliding does not match the event stream")
        return events
    }

    /// Sends a frame at an absolute timestamp.
    @discardableResult
    mutating func frame(at timestamp: Double, _ touches: [TouchPoint]) -> [GestureEvent] {
        time = timestamp
        return record(recognizer.process(TouchFrame(timestamp: timestamp, touches: touches, surface: carried)))
    }

    /// Sends a frame `after` seconds past the previous one.
    @discardableResult
    mutating func frame(_ touches: [TouchPoint], after: Double = frameInterval) -> [GestureEvent] {
        frame(at: time + after, touches)
    }

    /// One finger on the pad, nothing else.
    @discardableResult
    mutating func touch(_ x: Double, _ y: Double, id: Int32 = 1, after: Double = frameInterval) -> [GestureEvent] {
        frame([finger(x, y, id: id)], after: after)
    }

    /// An empty frame: everything has lifted.
    @discardableResult
    mutating func lift(after: Double = frameInterval) -> [GestureEvent] {
        frame([], after: after)
    }

    /// Keeps one finger still for `seconds`, one frame every 8 ms.
    @discardableResult
    mutating func hold(_ x: Double, _ y: Double, id: Int32 = 1, seconds: Double) -> [GestureEvent] {
        var out: [GestureEvent] = []
        let end = time + seconds
        while time + frameInterval <= end + 1e-9 { out += touch(x, y, id: id) }
        return out
    }

    /// Moves one finger in a straight line to a point in `frames` equal steps, 8 ms apart.
    /// The starting point is where the finger already is, so it is not sent again.
    @discardableResult
    mutating func glide(from: (x: Double, y: Double), to: (x: Double, y: Double), id: Int32 = 1, frames: Int) -> [GestureEvent] {
        var out: [GestureEvent] = []
        for step in 1...frames {
            let f = Double(step) / Double(frames)
            out += touch(from.x + (to.x - from.x) * f, from.y + (to.y - from.y) * f, id: id)
        }
        return out
    }

    /// Lands a still finger, keeps it down with a frame every 8 ms, and lifts it `duration` seconds after
    /// landing. Returns every event from the landing to the lift.
    @discardableResult
    mutating func tap(_ x: Double, _ y: Double, id: Int32 = 1, duration: Double = 0.08,
                      after: Double = frameInterval) -> [GestureEvent] {
        let landed = time + after
        var out = frame(at: landed, [finger(x, y, id: id)])
        var next = landed + frameInterval
        while next < landed + duration - 1e-9 {
            out += frame(at: next, [finger(x, y, id: id)])
            next += frameInterval
        }
        out += frame(at: landed + duration, [])
        return out
    }

    /// Lands on the middle of an edge strip and moves far enough to begin a slide.
    /// Returns the y the slide began at (its reference).
    @discardableResult
    mutating func beginSlide(_ edge: Edge, id: Int32 = 1) -> Double {
        let x = edge == .left ? 0.02 : 0.98
        #expect(touch(x, 0.5, id: id) == [.edgeTouchBegan(edge)])
        let y = 0.5 + mmY(4)
        #expect(touch(x, y, id: id) == [.slideBegan(edge)])
        return y
    }

    @discardableResult
    mutating func reset() -> [GestureEvent] { record(recognizer.reset()) }

    @discardableResult
    mutating func update(_ settings: Settings) -> [GestureEvent] { record(recognizer.update(settings: settings)) }
}

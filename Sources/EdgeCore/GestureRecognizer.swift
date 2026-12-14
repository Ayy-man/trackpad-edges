// OWNER: gesture agent.

import Foundation

/// Turns touch frames into gesture events. A value type with no timers and no clock of its own:
/// time only advances through the timestamps of the frames it is fed, so it is fully deterministic.
///
/// "Finger" below means a contact with `isTouching == true`. Every other contact is treated as absent.
///
/// The recognizer is always in one of three states:
///   - idle: the last frame had no fingers. The next frame with exactly one finger is a lone landing.
///   - tracking: one lone finger is down and still has a live edge candidate, slide or corner candidate.
///   - blocked: nothing can start until a frame with no fingers arrives.
public struct GestureRecognizer: Sendable {
    /// Always stored clamped. Assigning directly (instead of through `update(settings:)`) is safe: the next
    /// `process` or `reset` call closes whatever was open, exactly as `update(settings:)` would have.
    public var settings: Settings {
        didSet {
            let clamped = settings.clamped()
            if clamped != settings { settings = clamped }
            if settings != oldValue { needsResync = true }
        }
    }

    /// Assigning a different size mid-gesture is handled like a settings change.
    public var surface: SurfaceSize {
        didSet { if surface != oldValue { needsResync = true } }
    }

    public init(settings: Settings = Settings(), surface: SurfaceSize = .fallback) {
        self.settings = settings.clamped()
        self.surface = surface
    }

    /// True between `slideBegan` and `slideEnded`.
    public var isSliding: Bool {
        if case .tracking(let track) = state, case .sliding = track.edge { return true }
        return false
    }

    /// Feed every frame, in order, including empty ones.
    public mutating func process(_ frame: TouchFrame) -> [GestureEvent] {
        var events: [GestureEvent] = []

        // A frame from a trackpad of another size (the built-in one and a Magic Trackpad) is the same as
        // assigning `surface` before the call. A size that cannot be used is left out, not adopted.
        if let size = frame.surface, size != surface,
           size.widthMM.isFinite, size.heightMM.isFinite, size.widthMM > 0, size.heightMM > 0 {
            surface = size
        }

        // `settings` or `surface` was assigned directly since the last call: behave as `update(settings:)` would.
        if needsResync { events += reset() }

        // Remembered even while disabled, so that enabling the app under a resting finger blocks it.
        padOccupied = frame.touches.contains { $0.isTouching }

        // Rule 1: disabled means nothing is emitted and nothing is tracked.
        guard settings.enabled else { return events }

        let time = frame.timestamp
        var fingers = frame.touches.filter { $0.isTouching }

        // A frame that cannot be reasoned about (no usable time, or a finger with no usable position)
        // never starts or completes anything: close what is open and wait for the pad to clear.
        guard time.isFinite, fingers.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else {
            events += closeOpen()
            pendingFirstTap = nil
            state = fingers.isEmpty ? .idle : .blocked
            lastTimestamp = time.isFinite ? time : nil
            return events
        }
        // Positions are fractions of the surface. Pinning them to 0...1 changes nothing for real input and
        // keeps every distance and delta bounded.
        for index in fingers.indices {
            fingers[index].x = min(max(fingers[index].x, 0), 1)
            fingers[index].y = min(max(fingers[index].y, 0), 1)
        }

        // Rule 10: time went backwards, or jumped while a sequence was open.
        if let last = lastTimestamp {
            let wentBackwards = time < last
            let jumped = time - last > Tuning.maxFrameGap
            if wentBackwards || jumped {
                if hasOpenSequence {
                    events += closeOpen()
                    pendingFirstTap = nil
                    state = .idle // fresh start: a finger in this frame counts as landing now
                } else if wentBackwards {
                    // Nothing is open, so there is nothing to close and no reason to unblock. Stored times
                    // are now in the future, so the silent double-tap bookkeeping that depends on them goes.
                    pendingFirstTap = nil
                    if case .tracking = state { state = .blocked }
                }
                // A forward jump with nothing open needs no special handling: the tap and double-tap
                // time limits are far shorter than the jump and expire by the normal rules.
            }
        }
        lastTimestamp = time

        let config = Config(settings: settings, surface: surface)

        switch state {
        case .idle:
            if fingers.count == 1 {
                events += land(fingers[0], at: time, config: config)
            } else if fingers.count > 1 {
                // Several fingers landed together: none of them is alone.
                pendingFirstTap = nil
                state = .blocked
            }

        case .blocked:
            if fingers.isEmpty { state = .idle }

        case .tracking(let track):
            if fingers.isEmpty {
                events += lift(track, at: time)
                state = .idle
            } else if fingers.count == 1, fingers[0].id == track.id {
                events += advance(track, to: fingers[0], at: time, config: config)
            } else {
                // Another finger is down. That includes the frame where the tracked finger has gone and a
                // different one has appeared: which happened first is unknowable, so it counts as an overlap.
                events += Self.closingEvents(for: track)
                state = .blocked
            }
        }
        return events
    }

    /// Drop any gesture in progress and return the events that close it (`slideEnded`, `...Cancelled`).
    /// Call when the app is disabled, the settings change, or the Mac sleeps.
    /// If a finger was on the pad at the last frame seen, nothing can start until a frame with no fingers
    /// arrives, so a finger caught mid-gesture cannot start a new one. If the pad was empty (or no frame has
    /// been seen yet) the recognizer stays ready: the trackpad sends no frames while nothing is on it, so
    /// blocking here would swallow the first touch after launch, wake or a settings change.
    public mutating func reset() -> [GestureEvent] {
        let events = closeOpen()
        state = padOccupied ? .blocked : .idle
        pendingFirstTap = nil
        lastTimestamp = nil
        needsResync = false
        return events
    }

    /// Replace the settings. Closes any gesture in progress, like `reset()`.
    public mutating func update(settings: Settings) -> [GestureEvent] {
        self.settings = settings.clamped()
        return reset()
    }

    // MARK: - State

    private enum State: Sendable {
        case idle
        case blocked
        case tracking(Track)
    }

    private enum EdgePhase: Sendable {
        case none
        /// `edgeTouchBegan` has been emitted; the finger has not yet travelled far enough to be a slide.
        case candidate(Edge)
        /// `slideBegan` has been emitted. `lastReportedY` is the y that the emitted deltas add up to.
        case sliding(Edge, lastReportedY: Double)
    }

    private enum CornerPhase: Sendable {
        case none
        /// First tap of a `.double` corner: followed silently, no events.
        case silentFirstTap(Corner)
        /// `cornerTouchBegan` has been emitted.
        case open(Corner, action: CornerAction)
    }

    /// The one lone finger being followed. At least one of `edge` and `corner` is not `.none`.
    private struct Track: Sendable {
        var id: Int32
        var landX: Double
        var landY: Double
        var landTime: TimeInterval
        var edge: EdgePhase
        var corner: CornerPhase

        var isLive: Bool {
            if case .none = edge, case .none = corner { return false }
            return true
        }
    }

    /// A valid, silent first tap on a `.double` corner, waiting for the second landing.
    private struct PendingFirstTap: Sendable {
        var corner: Corner
        var liftTime: TimeInterval
    }

    private var state: State = .idle
    /// Only ever set while `state` is `.idle`.
    private var pendingFirstTap: PendingFirstTap?
    private var lastTimestamp: TimeInterval?
    private var needsResync = false
    /// Whether the last frame seen had a finger on the pad. False until the first frame arrives.
    private var padOccupied = false

    /// True while a `...Began` event has been emitted and not yet closed.
    private var hasOpenSequence: Bool {
        guard case .tracking(let track) = state else { return false }
        if case .open = track.corner { return true }
        if case .none = track.edge { return false }
        return true
    }

    // MARK: - Zones

    /// The settings and surface with every number made safe to divide and compare with.
    private struct Config {
        var settings: Settings
        var widthMM: Double
        var heightMM: Double
        var edgeWidth: Double
        var cornerWidth: Double
        var cornerHeight: Double
        var travelForFullRange: Double

        init(settings: Settings, surface: SurfaceSize) {
            let defaults = Settings()
            let clamped = settings.clamped()
            self.settings = clamped
            // `clamped()` lets NaN through, so fall back to the default for anything that is not a number.
            edgeWidth = clamped.edgeWidth.isFinite ? clamped.edgeWidth : defaults.edgeWidth
            travelForFullRange = clamped.travelForFullRange.isFinite
                ? clamped.travelForFullRange : defaults.travelForFullRange
            let cornerSizeMM = clamped.cornerSizeMM.isFinite ? clamped.cornerSizeMM : defaults.cornerSizeMM

            let usable = surface.widthMM.isFinite && surface.heightMM.isFinite
                && surface.widthMM > 0 && surface.heightMM > 0
            let size = usable ? surface : SurfaceSize.fallback
            widthMM = size.widthMM
            heightMM = size.heightMM
            cornerWidth = cornerSizeMM / widthMM
            cornerHeight = cornerSizeMM / heightMM
        }

        /// The edge strip containing `x`, if that strip has an action.
        func armedEdge(x: Double) -> Edge? {
            let inLeft = x <= edgeWidth
            let inRight = x >= 1 - edgeWidth
            guard inLeft != inRight else { return nil }
            let edge: Edge = inLeft ? .left : .right
            return settings.action(for: edge) == .none ? nil : edge
        }

        /// The corner square containing the point, with its binding, if that corner has an action.
        /// A point inside more than one square (only possible on a surface smaller than two squares)
        /// belongs to none of them.
        func armedCorner(x: Double, y: Double) -> (corner: Corner, binding: CornerBinding)? {
            let inLeft = x <= cornerWidth
            let inRight = x >= 1 - cornerWidth
            let inBottom = y <= cornerHeight
            let inTop = y >= 1 - cornerHeight
            guard inLeft != inRight, inBottom != inTop else { return nil }
            let corner: Corner = inTop ? (inLeft ? .topLeft : .topRight) : (inLeft ? .bottomLeft : .bottomRight)
            let binding = settings.binding(for: corner)
            return binding.action == .none ? nil : (corner, binding)
        }
    }

    // MARK: - Transitions

    /// A lone finger has just landed (the previous frame had no fingers).
    private mutating func land(_ finger: TouchPoint, at time: TimeInterval, config: Config) -> [GestureEvent] {
        var events: [GestureEvent] = []
        // Any landing uses up or discards the pending first tap.
        let pending = pendingFirstTap
        pendingFirstTap = nil

        // A palm or the side of a hand is not a finger: nothing starts, and nothing can until the pad clears.
        // (`size` may be NaN from a caller that does not fill it in; NaN compares false and counts as a finger.)
        if finger.size > Tuning.maxFingerSize {
            state = .blocked
            return events
        }

        var track = Track(id: finger.id, landX: finger.x, landY: finger.y, landTime: time, edge: .none, corner: .none)

        if let edge = config.armedEdge(x: finger.x) {
            events.append(.edgeTouchBegan(edge))
            track.edge = .candidate(edge)
        }

        if let (corner, binding) = config.armedCorner(x: finger.x, y: finger.y) {
            switch binding.tap {
            case .single:
                events.append(.cornerTouchBegan(corner))
                track.corner = .open(corner, action: binding.action)
            case .double:
                if let pending, pending.corner == corner,
                   time >= pending.liftTime, time - pending.liftTime <= Tuning.doubleTapMaxGap {
                    events.append(.cornerTouchBegan(corner))
                    track.corner = .open(corner, action: binding.action)
                } else {
                    track.corner = .silentFirstTap(corner)
                }
            }
        }

        // Landing outside every armed zone blocks until all fingers lift.
        state = track.isLive ? .tracking(track) : .blocked
        return events
    }

    /// The tracked finger is still down, alone.
    private mutating func advance(_ old: Track, to finger: TouchPoint, at time: TimeInterval, config: Config) -> [GestureEvent] {
        var track = old
        var events: [GestureEvent] = []

        if case .sliding(let edge, let lastReportedY) = track.edge {
            // The finger has left the edge for the middle of the pad: it is moving the pointer now.
            if abs(finger.x - track.landX) * config.widthMM > Tuning.slideMaxSidewaysMM {
                state = .blocked
                return [.slideEnded(edge)]
            }
            // Movement below the deadband stays unreported, and is not lost: `lastReportedY` only moves
            // when a delta is emitted, so the emitted deltas always add up to `lastReportedY - referenceY`.
            let unreported = finger.y - lastReportedY
            if abs(unreported) >= Tuning.slideDeadband {
                let delta = unreported / config.travelForFullRange
                events.append(.slideChanged(edge, delta: config.settings.invertDirection ? -delta : delta))
                track.edge = .sliding(edge, lastReportedY: finger.y)
            }
            state = .tracking(track)
            return events
        }

        // A contact that grows into a palm while it is still only a candidate was never a fingertip.
        if finger.size > Tuning.maxFingerSize {
            state = .blocked
            return Self.closingEvents(for: track)
        }

        let horizontalMM = abs(finger.x - track.landX) * config.widthMM
        let verticalMM = abs(finger.y - track.landY) * config.heightMM

        // The corner candidate stops being a tap the moment it strays too far or is held too long.
        let strayMM = (horizontalMM * horizontalMM + verticalMM * verticalMM).squareRoot()
        if strayMM > Tuning.tapMaxStrayMM || time - track.landTime > Tuning.tapMaxDuration {
            if case .open(let corner, _) = track.corner { events.append(.cornerTouchCancelled(corner)) }
            track.corner = .none
        }

        if case .candidate(let edge) = track.edge {
            if verticalMM >= Tuning.slideStartVerticalMM,
               verticalMM >= Tuning.slideVerticalToHorizontalRatio * horizontalMM {
                // A corner sequence still open here is cancelled before the slide begins.
                if case .open(let corner, _) = track.corner { events.append(.cornerTouchCancelled(corner)) }
                track.corner = .none
                events.append(.slideBegan(edge))
                // The reference is this frame's y: the travel used up reaching the threshold is not reported.
                track.edge = .sliding(edge, lastReportedY: finger.y)
            } else if horizontalMM > Tuning.edgeCancelSidewaysMM
                        || (horizontalMM > Tuning.edgeCancelHorizontalMM && horizontalMM > verticalMM) {
                events.append(.edgeTouchCancelled(edge))
                track.edge = .none
            }
        }

        // With nothing left to follow, the finger is just a finger on the pad: nothing starts until it lifts.
        state = track.isLive ? .tracking(track) : .blocked
        return events
    }

    /// The tracked finger has lifted and the pad is empty.
    private mutating func lift(_ track: Track, at time: TimeInterval) -> [GestureEvent] {
        var events: [GestureEvent] = []
        // Straying is checked on every frame the finger is down, so a corner candidate that is still
        // alive here never strayed. Only the time is left to check.
        let liftedInTime = time - track.landTime <= Tuning.tapMaxDuration

        switch track.corner {
        case .open(let corner, let action):
            if liftedInTime {
                if case .candidate(let edge) = track.edge { events.append(.edgeTouchCancelled(edge)) }
                events.append(.cornerTapped(corner, action: action))
                return events
            }
            return Self.closingEvents(for: track)
        case .silentFirstTap(let corner):
            if liftedInTime { pendingFirstTap = PendingFirstTap(corner: corner, liftTime: time) }
            return Self.closingEvents(for: track)
        case .none:
            return Self.closingEvents(for: track)
        }
    }

    /// Closes whatever is open without completing it, and leaves `state` for the caller to set.
    private func closeOpen() -> [GestureEvent] {
        guard case .tracking(let track) = state else { return [] }
        return Self.closingEvents(for: track)
    }

    /// The events that close a track's open sequences without completing them: the corner first
    /// (it was opened last), then the edge.
    private static func closingEvents(for track: Track) -> [GestureEvent] {
        var events: [GestureEvent] = []
        if case .open(let corner, _) = track.corner { events.append(.cornerTouchCancelled(corner)) }
        switch track.edge {
        case .none: break
        case .candidate(let edge): events.append(.edgeTouchCancelled(edge))
        case .sliding(let edge, _): events.append(.slideEnded(edge))
        }
        return events
    }
}

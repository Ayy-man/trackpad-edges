// Keeps the cursor still during a slide and holds back clicks during a corner tap.
//
// How the pieces divide the work:
//   - The protocol methods only flip flags under a lock and queue the rest, so the touch thread never waits
//     on the window server.
//   - One serial queue does everything that talks to the window server: reading the cursor position, putting
//     the cursor back, connecting and disconnecting mouse and cursor, switching the event tap on and off.
//   - A timer on that queue is the safety net. It lets the cursor go when the caller stops calling
//     `holdFreeze()`, and it ends any freeze that has lasted too long, whoever is still calling.
//   - The event tap lives on its own thread, is switched on only while a freeze or a click hold is under way,
//     and is off the rest of the time, so ordinary mouse events never pass through this process.
//
// Nothing here keeps the cursor still without this process doing something every few milliseconds, with one
// exception: the mouse and cursor are disconnected for the length of a freeze. That is undone on every path
// that ends a freeze and when the process exits.

import Foundation
import CoreGraphics
import ApplicationServices

private let cursorTapCallback: CGEventTapCallBack = { _, type, event, _ in
    // The "tap disabled" notices come with no usable event, so the event is only touched on the way out.
    if CursorCore.shared.shouldDrop(type) { return nil }
    return Unmanaged.passUnretained(event)
}

/// The four things the freeze asks of the window server. Swapped for fakes when the logic is tested.
struct CursorBackend {
    /// Where the cursor is, in global display coordinates. No permission needed.
    var position: () -> CGPoint?
    /// Moves the cursor without generating events. No permission needed.
    var warp: (CGPoint) -> Void
    /// Connects or disconnects mouse movement and the cursor.
    var setConnected: (Bool) -> Void
    /// Whether the real left button is down, whatever any tap did with its events.
    var leftButtonIsDown: () -> Bool

    static let live = CursorBackend(
        position: { CGEvent(source: nil)?.location },
        warp: { _ = CGWarpMouseCursorPosition($0) },
        setConnected: { _ = CGAssociateMouseAndMouseCursorPosition($0 ? 1 : 0) },
        leftButtonIsDown: { CGEventSource.buttonState(.hidSystemState, button: .left) })
}

final class CursorCore: @unchecked Sendable {
    static let shared: CursorCore = {
        let core = CursorCore(backend: .live)
        // A normal exit in the middle of a freeze must not leave mouse and cursor disconnected.
        atexit { CursorCore.shared.reconnectAtExit() }
        return core
    }()

    /// The time limits that make up the safety net. Only tests use anything but the defaults.
    struct Limits {
        /// Let the cursor go if `holdFreeze()` has not been called for this long.
        var silenceNanos: UInt64 = 500_000_000
        /// No freeze lasts longer than this from its `beginFreeze()`, even if `holdFreeze()` keeps arriving.
        var longestFreezeNanos: UInt64 = 15_000_000_000
        /// A freeze that was let go for silence can be picked up again by `holdFreeze()` for this long.
        var resumeWindowNanos: UInt64 = 3_000_000_000
    }

    /// Longest click hold a caller can ask for, and longest grace after it.
    static let longestClickHold: TimeInterval = 5
    static let longestClickGrace: TimeInterval = 2
    /// Put the cursor back at least this often while frozen, moved or not.
    private static let rewarpNanos: UInt64 = 100_000_000
    private static let tickMilliseconds = 50

    struct Snapshot {
        var armed = false
        var frozen = false
        var clickHoldActive = false
        var swallowedDownPending = false
        var tapInstalled = false
        var tapEnabled = false
        var disconnected = false
        var warps = 0
        var corrections = 0
        var silenceReleases = 0
        var longFreezeReleases = 0
        var tapEvents = 0
        var swallowedMoves = 0
        var swallowedClicks = 0
        var tapDisabledBySystem = 0
        var tapCreateFailures = 0
    }

    private let backend: CursorBackend
    private let limits: Limits
    private let lock = UnfairLock()
    private let queue = DispatchQueue(label: "trackpad-edges.cursor", qos: .userInteractive)
    private let timer: DispatchSourceTimer

    // Guarded by `lock`.
    private var armed = false               // between beginFreeze() and endFreeze()
    private var frozen = false              // the cursor is being held right now
    private var generation: UInt64 = 0      // changes whenever `frozen` changes
    private var sessionStart: UInt64 = 0
    private var lastHold: UInt64 = 0
    private var holdQueued = false
    private var clickHoldExpiry: UInt64 = 0 // 0 = no click hold
    private var swallowedDown = false       // a left button-down was swallowed and its button-up is still due
    private var probing = false             // diagnostics: keep the tap on without swallowing anything
    private var tapPort: CFMachPort?
    private var tapRunLoop: CFRunLoop?
    private var tapEnabled = false
    private var disconnected = false        // mouse and cursor are disconnected
    private var counts = Snapshot()

    // Used on `queue` only.
    private var anchor: CGPoint?
    /// True from the first warp or disconnect of a freeze until the reconnect that undoes it. While it is
    /// false there is nothing of ours to undo, so an `endFreeze()` that ends nothing leaves the system alone.
    private var needsReconnect = false
    private var lastWarp: UInt64 = 0
    private var timerRunning = false
    /// When the queue last tried to create the tap on its own (uptime, nanoseconds). Queue only.
    private var lastTapAttempt: UInt64 = 0
    private var buttonUpTicks = 0

    init(backend: CursorBackend, limits: Limits = Limits()) {
        self.backend = backend
        self.limits = limits
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .distantFuture)
        timer.setEventHandler { [weak self] in self?.tickOnQueue() }
        timer.activate()
    }

    private func reconnectAtExit() {
        if lock.withLock({ disconnected }) { backend.setConnected(true) }
    }

    // MARK: Trust and the tap

    var isTrusted: Bool { AXIsProcessTrusted() }

    func requestTrust() {
        queue.async {
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        }
    }

    func activate() {
        queue.async {
            // The app calls this when the permission has just been granted. A tap left over from before the
            // permission was taken away may no longer deliver events, so start again with a new one, unless
            // the old one is in use at this moment.
            let inUse: Bool = self.lock.withLock {
                self.frozen || self.clickHoldExpiry != 0 || self.swallowedDown || self.probing
            }
            if !inUse, self.lock.withLock({ self.tapPort }) != nil { self.removeTapOnQueue() }
            self.installTapOnQueue()
        }
    }

    private func installTapOnQueue() {
        // The tap's callback has no context pointer and answers for the shared core only.
        guard self === CursorCore.shared else { return }
        if let existing = lock.withLock({ tapPort }) {
            if CFMachPortIsValid(existing) { return }
            removeTapOnQueue()
        }
        guard AXIsProcessTrusted() else { return }
        var mask: CGEventMask = 0
        for type in [CGEventType.mouseMoved, .leftMouseDragged, .scrollWheel, .leftMouseDown, .leftMouseUp] {
            mask |= CGEventMask(1) << CGEventMask(type.rawValue)
        }
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: cursorTapCallback, userInfo: nil)
        else {
            lock.withLock { counts.tapCreateFailures += 1 }
            return
        }
        // A new tap starts switched on. It is only wanted during a freeze or a click hold.
        CGEvent.tapEnable(tap: port, enable: false)
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else {
            CFMachPortInvalidate(port)
            lock.withLock { counts.tapCreateFailures += 1 }
            return
        }
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [self] in
            let runLoop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(runLoop, source, .commonModes)
            lock.withLock { tapRunLoop = runLoop }
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "trackpad-edges.event-tap"
        thread.qualityOfService = .userInteractive
        lock.withLock {
            tapPort = port
            tapEnabled = false
        }
        thread.start()
        _ = ready.wait(timeout: .now() + 2)
        reconcileOnQueue()
    }

    private func removeTapOnQueue() {
        let (port, runLoop): (CFMachPort?, CFRunLoop?) = lock.withLock {
            let pair = (tapPort, tapRunLoop)
            tapPort = nil
            tapRunLoop = nil
            tapEnabled = false
            swallowedDown = false
            return pair
        }
        if let port {
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
        }
        if let runLoop { CFRunLoopStop(runLoop) }
    }

    /// Runs on the tap's thread for every event the tap is given. Keep it to a lock and a few comparisons.
    func shouldDrop(_ type: CGEventType) -> Bool {
        switch type {
        case .mouseMoved, .scrollWheel:
            return lock.withLock {
                counts.tapEvents += 1
                if frozen { counts.swallowedMoves += 1 }
                return frozen
            }
        case .leftMouseDragged:
            return lock.withLock {
                counts.tapEvents += 1
                return frozen || swallowedDown
            }
        case .leftMouseDown:
            let now = uptimeNanos()
            return lock.withLock {
                counts.tapEvents += 1
                // Whatever this button-down turns out to be, it settles what happens to its button-up:
                // swallowed with it, or let through with it.
                swallowedDown = !probing && now < clickHoldExpiry
                if swallowedDown { counts.swallowedClicks += 1 }
                return swallowedDown
            }
        case .leftMouseUp:
            return lock.withLock {
                counts.tapEvents += 1
                let drop = swallowedDown
                swallowedDown = false
                return drop
            }
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            tapWasDisabledBySystem()
            return true
        default:
            return false
        }
    }

    private func tapWasDisabledBySystem() {
        let now = uptimeNanos()
        let port: CFMachPort? = lock.withLock {
            counts.tapDisabledBySystem += 1
            // Events went past while the tap was off, so nothing is known about the button any more.
            // Forgetting the pending button-up errs towards letting a click through.
            swallowedDown = false
            let wanted = frozen || now < clickHoldExpiry || probing
            tapEnabled = wanted && tapPort != nil
            return wanted ? tapPort : nil
        }
        if let port { CGEvent.tapEnable(tap: port, enable: true) }
    }

    // MARK: Freeze

    func noteAnchor() {
        // Decided here, not on the queue, so a `beginFreeze()` that follows at once still finds this anchor
        // read before its own work runs.
        let holding: Bool = lock.withLock {
            if frozen { return true }
            // A new touch replaces a freeze that was let go and never ended.
            armed = false
            return false
        }
        if !holding { queue.async { self.anchor = self.backend.position() } }
    }

    func beginFreeze() {
        let now = uptimeNanos()
        let pin: UInt64? = lock.withLock {
            lastHold = now
            if armed && frozen { return nil }
            armed = true
            frozen = true
            sessionStart = now
            generation &+= 1
            return generation
        }
        if let pin { queue.async { self.pinOnQueue(pin) } }
    }

    func holdFreeze() {
        enum Step { case nothing, check(UInt64), pin(UInt64) }
        let now = uptimeNanos()
        let step: Step = lock.withLock {
            guard armed else { return .nothing }
            if !frozen {
                // The safety net let the cursor go for silence, and the caller is back. Pick the freeze up
                // again, unless it has already had its full time.
                guard nanosBetween(sessionStart, now) < limits.longestFreezeNanos else {
                    armed = false
                    return .nothing
                }
                lastHold = now
                frozen = true
                generation &+= 1
                return .pin(generation)
            }
            lastHold = now
            if holdQueued { return .nothing }
            holdQueued = true
            return .check(generation)
        }
        switch step {
        case .nothing: break
        case .check(let current): queue.async { self.checkOnQueue(current) }
        case .pin(let current): queue.async { self.pinOnQueue(current) }
        }
    }

    func endFreeze() {
        let wasArmed: Bool = lock.withLock {
            let was = armed
            armed = false
            if frozen {
                frozen = false
                generation &+= 1
            }
            return was
        }
        queue.async { self.releaseOnQueue(forgetAnchor: wasArmed) }
    }

    private func pinOnQueue(_ expected: UInt64) {
        guard lock.withLock({ frozen && generation == expected }) else { return }
        guard let target = anchor ?? backend.position() else {
            // The cursor position cannot be read, so there is nowhere to hold it. Give the freeze up.
            lock.withLock {
                if generation == expected {
                    armed = false
                    frozen = false
                    generation &+= 1
                }
            }
            releaseOnQueue(forgetAnchor: true)
            return
        }
        anchor = target
        needsReconnect = true
        backend.warp(target)
        backend.setConnected(false)
        lastWarp = uptimeNanos()
        lock.withLock {
            disconnected = true
            counts.warps += 1
        }
        reconcileOnQueue()
    }

    private func checkOnQueue(_ expected: UInt64) {
        let live: Bool = lock.withLock {
            holdQueued = false
            return frozen && generation == expected
        }
        guard live, let anchor else { return }
        let now = uptimeNanos()
        let moved = backend.position().map { abs($0.x - anchor.x) > 0.5 || abs($0.y - anchor.y) > 0.5 } ?? true
        guard moved || nanosBetween(lastWarp, now) > CursorCore.rewarpNanos else { return }
        needsReconnect = true
        backend.warp(anchor)
        lastWarp = now
        lock.withLock {
            counts.warps += 1
            if moved { counts.corrections += 1 }
        }
    }

    /// Lets the cursor go. Safe to run at any time, frozen or not.
    private func releaseOnQueue(forgetAnchor: Bool) {
        if needsReconnect {
            // Reconnecting also cancels the short pause the system adds after a warp, so the cursor answers
            // at once. It is tied to "something was warped or disconnected", not to the freeze flags, so no
            // mix-up in those flags can skip it.
            needsReconnect = false
            backend.setConnected(true)
            lock.withLock { disconnected = false }
        }
        if forgetAnchor { anchor = nil }
        reconcileOnQueue()
    }

    // MARK: Click hold

    func beginClickHold(timeout seconds: TimeInterval) {
        let length = nanos(fromSeconds: seconds, maxSeconds: CursorCore.longestClickHold)
        let now = uptimeNanos()
        lock.withLock { clickHoldExpiry = length == 0 ? 0 : now + length }
        queue.async { self.reconcileOnQueue() }
    }

    func endClickHold(grace: TimeInterval) {
        let length = nanos(fromSeconds: grace, maxSeconds: CursorCore.longestClickGrace)
        let now = uptimeNanos()
        lock.withLock {
            // Only a hold that is still running is moved. One that already ran out stays over.
            if clickHoldExpiry > now { clickHoldExpiry = now + length }
        }
        queue.async { self.reconcileOnQueue() }
    }

    // MARK: Safety net and upkeep (queue)

    private func tickOnQueue() {
        enum Release { case none, cursor(forgetAnchor: Bool), anchorOnly }
        let now = uptimeNanos()
        let (release, checkButton): (Release, Bool) = lock.withLock {
            var release = Release.none
            let tooLong = nanosBetween(sessionStart, now) > limits.longestFreezeNanos
            let silence = nanosBetween(lastHold, now)
            if frozen {
                if tooLong {
                    armed = false
                    frozen = false
                    generation &+= 1
                    counts.longFreezeReleases += 1
                    release = .cursor(forgetAnchor: true)
                } else if silence > limits.silenceNanos {
                    frozen = false
                    generation &+= 1
                    counts.silenceReleases += 1
                    release = .cursor(forgetAnchor: false)
                }
            } else if armed, tooLong || silence > limits.resumeWindowNanos {
                armed = false
                release = .anchorOnly
            }
            return (release, swallowedDown)
        }

        if checkButton {
            // A swallowed button-down whose button-up never reached the tap would otherwise be remembered
            // until the next click. Three ticks with the real button up means it is not coming.
            if backend.leftButtonIsDown() {
                buttonUpTicks = 0
            } else {
                buttonUpTicks += 1
                if buttonUpTicks >= 3 {
                    buttonUpTicks = 0
                    lock.withLock { swallowedDown = false }
                }
            }
        } else {
            buttonUpTicks = 0
        }

        switch release {
        case .cursor(let forgetAnchor): releaseOnQueue(forgetAnchor: forgetAnchor)
        case .anchorOnly: anchor = nil; reconcileOnQueue()
        case .none: reconcileOnQueue()
        }
    }

    /// Brings the tap and the timer in line with the flags.
    private func reconcileOnQueue() {
        let now = uptimeNanos()
        let view: (wantTap: Bool, busy: Bool, port: CFMachPort?, enabled: Bool) = lock.withLock {
            if clickHoldExpiry != 0, now >= clickHoldExpiry { clickHoldExpiry = 0 }
            let wantTap = frozen || clickHoldExpiry != 0 || swallowedDown || probing
            return (wantTap, wantTap || armed, tapPort, tapEnabled)
        }
        var port = view.port
        if port == nil, view.wantTap, now &- lastTapAttempt > 1_000_000_000 {
            // A tap is wanted and there is none: creating it failed earlier, or the permission was taken
            // away and given back without `activate()` being called. Try again, at most once a second.
            // (`installTapOnQueue` ends by calling this function again; the time stamp stops a loop.)
            lastTapAttempt = now
            if AXIsProcessTrusted() {
                installTapOnQueue()
                port = lock.withLock { tapPort }
            }
        }
        if let port {
            // Ask the system rather than trusting the cached flag: the tap's own thread also switches it
            // on (after the system disabled it), and that can cross with a switch-off made here.
            let isOn = CGEvent.tapIsEnabled(tap: port)
            if view.wantTap, !isOn {
                if AXIsProcessTrusted(), CFMachPortIsValid(port) {
                    CGEvent.tapEnable(tap: port, enable: true)
                    if CGEvent.tapIsEnabled(tap: port) {
                        lock.withLock { tapEnabled = true }
                    } else {
                        // It would not switch on: a tap left over from before the permission changed.
                        removeTapOnQueue()
                    }
                } else {
                    // The permission was taken away. Drop the tap; a new one is made when it is wanted
                    // again and the permission is back.
                    removeTapOnQueue()
                }
            } else if !view.wantTap, isOn {
                CGEvent.tapEnable(tap: port, enable: false)
                lock.withLock { tapEnabled = false }
            } else if view.enabled != isOn {
                lock.withLock { tapEnabled = isOn }
            }
        }
        guard view.busy != timerRunning else { return }
        timerRunning = view.busy
        if view.busy {
            let interval = DispatchTimeInterval.milliseconds(CursorCore.tickMilliseconds)
            timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(10))
        } else {
            timer.schedule(deadline: .distantFuture)
        }
    }

    // MARK: Diagnostics

    func snapshot() -> Snapshot {
        let now = uptimeNanos()
        return lock.withLock {
            var result = counts
            result.armed = armed
            result.frozen = frozen
            result.clickHoldActive = clickHoldExpiry != 0 && now < clickHoldExpiry
            result.swallowedDownPending = swallowedDown
            result.tapInstalled = tapPort != nil
            result.tapEnabled = tapEnabled
            result.disconnected = disconnected
            return result
        }
    }

    /// Waits until everything queued so far has run.
    func flush() {
        queue.sync {}
    }

    /// Switches the tap on for a moment with nothing being swallowed, runs `during` half way through, and
    /// reports what the system says about the tap and how many events it was handed.
    func probeTap(for seconds: TimeInterval, during: () -> Void = {}) -> (enabledWhileWanted: Bool, enabledAfter: Bool, eventsSeen: Int)? {
        guard let port = lock.withLock({ tapPort }) else { return nil }
        let before = lock.withLock { () -> Int in
            probing = true
            return counts.tapEvents
        }
        queue.sync { self.reconcileOnQueue() }
        let enabledWhileWanted = CGEvent.tapIsEnabled(tap: port)
        let half = max(0, min(seconds, 2)) / 2
        Thread.sleep(forTimeInterval: half)
        during()
        Thread.sleep(forTimeInterval: half)
        let after = lock.withLock { () -> Int in
            probing = false
            return counts.tapEvents
        }
        queue.sync { self.reconcileOnQueue() }
        return (enabledWhileWanted, CGEvent.tapIsEnabled(tap: port), max(0, after - before))
    }

    func removeTap() {
        queue.sync { self.removeTapOnQueue() }
    }

    func currentPosition() -> CGPoint? {
        backend.position()
    }
}

/// `CursorGuarding` on the real cursor. Every instance shares the one core.
final class LiveCursorGuard: CursorGuarding {
    var isTrusted: Bool { CursorCore.shared.isTrusted }
    func requestTrust() { CursorCore.shared.requestTrust() }
    func activate() { CursorCore.shared.activate() }

    func noteAnchor() { CursorCore.shared.noteAnchor() }
    func beginFreeze() { CursorCore.shared.beginFreeze() }
    func holdFreeze() { CursorCore.shared.holdFreeze() }
    func endFreeze() { CursorCore.shared.endFreeze() }

    func beginClickHold(timeout seconds: TimeInterval) { CursorCore.shared.beginClickHold(timeout: seconds) }
    func endClickHold(grace: TimeInterval) { CursorCore.shared.endClickHold(grace: grace) }
}

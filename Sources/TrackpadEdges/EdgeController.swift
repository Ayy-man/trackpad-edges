// The one object that owns the settings, the gesture recognizer and the system services.
//
// Threads:
//   - The touch source calls `handleFrame` on its driver thread, about 125 times a second.
//   - Everything else runs on the main thread.
//
// One lock (`lock`) guards everything both threads touch: the recognizer, the cursor-freeze flag, the
// queue of work for the main thread and the preview hand-off. The cursor guard is called while that
// lock is held, so "the recognizer said X" and "the cursor guard was told X" can never be reordered
// between a frame and a reset coming from the main thread. The guard's methods return at once by
// contract, so holding the lock across them is cheap.
//
// Level changes and the pill happen on the main thread. The driver thread only appends to a queue
// (adding consecutive slide deltas together) and asks for one drain, no sooner than a display refresh
// after the last one.

import AppKit
import EdgeCore
import EdgeSystem

final class EdgeController {
    // MARK: Main-thread state

    private(set) var settings: Settings
    private(set) var surface: SurfaceSize = .fallback
    private(set) var isTrusted = false
    let services: SystemServices
    let pill = LevelPill()

    /// Called on the main thread after the settings changed, whoever changed them.
    var onSettingsChanged: ((Settings) -> Void)?
    /// Called on the main thread when Accessibility trust, the trackpad or its size changed.
    var onStatusChanged: (() -> Void)?
    /// Called on the main thread, at most 30 times a second, while the preview is on.
    var onPreviewFrame: ((TouchFrame) -> Void)?
    /// Self-test only: a line per gesture event and per level set. Set before `start()`, never after.
    var trace: ((String) -> Void)?
    /// A brightness slide changes the display the pointer is on. Off (the self-test), always the built-in
    /// one. Set before `start()`.
    var brightnessFollowsPointer = true

    private let store: SettingsStore
    private var slides: [Edge: SlideState] = [:]
    private var trustTimer: Timer?
    private var touchRetryTimer: Timer?
    private var tapToClickTimer: Timer?
    private var restartWork: DispatchWorkItem?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var started = false
    /// False while another user has the screen (fast user switching). The touch source is stopped then.
    private var sessionActive = true
    /// Held while running. A menu bar app with no window is a candidate for App Nap, which delays timers
    /// by seconds; the level hop and the pill's fade both rely on short ones. This does not keep the Mac awake.
    private var activity: NSObjectProtocol?

    /// One slide's running level. `level` is nil once the control turned out to be unavailable.
    private struct SlideState {
        var action: EdgeAction
        var level: Double?
        var muted = false
        var unmuteFailed = false
        /// What the device reported after this slide last set it (or when the slide began). If it reads
        /// something else later, someone else changed it (the volume keys) and the slide carries on from there.
        var lastReported: Double?
        /// Which sixteenth the level is in (0...15), with a little hysteresis.
        var step = 0
        var atEnd = false
    }

    // MARK: State guarded by `lock`

    private let lock = NSLock()
    private var recognizer: GestureRecognizer
    private var enabled: Bool
    /// True while this object has the cursor frozen.
    private var frozen = false
    private var watchdogArmed = false
    private var lastFrameUptime: TimeInterval = 0
    private var queue: [MainWork] = []
    private var drainScheduled = false
    private var lastDrainUptime: TimeInterval = 0
    private var previewActive = false
    /// The size the latest frame carried: the trackpad in use, when there is more than one.
    private var frameSurface: SurfaceSize?
    private var previewLatest: TouchFrame?
    private var previewScheduled = false
    /// The touch now on the pad is not treated as a gesture: the user was typing when it arrived (a palm
    /// brushing the pad), or the trackpad button is down (a press-and-drag along the edge). The recognizer
    /// still follows it, but nothing is frozen, no level moves and no corner action fires. Decided afresh
    /// at each landing; the recognizer only ever follows one touch at a time.
    private var ignoreTouch = false
    /// When the finger of the open corner sequence landed (system uptime).
    private var cornerTouchStart: TimeInterval = 0
    /// Whether "Tap to click" is on. Only then can a corner tap also produce a click that needs holding back.
    private var tapToClick = true
    /// Slide movement not yet passed on, newest last. Movement is held back for `liftHoldBack` and thrown
    /// away if the finger lifts in that time: as a fingertip peels off the glass its centre shifts, and
    /// that shift would otherwise nudge the level at the moment of release.
    private var heldDeltas: [(time: TimeInterval, edge: Edge, delta: Double)] = []

    private let watchdogQueue = DispatchQueue(label: "local.trackpad-edges.watchdog", qos: .userInteractive)

    /// What the main thread does for a gesture event. A slide's action travels with it, so a settings
    /// change that lands between the frame and the drain cannot relabel it.
    private enum MainWork {
        /// A finger landed on an edge that changes the brightness: time to find out which display.
        case brightnessEdgeTouched
        case slideBegan(Edge, EdgeAction)
        case slideChanged(Edge, delta: Double)
        case slideEnded(Edge)
        case cornerTapped(Corner, CornerAction)
    }

    // MARK: Tuning

    /// Levels are set at most this often (one 60 Hz refresh), however fast frames arrive.
    private static let minDrainInterval: TimeInterval = 1.0 / 60.0
    private static let previewInterval: TimeInterval = 1.0 / 30.0
    private static let clickHoldTimeout: TimeInterval = 0.6
    private static let clickHoldGrace: TimeInterval = 0.25
    /// With the cursor frozen and no frame for this long, the driver has gone quiet: let the cursor go.
    private static let frameSilenceLimit: TimeInterval = 1.0
    /// A touch that arrives, starts sliding or completes a tap within this long of a key press is ignored.
    private static let typingQuietTime: TimeInterval = 0.4
    /// How long slide movement is held back before it takes effect. Three frames at 125 Hz.
    private static let liftHoldBack: TimeInterval = 0.024
    private static let hapticSteps = 16
    private static let hapticHysteresis = 0.004
    /// A device reading this far from what the slide last set means something else changed it.
    private static let externalChangeTolerance = 0.015

    // MARK: Life cycle

    init(services: SystemServices, store: SettingsStore) {
        self.services = services
        self.store = store
        let loaded = store.load()
        self.settings = loaded
        self.enabled = loaded.enabled
        self.recognizer = GestureRecognizer(settings: loaded, surface: .fallback)
        pill.displayProvider = { [services] in services.brightness.displayID }
    }

    /// Starts the touch source and the Accessibility check.
    /// - Parameter promptForAccessibility: show the system prompt if this is the first launch.
    func start(promptForAccessibility: Bool) {
        precondition(Thread.isMainThread)
        guard !started else { return }
        started = true
        activity = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep, reason: "Responding to trackpad gestures")

        refreshTapToClick()
        // The first call starts the search for external monitors, so they are known before the first slide.
        services.brightness.aim(at: nil)
        services.touch.onFrame = { [weak self] frame in self?.handleFrame(frame) }
        services.touch.start()
        refreshSurface()
        startTouchRetryIfNeeded()

        isTrusted = services.cursor.isTrusted
        if isTrusted {
            services.cursor.activate()
        } else if promptForAccessibility && !store.askedForAccessibility {
            store.askedForAccessibility = true
            services.cursor.requestTrust()
        }
        // Keep watching for as long as the app runs: the permission can be taken away and given back.
        startTrustPolling()
        if isTrusted { store.hadAccessibility = true }

        // The user can change "Tap to click" at any time; a cheap read now and then keeps up with it.
        let tapTimer = Timer(timeInterval: 15, repeats: true) { [weak self] _ in self?.refreshTapToClick() }
        tapTimer.tolerance = 5
        RunLoop.main.add(tapTimer, forMode: .common)
        tapToClickTimer = tapTimer

        let workspace = NSWorkspace.shared.notificationCenter
        observers.append((workspace, workspace.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                self?.resync()
        }))
        // Fast user switching: the trackpad's raw frames reach every logged-in user's copy of the app,
        // so a copy whose user is switched out must stop listening or it would act on someone else's touches.
        observers.append((workspace, workspace.addObserver(
            forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                self?.sessionChanged(active: false)
        }))
        observers.append((workspace, workspace.addObserver(
            forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                self?.sessionChanged(active: true)
        }))
        let center = NotificationCenter.default
        observers.append((center, center.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                self?.resync()
        }))
    }

    /// Stops everything and lets go of the cursor and of clicks. Safe to call twice.
    func shutdown() {
        precondition(Thread.isMainThread)
        for (center, token) in observers { center.removeObserver(token) }
        observers.removeAll()
        trustTimer?.invalidate(); trustTimer = nil
        touchRetryTimer?.invalidate(); touchRetryTimer = nil
        tapToClickTimer?.invalidate(); tapToClickTimer = nil
        restartWork?.cancel(); restartWork = nil

        services.touch.stop()
        lock.lock()
        enabled = false
        let closing = recognizer.reset()
        applyLocked(closing)
        releaseCursorLocked()
        services.cursor.endClickHold(grace: 0)
        queue.removeAll()
        previewActive = false
        lock.unlock()
        slides.removeAll()
        pill.hideNow()
        if let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
    }

    // MARK: Settings

    /// Replaces the settings: closes any gesture in progress, saves, and tells the UI.
    func update(_ newSettings: Settings) {
        precondition(Thread.isMainThread)
        let new = newSettings.clamped()
        guard new != settings else { return }

        lock.lock()
        enabled = new.enabled
        let closing = recognizer.update(settings: new)
        applyLocked(closing)
        releaseCursorLocked()
        lock.unlock()
        // Finish whatever was queued (and the closing events) before the new settings take over here.
        drain()

        settings = new
        store.save(new)
        if !new.showLevelPill { pill.hideNow() }
        onSettingsChanged?(new)
    }

    /// After a wake or a change of screens: drop any gesture, free the cursor, find the trackpads again.
    func resync() {
        precondition(Thread.isMainThread)
        resetGesture()
        // These notifications arrive in bursts; one restart shortly after the last one is enough.
        restartWork?.cancel()
        guard sessionActive else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.started, self.sessionActive else { return }
            self.services.touch.restart()
            self.resetGesture()
            self.refreshSurface()
            self.startTouchRetryIfNeeded()
        }
        restartWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func sessionChanged(active: Bool) {
        precondition(Thread.isMainThread)
        guard started, active != sessionActive else { return }
        sessionActive = active
        if active {
            resync()
        } else {
            restartWork?.cancel(); restartWork = nil
            touchRetryTimer?.invalidate(); touchRetryTimer = nil
            resetGesture()
            services.touch.stop()
            resetGesture()
            pill.hideNow()
        }
    }

    private func resetGesture() {
        lock.lock()
        let closing = recognizer.reset()
        applyLocked(closing)
        releaseCursorLocked()
        lock.unlock()
        drain()
    }

    private func refreshSurface() {
        let reported = services.touch.surface ?? .fallback
        lock.lock()
        // Once a frame has said which trackpad is in use, that size stays until another trackpad is touched.
        let found = frameSurface ?? reported
        if recognizer.surface != found {
            let closing = recognizer.reset()
            applyLocked(closing)
            releaseCursorLocked()
            recognizer.surface = found
        }
        lock.unlock()
        drain()
        if found != surface {
            surface = found
        }
        onStatusChanged?()
    }

    /// A trackpad can be missing at login or arrive later (a Magic Trackpad). Keep looking until one streams.
    private func startTouchRetryIfNeeded() {
        guard sessionActive, touchRetryTimer == nil, !services.touch.isRunning else { return }
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] timer in
            guard let self, self.started, self.sessionActive else {
                timer.invalidate()
                self?.touchRetryTimer = nil
                return
            }
            if !self.services.touch.isRunning { self.services.touch.restart() }
            if self.services.touch.isRunning {
                timer.invalidate()
                self.touchRetryTimer = nil
                self.refreshSurface()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        touchRetryTimer = timer
    }

    // MARK: Accessibility

    /// Reads the permission again (the menu and the settings window call this when they open).
    func refreshTrust() {
        precondition(Thread.isMainThread)
        let now = services.cursor.isTrusted
        guard now != isTrusted else { return }
        isTrusted = now
        if now {
            services.cursor.activate()
            store.hadAccessibility = true
        }
        onStatusChanged?()
    }

    /// The user asked to grant the permission: make sure the app is listed, then open the pane.
    func requestAccessibility() {
        precondition(Thread.isMainThread)
        store.askedForAccessibility = true
        services.cursor.requestTrust()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    private func startTrustPolling() {
        guard trustTimer == nil else { return }
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.refreshTrust() }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        trustTimer = timer
    }

    // MARK: What else the user is doing

    /// Reads the system's "Tap to click" setting for the built-in and Bluetooth trackpads. Main thread.
    private func refreshTapToClick() {
        var on = false
        for domain in ["com.apple.AppleMultitouchTrackpad", "com.apple.driver.AppleBluetoothMultitouch.trackpad"] {
            CFPreferencesAppSynchronize(domain as CFString)
            if let value = CFPreferencesCopyAppValue("Clicking" as CFString, domain as CFString) as? NSNumber, value.boolValue {
                on = true
            }
        }
        lock.lock()
        tapToClick = on
        lock.unlock()
    }

    /// True if a key went down a moment ago. Needs no permission. Safe on any thread.
    private static func typedJustNow() -> Bool {
        let since = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown)
        return since >= 0 && since < typingQuietTime
    }

    /// True while the trackpad (or mouse) button is physically down. Needs no permission. Safe on any thread.
    private static func buttonIsDown() -> Bool {
        CGEventSource.buttonState(.hidSystemState, button: .left)
    }

    /// True if the button went down at any time since `start` (system uptime).
    private static func buttonWentDown(since start: TimeInterval) -> Bool {
        let since = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .leftMouseDown)
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        return since >= 0 && since <= elapsed + 0.05
    }

    // MARK: Preview

    /// Turns the 30 Hz preview feed on or off. Off, frames cause no main-thread work at all.
    func setPreviewActive(_ active: Bool) {
        lock.lock()
        previewActive = active
        if !active { previewLatest = nil }
        lock.unlock()
    }

    private func deliverPreview() {
        lock.lock()
        let frame = previewLatest
        previewLatest = nil
        previewScheduled = false
        lock.unlock()
        if let frame { onPreviewFrame?(frame) }
    }

    // MARK: Driver thread

    private func handleFrame(_ frame: TouchFrame) {
        var drainDelay: TimeInterval?
        var schedulePreview = false
        var newSurface: SurfaceSize?
        let now = ProcessInfo.processInfo.systemUptime

        lock.lock()
        lastFrameUptime = now
        if let size = frame.surface, size != frameSurface {
            // Another trackpad is in use. The recognizer takes the size from the frame itself; the main
            // thread hears about it for the settings window's picture.
            frameSurface = size
            newSurface = size
        }
        if enabled {
            let events = recognizer.process(frame)
            if !events.isEmpty {
                applyLocked(events, now: now)
            }
            if recognizer.isSliding && !ignoreTouch {
                // Normally frozen since `slideBegan`. Not frozen means the watchdog let go during a
                // silence; the slide is still on, so hold the cursor where it is now.
                if !frozen {
                    services.cursor.noteAnchor()
                    freezeLocked()
                }
                services.cursor.holdFreeze()
                releaseHeldDeltasLocked(before: now - Self.liftHoldBack)
            } else if frozen {
                // The recognizer is not sliding, so nothing may stay frozen whatever events it sent.
                releaseCursorLocked()
            }
            if !queue.isEmpty && !drainScheduled {
                drainScheduled = true
                drainDelay = max(0, lastDrainUptime + Self.minDrainInterval - now)
            }
        }
        else if !recognizer.settings.enabled {
            // Switched off in settings: the recognizer emits nothing, but it still has to see the frames
            // so that it knows whether a finger is on the pad at the moment it is switched back on.
            _ = recognizer.process(frame)
        }
        if previewActive {
            previewLatest = frame
            if !previewScheduled {
                previewScheduled = true
                schedulePreview = true
            }
        }
        lock.unlock()

        if let drainDelay {
            if drainDelay <= 0 {
                DispatchQueue.main.async { [weak self] in self?.drain() }
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + drainDelay) { [weak self] in self?.drain() }
            }
        }
        if schedulePreview {
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.previewInterval) { [weak self] in
                self?.deliverPreview()
            }
        }
        if let newSurface {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.surface != newSurface else { return }
                self.surface = newSurface
                self.onStatusChanged?()
            }
        }
    }

    /// Tells the cursor guard about each event and queues the main thread's share. Call with `lock` held.
    /// `now` is the system uptime of the frame (or of the call, for resets from the main thread).
    private func applyLocked(_ events: [GestureEvent], now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        for event in events {
            trace?("event  " + String(describing: event).replacingOccurrences(of: "EdgeCore.", with: ""))
            switch event {
            case .edgeTouchBegan(let edge):
                // A new touch: decide afresh whether it is one to ignore. (If a corner sequence opens on
                // this same landing it comes next in the batch and reaches the same answer.)
                ignoreTouch = Self.typedJustNow()
                if !ignoreTouch {
                    services.cursor.noteAnchor()
                    // A monitor is asked for its level now, so the answer is in before the slide starts.
                    if recognizer.settings.action(for: edge) == .brightness { queue.append(.brightnessEdgeTouched) }
                }
            case .edgeTouchCancelled:
                // Always safe; `frozen` is cleared with it so a slide still running on the other edge
                // is frozen again on its next frame.
                releaseCursorLocked()
            case .slideBegan(let edge):
                heldDeltas.removeAll(keepingCapacity: true)
                if !ignoreTouch && (Self.typedJustNow() || Self.buttonIsDown()) {
                    // A palm creeping along the edge while typing, or a press-and-drag (selecting text,
                    // dragging a scroll bar) that happens to run along the edge of the pad.
                    ignoreTouch = true
                    trace?("ignored  the slide (typing or button down)")
                }
                guard !ignoreTouch else { break }
                freezeLocked()
                queue.append(.slideBegan(edge, recognizer.settings.action(for: edge)))
            case .slideChanged(let edge, let delta):
                guard !ignoreTouch else { break }
                heldDeltas.append((now, edge, delta))
            case .slideEnded(let edge):
                // Movement from the last moments before the lift is the fingertip peeling off: drop it.
                heldDeltas.removeAll(keepingCapacity: true)
                releaseCursorLocked()
                queue.append(.slideEnded(edge))
            case .cornerTouchBegan:
                ignoreTouch = Self.typedJustNow()
                cornerTouchStart = now
                // Only a tap-to-click tap produces a click to hold back. With tap to click off, every
                // click is a real press of the button and must never be swallowed.
                if tapToClick && !ignoreTouch {
                    services.cursor.beginClickHold(timeout: Self.clickHoldTimeout)
                }
            case .cornerTouchCancelled:
                services.cursor.endClickHold(grace: Self.clickHoldGrace)
            case .cornerTapped(let corner, let action):
                services.cursor.endClickHold(grace: Self.clickHoldGrace)
                if ignoreTouch || Self.typedJustNow() {
                    trace?("ignored  the corner tap (typing)")
                } else if !tapToClick && Self.buttonWentDown(since: cornerTouchStart) {
                    // The finger pressed the button in the corner: that was a click, not a tap.
                    trace?("ignored  the corner tap (it was a click)")
                } else {
                    queue.append(.cornerTapped(corner, action))
                }
            }
        }
    }

    /// Passes on slide movement that has been held long enough. Call with `lock` held.
    private func releaseHeldDeltasLocked(before cutoff: TimeInterval) {
        var released = 0
        for held in heldDeltas {
            guard held.time <= cutoff else { break }
            if case .slideChanged(let lastEdge, let lastDelta)? = queue.last, lastEdge == held.edge {
                queue[queue.count - 1] = .slideChanged(held.edge, delta: lastDelta + held.delta)
            } else {
                queue.append(.slideChanged(held.edge, delta: held.delta))
            }
            released += 1
        }
        if released > 0 { heldDeltas.removeFirst(released) }
    }

    /// Call with `lock` held.
    private func freezeLocked() {
        services.cursor.beginFreeze()
        frozen = true
        guard !watchdogArmed else { return }
        watchdogArmed = true
        watchdogQueue.asyncAfter(deadline: .now() + Self.frameSilenceLimit / 2) { [weak self] in
            self?.watchdogCheck()
        }
    }

    /// Call with `lock` held. `endFreeze` is safe when nothing is frozen.
    private func releaseCursorLocked() {
        services.cursor.endFreeze()
        frozen = false
    }

    /// Runs on the watchdog queue while the cursor is frozen. If frames stop arriving mid-slide (the
    /// trackpad was unplugged, the driver stalled) nothing else would ever end the freeze.
    private func watchdogCheck() {
        lock.lock()
        defer { lock.unlock() }
        guard frozen else {
            watchdogArmed = false
            return
        }
        if ProcessInfo.processInfo.systemUptime - lastFrameUptime > Self.frameSilenceLimit {
            trace?("watchdog  no frames for \(Self.frameSilenceLimit) s, cursor released")
            releaseCursorLocked()
            watchdogArmed = false
            return
        }
        watchdogQueue.asyncAfter(deadline: .now() + Self.frameSilenceLimit / 2) { [weak self] in
            self?.watchdogCheck()
        }
    }

    // MARK: Main thread: levels, pill, haptics

    /// Does the queued work. Runs on the main thread, from the scheduled hop or directly.
    private func drain() {
        precondition(Thread.isMainThread)
        lock.lock()
        let work = queue
        queue.removeAll(keepingCapacity: true)
        drainScheduled = false
        lastDrainUptime = ProcessInfo.processInfo.systemUptime
        lock.unlock()
        for item in work { perform(item) }
    }

    private func perform(_ work: MainWork) {
        switch work {
        case .brightnessEdgeTouched: aimBrightness()
        case .slideBegan(let edge, let action): beginSlide(edge, action)
        case .slideChanged(let edge, let delta): changeSlide(edge, delta)
        case .slideEnded(let edge): slides[edge] = nil
        case .cornerTapped(_, let action): cornerTapped(action)
        }
    }

    /// Points the brightness service at the display the pointer is on. The cursor is held still for the
    /// length of a slide, so the display chosen at its start is the one for all of it.
    private func aimBrightness() {
        services.brightness.aim(at: brightnessFollowsPointer ? CGEvent(source: nil)?.location : nil)
    }

    private func beginSlide(_ edge: Edge, _ action: EdgeAction) {
        var state = SlideState(action: action)
        switch action {
        case .none:
            return
        case .volume:
            if let level = services.volume.volume {
                state.level = min(max(level, 0), 1)
                state.lastReported = level
                state.muted = services.volume.isMuted ?? false
                showPill(.volume(level: level, muted: state.muted))
            } else {
                showPill(Self.noVolume)
            }
        case .brightness:
            aimBrightness()
            if let level = services.brightness.brightness {
                state.level = min(max(level, 0), 1)
                state.lastReported = level
                showPill(.brightness(level: level))
            } else {
                showPill(Self.noBrightness)
            }
        }
        if let level = state.level {
            state.step = min(Self.hapticSteps - 1, Int(level * Double(Self.hapticSteps)))
            state.atEnd = level <= 0 || level >= 1
        }
        slides[edge] = state
    }

    private func changeSlide(_ edge: Edge, _ delta: Double) {
        // No state: the slide never began here. Nil level: the control is unavailable, already said so.
        guard var state = slides[edge], var old = state.level else { return }
        // If the device no longer reads what this slide last left it at, something else moved it (the
        // volume or brightness keys, another app). Carry on from where it is now instead of snapping back.
        if let last = state.lastReported {
            let current: Double?
            switch state.action {
            case .volume: current = services.volume.volume
            case .brightness: current = services.brightness.brightness
            case .none: current = nil
            }
            if let current, abs(current - last) > Self.externalChangeTolerance {
                old = min(max(current, 0), 1)
                state.lastReported = current
                state.muted = state.action == .volume ? (services.volume.isMuted ?? state.muted) : state.muted
            }
        }
        // A running level, clamped as it goes: pushing past an end is thrown away, so the first
        // movement back takes effect at once.
        let new = min(max(old + delta, 0), 1)
        state.level = new

        switch state.action {
        case .none:
            return
        case .volume:
            if delta > 0, state.muted, !state.unmuteFailed {
                if let muted = services.volume.setMuted(false) {
                    state.muted = muted
                    state.unmuteFailed = muted
                    trace?("set    mute off (raising the volume)")
                } else {
                    state.unmuteFailed = true
                }
            }
            var shown = new
            if new != old {
                guard let actual = services.volume.setVolume(new) else {
                    state.level = nil
                    slides[edge] = state
                    showPill(Self.noVolume)
                    return
                }
                state.lastReported = actual
                trace?(String(format: "set    volume %.4f (device reports %.4f)", new, actual))
                // The running level is what the finger asked for; the device rounds it to its own steps.
                // Show the device's figure only if it disagrees by more than rounding.
                if abs(actual - new) > 0.04 { shown = actual }
            }
            showPill(.volume(level: shown, muted: state.muted))
        case .brightness:
            var shown = new
            if new != old {
                guard let actual = services.brightness.setBrightness(new) else {
                    state.level = nil
                    slides[edge] = state
                    showPill(Self.noBrightness)
                    return
                }
                state.lastReported = actual
                trace?(String(format: "set    brightness %.4f (display reports %.4f)", new, actual))
                if abs(actual - new) > 0.04 { shown = actual }
            }
            showPill(.brightness(level: shown))
        }

        if hapticDue(&state, level: new), settings.hapticFeedback {
            services.haptics.tick()
        }
        slides[edge] = state
    }

    /// One tick each time the level moves into another sixteenth, and one on arriving at 0 or 1.
    /// Never more than one per change, and none for sitting at an end.
    private func hapticDue(_ state: inout SlideState, level: Double) -> Bool {
        let steps = Double(Self.hapticSteps)
        var step = state.step
        while step < Self.hapticSteps - 1, level >= Double(step + 1) / steps + Self.hapticHysteresis { step += 1 }
        while step > 0, level < Double(step) / steps - Self.hapticHysteresis { step -= 1 }
        let crossed = step != state.step
        state.step = step

        let atEnd = level <= 0 || level >= 1
        let arrived = atEnd && !state.atEnd
        state.atEnd = atEnd
        return crossed || arrived
    }

    private func cornerTapped(_ action: CornerAction) {
        switch action {
        case .none:
            break
        case .mute:
            guard let muted = services.volume.isMuted, let now = services.volume.setMuted(!muted) else {
                showPill(.unavailable(symbol: "speaker.slash.fill", label: "No mute control"))
                return
            }
            trace?("set    mute \(now ? "on" : "off")")
            let level = services.volume.volume ?? (now ? 0 : 1)
            showPill(.volume(level: level, muted: now))
        case .playPause:
            sendMediaKey(.playPause)
        case .nextTrack:
            sendMediaKey(.nextTrack)
        case .previousTrack:
            sendMediaKey(.previousTrack)
        }
    }

    private func sendMediaKey(_ key: MediaKey) {
        trace?("send   media key \(key)")
        if services.mediaKeys.send(key) {
            showPill(.media(key))
        } else {
            showPill(.unavailable(symbol: PillContent.media(key).symbolName, label: "Needs Accessibility"))
        }
    }

    private func showPill(_ content: PillContent) {
        guard settings.showLevelPill else { return }
        pill.show(content)
    }

    private static let noVolume = PillContent.unavailable(symbol: "speaker.slash.fill", label: "No volume control")
    // There is no slashed sun among the system symbols; the slashed bulb is the nearest.
    private static let noBrightness = PillContent.unavailable(symbol: "lightbulb.slash.fill", label: "No brightness control")
}

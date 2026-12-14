// `TrackpadEdges --selftest [--hold N]`
//
// Runs the real controller against the real machine (volume, brightness, mute, cursor guard, haptics,
// pill) with a scripted finger in place of the trackpad. It never reads or writes the saved settings,
// never sends a media key, and puts volume, mute and brightness back exactly as it found them.

import AppKit
import EdgeCore
import EdgeSystem

/// Stands in for the trackpad. Frames are pushed in by the script thread, which plays the driver thread.
private final class ScriptedTouchSource: TouchSourcing {
    var onFrame: ((TouchFrame) -> Void)?
    var surface: SurfaceSize? { .fallback }
    private(set) var isRunning = false
    func start() -> Bool { isRunning = true; return true }
    func stop() { isRunning = false }
    func restart() -> Bool { isRunning = true; return true }
}

/// Refuses every media key and remembers that one was asked for, which fails the test.
private final class BlockedMediaKeys: MediaKeySending {
    private let lock = NSLock()
    private var count = 0
    var attempts: Int { lock.lock(); defer { lock.unlock() }; return count }
    func send(_ key: MediaKey) -> Bool {
        lock.lock(); count += 1; lock.unlock()
        return false
    }
}

final class SelfTest {
    /// Runs the test and exits the process: 0 if every check passed, 1 otherwise.
    static func run(arguments: [String]) -> Never {
        setvbuf(stdout, nil, _IOLBF, 0)
        var hold: TimeInterval = 0
        if let index = arguments.firstIndex(of: "--hold"), index + 1 < arguments.count,
           let seconds = TimeInterval(arguments[index + 1]), seconds >= 0 {
            hold = min(seconds, 60)
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let test = SelfTest(hold: hold)
        DispatchQueue.main.async { test.begin() }
        app.run()
        exit(1)
    }

    // MARK: Script constants

    private static let frameInterval: TimeInterval = 0.008
    /// Fraction of the pad's height the finger travels: about a third.
    private static let travel = 0.33
    /// Slow enough that the slide moves each level by about a fifth, not by 40%, on a laptop in use.
    private static let travelForFullRange = 1.5
    private static let slideStartY = 0.30
    private static let slideDuration: TimeInterval = 0.6
    private static let rightEdgeX = 0.975
    private static let leftEdgeX = 0.025
    /// Inside the top-right corner square, clear of the right edge strip.
    private static let cornerTap = (x: 0.93, y: 0.90)

    // MARK: State

    private let hold: TimeInterval
    private let source = ScriptedTouchSource()
    private let mediaKeys = BlockedMediaKeys()
    private let services: SystemServices
    private let controller: EdgeController

    private var timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime
    private var nextFrameDeadline = Date()
    private var results: [(ok: Bool, text: String)] = []

    private var originalVolume: Double?
    private var originalMuted: Bool?
    private var originalBrightness: Double?
    private var captured = false
    private var restored = false
    private var signalSources: [DispatchSourceSignal] = []

    private init(hold: TimeInterval) {
        self.hold = hold
        var live = SystemServices.live()
        live.touch = source
        live.mediaKeys = mediaKeys
        services = live
        // No defaults: the saved settings are neither read nor written.
        controller = EdgeController(services: live, store: SettingsStore(defaults: nil))
    }

    // MARK: Main thread

    private func begin() {
        // Only mute is bound to a corner, so no tap in the script can reach a media key.
        var settings = Settings()
        settings.enabled = true
        settings.leftEdge = .brightness
        settings.rightEdge = .volume
        settings.topLeft = CornerBinding()
        settings.topRight = CornerBinding(action: .mute, tap: .single)
        settings.bottomLeft = CornerBinding()
        settings.bottomRight = CornerBinding()
        settings.travelForFullRange = Self.travelForFullRange
        settings.invertDirection = false
        settings.showLevelPill = true
        settings.hapticFeedback = true
        controller.update(settings)
        controller.trace = { line in print("    " + line) }
        // Always the built-in display, wherever the pointer is: its level can be read back and restored
        // exactly, which a monitor that never answers cannot promise.
        controller.brightnessFollowsPointer = false
        if hold > 0 { controller.pill.minimumLinger = hold + 0.5 }

        originalVolume = services.volume.volume
        originalMuted = services.volume.isMuted
        originalBrightness = services.brightness.brightness
        captured = true

        // Ctrl-C, kill, or a script that never finishes still put everything back.
        for number in [SIGINT, SIGTERM, SIGHUP] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { [weak self] in
                print("interrupted")
                self?.finish(extraFailure: "interrupted before the end")
            }
            source.resume()
            signalSources.append(source)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 60 + hold * 8) { [weak self] in
            self?.finish(extraFailure: "timed out")
        }

        controller.start(promptForAccessibility: false)

        print("Trackpad Edges self-test")
        print("  accessibility: \(services.cursor.isTrusted ? "granted" : "not granted (cursor freeze and click hold run in their reduced form)")")
        print("  original volume: \(Self.describe(originalVolume)), \(Self.describe(muted: originalMuted)), brightness: \(Self.describe(originalBrightness))")
        print("  settings: in memory only; right edge volume, left edge brightness, top right corner mute, travel for full range \(Self.travelForFullRange)")

        let thread = Thread { [self] in
            script()
            DispatchQueue.main.async { self.finish(extraFailure: nil) }
        }
        thread.name = "selftest-script"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    /// Restores the machine, prints the verdict and exits. Main thread; only the first call does anything.
    private func finish(extraFailure: String?) {
        guard !restored else { return }
        restored = true
        if let extraFailure { results.append((false, "run: \(extraFailure)")) }

        controller.shutdown()
        if captured {
            if originalMuted == true { services.volume.setMuted(true) }
            if let volume = originalVolume { services.volume.setVolume(volume) }
            if let muted = originalMuted { services.volume.setMuted(muted) }
            if let brightness = originalBrightness { services.brightness.setBrightness(brightness) }

            let volumeNow = services.volume.volume
            let mutedNow = services.volume.isMuted
            let brightnessNow = services.brightness.brightness
            record(Self.same(volumeNow, originalVolume),
                   "volume restored: was \(Self.describe(originalVolume)), is \(Self.describe(volumeNow))")
            record(mutedNow == originalMuted,
                   "mute restored: was \(Self.describe(muted: originalMuted)), is \(Self.describe(muted: mutedNow))")
            record(Self.same(brightnessNow, originalBrightness),
                   "brightness restored: was \(Self.describe(originalBrightness)), is \(Self.describe(brightnessNow))")
        }
        record(mediaKeys.attempts == 0, "no media key sent (attempts: \(mediaKeys.attempts))")

        print("")
        for result in results { print("\(result.ok ? "PASS" : "FAIL")  \(result.text)") }
        let failed = results.filter { !$0.ok }.count
        print("")
        print(failed == 0 ? "RESULT: PASS (\(results.count) checks)" : "RESULT: FAIL (\(failed) of \(results.count) checks failed)")
        exit(failed == 0 ? 0 : 1)
    }

    // MARK: Script thread

    private func script() {
        slideTest(name: "volume", edgeX: Self.rightEdgeX,
                  read: { self.services.volume.volume },
                  write: { self.services.volume.setVolume($0) },
                  // Start with room to rise. A muted Mac starts from silence, because raising the
                  // volume unmutes, and nobody wants a muted laptop to sound off at its old volume.
                  baseline: { original in self.originalMuted == true ? 0 : min(original, 0.8) })

        slideTest(name: "brightness", edgeX: Self.leftEdgeX,
                  read: { self.services.brightness.brightness },
                  write: { self.services.brightness.setBrightness($0) },
                  baseline: { original in min(original, 0.8) })

        muteTest()
    }

    private func slideTest(name: String, edgeX: Double,
                           read: @escaping () -> Double?,
                           write: @escaping (Double) -> Double?,
                           baseline: @escaping (Double) -> Double) {
        say("\n\(name): slide up \(Int(Self.travel * 100))% of the pad on the \(edgeX > 0.5 ? "right" : "left") edge, then back down")
        guard let original = onMain(read) else {
            record(false, "\(name): no control available on this machine right now, cannot test")
            return
        }
        let start = baseline(original)
        if abs(start - original) > 0.0005 {
            say(String(format: "  starting level moved from %.4f to %.4f for the test", original, start))
            _ = onMain { write(start) }
            pause(0.2)
        }
        guard let before = onMain(read) else {
            record(false, "\(name): level could not be read before the slide")
            return
        }

        let id: Int32 = 11
        let y0 = Self.slideStartY
        let y1 = y0 + Self.travel
        land(id: id, x: edgeX, y: y0)
        still(id: id, x: edgeX, y: y0, for: 0.05)
        glide(id: id, x: edgeX, from: y0, to: y1)
        still(id: id, x: edgeX, y: y1, for: 0.25)
        let peak = onMain(read)
        say(String(format: "  after the slide up: %@ (was %.4f)", Self.describe(peak), before))
        if hold > 0 { still(id: id, x: edgeX, y: y1, for: hold) }

        glide(id: id, x: edgeX, from: y1, to: y0)
        still(id: id, x: edgeX, y: y0, for: 0.05)
        lift(id: id, x: edgeX, y: y0)
        pause(0.25)
        let after = onMain(read)
        say(String(format: "  after the slide down: %@", Self.describe(after)))
        if hold > 0 { pause(hold) }

        // The most the level can rise is travel / travelForFullRange; the recognizer spends a few
        // millimetres of that deciding the touch is a slide.
        let most = Self.travel / Self.travelForFullRange
        if let peak {
            let rise = peak - before
            record(rise > 0.05, String(format: "%@ went up on the slide up (%+.4f)", name, rise))
            record(rise >= most - 0.08 && rise <= most + 0.03,
                   String(format: "%@ rose by about the right amount (%+.4f, expected %.2f to %.2f)", name, rise, most - 0.08, most + 0.03))
        } else {
            record(false, "\(name): level could not be read at the top of the slide")
        }
        if let after {
            // The way down has no start threshold to pay, so it ends a little below where it began.
            record(abs(after - before) <= 0.04,
                   String(format: "%@ came back down (%.4f, started at %.4f)", name, after, before))
        } else {
            record(false, "\(name): level could not be read after the slide")
        }
    }

    private func muteTest() {
        say("\nmute: two single taps in the top right corner")
        guard let before = onMain({ self.services.volume.isMuted }) else {
            record(false, "mute: this output has no mute control, cannot test")
            return
        }
        if before {
            // The script expects "on, then off". The volume slide normally leaves the Mac unmuted.
            _ = onMain { self.services.volume.setMuted(false) }
            pause(0.2)
        }

        tap(id: 21)
        pause(0.3)
        let afterFirst = onMain { self.services.volume.isMuted }
        say("  after the first tap: \(Self.describe(muted: afterFirst))")
        record(afterFirst == true, "first corner tap muted the output")
        pause(max(hold, 0.4))

        tap(id: 22)
        pause(0.3)
        let afterSecond = onMain { self.services.volume.isMuted }
        say("  after the second tap: \(Self.describe(muted: afterSecond))")
        record(afterSecond == false, "second corner tap unmuted the output")
        if hold > 0 { pause(hold) }
    }

    // MARK: The scripted finger

    /// A finger arrives: one frame of hover, as the driver reports it, then contact.
    private func land(id: Int32, x: Double, y: Double) {
        emit([TouchPoint(id: id, x: x, y: y, isTouching: false, size: 0.08)])
        emit([TouchPoint(id: id, x: x, y: y, isTouching: true, size: 0.3)])
    }

    private func still(id: Int32, x: Double, y: Double, for duration: TimeInterval) {
        let frames = max(1, Int((duration / Self.frameInterval).rounded()))
        for index in 0..<frames {
            // A resting fingertip is never perfectly still.
            let jitter = (index % 2 == 0 ? 1.0 : -1.0) * 0.0001
            emit([TouchPoint(id: id, x: x, y: y + jitter, isTouching: true, size: 0.45)])
        }
    }

    /// Moves along the edge with a natural ease in and out, and a slight sideways wobble.
    private func glide(id: Int32, x: Double, from: Double, to: Double) {
        let frames = Int((Self.slideDuration / Self.frameInterval).rounded())
        for index in 1...frames {
            let t = Double(index) / Double(frames)
            let eased = t * t * (3 - 2 * t)
            let wobble = sin(t * .pi * 3) * 0.002
            emit([TouchPoint(id: id, x: x + wobble, y: from + (to - from) * eased, isTouching: true, size: 0.45)])
        }
    }

    /// The finger leaves: one lingering frame, then an empty pad.
    private func lift(id: Int32, x: Double, y: Double) {
        emit([TouchPoint(id: id, x: x, y: y, isTouching: false, size: 0.05)])
        for _ in 0..<6 { emit([]) }
    }

    private func tap(id: Int32) {
        let (x, y) = Self.cornerTap
        land(id: id, x: x, y: y)
        still(id: id, x: x, y: y, for: 0.064)
        lift(id: id, x: x, y: y)
    }

    /// Sends one frame, then waits out the rest of its 8 ms, like the driver's steady stream.
    private func emit(_ touches: [TouchPoint]) {
        let now = Date()
        if nextFrameDeadline < now { nextFrameDeadline = now }
        source.onFrame?(TouchFrame(timestamp: timestamp, touches: touches))
        timestamp += Self.frameInterval
        nextFrameDeadline += Self.frameInterval
        Thread.sleep(until: nextFrameDeadline)
    }

    /// Nothing on the pad: the driver sends nothing, and the frame clock moves on.
    private func pause(_ seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
        timestamp += seconds
    }

    // MARK: Helpers

    private func onMain<T>(_ body: @escaping () -> T) -> T {
        DispatchQueue.main.sync(execute: body)
    }

    private func say(_ text: String) {
        onMain { print(text) }
    }

    private func record(_ ok: Bool, _ text: String) {
        if Thread.isMainThread {
            results.append((ok, text))
        } else {
            onMain { self.results.append((ok, text)) }
        }
    }

    private static func describe(_ value: Double?) -> String {
        value.map { String(format: "%.4f", $0) } ?? "unavailable"
    }

    private static func describe(muted: Bool?) -> String {
        muted.map { $0 ? "muted" : "not muted" } ?? "no mute control"
    }

    /// Equal to within float noise, or both unavailable.
    private static func same(_ a: Double?, _ b: Double?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (a?, b?): return abs(a - b) < 0.001
        default: return false
        }
    }
}

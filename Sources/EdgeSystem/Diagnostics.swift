// `TrackpadEdges --diagnose`: checks the system layer against the real machine and prints what it finds.
//
//   --seconds N   how long to listen for touches (default 3)
//   --media       also press play/pause twice, half a second apart
//   --cursor      also freeze the cursor for a second, then check it is let go
//
// The volume and brightness checks change the level by 0.02 and put the exact original back. The put-back
// also runs if the check fails half way or the run is interrupted with Ctrl-C.

import Foundation
import CoreGraphics
import CoreAudio
import ApplicationServices
import EdgeCore

/// Command line checks of the system layer, run as `TrackpadEdges --diagnose`.
/// Prints what it finds and returns a process exit code (0 = every check passed).
public func runDiagnostics(arguments: [String]) -> Int32 {
    setvbuf(stdout, nil, _IOLBF, 0)
    let run = DiagnosticRun(arguments: arguments)
    return run.run()
}

/// Changes that must be undone, and the undoing of them. A change and its undo can never overlap, and once
/// an interrupt has started undoing, no new change is allowed to begin.
private final class PendingRestores: @unchecked Sendable {
    static let shared = PendingRestores()
    private let gate = NSLock()
    private var undos: [(id: Int, undo: () -> Void)] = []
    private var nextID = 1
    private var stopping = false

    /// Makes `change` and remembers `undo` for it. Returns nil, without changing anything, if the run is
    /// being interrupted.
    func change(_ change: () -> Void, undo: @escaping () -> Void) -> Int? {
        gate.lock()
        defer { gate.unlock() }
        guard !stopping else { return nil }
        let id = nextID
        nextID += 1
        undos.append((id, undo))
        change()
        return id
    }

    func undo(_ id: Int) {
        gate.lock()
        defer { gate.unlock() }
        guard let index = undos.firstIndex(where: { $0.id == id }) else { return }
        let entry = undos.remove(at: index)
        entry.undo()
    }

    func undoEverythingAndStop() {
        gate.lock()
        defer { gate.unlock() }
        stopping = true
        for entry in undos.reversed() { entry.undo() }
        undos.removeAll()
    }
}

/// What the touch callbacks saw during the listening window.
private final class TouchTally: @unchecked Sendable {
    private let lock = UnfairLock()
    private var callbacks = 0
    private var frames = 0
    private var framesWithFinger = 0
    private var contacts = 0
    private var mostContacts = 0
    private var outOfOrder = 0
    private var lastTimestamp: TimeInterval?
    private var lines: [String] = []
    private var clockLine: String?
    /// How many frames with a contact carried each size ("none" for a frame that carried no size).
    private var sizes: [String: Int] = [:]

    static func sizeName(_ surface: SurfaceSize?) -> String {
        surface.map { String(format: "%.2f x %.2f mm", $0.widthMM, $0.heightMM) } ?? "none"
    }

    func sawRaw(_ pointer: UnsafeRawPointer?, count: Int, timestamp: Double) {
        let uptime = ProcessInfo.processInfo.systemUptime
        var described: [String] = []
        if let pointer {
            for index in 0..<count {
                let contact = pointer + index * MTTouchLayout.stride
                let frame = contact.loadUnaligned(fromByteOffset: MTTouchLayout.frame, as: Int32.self)
                let id = contact.loadUnaligned(fromByteOffset: MTTouchLayout.pathID, as: Int32.self)
                let state = contact.loadUnaligned(fromByteOffset: MTTouchLayout.state, as: Int32.self)
                let x = contact.loadUnaligned(fromByteOffset: MTTouchLayout.x, as: Float.self)
                let y = contact.loadUnaligned(fromByteOffset: MTTouchLayout.y, as: Float.self)
                let size = contact.loadUnaligned(fromByteOffset: MTTouchLayout.size, as: Float.self)
                described.append(String(format: "frame %d  id %d  state %d  x %.4f  y %.4f  size %.3f  t %.4f",
                                        frame, id, state, x, y, size, timestamp))
            }
        }
        lock.withLock {
            callbacks += 1
            for line in described where lines.count < 6 { lines.append(line) }
            if clockLine == nil, count > 0 {
                clockLine = String(format: "driver timestamp %.4f s, system uptime %.4f s (difference %.4f s)",
                                   timestamp, uptime, uptime - timestamp)
            }
        }
    }

    func sawFrame(_ frame: TouchFrame) {
        lock.withLock {
            frames += 1
            contacts += frame.touches.count
            mostContacts = max(mostContacts, frame.touches.count)
            if frame.touches.contains(where: \.isTouching) { framesWithFinger += 1 }
            if !frame.touches.isEmpty { sizes[TouchTally.sizeName(frame.surface), default: 0] += 1 }
            if let last = lastTimestamp, frame.timestamp < last { outOfOrder += 1 }
            lastTimestamp = frame.timestamp
        }
    }

    struct Totals {
        var callbacks = 0, frames = 0, framesWithFinger = 0, contacts = 0, mostContacts = 0, outOfOrder = 0
        var lines: [String] = []
        var clockLine: String?
        var sizes: [String: Int] = [:]
    }

    func totals() -> Totals {
        lock.withLock {
            Totals(callbacks: callbacks, frames: frames, framesWithFinger: framesWithFinger, contacts: contacts,
                   mostContacts: mostContacts, outOfOrder: outOfOrder, lines: lines, clockLine: clockLine, sizes: sizes)
        }
    }
}

/// Frames seen by the delivery self-test, and the one thing it does from inside the handler.
private final class DeliveryProbe: @unchecked Sendable {
    private let lock = UnfairLock()
    private var frames: [TouchFrame] = []
    private var stopFromInside: (() -> Void)?
    private var stopTook: TimeInterval?

    func armStopFromInside(_ stop: @escaping () -> Void) {
        lock.withLock { stopFromInside = stop }
    }

    func saw(_ frame: TouchFrame) {
        let stop: (() -> Void)? = lock.withLock {
            frames.append(frame)
            // Only once, and only for a frame that carries the made-up contact.
            guard frame.touches.contains(where: { $0.id == DeliveryProbe.contactID }) else { return nil }
            let stop = stopFromInside
            stopFromInside = nil
            return stop
        }
        if let stop {
            let began = Date()
            stop()
            let took = Date().timeIntervalSince(began)
            lock.withLock { stopTook = took }
        }
    }

    func seen() -> [TouchFrame] { lock.withLock { frames } }
    func timeInsideStop() -> TimeInterval? { lock.withLock { stopTook } }
    func forget() { lock.withLock { frames = [] } }

    static let contactID: Int32 = 0x7E57
}

private final class DiagnosticRun {
    private var seconds: TimeInterval = 3
    private var pressMediaKey = false
    private var freezeCursor = false

    private var passed = 0
    private var failed = 0
    private var notChecked = 0
    private var signalSources: [DispatchSourceSignal] = []

    init(arguments: [String]) {
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            if argument == "--media" { pressMediaKey = true }
            if argument == "--cursor" { freezeCursor = true }
            if argument == "--seconds", index + 1 < arguments.count, let value = Double(arguments[index + 1]) {
                seconds = value
                index += 1
            } else if argument.hasPrefix("--seconds="), let value = Double(argument.dropFirst("--seconds=".count)) {
                seconds = value
            }
            index += 1
        }
        if !seconds.isFinite { seconds = 3 }
        seconds = min(max(seconds, 0), 120)
    }

    // MARK: Printing

    private func section(_ title: String) { print("\n\(title)") }
    private func ok(_ text: String) { passed += 1; print("  [ ok ]  \(text)") }
    private func bad(_ text: String) { failed += 1; print("  [FAIL]  \(text)") }
    private func unchecked(_ text: String) { notChecked += 1; print("  [ -- ]  \(text)") }
    private func note(_ text: String) { print("          \(text)") }
    private func check(_ condition: Bool, _ text: String, else failure: String? = nil) {
        if condition { ok(text) } else { bad(failure ?? text) }
    }

    // MARK: Run

    func run() -> Int32 {
        watchForInterrupts()
        defer {
            // Whatever happened above, nothing is left changed, running or held.
            PendingRestores.shared.undoEverythingAndStop()
            TouchHub.shared.setRawObserver(nil)
            TouchHub.shared.onFrame = nil
            TouchHub.shared.stop()
            CursorCore.shared.endFreeze()
            CursorCore.shared.endClickHold(grace: 0)
            CursorCore.shared.removeTap()
        }

        let version = ProcessInfo.processInfo.operatingSystemVersionString
        print("Trackpad Edges system check, macOS \(version)")

        checkTrackpads()
        checkVolume()
        checkBrightness()
        checkMonitors()
        checkAccessibilityAndTap()
        if pressMediaKey { checkMediaKey() } else { section("Media keys"); note("not run (pass --media to press play/pause twice)") }
        if freezeCursor { checkCursorFreeze() } else { section("Cursor freeze"); note("not run (pass --cursor to freeze the cursor for a second)") }

        section("Result")
        print("  \(passed) passed, \(failed) failed, \(notChecked) not checked")
        return failed == 0 ? 0 : 1
    }

    private func watchForInterrupts() {
        for number in [SIGINT, SIGTERM, SIGHUP] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: DispatchQueue.global(qos: .userInitiated))
            source.setEventHandler {
                PendingRestores.shared.undoEverythingAndStop()
                CursorCore.shared.endFreeze()
                CursorCore.shared.endClickHold(grace: 0)
                CursorCore.shared.flush()
                print("\ninterrupted: volume, brightness and cursor put back")
                exit(128 + number)
            }
            source.resume()
            signalSources.append(source)
        }
    }

    // MARK: Trackpads

    private func checkTrackpads() {
        section("Trackpads")
        guard MultitouchAPI.shared != nil else {
            bad("MultitouchSupport is not usable: \(MultitouchAPI.loadFailure ?? "unknown reason")")
            return
        }
        ok("MultitouchSupport loaded with every function needed to start and stop a device")

        let hub = TouchHub.shared
        let source = LiveTouchSource()
        let devices = hub.listDevices()
        for (index, device) in devices.enumerated() {
            let size = device.surface.map { String(format: "%.2f x %.2f mm", $0.widthMM, $0.heightMM) } ?? "size unknown"
            let family = device.family.map { "family \($0)" } ?? "family unknown"
            let use = device.ignoredBecause.map { "ignored (\($0))" } ?? "trackpad"
            note("device \(index + 1): \(device.builtIn ? "built-in" : "external"), \(size), \(family), \(use)")
        }
        let trackpads = devices.filter(\.isTrackpad)
        check(!trackpads.isEmpty, "\(trackpads.count) trackpad\(trackpads.count == 1 ? "" : "s") found (\(devices.count) multitouch device\(devices.count == 1 ? "" : "s") listed)",
              else: "no trackpad found (\(devices.count) multitouch devices listed)")
        if let surface = source.surface {
            ok(String(format: "size the app starts with: %.2f x %.2f mm (each frame then carries its own trackpad's)", surface.widthMM, surface.heightMM))
        } else {
            bad("no surface size reported")
        }
        guard !trackpads.isEmpty else { return }

        let started = source.start()
        check(started && source.isRunning, "stream started", else: "stream did not start (start() returned \(started), isRunning \(source.isRunning))")
        guard started else { return }
        if let running = hub.frameworkReportsRunning() {
            check(running, "the framework reports the device running")
        }
        check(source.start(), "a second start() is harmless")

        checkDeliveryPath(source: source, hub: hub)

        // From here on only the driver's own frames are counted.
        let tally = TouchTally()
        hub.setRawObserver { _, pointer, count, timestamp in tally.sawRaw(pointer, count: count, timestamp: timestamp) }
        source.onFrame = { frame in tally.sawFrame(frame) }
        guard source.start(), source.isRunning else {
            bad("the stream did not start again after the delivery checks")
            return
        }

        print(String(format: "          listening for %.1f s: touch the trackpad now to see frames", seconds))
        Thread.sleep(forTimeInterval: seconds)
        var totals = tally.totals()
        note("\(totals.callbacks) driver callbacks, \(totals.frames) frames delivered, \(totals.framesWithFinger) with a finger down, most contacts in one frame \(totals.mostContacts)")
        if totals.lines.isEmpty {
            note("no touches during the window (not a failure)")
        } else {
            for line in totals.lines { note(line) }
            if let clock = totals.clockLine { note(clock) }
        }
        if !totals.sizes.isEmpty {
            // Every frame with a contact must say which trackpad it came from, by that trackpad's own size.
            let listed = Set(trackpads.map { TouchTally.sizeName($0.surface) })
            let summary = totals.sizes.sorted { $0.key < $1.key }.map { "\($0.value) frames carried \($0.key)" }.joined(separator: ", ")
            check(totals.sizes.keys.allSatisfy { $0 != "none" && listed.contains($0) },
                  "every frame carried the size of the trackpad it came from: \(summary)",
                  else: "frames carried a size no listed trackpad has: \(summary)")
        }

        let restarted = source.restart()
        check(restarted && source.isRunning, "restart() stopped, looked again and started", else: "restart() failed (returned \(restarted), isRunning \(source.isRunning))")
        if let running = hub.frameworkReportsRunning() {
            check(running, "the framework reports the device running after the restart")
        }
        source.stop()
        check(!source.isRunning, "stop() stopped the stream", else: "still running after stop()")
        if let running = hub.frameworkReportsRunning() {
            check(!running, "no device left running after stop()", else: "the framework still reports a device running after stop()")
        }
        totals = tally.totals()
        check(totals.outOfOrder == 0, "frame timestamps never went backwards (\(totals.frames) frames)",
              else: "\(totals.outOfOrder) frames arrived with an earlier timestamp than the one before")
        hub.setRawObserver(nil)
        source.onFrame = nil
    }

    /// Sends made-up frames down the same path the driver's callback uses. This covers everything between
    /// the callback and the app's handler without a finger on the trackpad: reading the contact array, the
    /// empty frame that closes a touch when the stream stops, and stopping from inside the handler.
    /// Leaves the stream stopped.
    private func checkDeliveryPath(source: LiveTouchSource, hub: TouchHub) {
        let stride = MTTouchLayout.stride
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: stride * 2, alignment: 8)
        defer { buffer.deallocate() }
        memset(buffer, 0, stride * 2)
        func fill(_ index: Int, id: Int32, state: Int32, x: Float, y: Float, size: Float) {
            let contact = buffer + index * stride
            contact.storeBytes(of: id, toByteOffset: MTTouchLayout.pathID, as: Int32.self)
            contact.storeBytes(of: state, toByteOffset: MTTouchLayout.state, as: Int32.self)
            contact.storeBytes(of: x, toByteOffset: MTTouchLayout.x, as: Float.self)
            contact.storeBytes(of: y, toByteOffset: MTTouchLayout.y, as: Float.self)
            contact.storeBytes(of: size, toByteOffset: MTTouchLayout.size, as: Float.self)
        }
        fill(0, id: DeliveryProbe.contactID, state: MTTouchLayout.touchingState, x: 0.5, y: 0.5, size: 0.5)
        fill(1, id: DeliveryProbe.contactID + 1, state: 3, x: 0.25, y: 0.75, size: 0.1)

        let probe = DeliveryProbe()
        source.onFrame = { frame in probe.saw(frame) }

        /// Injects from a thread of its own, the way the driver calls from its own, and says whether it came back.
        func inject() -> Bool {
            let done = DispatchSemaphore(value: 0)
            Thread.detachNewThread {
                _ = hub.injectFrame(buffer, count: 2, timestamp: ProcessInfo.processInfo.systemUptime)
                done.signal()
            }
            return done.wait(timeout: .now() + 3) == .success
        }
        func waitUntilStopped() -> Bool {
            for _ in 0..<150 where source.isRunning { Thread.sleep(forTimeInterval: 0.02) }
            return !source.isRunning
        }
        func madeUpFrame(in frames: [TouchFrame]) -> TouchFrame? {
            frames.first { $0.touches.contains { $0.id == DeliveryProbe.contactID } }
        }

        // 1. A made-up frame arrives with its fields intact.
        guard inject() else {
            bad("a made-up frame did not come back from the delivery path within 3 s")
            return
        }
        if let frame = madeUpFrame(in: probe.seen()), frame.touches.count == 2 {
            let finger = frame.touches[0], hover = frame.touches[1]
            check(finger.isTouching && finger.x == 0.5 && finger.y == 0.5 && finger.size == 0.5
                    && !hover.isTouching && hover.x == 0.25 && hover.y == 0.75,
                  "a made-up frame came through the delivery path with its fields intact, carrying \(TouchTally.sizeName(frame.surface))",
                  else: "a made-up frame came through changed: \(frame.touches)")
        } else {
            bad("a made-up frame was not delivered to the handler")
        }

        // 2. Stopping in the middle of a touch closes it with an empty frame.
        source.stop()
        let afterStop = probe.seen()
        if let last = afterStop.last, let open = madeUpFrame(in: afterStop) {
            check(!source.isRunning && last.touches.isEmpty && last.timestamp > open.timestamp,
                  "stopping in the middle of a touch delivers an empty frame that closes it",
                  else: "no closing frame after stop() (last frame had \(last.touches.count) contacts, running \(source.isRunning))")
        } else {
            bad("no frames recorded around stop()")
        }

        // 3. stop() from inside the handler returns at once and still stops the stream.
        probe.forget()
        guard source.start() else {
            bad("the stream did not start again for the stop-from-inside check")
            return
        }
        probe.armStopFromInside { source.stop() }
        let cameBack = inject()
        check(cameBack, "the handler can call stop() without a deadlock", else: "stop() from inside the handler deadlocked")
        guard cameBack else { return }
        if let took = probe.timeInsideStop() {
            check(took < 0.1, String(format: "stop() from inside the handler returned in %.1f ms", took * 1000),
                  else: String(format: "stop() from inside the handler took %.0f ms", took * 1000))
        } else {
            bad("the handler never saw the made-up frame, so stop() was not called from inside it")
        }
        check(waitUntilStopped(), "and the stream stopped shortly after", else: "the stream was still running 3 s after stop() from inside the handler")
        let last = probe.seen().last
        check(last?.touches.isEmpty == true, "and the open touch was closed with an empty frame",
              else: "no closing frame after stop() from inside the handler")
    }

    // MARK: Volume

    /// Reads until two readings in a row agree (a device may take a moment to settle), for at most 0.3 s.
    private func settled<T: Equatable>(_ read: () -> T?) -> T? {
        var previous = read()
        for _ in 0..<15 {
            Thread.sleep(forTimeInterval: 0.02)
            let next = read()
            if next == previous { return next }
            previous = next
        }
        return previous
    }

    private func checkVolume() {
        section("Volume")
        guard let device = AudioOutput.defaultDevice() else {
            bad("no default output device")
            return
        }
        note("output device \(device): \(AudioOutput.name(of: device) ?? "unnamed")")
        let live = LiveVolume()
        let muteBefore = live.isMuted
        note("mute: \(muteBefore.map { $0 ? "on" : "off" } ?? "this device has no mute control")")
        guard let original = AudioOutput.rawVolume(of: device), let reported = live.volume else {
            unchecked("this device has no volume the software can set, so volume reads nil and the round trip was skipped")
            return
        }
        ok(String(format: "volume reads %.6f", reported))

        let target = Double(original <= 0.9 ? original + 0.02 : original - 0.02)
        var returned: Double?
        let change = PendingRestores.shared.change({ returned = live.setVolume(target) },
                                                   undo: { _ = AudioOutput.setRawVolume(original, on: device) })
        guard let change else { return }
        let nudged = settled { AudioOutput.rawVolume(of: device) }
        PendingRestores.shared.undo(change)
        var after = settled { AudioOutput.rawVolume(of: device) }
        if after != original {
            _ = AudioOutput.setRawVolume(original, on: device)
            after = settled { AudioOutput.rawVolume(of: device) }
        }

        if let returned, let nudged {
            check(abs(Double(nudged) - target) <= 0.011 && nudged != original,
                  String(format: "set %.6f, read back %.6f (setVolume returned %.6f)", target, nudged, returned),
                  else: String(format: "asked for %.6f but read back %.6f (setVolume returned %.6f)", target, nudged, returned))
        } else {
            bad("setVolume(\(target)) returned \(returned.map { "\($0)" } ?? "nil"), read back \(nudged.map { "\($0)" } ?? "nil")")
        }
        if let after {
            check(after == original, String(format: "restored: %.6f before, %.6f after", original, after),
                  else: String(format: "NOT restored: %.6f before, %.6f after", original, after))
        } else {
            bad("could not read the volume after restoring it")
        }
        let muteAfter = live.isMuted
        check(muteAfter == muteBefore, "mute unchanged by the volume change", else: "mute changed from \(String(describing: muteBefore)) to \(String(describing: muteAfter))")
    }

    // MARK: Brightness

    private func checkBrightness() {
        section("Brightness")
        guard DisplayServicesAPI.shared != nil else {
            bad("DisplayServices is not usable (framework or its get/set functions missing)")
            return
        }
        let online = DisplayBrightness.onlineDisplays()
        guard !online.isEmpty else {
            bad("no display is online")
            return
        }
        let live = LiveBrightness()
        guard let display = live.displayID else {
            unchecked("none of the \(online.count) online displays has brightness the software can change")
            return
        }
        let canChange = DisplayServicesAPI.shared?.canChange?(display)
        note("display \(display): \(CGDisplayIsBuiltin(display) != 0 ? "built-in" : "external"), can change brightness: \(canChange.map { $0 ? "yes" : "no" } ?? "unknown")")
        guard let original = DisplayBrightness.raw(of: display), let reported = live.brightness else {
            bad("brightness of display \(display) could not be read")
            return
        }
        ok(String(format: "brightness reads %.6f", reported))

        let target = Double(original <= 0.9 ? original + 0.02 : original - 0.02)
        var returned: Double?
        let change = PendingRestores.shared.change({ returned = live.setBrightness(target) },
                                                   undo: { _ = DisplayBrightness.setRaw(original, on: display) })
        guard let change else { return }
        let nudged = settled { DisplayBrightness.raw(of: display) }
        PendingRestores.shared.undo(change)
        var after = settled { DisplayBrightness.raw(of: display) }
        if let value = after, abs(value - original) > 0.0005 {
            _ = DisplayBrightness.setRaw(original, on: display)
            after = settled { DisplayBrightness.raw(of: display) }
        }

        if let returned, let nudged {
            check(abs(Double(nudged) - target) <= 0.011 && nudged != original,
                  String(format: "set %.6f, read back %.6f (setBrightness returned %.6f)", target, nudged, returned),
                  else: String(format: "asked for %.6f but read back %.6f (setBrightness returned %.6f)", target, nudged, returned))
        } else {
            bad("setBrightness(\(target)) returned \(returned.map { "\($0)" } ?? "nil"), read back \(nudged.map { "\($0)" } ?? "nil")")
        }
        if let after {
            check(abs(after - original) <= 0.0005, String(format: "restored: %.6f before, %.6f after", original, after),
                  else: String(format: "NOT restored: %.6f before, %.6f after", original, after))
        } else {
            bad("could not read the brightness after restoring it")
        }
    }

    // MARK: External monitors

    private func checkMonitors() {
        section("External monitors")

        // The bytes, against what two real monitors accepted and sent back.
        check(DDCPacket.getRequest(code: 0x10) == [0x82, 0x01, 0x10, 0xAC]
                && DDCPacket.getRequest(code: 0x10, standardChecksum: false) == [0x82, 0x01, 0x10, 0xFD]
                && DDCPacket.setRequest(code: 0x10, value: 26) == [0x84, 0x03, 0x10, 0x00, 0x1A, 0xB2],
              "the brightness requests are built byte for byte as the ones a real monitor accepted")
        let captured: [UInt8] = [0x6E, 0x00, 0x02, 0x00, 0x10, 0x00, 0x00, 0x64, 0x00, 0x19, 0xD9]
        var withLength = captured; withLength[1] = 0x88
        var damaged = captured; damaged[9] = 0x1A
        var unsupported = captured; unsupported[3] = 0x01; unsupported[10] ^= 0x01
        let first = DDCPacket.parseGetReply(captured, code: 0x10)
        let second = DDCPacket.parseGetReply([0x6E, 0x51, 0x02, 0x00, 0x10, 0x00, 0x00, 0x64, 0x00, 0x32, 0xF2], code: 0x10)
        let third = DDCPacket.parseGetReply(withLength, code: 0x10)
        check(first?.current == 25 && first?.maximum == 100 && second?.current == 50 && second?.maximum == 100
                && third?.current == 25,
              "a real monitor's answers read as 25 of 100 and 50 of 100")
        check(DDCPacket.parseGetReply(damaged, code: 0x10) == nil
                && DDCPacket.parseGetReply(unsupported, code: 0x10) == nil
                && DDCPacket.parseGetReply(captured, code: 0x12) == nil
                && DDCPacket.parseGetReply([UInt8](repeating: 0, count: 11), code: 0x10) == nil
                && DDCPacket.parseGetReply([0x6E, 0x00], code: 0x10) == nil,
              "a damaged, refused, mismatched, empty or short answer is not believed")
        let identity = DDCPacket.identity(fromEDID: [0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00, 0x30, 0xAE, 0xB4, 0x67, 0x78, 0x56, 0x34, 0x12])
        check(identity == MonitorIdentity(vendor: 12462, product: 26548, serial: 0x12345678)
                && DDCPacket.identity(fromEDID: [UInt8](repeating: 0, count: 16)) == nil,
              "a monitor's maker, model and serial are read from its EDID as CoreGraphics reports them")

        let candidates = DDCMonitors.candidates()
        guard !candidates.isEmpty else {
            note("no external monitor attached that needs its own control channel")
            return
        }
        guard AVServiceAPI.shared != nil else {
            bad("IOKit's monitor channel calls are missing; external monitors cannot be dimmed")
            return
        }
        // Through the same object the app uses, aimed at the middle of each monitor in turn.
        let live = LiveBrightness()
        live.aim(at: nil)
        let monitors = DDCMonitors.shared.discoverNow()
        defer { live.aim(at: nil) }
        for display in candidates {
            let who = MonitorIdentity(display: display)
            let name = "display \(display) (maker \(who.vendor), model \(who.product))"
            let bounds = CGDisplayBounds(display)
            live.aim(at: CGPoint(x: bounds.midX, y: bounds.midY))
            guard CGDisplayIsInMirrorSet(display) == 0 else {
                note("\(name): mirrored, left alone")
                continue
            }
            check(live.displayID == display, "\(name): a pointer in its middle aims the brightness at it",
                  else: "\(name): a pointer in its middle aimed at display \(live.displayID.map { "\($0)" } ?? "none")")
            guard let monitor = monitors.first(where: { $0.displayID == display }) else {
                check(live.brightness == nil, "\(name): reports no brightness control, as it has no channel")
                unchecked("\(name): no control channel found, so its brightness cannot be changed from here")
                continue
            }
            monitor.waitUntilIdle()
            switch monitor.state.answering {
            case .unknown:
                bad("\(name): was never asked for its brightness")
            case .no:
                let level = monitor.brightness.map { String(format: "%.0f%%", $0 * 100) } ?? "unknown"
                unchecked("\(name): takes commands but does not answer, so it is set from a remembered level (now \(level)) and this check does not write to it. If a slide changes nothing, switch DDC/CI on in the monitor's own menu")
            case .yes:
                guard let before = monitor.readNow() else {
                    bad("\(name): answered once and then not again")
                    continue
                }
                ok("\(name): brightness reads \(before.current) of \(before.maximum)")
                let step = before.current < before.maximum ? before.current + 1 : before.current - 1
                let scale = Double(before.maximum)
                check(live.brightness.map { abs($0 - Double(before.current) / scale) < 0.0001 } ?? false,
                      "\(name): the app sees the same level",
                      else: "\(name): the app sees \(live.brightness.map { "\($0)" } ?? "nothing")")
                var returned: Double?
                let change = PendingRestores.shared.change({
                    returned = live.setBrightness(Double(step) / scale)
                    monitor.waitUntilIdle()
                }, undo: {
                    monitor.set(Double(before.current) / scale)
                    monitor.waitUntilIdle()
                })
                guard let change else { continue }
                Thread.sleep(forTimeInterval: 0.15)
                let nudged = monitor.readNow()
                PendingRestores.shared.undo(change)
                Thread.sleep(forTimeInterval: 0.15)
                let after = monitor.readNow()
                check(returned != nil, "\(name): the app's set call was taken", else: "\(name): the app's set call returned nil")
                check(nudged?.current == step, "\(name): set \(step), read back \(nudged.map { "\($0.current)" } ?? "nothing")",
                      else: "\(name): asked for \(step) but read back \(nudged.map { "\($0.current)" } ?? "nothing")")
                check(after?.current == before.current, "\(name): restored to \(before.current)",
                      else: "\(name): NOT restored: \(before.current) before, \(after.map { "\($0.current)" } ?? "unreadable") after")

                // A slide: far more levels a second than a monitor takes. Up eight steps and back in 0.6 s.
                let swing = before.current + 8 <= before.maximum ? 8 : -8
                let burst = PendingRestores.shared.change({
                    for index in 0...60 {
                        let offset = Double(swing) * (1 - abs(Double(index) - 30) / 30)
                        live.setBrightness((Double(before.current) + offset) / scale)
                        Thread.sleep(forTimeInterval: 0.01)
                    }
                    monitor.waitUntilIdle()
                }, undo: {
                    monitor.set(Double(before.current) / scale)
                    monitor.waitUntilIdle()
                })
                guard let burst else { continue }
                Thread.sleep(forTimeInterval: 0.15)
                let settledAt = monitor.readNow()
                PendingRestores.shared.undo(burst)
                check(settledAt?.current == before.current && live.brightness.map { abs($0 - Double(before.current) / scale) < 0.0001 } ?? false,
                      "\(name): after 61 levels in 0.6 s it rests on the last one asked for (\(before.current))",
                      else: "\(name): after a burst of levels it reads \(settledAt.map { "\($0.current)" } ?? "nothing"), not \(before.current)")
            }
        }
    }

    // MARK: Accessibility and the event tap

    private func checkAccessibilityAndTap() {
        section("Accessibility and event tap")
        let core = CursorCore.shared
        let idle = core.snapshot()
        check(!idle.frozen && !idle.disconnected && !idle.clickHoldActive, "cursor guard is idle: nothing frozen, nothing held")
        guard core.isTrusted else {
            unchecked("this process is not trusted for Accessibility, so the event tap and media keys were not checked")
            note("the trust belongs to whatever launched this (the terminal, or the app once it is in the list)")
            return
        }
        ok("trusted for Accessibility")
        core.activate()
        core.flush()
        let installed = core.snapshot()
        check(installed.tapInstalled, "event tap installed", else: "event tap could not be created (\(installed.tapCreateFailures) failed attempts)")
        guard installed.tapInstalled else { return }
        check(!installed.tapEnabled, "the tap is off while nothing is frozen or held")
        // A scroll event that scrolls nothing is posted while the tap is on. It changes nothing on screen,
        // and it shows that events really reach the tap's callback and are handed on.
        let probe = core.probeTap(for: 0.25) {
            CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 0, wheel2: 0, wheel3: 0)?
                .post(tap: .cghidEventTap)
        }
        if let probe {
            check(probe.enabledWhileWanted, "the tap switches on when wanted", else: "the tap did not switch on")
            check(probe.eventsSeen >= 1, "an empty scroll event posted meanwhile reached the tap and was passed on (\(probe.eventsSeen) events seen in 0.25 s)",
                  else: "no event reached the tap while it was on")
            check(!probe.enabledAfter, "the tap switches off again", else: "the tap stayed on")
        } else {
            bad("the tap disappeared before it could be probed")
        }
        let end = core.snapshot()
        check(end.swallowedClicks == idle.swallowedClicks && end.swallowedMoves == idle.swallowedMoves, "nothing was swallowed during the probe")
    }

    // MARK: Opt-in checks

    private func checkMediaKey() {
        section("Media keys (--media)")
        let keys = LiveMediaKeys()
        let first = keys.send(.playPause)
        Thread.sleep(forTimeInterval: 0.5)
        let second = keys.send(.playPause)
        check(first && second, "play/pause posted twice, half a second apart (playback should have toggled and toggled back)",
              else: "play/pause could not be posted (first \(first), second \(second)); needs Accessibility")
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> Double {
        let dx = Double(a.x - b.x), dy = Double(a.y - b.y)
        return (dx * dx + dy * dy).squareRoot()
    }

    private func checkCursorFreeze() {
        section("Cursor freeze (--cursor)")
        let core = CursorCore.shared
        guard let anchor = core.currentPosition() else {
            bad("the cursor position could not be read")
            return
        }
        let before = core.snapshot()
        note(String(format: "cursor at %.1f, %.1f; freezing for 1 s: move a finger on the trackpad to test it", anchor.x, anchor.y))
        core.noteAnchor()
        core.flush()
        core.beginFreeze()
        var largestDrift = 0.0
        var largestAfterCorrection = 0.0
        let end = Date().addingTimeInterval(1)
        while Date() < end {
            if let position = core.currentPosition() { largestDrift = max(largestDrift, distance(position, anchor)) }
            core.holdFreeze()
            core.flush()
            if let position = core.currentPosition() { largestAfterCorrection = max(largestAfterCorrection, distance(position, anchor)) }
            usleep(8000)
        }
        let during = core.snapshot()
        core.endFreeze()
        core.flush()
        let after = core.snapshot()
        note(String(format: "largest drift between holds %.1f px, largest after a hold %.1f px, %d warps (%d because the cursor had moved), %d moves kept from apps",
                    largestDrift, largestAfterCorrection, during.warps - before.warps, during.corrections - before.corrections,
                    during.swallowedMoves - before.swallowedMoves))
        check(during.frozen, "the freeze held for the whole second", else: "the freeze ended on its own during the second")
        check(largestAfterCorrection <= 1.0, "the cursor stayed at the anchor", else: String(format: "the cursor was %.1f px off the anchor after a hold", largestAfterCorrection))
        check(!after.frozen && !after.armed && !after.disconnected, "endFreeze() let the cursor go", else: "still frozen after endFreeze()")
        check(!after.tapEnabled, "the tap is off again after the freeze")

        // The safety net: a caller that begins a freeze and then goes quiet.
        core.beginFreeze()
        Thread.sleep(forTimeInterval: 0.8)
        core.flush()
        let abandoned = core.snapshot()
        check(!abandoned.frozen && !abandoned.disconnected && abandoned.silenceReleases == after.silenceReleases + 1,
              "a freeze with no holdFreeze() calls was let go on its own within 0.8 s",
              else: "an abandoned freeze was still held after 0.8 s")
        core.endFreeze()
        core.flush()
        let final = core.snapshot()
        check(!final.frozen && !final.armed && !final.disconnected && !final.tapEnabled, "cursor guard is idle again")
        if let position = core.currentPosition() {
            note(String(format: "cursor now at %.1f, %.1f", position.x, position.y))
        }
    }
}

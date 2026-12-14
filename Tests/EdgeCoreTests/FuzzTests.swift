import Testing
@testable import EdgeCore

// Seeded fuzzing: random walks, random extra fingers, random lifts, random settings, bad timestamps and
// bad positions. The same seeds run every time, so a failure is reproducible.
//
// Besides the grammar in Contract.swift, the fuzzer checks rules that can be stated without re-implementing
// the recognizer: a sequence only opens for a lone finger whose previous frame had no fingers, nothing
// opens while blocked, a tap only completes on an empty frame, deltas are finite and add up to the travel.

private struct Contact {
    var id: Int32
    var x: Double
    var y: Double
    var vx: Double
    var vy: Double
    var jitter: Double
    /// Frames until it stops touching.
    var framesLeft: Int
    /// Frames it keeps being reported as not touching before it disappears.
    var lingerLeft: Int
    var touching = true
}

private func isClosing(_ event: GestureEvent) -> Bool {
    switch event {
    case .edgeTouchCancelled, .slideEnded, .cornerTouchCancelled: return true
    default: return false
    }
}

private struct Fuzzer {
    var rng: SplitMix64
    var recognizer: GestureRecognizer
    var grammar = GrammarChecker()
    var time: Double = 1000
    var contacts: [Contact] = []
    var lastSpawn: (x: Double, y: Double, style: Int)?

    // What the fuzzer knows independently of the recognizer.
    /// True from an interruption, or from a reset or settings change made while a finger was on the pad,
    /// until a frame with no fingers has been processed.
    var mustBeBlocked = false
    /// Fingers in the previous frame the recognizer was given, enabled or not.
    var previousFingers = 0
    /// Timestamp of that frame, when the recognizer still remembers it.
    var lastFedTime: Double?
    /// `settings` or `surface` was assigned directly and no call has delivered the closing events yet.
    var pendingDirectChange = false
    var slide: (referenceY: Double, sum: Double, travel: Double, sign: Double)?

    var frames = 0
    var failures: [String] = []

    init(seed: UInt64) {
        rng = SplitMix64(seed: seed)
        recognizer = GestureRecognizer(settings: allSingleCorners(), surface: testSurface)
    }

    // MARK: Random helpers

    mutating func unit() -> Double { Double.random(in: 0..<1, using: &rng) }
    mutating func chance(_ p: Double) -> Bool { unit() < p }
    mutating func uniform(_ low: Double, _ high: Double) -> Double { Double.random(in: low...high, using: &rng) }

    /// Messages are plain literals so that a passing check costs nothing; `feed` adds the frame's details
    /// to whatever failed.
    mutating func check(_ condition: Bool, _ message: String) {
        if !condition, failures.count < 10 { failures.append("frame \(frames): \(message)") }
    }

    mutating func randomNumber(sane: ClosedRange<Double>) -> Double {
        let roll = unit()
        if roll < 0.85 { return uniform(sane.lowerBound, sane.upperBound) }
        if roll < 0.93 { return uniform(-10, 100) }
        if roll < 0.95 { return 0 }
        if roll < 0.97 { return .nan }
        if roll < 0.985 { return .infinity }
        return -.infinity
    }

    mutating func randomSettings() -> Settings {
        var s = Settings()
        s.enabled = chance(0.9)
        s.leftEdge = chance(0.8) ? (chance(0.5) ? .brightness : .volume) : .none
        s.rightEdge = chance(0.8) ? (chance(0.5) ? .brightness : .volume) : .none
        for corner in Corner.allCases {
            let action: CornerAction = chance(0.8) ? [.playPause, .mute, .nextTrack, .previousTrack][Int(unit() * 4)] : .none
            s.setBinding(CornerBinding(action: action, tap: chance(0.5) ? .single : .double), for: corner)
        }
        s.edgeWidth = randomNumber(sane: 0.02...0.15)
        s.cornerSizeMM = randomNumber(sane: 6...25)
        s.travelForFullRange = randomNumber(sane: 0.3...2.0)
        s.invertDirection = chance(0.5)
        return s
    }

    mutating func randomSurface() -> SurfaceSize {
        let roll = unit()
        if roll < 0.4 { return testSurface }
        if roll < 0.7 { return realSurface }
        if roll < 0.8 { return .fallback }
        if roll < 0.9 { return SurfaceSize(widthMM: 40, heightMM: 30) } // corner squares can overlap here
        if roll < 0.95 { return SurfaceSize(widthMM: 0, heightMM: 80) }
        return SurfaceSize(widthMM: .nan, heightMM: -.infinity)
    }

    // MARK: Lifecycle calls

    mutating func noteClosed(by what: String, _ events: [GestureEvent]) {
        grammar.consume(events)
        let before = failures.count
        check(events.allSatisfy(isClosing), "a non-closing event was returned")
        check(!grammar.hasOpenSequence, "a sequence was left open")
        check(!recognizer.isSliding, "isSliding is still true")
        check(grammar.violations.isEmpty, "grammar violation")
        if failures.count > before {
            failures.append("  after \(what) returned \(events); violations: \(grammar.violations)")
        }
        mustBeBlocked = previousFingers > 0
        lastFedTime = nil
        pendingDirectChange = false
        slide = nil
    }

    mutating func lifecycleCall() {
        let roll = unit()
        if roll < 0.3 {
            let new = randomSettings()
            let events = recognizer.update(settings: new)
            noteClosed(by: "update(settings:)", events)
        } else if roll < 0.5 {
            let events = recognizer.reset()
            noteClosed(by: "reset()", events)
        } else if roll < 0.85 {
            let old = recognizer.settings
            recognizer.settings = chance(0.5) ? randomSettings() : old
            if recognizer.settings != old {
                pendingDirectChange = true
                mustBeBlocked = previousFingers > 0
                lastFedTime = nil
            }
        } else {
            let old = recognizer.surface
            recognizer.surface = randomSurface()
            if recognizer.surface != old {
                pendingDirectChange = true
                mustBeBlocked = previousFingers > 0
                lastFedTime = nil
            }
        }
        check(recognizer.isSliding == grammar.isSliding, "isSliding does not match the stream after a lifecycle call")
        check(recognizer.settings.clamped() == recognizer.settings
              || recognizer.settings != recognizer.settings, // settings holding NaN never equal themselves
              "settings are not stored clamped")
    }

    // MARK: Feeding one frame and checking it

    mutating func feed(_ touches: [TouchPoint], at timestamp: Double) {
        frames += 1
        let enabled = recognizer.settings.enabled
        let fingers = touches.filter { $0.isTouching }
        let usable = timestamp.isFinite && fingers.allSatisfy { $0.x.isFinite && $0.y.isFinite }
        let wasOpen = grammar.hasOpenSequence
        let wasSliding = grammar.isSliding
        var anomaly = false
        if let last = lastFedTime, timestamp.isFinite {
            anomaly = timestamp < last || timestamp - last > Tuning.maxFrameGap
        }
        let hadPendingChange = pendingDirectChange
        let failuresBefore = failures.count
        defer {
            if failures.count > failuresBefore {
                failures.append("  timestamp \(timestamp), last \(String(describing: lastFedTime)), touches \(touches)")
            }
        }
        check(!mustBeBlocked || !wasOpen || hadPendingChange, "a sequence is open while the recognizer must be blocked")

        let events = recognizer.process(TouchFrame(timestamp: timestamp, touches: touches))
        pendingDirectChange = false
        grammar.consume(events)
        check(grammar.violations.isEmpty, "grammar violation")
        check(recognizer.isSliding == grammar.isSliding, "isSliding does not match the stream")
        defer {
            if failures.count > failuresBefore {
                failures.append("  events \(events); violations \(grammar.violations); previous fingers \(previousFingers)")
            }
        }

        guard enabled else {
            check(events.allSatisfy(isClosing), "a disabled recognizer emitted a non-closing event")
            check(hadPendingChange || events.isEmpty, "a disabled recognizer emitted events")
            check(!grammar.hasOpenSequence, "a sequence is open while disabled")
            slide = nil
            previousFingers = fingers.count
            return
        }

        for event in events {
            switch event {
            case .edgeTouchBegan, .cornerTouchBegan:
                check(usable && fingers.count == 1, "a sequence opened on a frame without exactly one usable finger")
                check(!mustBeBlocked, "a sequence opened while blocked")
                check(previousFingers == 0 || (anomaly && wasOpen), "a sequence opened for a finger that did not just land")
            case .cornerTapped:
                check(usable && fingers.isEmpty, "a tap completed on a frame that still had fingers")
                check(previousFingers == 1 && !anomaly && !hadPendingChange, "a tap completed after an interruption")
            case .slideBegan:
                check(usable && fingers.count == 1 && previousFingers == 1 && !anomaly, "slideBegan not from one continuous finger")
            case .slideChanged(_, let delta):
                check(usable && fingers.count == 1 && previousFingers == 1 && !anomaly && wasSliding,
                      "slideChanged not from one continuous sliding finger")
                // Positions are pinned to 0...1, so no delta can exceed the full height over the smallest travel.
                check(delta.isFinite && abs(delta) <= 1 / 0.3 + 1e-9, "delta out of range")
            case .edgeTouchCancelled, .slideEnded, .cornerTouchCancelled:
                break
            }
        }

        // The deltas of a slide always add up to the travel from its reference, within the deadband.
        if events.contains(where: { if case .slideBegan = $0 { return true } else { return false } }), fingers.count == 1 {
            let travel = recognizer.settings.travelForFullRange
            slide = (min(max(fingers[0].y, 0), 1), 0, travel.isFinite ? travel : Settings().travelForFullRange,
                     recognizer.settings.invertDirection ? -1 : 1)
        } else if grammar.isSliding, var current = slide, fingers.count == 1, usable {
            current.sum += deltas(events).reduce(0, +)
            let y = min(max(fingers[0].y, 0), 1)
            check(abs(current.sum * current.travel * current.sign - (y - current.referenceY)) < Tuning.slideDeadband + 1e-9,
                  "the deltas of the slide do not add up to its travel")
            slide = current
        }
        if !grammar.isSliding { slide = nil }

        // Nothing stays open through an empty frame, a second finger, a frame that cannot be used,
        // or a settings change.
        if fingers.count != 1 || !usable || hadPendingChange {
            check(!grammar.hasOpenSequence, "a sequence is still open after a frame that must close everything")
        }

        if fingers.isEmpty {
            mustBeBlocked = false
        } else if fingers.count >= 2 || !usable {
            mustBeBlocked = true
        }
        lastFedTime = timestamp.isFinite ? timestamp : nil
        previousFingers = fingers.count
    }

    // MARK: Generating touches

    mutating func spawn() {
        var x: Double, y: Double, style: Int
        if let last = lastSpawn, chance(0.4) {
            // Come back to where the last touch landed: this is what makes double taps.
            (x, y, style) = (last.x + uniform(-0.004, 0.004), last.y + uniform(-0.004, 0.004), last.style)
        } else {
            let zone = unit()
            if zone < 0.3 {
                (x, y) = (uniform(0.96, 1), uniform(0.2, 0.8))
            } else if zone < 0.5 {
                (x, y) = (uniform(0, 0.04), uniform(0.2, 0.8))
            } else if zone < 0.8 {
                x = chance(0.5) ? uniform(0, 0.1) : uniform(0.9, 1)
                y = chance(0.5) ? uniform(0, 0.15) : uniform(0.85, 1)
            } else {
                (x, y) = (uniform(0, 1), uniform(0, 1))
            }
            style = Int(unit() * 10)
        }
        lastSpawn = (x, y, style)

        var contact = Contact(id: 0, x: x, y: y, vx: 0, vy: 0, jitter: 0.0002, framesLeft: 1, lingerLeft: 0)
        switch style {
        case 0...3: // a tap: still, usually short
            contact.framesLeft = chance(0.8) ? Int(uniform(1, 30)) : Int(uniform(30, 70))
        case 4...7: // a slide along the edge
            contact.vy = (chance(0.5) ? 1 : -1) * uniform(0.0008, 0.012)
            contact.vx = uniform(-0.001, 0.001)
            contact.framesLeft = Int(uniform(10, 200))
        case 8: // a swipe into the pad
            contact.vx = (x < 0.5 ? 1 : -1) * uniform(0.001, 0.01)
            contact.vy = uniform(-0.003, 0.003)
            contact.framesLeft = Int(uniform(5, 80))
        default: // wandering
            contact.vx = uniform(-0.01, 0.01)
            contact.vy = uniform(-0.01, 0.01)
            contact.jitter = 0.002
            contact.framesLeft = Int(uniform(5, 150))
        }
        contact.lingerLeft = chance(0.5) ? 0 : Int(uniform(1, 4))

        // Ids come from a small pool so they are reused all the time, and now and then duplicated.
        let used = Set(contacts.map(\.id))
        let free = (0..<5).map(Int32.init).filter { !used.contains($0) }
        contact.id = (chance(0.9) && !free.isEmpty) ? free[Int(unit() * Double(free.count))] : Int32(unit() * 5)
        contacts.append(contact)
    }

    mutating func evolve() {
        var kept: [Contact] = []
        for var contact in contacts {
            if contact.touching {
                contact.x += contact.vx + uniform(-1, 1) * contact.jitter
                contact.y += contact.vy + uniform(-1, 1) * contact.jitter
                if chance(0.01) { contact.vy = -contact.vy }
                contact.framesLeft -= 1
                if contact.framesLeft <= 0 {
                    if contact.lingerLeft <= 0 { continue } // gone without a single non-touching frame
                    contact.touching = false
                }
            } else {
                contact.lingerLeft -= 1
                if contact.lingerLeft <= 0 {
                    // Now and then a re-touch: the same contact presses down again after hovering.
                    guard chance(0.1) else { continue }
                    contact.touching = true
                    contact.framesLeft = Int(uniform(2, 40))
                    contact.lingerLeft = Int(uniform(0, 3))
                }
            }
            kept.append(contact)
        }
        contacts = kept
    }

    mutating func feedContacts() {
        var touches = contacts.map { TouchPoint(id: $0.id, x: $0.x, y: $0.y, isTouching: $0.touching, size: 0.44) }
        // Now and then one reported position is garbage for a single frame.
        if !touches.isEmpty, chance(0.0015) {
            let index = Int(unit() * Double(touches.count))
            let garbage: [Double] = [.nan, .infinity, -.infinity, 1e300, -5, 7]
            let value = garbage[Int(unit() * Double(garbage.count))]
            if chance(0.5) { touches[index].x = value } else { touches[index].y = value }
        }
        touches.shuffle(using: &rng)

        // Mostly the hardware's 8 ms, sometimes a stall, a jump, a step back in time or no time at all.
        let roll = unit()
        if roll < 0.975 {
            time += frameInterval
        } else if roll < 0.985 {
            time += uniform(0, 0.3)
        } else if roll < 0.991 {
            time += uniform(0.9, 1.6)
        } else if roll < 0.994 {
            time -= uniform(0, 2)
        } else if roll < 0.997 {
            // the same timestamp again
        } else {
            feed(touches, at: [Double.nan, .infinity, -.infinity][Int(unit() * 3)])
            return
        }
        feed(touches, at: time)
    }

    mutating func step() {
        if chance(0.0015) { lifecycleCall() }

        if contacts.isEmpty {
            // The real pad stops sending frames once it is empty; it usually sends one empty frame first.
            if chance(0.3) {
                time += frameInterval
                feed([], at: time)
                return
            }
            time += chance(0.6) ? uniform(0, 0.45) : uniform(0.45, 3)
            spawn()
            if chance(0.03) { spawn() } // two fingers landing together
            feedContacts()
            return
        }
        evolve()
        if chance(0.004) { spawn() }
        feedContacts()
    }
}

@Suite struct FuzzTests {
    static let framesPerSeed = 150_000

    @Test(arguments: [0x01, 0x02, 0x03, 0x5EED, 0xBADC0DE, 0xFACADE, 0xC0FFEE, 0xDEADBEEF] as [UInt64])
    func randomFramesAlwaysObeyTheGrammar(seed: UInt64) {
        var fuzzer = Fuzzer(seed: seed)
        while fuzzer.frames < Self.framesPerSeed, fuzzer.failures.isEmpty {
            fuzzer.step()
        }
        #expect(fuzzer.failures.isEmpty, "seed \(seed): \(fuzzer.failures.joined(separator: "\n"))")
        #expect(fuzzer.frames >= Self.framesPerSeed)

        // Whatever was going on, lifting everything closes it.
        if !fuzzer.recognizer.settings.enabled {
            let events = fuzzer.recognizer.update(settings: Settings())
            fuzzer.noteClosed(by: "update(settings:)", events)
        }
        fuzzer.time += frameInterval
        fuzzer.feed([], at: fuzzer.time)
        #expect(!fuzzer.grammar.hasOpenSequence)
        #expect(!fuzzer.recognizer.isSliding)
        #expect(fuzzer.failures.isEmpty, "seed \(seed): \(fuzzer.failures.joined(separator: "\n"))")

        // The run must actually have exercised every kind of event, or the checks above prove nothing.
        let counts = fuzzer.grammar.counts
        for name in ["edgeTouchBegan", "edgeTouchCancelled", "slideBegan", "slideChanged", "slideEnded",
                     "cornerTouchBegan", "cornerTouchCancelled", "cornerTapped"] {
            #expect(counts[name, default: 0] >= 50, "seed \(seed) produced only \(counts[name, default: 0]) \(name) events")
        }
    }
}

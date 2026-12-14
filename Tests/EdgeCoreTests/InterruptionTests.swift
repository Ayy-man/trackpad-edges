import Testing
@testable import EdgeCore

// Rules 1 and 2: disabled, lone fingers only, and the blocked state after an interruption.

/// Asserts that the recognizer is blocked: with `fingers` still down, nothing a lone finger does in an
/// armed strip or corner produces an event, until everything lifts.
private func expectBlocked(_ sim: inout Sim, remaining id: Int32, at start: (x: Double, y: Double),
                           sourceLocation: SourceLocation = #_sourceLocation) {
    // A vertical run down the right strip, a rest in the top right corner, a run across the pad.
    var events = sim.glide(from: start, to: (0.98, 0.5), id: id, frames: 5)
    events += sim.glide(from: (0.98, 0.5), to: (0.98, 0.2), id: id, frames: 20)
    events += sim.glide(from: (0.98, 0.2), to: (0.98, 0.95), id: id, frames: 20)
    events += sim.hold(0.98, 0.95, id: id, seconds: 0.05)
    events += sim.glide(from: (0.98, 0.95), to: (0.02, 0.5), id: id, frames: 20)
    events += sim.lift()
    #expect(events == [], sourceLocation: sourceLocation)
    #expect(!sim.recognizer.isSliding, sourceLocation: sourceLocation)
    // After a frame with no fingers a new lone finger works again.
    #expect(sim.touch(0.98, 0.5, id: id) == [.edgeTouchBegan(.right)], sourceLocation: sourceLocation)
    #expect(sim.lift() == [.edgeTouchCancelled(.right)], sourceLocation: sourceLocation)
}

@Suite struct DisabledTests {
    @Test func disabledProducesNothing() {
        var settings = allSingleCorners()
        settings.enabled = false
        var sim = Sim(settings)
        var events: [GestureEvent] = []
        // A slide on each edge and a tap in each corner.
        for x in [0.02, 0.98] {
            events += sim.touch(x, 0.5)
            events += sim.glide(from: (x, 0.5), to: (x, 0.8), frames: 20)
            events += sim.lift()
        }
        for corner in Corner.allCases {
            let p = cornerInStrip(corner)
            events += sim.tap(p.x, p.y)
        }
        #expect(events == [])
        #expect(!sim.recognizer.isSliding)
    }

    @Test func disablingMidSlideEndsItAndThenProducesNothing() {
        var sim = Sim()
        let start = sim.beginSlide(.right)
        var off = Settings()
        off.enabled = false
        #expect(sim.update(off) == [.slideEnded(.right)])
        #expect(!sim.recognizer.isSliding)
        #expect(sim.glide(from: (0.98, start), to: (0.98, 0.9), frames: 20) == [])
        #expect(sim.lift() == [])
        #expect(sim.tap(0.98, 0.5) == [])
    }

    @Test func nothingIsTrackedWhileDisabled() {
        // A finger that landed while disabled must not start anything when the app is enabled under it.
        var off = Settings()
        off.enabled = false
        var sim = Sim(off)
        #expect(sim.touch(0.98, 0.5) == [])
        #expect(sim.update(Settings()) == [])
        #expect(sim.glide(from: (0.98, 0.5), to: (0.98, 0.8), frames: 20) == [])
        #expect(sim.lift() == [])
        // The next touch is a real landing.
        #expect(sim.touch(0.98, 0.5) == [.edgeTouchBegan(.right)])
    }

    @Test func aFirstTapFromBeforeDisablingIsForgotten() {
        var sim = Sim()
        let p = cornerOnly(.topLeft)
        #expect(sim.tap(p.x, p.y) == [])
        var off = Settings()
        off.enabled = false
        #expect(sim.update(off) == [])
        #expect(sim.update(Settings()) == [])
        #expect(sim.lift() == []) // the frame with no fingers that unblocks
        #expect(sim.tap(p.x, p.y, after: 0.05) == [])
    }
}

@Suite struct UnarmedTests {
    @Test func withNoActionsNothingEverHappens() {
        var settings = Settings()
        settings.leftEdge = .none
        settings.rightEdge = .none
        for corner in Corner.allCases { settings.setBinding(CornerBinding(action: .none, tap: .single), for: corner) }
        var sim = Sim(settings)
        var events: [GestureEvent] = []
        for x in [0.02, 0.98] {
            events += sim.touch(x, 0.5)
            events += sim.glide(from: (x, 0.5), to: (x, 0.8), frames: 20)
            events += sim.lift()
        }
        for corner in Corner.allCases {
            let p = cornerInStrip(corner)
            events += sim.tap(p.x, p.y)
            events += sim.tap(p.x, p.y, after: 0.1)
        }
        #expect(events == [])
    }

    @Test func landingInAnUnarmedZoneBlocksUntilLift() {
        var settings = Settings()
        settings.leftEdge = .none
        var sim = Sim(settings)
        // Lands in the unarmed left strip, then travels to the armed right strip and slides there.
        #expect(sim.touch(0.02, 0.5) == [])
        expectBlocked(&sim, remaining: 1, at: (0.02, 0.5))
    }

    @Test func landingInTheMiddleBlocksUntilLift() {
        var sim = Sim()
        #expect(sim.touch(0.5, 0.5) == [])
        expectBlocked(&sim, remaining: 1, at: (0.5, 0.5))
    }
}

@Suite struct TwoFingerTests {
    @Test func twoFingersLandingTogetherStartNothing() {
        var sim = Sim()
        let corner = cornerInStrip(.topRight)
        #expect(sim.frame([finger(0.02, 0.5, id: 1), finger(corner.x, corner.y, id: 2)]) == [])
        // One lifts; the one left behind is not a lone landing.
        #expect(sim.frame([finger(corner.x, corner.y, id: 2)]) == [])
        expectBlocked(&sim, remaining: 2, at: corner)
    }

    @Test func aFingerJoiningAnotherThatIsAlreadyDownStartsNothing() {
        var sim = Sim()
        #expect(sim.touch(0.5, 0.5, id: 1) == [])
        #expect(sim.frame([finger(0.5, 0.5, id: 1), finger(0.98, 0.5, id: 2)]) == [])
        // The first one lifts, the newcomer stays in the strip and tries to slide.
        #expect(sim.frame([finger(0.98, 0.5, id: 2)]) == [])
        expectBlocked(&sim, remaining: 2, at: (0.98, 0.5))
    }

    @Test func aSecondFingerCancelsAnEdgeCandidate() {
        var sim = Sim()
        #expect(sim.touch(0.98, 0.5) == [.edgeTouchBegan(.right)])
        #expect(sim.frame([finger(0.98, 0.5), finger(0.3, 0.3, id: 2)]) == [.edgeTouchCancelled(.right)])
        #expect(sim.frame([finger(0.98, 0.5), finger(0.3, 0.3, id: 2)]) == [])
        // The second finger goes; the first is still down but can no longer slide.
        #expect(sim.touch(0.98, 0.5) == [])
        expectBlocked(&sim, remaining: 1, at: (0.98, 0.5))
    }

    @Test func aSecondFingerEndsASlide() {
        var sim = Sim()
        let start = sim.beginSlide(.right)
        #expect(sim.touch(0.98, start + 0.04).count == 1)
        // Movement on the frame the second finger lands is not reported.
        #expect(sim.frame([finger(0.98, start + 0.1), finger(0.3, 0.3, id: 2)]) == [.slideEnded(.right)])
        #expect(!sim.recognizer.isSliding)
        #expect(sim.frame([finger(0.98, start + 0.2), finger(0.3, 0.3, id: 2)]) == [])
        #expect(sim.touch(0.98, start + 0.3) == [])
        expectBlocked(&sim, remaining: 1, at: (0.98, start + 0.3))
    }

    @Test func aSecondFingerCancelsACornerTap() {
        var sim = Sim()
        let p = cornerOnly(.topRight)
        #expect(sim.touch(p.x, p.y) == [.cornerTouchBegan(.topRight)])
        #expect(sim.frame([finger(p.x, p.y), finger(0.3, 0.3, id: 2)]) == [.cornerTouchCancelled(.topRight)])
        // Lifting quickly afterwards is not a tap.
        #expect(sim.lift() == [])
    }

    @Test func aSecondFingerInTheSameZoneStillInterrupts() {
        var sim = Sim()
        #expect(sim.touch(0.98, 0.5) == [.edgeTouchBegan(.right)])
        #expect(sim.frame([finger(0.98, 0.5), finger(0.98, 0.6, id: 2)]) == [.edgeTouchCancelled(.right)])
        #expect(sim.frame([finger(0.98, 0.6, id: 2)]) == [])
        expectBlocked(&sim, remaining: 2, at: (0.98, 0.6))
    }

    @Test func aHoveringContactThatPressesDownInterrupts() {
        var sim = Sim()
        let start = sim.beginSlide(.right)
        #expect(sim.frame([finger(0.98, start), hover(0.3, 0.3, id: 2)]) == [])
        #expect(sim.recognizer.isSliding)
        #expect(sim.frame([finger(0.98, start), finger(0.3, 0.3, id: 2)]) == [.slideEnded(.right)])
    }

    @Test func handingOverToAnotherFingerOnOneFrameIsAnInterruption() {
        // The tracked finger is gone and a different one is down on the same frame. Which came first
        // cannot be known, so it is not a tap and the newcomer starts nothing.
        var sim = Sim()
        let p = cornerInStrip(.topRight)
        #expect(sim.touch(p.x, p.y, id: 1) == [.edgeTouchBegan(.right), .cornerTouchBegan(.topRight)])
        #expect(sim.frame([finger(0.98, 0.5, id: 2)]) == [.cornerTouchCancelled(.topRight), .edgeTouchCancelled(.right)])
        expectBlocked(&sim, remaining: 2, at: (0.98, 0.5))
    }

    @Test func handingOverMidSlideEndsTheSlideAndBlocks() {
        var sim = Sim()
        let start = sim.beginSlide(.right, id: 1)
        #expect(sim.frame([finger(0.98, start + 0.1, id: 2)]) == [.slideEnded(.right)])
        expectBlocked(&sim, remaining: 2, at: (0.98, start + 0.1))
    }

    @Test func aHandOverDuringASilentFirstTapDoesNotCountAsAFirstTap() {
        var sim = Sim()
        let p = cornerOnly(.topLeft)
        #expect(sim.touch(p.x, p.y, id: 1) == [])
        #expect(sim.frame([finger(p.x, p.y, id: 2)]) == [])
        #expect(sim.lift() == [])
        #expect(sim.tap(p.x, p.y, after: 0.05) == [])
    }

    @Test func blockedLastsWhileFingersSwapWithoutThePadEverClearing() {
        var sim = Sim()
        #expect(sim.frame([finger(0.4, 0.5, id: 1), finger(0.6, 0.5, id: 2)]) == [])
        // Each frame one finger leaves as another arrives in an armed zone: never zero, never unblocked.
        let corner = cornerInStrip(.topRight)
        #expect(sim.frame([finger(0.6, 0.5, id: 2)]) == [])
        #expect(sim.frame([finger(0.98, 0.5, id: 3)]) == [])
        #expect(sim.frame([finger(corner.x, corner.y, id: 4)]) == [])
        #expect(sim.frame([finger(0.02, 0.5, id: 5), finger(0.5, 0.5, id: 6)]) == [])
        #expect(sim.frame([finger(0.02, 0.5, id: 5)]) == [])
        expectBlocked(&sim, remaining: 5, at: (0.02, 0.5))
    }

    @Test func hoveringContactsDoNotKeepTheBlockAlive() {
        // A frame whose only contacts are not touching is a frame with zero fingers.
        var sim = Sim()
        #expect(sim.frame([finger(0.4, 0.5, id: 1), finger(0.6, 0.5, id: 2)]) == [])
        #expect(sim.frame([hover(0.4, 0.5, id: 1), hover(0.6, 0.5, id: 2)]) == [])
        #expect(sim.frame([hover(0.4, 0.5, id: 1), finger(0.98, 0.5, id: 3)]) == [.edgeTouchBegan(.right)])
    }

    @Test func threeFingersBehaveLikeTwo() {
        var sim = Sim()
        let start = sim.beginSlide(.left)
        #expect(sim.frame([finger(0.02, start), finger(0.4, 0.4, id: 2), finger(0.6, 0.4, id: 3)]) == [.slideEnded(.left)])
        #expect(sim.frame([finger(0.02, start), finger(0.4, 0.4, id: 2)]) == [])
        #expect(sim.touch(0.02, start) == [])
        expectBlocked(&sim, remaining: 1, at: (0.02, start))
    }

    @Test func twoContactsSharingAnIdCountAsTwoFingers() {
        var sim = Sim()
        sim.beginSlide(.right)
        #expect(sim.frame([finger(0.98, 0.6), finger(0.5, 0.5)]) == [.slideEnded(.right)])
    }
}

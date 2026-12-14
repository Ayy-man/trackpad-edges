import Testing
@testable import EdgeCore

// Rules 10, 11 and 12: odd input, reset() and update(settings:).

/// Asserts that the finger at `position` can do nothing until it lifts, and that a fresh touch then works.
private func expectBlockedUntilLift(_ sim: inout Sim, at position: (x: Double, y: Double),
                                    sourceLocation: SourceLocation = #_sourceLocation) {
    var events = sim.glide(from: position, to: (0.98, 0.5), frames: 5)
    events += sim.glide(from: (0.98, 0.5), to: (0.98, 0.2), frames: 20)
    events += sim.glide(from: (0.98, 0.2), to: (0.98, 0.95), frames: 20)
    events += sim.lift()
    #expect(events == [], sourceLocation: sourceLocation)
    #expect(!sim.recognizer.isSliding, sourceLocation: sourceLocation)
    #expect(sim.touch(0.98, 0.5) == [.edgeTouchBegan(.right)], sourceLocation: sourceLocation)
    #expect(sim.lift() == [.edgeTouchCancelled(.right)], sourceLocation: sourceLocation)
}

@Suite struct ResetTests {
    @Test func resetWithNothingOpenReturnsNothing() {
        var sim = Sim()
        #expect(sim.reset() == [])
        sim.touch(0.5, 0.5)
        #expect(sim.reset() == [])
    }

    @Test func resetCancelsAnEdgeCandidate() {
        var sim = Sim()
        sim.touch(0.98, 0.5)
        #expect(sim.reset() == [.edgeTouchCancelled(.right)])
        #expect(sim.reset() == [])
        expectBlockedUntilLift(&sim, at: (0.98, 0.5))
    }

    @Test func resetEndsASlide() {
        var sim = Sim()
        let start = sim.beginSlide(.left)
        #expect(sim.recognizer.isSliding)
        #expect(sim.reset() == [.slideEnded(.left)])
        #expect(!sim.recognizer.isSliding)
        #expect(sim.reset() == [])
        expectBlockedUntilLift(&sim, at: (0.02, start))
    }

    @Test func resetCancelsACornerTap() {
        var sim = Sim()
        let p = cornerOnly(.topRight)
        sim.touch(p.x, p.y)
        #expect(sim.reset() == [.cornerTouchCancelled(.topRight)])
        // Lifting quickly afterwards is not a tap.
        #expect(sim.lift() == [])
    }

    @Test func resetWithBothOpenCancelsTheCornerThenTheEdge() {
        var sim = Sim()
        let p = cornerInStrip(.topRight)
        sim.touch(p.x, p.y)
        #expect(sim.reset() == [.cornerTouchCancelled(.topRight), .edgeTouchCancelled(.right)])
        #expect(sim.lift() == [])
    }

    @Test func resetForgetsASilentFirstTap() {
        var sim = Sim()
        let p = cornerOnly(.topLeft)
        #expect(sim.tap(p.x, p.y) == [])
        #expect(sim.reset() == [])
        #expect(sim.lift() == [])
        #expect(sim.tap(p.x, p.y, after: 0.05) == [])

        // Also when the reset comes while the first tap's finger is still down.
        sim = Sim()
        #expect(sim.touch(p.x, p.y) == [])
        #expect(sim.reset() == [])
        #expect(sim.lift() == [])
        #expect(sim.tap(p.x, p.y, after: 0.05) == [])
    }

    @Test func aResetOnAnEmptyPadLeavesTheRecognizerReady() {
        // The pad sends no frames while empty, so blocking here would swallow the first touch after
        // launch, wake or a settings change.
        var sim = Sim()
        #expect(sim.reset() == [])
        #expect(sim.touch(0.98, 0.5) == [.edgeTouchBegan(.right)])
        #expect(sim.lift() == [.edgeTouchCancelled(.right)])
    }

    @Test func aResetAfterTheFingerLiftedLeavesTheRecognizerReady() {
        var sim = Sim()
        _ = sim.touch(0.98, 0.5)
        _ = sim.lift()
        #expect(sim.reset() == [])
        #expect(sim.touch(0.98, 0.5) == [.edgeTouchBegan(.right)])
    }

    @Test func aResetUnderAFingerBlocksUntilItLifts() {
        var sim = Sim()
        #expect(sim.touch(0.98, 0.5) == [.edgeTouchBegan(.right)])
        #expect(sim.reset() == [.edgeTouchCancelled(.right)])
        expectBlockedUntilLift(&sim, at: (0.98, 0.5))
    }

    @Test func enablingUnderAFingerThatLiftedWhileDisabledIsReady() {
        var off = Settings()
        off.enabled = false
        var sim = Sim(off)
        #expect(sim.touch(0.98, 0.5) == [])
        #expect(sim.lift() == [])
        #expect(sim.update(Settings()) == [])
        #expect(sim.touch(0.98, 0.5) == [.edgeTouchBegan(.right)])
    }

    @Test func aResetWhileBlockedStaysBlocked() {
        var sim = Sim()
        sim.frame([finger(0.4, 0.5, id: 1), finger(0.98, 0.5, id: 2)])
        #expect(sim.reset() == [])
        #expect(sim.frame([finger(0.98, 0.5, id: 2)]) == [])
        #expect(sim.glide(from: (0.98, 0.5), to: (0.98, 0.8), id: 2, frames: 10) == [])
    }
}

@Suite struct UpdateSettingsTests {
    @Test func updateMidSlideEndsItAndBlocks() {
        var sim = Sim()
        let start = sim.beginSlide(.right)
        var changed = Settings()
        changed.travelForFullRange = 0.4
        #expect(sim.update(changed) == [.slideEnded(.right)])
        #expect(!sim.recognizer.isSliding)
        #expect(sim.recognizer.settings == changed)
        expectBlockedUntilLift(&sim, at: (0.98, start))
        // The new setting is in force for the next slide.
        let next = sim.beginSlide(.right)
        #expect(isClose(delta(sim.touch(0.98, next + 0.04)), 0.1))
    }

    @Test func updateWithTheSameSettingsStillClosesAndBlocks() {
        var sim = Sim()
        let p = cornerInStrip(.topRight)
        sim.touch(p.x, p.y)
        #expect(sim.update(Settings()) == [.cornerTouchCancelled(.topRight), .edgeTouchCancelled(.right)])
        expectBlockedUntilLift(&sim, at: p)
    }

    @Test func updateMidCandidateCancelsIt() {
        var sim = Sim()
        sim.touch(0.02, 0.5)
        var changed = Settings()
        changed.leftEdge = .volume
        #expect(sim.update(changed) == [.edgeTouchCancelled(.left)])
    }

    @Test func updateClampsNumbers() {
        var sim = Sim()
        var wild = Settings()
        wild.edgeWidth = 0.9
        wild.cornerSizeMM = 500
        wild.travelForFullRange = 0
        #expect(sim.update(wild) == [])
        #expect(sim.recognizer.settings.edgeWidth == 0.15)
        #expect(sim.recognizer.settings.cornerSizeMM == 25)
        #expect(sim.recognizer.settings.travelForFullRange == 0.3)
        #expect(GestureRecognizer(settings: wild).settings == wild.clamped())
    }

    @Test func newlyArmedZonesWorkAfterTheNextLift() {
        var settings = Settings()
        settings.leftEdge = .none
        var sim = Sim(settings)
        #expect(sim.tap(0.02, 0.5) == [])
        settings.leftEdge = .brightness
        #expect(sim.update(settings) == [])
        #expect(sim.lift() == [])
        #expect(sim.touch(0.02, 0.5) == [.edgeTouchBegan(.left)])
    }

    // Assigning the public properties directly, without update(settings:), must be just as safe.

    @Test func assigningSettingsDirectlyMidSlideEndsItOnTheNextFrame() {
        var sim = Sim()
        let start = sim.beginSlide(.right)
        sim.recognizer.settings.invertDirection = true
        // The slideEnded has not been delivered yet, so the stream and isSliding still agree.
        #expect(sim.recognizer.isSliding)
        #expect(sim.touch(0.98, start + 0.1) == [.slideEnded(.right)])
        #expect(!sim.recognizer.isSliding)
        expectBlockedUntilLift(&sim, at: (0.98, start + 0.1))
    }

    @Test func disablingDirectlyMidSlideStillEndsTheSlide() {
        var sim = Sim()
        let start = sim.beginSlide(.right)
        sim.recognizer.settings.enabled = false
        #expect(sim.touch(0.98, start + 0.1) == [.slideEnded(.right)])
        #expect(sim.touch(0.98, start + 0.2) == [])
        #expect(sim.lift() == [])
        #expect(sim.tap(0.98, 0.5) == [])
    }

    @Test func assigningSettingsDirectlyThenResetReturnsTheClosingEventsOnce() {
        var sim = Sim()
        let p = cornerOnly(.topRight)
        sim.touch(p.x, p.y)
        sim.recognizer.settings.cornerSizeMM = 20
        #expect(sim.reset() == [.cornerTouchCancelled(.topRight)])
        #expect(sim.touch(p.x, p.y) == [])
    }

    @Test func assigningTheSameSettingsDirectlyChangesNothing() {
        var sim = Sim()
        let start = sim.beginSlide(.right)
        sim.recognizer.settings = Settings()
        sim.recognizer.surface = testSurface
        #expect(sim.touch(0.98, start + 0.04).count == 1)
        #expect(sim.recognizer.isSliding)
    }

    @Test func assigningSettingsDirectlyClamps() {
        var sim = Sim()
        sim.recognizer.settings.travelForFullRange = 0
        sim.recognizer.settings.edgeWidth = 7
        #expect(sim.recognizer.settings.travelForFullRange == 0.3)
        #expect(sim.recognizer.settings.edgeWidth == 0.15)
    }

    @Test func changingTheSurfaceMidGestureClosesIt() {
        var sim = Sim()
        sim.touch(0.98, 0.5)
        sim.recognizer.surface = realSurface
        #expect(sim.touch(0.98, 0.5) == [.edgeTouchCancelled(.right)])
        expectBlockedUntilLift(&sim, at: (0.98, 0.5))
    }

    @Test func numbersThatAreNotNumbersFallBackToTheDefaults() {
        // clamped() lets NaN through. The recognizer must still never produce a NaN delta.
        var broken = Settings()
        broken.travelForFullRange = .nan
        broken.edgeWidth = .nan
        broken.cornerSizeMM = .nan
        var sim = Sim(broken, surface: SurfaceSize(widthMM: 0, heightMM: .nan))
        #expect(sim.touch(0.98, 0.5) == [.edgeTouchBegan(.right)])
        // The fallback surface is 74 mm tall: 4 mm is 0.054 of the height.
        #expect(sim.touch(0.98, 0.56) == [.slideBegan(.right)])
        let events = sim.touch(0.98, 0.64)
        #expect(isClose(delta(events), 0.1)) // default travel 0.8
        #expect(sim.lift() == [.slideEnded(.right)])
        // The corner squares fall back to 14 mm on the fallback surface.
        var p = point(in: .topRight, fromSideMM: 13.5, fromEndMM: 13.5, on: .fallback)
        #expect(sim.tap(p.x, p.y) == [.cornerTouchBegan(.topRight), .cornerTapped(.topRight, action: .mute)])
        p = point(in: .topRight, fromSideMM: 14.5, fromEndMM: 7, on: .fallback)
        #expect(sim.tap(p.x, p.y) == [])
        // And the strips to 0.05 of the width.
        #expect(sim.tap(0.94, 0.5) == [])
    }
}

@Suite struct OddInputTests {
    @Test func pathIdsCanBeReused() {
        var sim = Sim()
        for _ in 0..<3 {
            #expect(sim.touch(0.98, 0.5, id: 5) == [.edgeTouchBegan(.right)])
            #expect(sim.touch(0.98, 0.5 + mmY(4), id: 5) == [.slideBegan(.right)])
            #expect(sim.lift() == [.slideEnded(.right)])
        }
        let p = cornerOnly(.topRight)
        for _ in 0..<3 {
            #expect(sim.tap(p.x, p.y, id: 5) == [.cornerTouchBegan(.topRight), .cornerTapped(.topRight, action: .mute)])
        }
    }

    @Test func aReTouchIsANewLanding() {
        var sim = Sim()
        let start = sim.beginSlide(.right)
        // Same contact, same id: not touching for one frame, then touching again.
        #expect(sim.frame([hover(0.98, start + 0.05)]) == [.slideEnded(.right)])
        #expect(sim.touch(0.98, start + 0.1) == [.edgeTouchBegan(.right)])
        #expect(!sim.recognizer.isSliding)
        // It needs its own 3 mm before it slides again, measured from the new landing.
        #expect(sim.touch(0.98, start + 0.1 + mmY(2.9)) == [])
        #expect(sim.touch(0.98, start + 0.1 + mmY(3.1)) == [.slideBegan(.right)])
    }

    @Test func aReTouchOutsideEveryZoneStartsNothing() {
        var sim = Sim()
        let start = sim.beginSlide(.right)
        sim.glide(from: (0.98, start), to: (0.85, start), frames: 10)
        #expect(sim.frame([hover(0.85, start)]) == [.slideEnded(.right)])
        #expect(sim.touch(0.85, start) == [])
        #expect(sim.glide(from: (0.85, start), to: (0.85, 0.9), frames: 10) == [])
    }

    // Timestamps going backwards.

    @Test func timeGoingBackwardsMidSlideEndsItAndStartsFresh() {
        var sim = Sim()
        let start = sim.beginSlide(.right)
        // The finger is still in the strip, so as a fresh start it is a new landing there.
        #expect(sim.frame(at: sim.time - 0.5, [finger(0.98, start + 0.1)]) == [.slideEnded(.right), .edgeTouchBegan(.right)])
        #expect(!sim.recognizer.isSliding)
        #expect(sim.touch(0.98, start + 0.1 + mmY(3.1)) == [.slideBegan(.right)])
    }

    @Test func timeGoingBackwardsMidSlideOutsideTheStripJustEndsIt() {
        var sim = Sim()
        let start = sim.beginSlide(.right)
        sim.glide(from: (0.98, start), to: (0.85, start), frames: 10)
        #expect(sim.frame(at: sim.time - 0.5, [finger(0.85, start)]) == [.slideEnded(.right)])
        expectBlockedUntilLift(&sim, at: (0.85, start))
    }

    @Test func timeGoingBackwardsOnALiftIsNotATap() {
        var sim = Sim()
        let p = cornerInStrip(.topRight)
        sim.touch(p.x, p.y)
        #expect(sim.frame(at: sim.time - 0.5, []) == [.cornerTouchCancelled(.topRight), .edgeTouchCancelled(.right)])
    }

    @Test func timeGoingBackwardsMidCandidateCancelsAndStartsFresh() {
        var sim = Sim()
        let p = cornerInStrip(.topRight)
        sim.touch(p.x, p.y)
        #expect(sim.frame(at: sim.time - 2, [finger(p.x, p.y)]) == [
            .cornerTouchCancelled(.topRight), .edgeTouchCancelled(.right),
            .edgeTouchBegan(.right), .cornerTouchBegan(.topRight),
        ])
        #expect(sim.lift() == [.edgeTouchCancelled(.right), .cornerTapped(.topRight, action: .mute)])
    }

    @Test func timeGoingBackwardsWhileBlockedStaysBlocked() {
        var sim = Sim()
        sim.frame([finger(0.4, 0.5, id: 1), finger(0.98, 0.5, id: 2)])
        #expect(sim.frame(at: sim.time - 0.5, [finger(0.98, 0.5, id: 2)]) == [])
        #expect(sim.glide(from: (0.98, 0.5), to: (0.98, 0.8), id: 2, frames: 10) == [])
        #expect(sim.lift() == [])
        #expect(sim.touch(0.98, 0.5) == [.edgeTouchBegan(.right)])
    }

    @Test func timeGoingBackwardsForgetsAFirstTap() {
        var sim = Sim()
        let p = cornerOnly(.topLeft)
        #expect(sim.tap(p.x, p.y) == [])
        // The second landing carries an earlier timestamp than the first tap's lift.
        #expect(sim.frame(at: sim.time - 0.05, [finger(p.x, p.y)]) == [])
        #expect(sim.lift() == [])
        // That landing counted as a new first tap.
        #expect(sim.tap(p.x, p.y, after: 0.1) == [.cornerTouchBegan(.topLeft), .cornerTapped(.topLeft, action: .playPause)])
    }

    @Test func timeGoingBackwardsOnAnEmptyFrameForgetsAFirstTap() {
        var sim = Sim()
        let p = cornerOnly(.topLeft)
        #expect(sim.tap(p.x, p.y) == [])
        let lifted = sim.time
        #expect(sim.frame(at: lifted - 0.1, []) == [])
        // Later than the first tap's lift and well inside the gap, but the clock was not trustworthy.
        #expect(sim.frame(at: lifted + 0.1, [finger(p.x, p.y)]) == [])
    }

    @Test func timeGoingBackwardsDuringASilentFirstTapSpoilsIt() {
        var sim = Sim()
        let p = cornerOnly(.topLeft)
        #expect(sim.touch(p.x, p.y) == [])
        #expect(sim.frame(at: sim.time - 0.05, [finger(p.x, p.y)]) == [])
        #expect(sim.lift() == [])
        #expect(sim.tap(p.x, p.y, after: 0.1) == [])
    }

    @Test func equalTimestampsAreNotBackwards() {
        var sim = Sim()
        let start = sim.beginSlide(.right)
        let events = sim.frame(at: sim.time, [finger(0.98, start + 0.04)])
        #expect(isClose(delta(events), 0.05))
        #expect(sim.recognizer.isSliding)
    }

    // Timestamps jumping forwards.

    @Test func aGapOverOneSecondMidSlideEndsItAndStartsFresh() {
        var sim = Sim()
        let start = sim.beginSlide(.right)
        #expect(sim.touch(0.98, start + 0.1, after: 1.1) == [.slideEnded(.right), .edgeTouchBegan(.right)])
        #expect(!sim.recognizer.isSliding)
    }

    @Test func aGapUnderOneSecondMidSlideCarriesOn() {
        var sim = Sim()
        let start = sim.beginSlide(.right)
        let events = sim.touch(0.98, start + 0.04, after: 0.9)
        #expect(events.count == 1)
        #expect(isClose(delta(events), 0.05))
        #expect(sim.recognizer.isSliding)
    }

    @Test func aGapOfExactlyOneSecondCarriesOn() {
        var sim = Sim()
        sim.frame(at: 0, [finger(0.98, 0.5)])
        #expect(sim.frame(at: 1.0, [finger(0.98, 0.5 + mmY(4))]) == [.slideBegan(.right)])
        #expect(sim.frame(at: 2.0, [finger(0.98, 0.6)]).count == 1)
        #expect(sim.frame(at: 3.0001, [finger(0.98, 0.7)]) == [.slideEnded(.right), .edgeTouchBegan(.right)])
    }

    @Test func aGapOverOneSecondMidCandidateCancelsAndStartsFresh() {
        var sim = Sim()
        sim.touch(0.98, 0.5)
        #expect(sim.touch(0.98, 0.5, after: 1.1) == [.edgeTouchCancelled(.right), .edgeTouchBegan(.right)])
        // The fresh start has its own landing point.
        #expect(sim.touch(0.98, 0.5 + mmY(3.1)) == [.slideBegan(.right)])
    }

    @Test func aGapOverOneSecondEndingInAnEmptyFrameIsNotATap() {
        var sim = Sim()
        let p = cornerOnly(.topRight)
        sim.touch(p.x, p.y)
        #expect(sim.lift(after: 1.1) == [.cornerTouchCancelled(.topRight)])
    }

    @Test func aGapOverOneSecondWhileBlockedStaysBlocked() {
        var sim = Sim()
        sim.frame([finger(0.4, 0.5, id: 1), finger(0.98, 0.5, id: 2)])
        #expect(sim.frame([finger(0.98, 0.5, id: 2)], after: 1.5) == [])
        #expect(sim.glide(from: (0.98, 0.5), to: (0.98, 0.8), id: 2, frames: 10) == [])
    }

    @Test func aGapOverOneSecondDuringASilentFirstTapJustSpoilsIt() {
        // Nothing is open during a silent first tap, so there is nothing to restart: it is simply too long.
        var sim = Sim()
        let p = cornerOnly(.topLeft)
        #expect(sim.touch(p.x, p.y) == [])
        #expect(sim.touch(p.x, p.y, after: 1.1) == [])
        #expect(sim.lift() == [])
        #expect(sim.tap(p.x, p.y, after: 0.1) == [])
    }

    @Test func longGapsBetweenTouchesAreNormal() {
        var sim = Sim()
        #expect(sim.tap(0.98, 0.5) == [.edgeTouchBegan(.right), .edgeTouchCancelled(.right)])
        #expect(sim.touch(0.98, 0.5, after: 3600) == [.edgeTouchBegan(.right)])
        #expect(sim.touch(0.98, 0.5 + mmY(4)) == [.slideBegan(.right)])
    }

    // Values that are not numbers.

    @Test func aPositionThatIsNotANumberClosesEverythingAndBlocks() {
        var sim = Sim()
        let start = sim.beginSlide(.right)
        #expect(sim.touch(0.98, .nan) == [.slideEnded(.right)])
        expectBlockedUntilLift(&sim, at: (0.98, start))

        sim = Sim()
        let p = cornerInStrip(.topRight)
        sim.touch(p.x, p.y)
        #expect(sim.touch(.infinity, p.y) == [.cornerTouchCancelled(.topRight), .edgeTouchCancelled(.right)])
        #expect(sim.lift() == [])
    }

    @Test func aLandingWithNoUsablePositionStartsNothing() {
        var sim = Sim()
        #expect(sim.touch(.nan, 0.5) == [])
        expectBlockedUntilLift(&sim, at: (0.98, 0.5))
    }

    @Test func aTimestampThatIsNotANumberClosesEverythingAndBlocks() {
        var sim = Sim()
        let start = sim.beginSlide(.right)
        let before = sim.time
        #expect(sim.frame(at: .nan, [finger(0.98, start + 0.1)]) == [.slideEnded(.right)])
        sim.time = before
        expectBlockedUntilLift(&sim, at: (0.98, start + 0.1))
    }

    @Test func aTimestampThatIsNotANumberOnALiftIsNotATap() {
        var sim = Sim()
        let p = cornerOnly(.topRight)
        sim.touch(p.x, p.y)
        #expect(sim.frame(at: .infinity, []) == [.cornerTouchCancelled(.topRight)])
    }

    @Test func positionsOffThePadArePinnedToIt() {
        var sim = Sim()
        #expect(sim.touch(1.02, 0.5) == [.edgeTouchBegan(.right)])
        #expect(sim.touch(1.02, 0.6) == [.slideBegan(.right)])
        // 1e300 is treated as the top of the pad: the delta is 0.4 of the height over the travel of 0.8.
        let events = sim.touch(1.02, 1e300)
        #expect(isClose(delta(events), 0.5))
        #expect(sim.touch(1.02, -1e300).allSatisfy { if case .slideChanged(_, let d) = $0 { return d.isFinite } else { return false } })
        // An x far off the other side is the far edge of the pad: more than 20 mm away, so the slide ends.
        #expect(sim.touch(-1e300, 0.5) == [.slideEnded(.right)])
    }

    @Test func travelOffThePadDoesNotCount() {
        // A finger reported beyond the right edge is at the edge: moving further out is no sideways travel.
        var sim = Sim()
        #expect(sim.touch(1.0, 0.5) == [.edgeTouchBegan(.right)])
        #expect(sim.touch(1.5, 0.5) == [])
        #expect(sim.touch(1.5, 0.5 + mmY(3.1)) == [.slideBegan(.right)])
        #expect(sim.lift() == [.slideEnded(.right)])
        #expect(sim.touch(0.0, 0.5) == [.edgeTouchBegan(.left)])
        #expect(sim.touch(-0.5, 0.5) == [])
        #expect(sim.lift() == [.edgeTouchCancelled(.left)])
    }

    @Test func aFrameThatCannotBeUsedForgetsAFirstTap() {
        let p = cornerOnly(.topLeft)
        // A timestamp that is not a number, on an empty frame between the two taps.
        var sim = Sim()
        #expect(sim.tap(p.x, p.y) == [])
        let lifted = sim.time
        #expect(sim.frame(at: .nan, []) == [])
        #expect(sim.frame(at: lifted + 0.1, [finger(p.x, p.y)]) == [])

        // A finger with no usable position between the two taps.
        sim = Sim()
        #expect(sim.tap(p.x, p.y) == [])
        #expect(sim.touch(.nan, 0.5) == [])
        #expect(sim.lift() == [])
        #expect(sim.touch(p.x, p.y, after: 0.05) == [])
    }

    @Test func aHoveringContactWithNoUsablePositionIsIgnored() {
        var sim = Sim()
        let start = sim.beginSlide(.right)
        let events = sim.frame([finger(0.98, start + 0.04), TouchPoint(id: 2, x: .nan, y: .nan, isTouching: false)])
        #expect(isClose(delta(events), 0.05))
    }
}

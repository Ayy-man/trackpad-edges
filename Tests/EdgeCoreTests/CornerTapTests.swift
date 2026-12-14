import Testing
@testable import EdgeCore

// Rules 6, 7 and 8: corner squares, single taps and double taps.
// These tests land 10 mm from the side, outside the 6 mm edge strip, so only the corner is involved.

private func action(of corner: Corner) -> CornerAction {
    allSingleCorners().binding(for: corner).action
}

@Suite struct CornerSquareTests {
    @Test(arguments: Corner.allCases)
    func aTapInEachCornerFiresThatCornersAction(corner: Corner) {
        var sim = Sim(allSingleCorners())
        let p = cornerOnly(corner)
        #expect(sim.touch(p.x, p.y) == [.cornerTouchBegan(corner)])
        #expect(sim.hold(p.x, p.y, seconds: 0.05) == [])
        #expect(sim.lift() == [.cornerTapped(corner, action: action(of: corner))])
        #expect(sim.lift() == [])
    }

    @Test func topLeftIsLowXHighY() {
        var sim = Sim(edgesOff(allSingleCorners()))
        #expect(sim.tap(0.01, 0.99) == [.cornerTouchBegan(.topLeft), .cornerTapped(.topLeft, action: .playPause)])
        #expect(sim.tap(0.99, 0.99) == [.cornerTouchBegan(.topRight), .cornerTapped(.topRight, action: .mute)])
        #expect(sim.tap(0.01, 0.01) == [.cornerTouchBegan(.bottomLeft), .cornerTapped(.bottomLeft, action: .nextTrack)])
        #expect(sim.tap(0.99, 0.01) == [.cornerTouchBegan(.bottomRight), .cornerTapped(.bottomRight, action: .previousTrack)])
    }

    @Test(arguments: Corner.allCases)
    func cornerIsASquareOfTheConfiguredSideInMillimetres(corner: Corner) {
        // Default side 14 mm. Edges are off so only the square decides.
        let settings = edgesOff(allSingleCorners())
        let tapped: [GestureEvent] = [.cornerTouchBegan(corner), .cornerTapped(corner, action: action(of: corner))]

        var sim = Sim(settings)
        var p = point(in: corner, fromSideMM: 13.8, fromEndMM: 13.8)
        #expect(sim.tap(p.x, p.y) == tapped)
        p = point(in: corner, fromSideMM: 14, fromEndMM: 14) // the boundary itself is inside
        #expect(sim.tap(p.x, p.y) == tapped)
        p = point(in: corner, fromSideMM: 13.8, fromEndMM: 0.2)
        #expect(sim.tap(p.x, p.y) == tapped)
        p = point(in: corner, fromSideMM: 0.2, fromEndMM: 13.8)
        #expect(sim.tap(p.x, p.y) == tapped)

        // Just outside sideways, just outside lengthways, and just outside both.
        p = point(in: corner, fromSideMM: 14.2, fromEndMM: 7)
        #expect(sim.tap(p.x, p.y) == [])
        p = point(in: corner, fromSideMM: 7, fromEndMM: 14.2)
        #expect(sim.tap(p.x, p.y) == [])
        p = point(in: corner, fromSideMM: 14.2, fromEndMM: 14.2)
        #expect(sim.tap(p.x, p.y) == [])
    }

    @Test(arguments: Corner.allCases)
    func cornerSquareIsMeasuredInMillimetresOnTheRealPad(corner: Corner) {
        var sim = Sim(edgesOff(allSingleCorners()), surface: realSurface)
        var p = point(in: corner, fromSideMM: 13.8, fromEndMM: 13.8, on: realSurface)
        #expect(sim.tap(p.x, p.y).count == 2)
        p = point(in: corner, fromSideMM: 14.2, fromEndMM: 7, on: realSurface)
        #expect(sim.tap(p.x, p.y) == [])
        p = point(in: corner, fromSideMM: 7, fromEndMM: 14.2, on: realSurface)
        #expect(sim.tap(p.x, p.y) == [])
    }

    @Test func cornerSizeSettingChangesTheSquare() {
        var settings = edgesOff(allSingleCorners())
        let p = point(in: .bottomRight, fromSideMM: 17, fromEndMM: 17)
        var sim = Sim(settings)
        #expect(sim.tap(p.x, p.y) == [])

        settings.cornerSizeMM = 20
        sim = Sim(settings)
        #expect(sim.tap(p.x, p.y).count == 2)

        settings.cornerSizeMM = 6
        sim = Sim(settings)
        var q = point(in: .bottomRight, fromSideMM: 6.2, fromEndMM: 3)
        #expect(sim.tap(q.x, q.y) == [])
        q = point(in: .bottomRight, fromSideMM: 5.8, fromEndMM: 5.8)
        #expect(sim.tap(q.x, q.y).count == 2)
    }

    @Test func aCornerWithNoActionIsNotArmed() {
        // Defaults: the bottom corners have no action.
        var sim = Sim()
        for corner in [Corner.bottomLeft, .bottomRight] {
            let p = cornerOnly(corner)
            #expect(sim.tap(p.x, p.y) == [])
        }
        // An action of none is unarmed whatever the tap kind says.
        var settings = Settings()
        settings.topRight = CornerBinding(action: .none, tap: .single)
        settings.topLeft = CornerBinding(action: .none, tap: .double)
        sim = Sim(settings)
        for corner in Corner.allCases {
            let p = cornerOnly(corner)
            #expect(sim.tap(p.x, p.y) == [])
            #expect(sim.tap(p.x, p.y, after: 0.1) == [])
        }
    }

    @Test func draggingIntoACornerDoesNothing() {
        var sim = Sim(allSingleCorners())
        let p = cornerOnly(.topRight)
        #expect(sim.touch(0.5, 0.5) == [])
        #expect(sim.glide(from: (0.5, 0.5), to: p, frames: 10) == [])
        #expect(sim.lift() == [])
    }
}

@Suite struct SingleTapTests {
    // Default binding for the top right corner: mute on a single tap.
    var p: (x: Double, y: Double) { cornerOnly(.topRight) }

    @Test func liftWithinTheTimeLimitIsATap() {
        var sim = Sim()
        #expect(sim.tap(p.x, p.y, duration: 0.29) == [.cornerTouchBegan(.topRight), .cornerTapped(.topRight, action: .mute)])
    }

    @Test func heldPastTheTimeLimitIsCancelledWhileStillDown() {
        var sim = Sim()
        sim.time = 0
        #expect(sim.frame(at: 1.0, [finger(p.x, p.y)]) == [.cornerTouchBegan(.topRight)])
        // Frames every 8 ms: 1.296 is still inside the limit, 1.304 is the first frame past it.
        var t = 1.008
        while t < 1.2999 {
            #expect(sim.frame(at: t, [finger(p.x, p.y)]) == [])
            t += frameInterval
        }
        #expect(sim.time > 1.29 && sim.time < 1.30)
        #expect(sim.frame(at: 1.304, [finger(p.x, p.y)]) == [.cornerTouchCancelled(.topRight)])
        // Nothing more while it stays down or when it lifts.
        #expect(sim.frame(at: 1.312, [finger(p.x, p.y)]) == [])
        #expect(sim.frame(at: 1.320, []) == [])
    }

    @Test func aLiftThatArrivesPastTheTimeLimitIsCancelledNotTapped() {
        var sim = Sim()
        #expect(sim.tap(p.x, p.y, duration: 0.31) == [.cornerTouchBegan(.topRight), .cornerTouchCancelled(.topRight)])

        // Even when no frame showed the finger still down past the limit.
        sim = Sim()
        #expect(sim.frame(at: 0, [finger(p.x, p.y)]) == [.cornerTouchBegan(.topRight)])
        #expect(sim.frame(at: 0.296, [finger(p.x, p.y)]) == [])
        #expect(sim.frame(at: 0.31, []) == [.cornerTouchCancelled(.topRight)])
    }

    @Test func timeLimitBoundaryIsInclusive() {
        var sim = Sim()
        #expect(sim.frame(at: 0, [finger(p.x, p.y)]) == [.cornerTouchBegan(.topRight)])
        #expect(sim.frame(at: 0.30, []) == [.cornerTapped(.topRight, action: .mute)])

        sim = Sim()
        #expect(sim.frame(at: 0, [finger(p.x, p.y)]) == [.cornerTouchBegan(.topRight)])
        #expect(sim.frame(at: 0.30, [finger(p.x, p.y)]) == []) // still down exactly at the limit: not yet failed
        #expect(sim.frame(at: 0.3001, []) == [.cornerTouchCancelled(.topRight)])
    }

    @Test(arguments: [[1.0, 0.0], [-1.0, 0.0], [0.0, 1.0], [0.0, -1.0], [0.7071, 0.7071], [-0.7071, -0.7071]])
    func strayingMoreThanTwoAndAHalfMillimetresCancels(direction: [Double]) {
        let (ux, uy) = (direction[0], direction[1])
        // 2.4 mm away in a straight line: still a tap.
        var sim = Sim()
        #expect(sim.touch(p.x, p.y) == [.cornerTouchBegan(.topRight)])
        #expect(sim.touch(p.x + ux * mmX(2.4), p.y + uy * mmY(2.4)) == [])
        #expect(sim.lift() == [.cornerTapped(.topRight, action: .mute)])

        // 2.6 mm away: cancelled on that frame.
        sim = Sim()
        #expect(sim.touch(p.x, p.y) == [.cornerTouchBegan(.topRight)])
        #expect(sim.touch(p.x + ux * mmX(2.6), p.y + uy * mmY(2.6)) == [.cornerTouchCancelled(.topRight)])
        // Coming back does not revive it.
        #expect(sim.touch(p.x, p.y) == [])
        #expect(sim.lift() == [])
    }

    @Test func strayBoundaryIsTight() {
        var sim = Sim()
        sim.touch(p.x, p.y)
        #expect(sim.touch(p.x - mmX(2.49), p.y) == [])
        #expect(sim.touch(p.x, p.y - mmY(2.49)) == [])
        #expect(sim.touch(p.x - mmX(2.51), p.y) == [.cornerTouchCancelled(.topRight)])

        sim = Sim()
        sim.touch(p.x, p.y)
        #expect(sim.touch(p.x, p.y - mmY(2.51)) == [.cornerTouchCancelled(.topRight)])

        // 1.76 mm on each axis is 2.489 mm away; 1.78 mm on each axis is 2.517 mm away.
        sim = Sim()
        sim.touch(p.x, p.y)
        #expect(sim.touch(p.x - mmX(1.76), p.y - mmY(1.76)) == [])
        #expect(sim.touch(p.x - mmX(1.78), p.y - mmY(1.78)) == [.cornerTouchCancelled(.topRight)])
    }

    @Test func strayIsAStraightLineDistanceNotPerAxis() {
        // 2 mm sideways and 2 mm lengthways is 2.83 mm away.
        var sim = Sim()
        sim.touch(p.x, p.y)
        #expect(sim.touch(p.x - mmX(2), p.y - mmY(2)) == [.cornerTouchCancelled(.topRight)])
    }

    @Test func strayIsMeasuredFromTheLandingPoint() {
        // Circling within 2 mm of the landing point for a while is still a tap.
        var sim = Sim()
        sim.touch(p.x, p.y)
        let around: [(Double, Double)] = [(1, 0), (0.8, 0.6), (0, 1), (-0.6, 0.8), (-1, 0), (-0.8, -0.6), (0, -1), (0.6, -0.8)]
        for i in 0..<20 {
            let (ux, uy) = around[i % around.count]
            #expect(sim.touch(p.x + ux * mmX(2), p.y + uy * mmY(2)) == [])
        }
        #expect(sim.lift() == [.cornerTapped(.topRight, action: .mute)])
    }

    @Test func aTapMayLeaveTheSquareWithinTheStrayLimit() {
        // Landing 0.5 mm inside the square's inner side and drifting 2 mm out of it is still a tap.
        var sim = Sim()
        let q = point(in: .topRight, fromSideMM: 13.5, fromEndMM: 7)
        #expect(sim.touch(q.x, q.y) == [.cornerTouchBegan(.topRight)])
        #expect(sim.touch(q.x - mmX(2), q.y) == [])
        #expect(sim.lift() == [.cornerTapped(.topRight, action: .mute)])
    }

    @Test func tapCompletesOnTheFirstFrameTheFingerIsNoLongerTouching() {
        var sim = Sim()
        #expect(sim.touch(p.x, p.y) == [.cornerTouchBegan(.topRight)])
        #expect(sim.frame([hover(p.x, p.y)]) == [.cornerTapped(.topRight, action: .mute)])
        #expect(sim.frame([hover(p.x, p.y)]) == [])
        #expect(sim.lift() == [])
    }

    @Test func aHoveringSecondContactDoesNotSpoilATap() {
        var sim = Sim()
        #expect(sim.frame([finger(p.x, p.y), hover(0.5, 0.5, id: 2)]) == [.cornerTouchBegan(.topRight)])
        #expect(sim.frame([finger(p.x, p.y), hover(0.5, 0.5, id: 2)]) == [])
        #expect(sim.frame([hover(0.5, 0.5, id: 2)]) == [.cornerTapped(.topRight, action: .mute)])
    }

    @Test func tapsRepeat() {
        var sim = Sim()
        for _ in 0..<5 {
            #expect(sim.tap(p.x, p.y, after: 0.05) == [.cornerTouchBegan(.topRight), .cornerTapped(.topRight, action: .mute)])
        }
    }
}

@Suite struct DoubleTapTests {
    // Default binding for the top left corner: play/pause on a double tap.
    var p: (x: Double, y: Double) { cornerOnly(.topLeft) }
    let pair: [GestureEvent] = [.cornerTouchBegan(.topLeft), .cornerTapped(.topLeft, action: .playPause)]

    @Test func firstTapIsSilentSecondTapFires() {
        var sim = Sim()
        #expect(sim.touch(p.x, p.y) == [])
        #expect(sim.hold(p.x, p.y, seconds: 0.05) == [])
        #expect(sim.lift() == [])
        #expect(sim.touch(p.x, p.y, after: 0.15) == [.cornerTouchBegan(.topLeft)])
        #expect(sim.hold(p.x, p.y, seconds: 0.05) == [])
        #expect(sim.lift() == [.cornerTapped(.topLeft, action: .playPause)])
    }

    @Test(arguments: Corner.allCases)
    func doubleTapWorksInEveryCorner(corner: Corner) {
        var sim = Sim(allDoubleCorners())
        let q = cornerOnly(corner)
        #expect(sim.tap(q.x, q.y) == [])
        #expect(sim.tap(q.x, q.y, after: 0.1) == [.cornerTouchBegan(corner), .cornerTapped(corner, action: action(of: corner))])
    }

    @Test func secondLandingWithinTheGapPairsUp() {
        var sim = Sim()
        #expect(sim.tap(p.x, p.y) == [])
        #expect(sim.touch(p.x, p.y, after: 0.39) == [.cornerTouchBegan(.topLeft)])
        #expect(sim.lift(after: 0.05) == [.cornerTapped(.topLeft, action: .playPause)])
    }

    @Test func secondLandingAfterTheGapStartsOver() {
        var sim = Sim()
        #expect(sim.tap(p.x, p.y) == [])
        // Too late: silent, and it counts as a new first tap.
        #expect(sim.tap(p.x, p.y, after: 0.41) == [])
        #expect(sim.tap(p.x, p.y, after: 0.2) == pair)
    }

    @Test func gapBoundaryIsInclusive() {
        var sim = Sim()
        sim.frame(at: -0.1, [finger(p.x, p.y)])
        sim.frame(at: 0, [])
        #expect(sim.frame(at: 0.40, [finger(p.x, p.y)]) == [.cornerTouchBegan(.topLeft)])

        sim = Sim()
        sim.frame(at: -0.1, [finger(p.x, p.y)])
        sim.frame(at: 0, [])
        #expect(sim.frame(at: 0.4001, [finger(p.x, p.y)]) == [])
    }

    @Test func gapIsMeasuredFromTheFirstTapsLiftNotItsLanding() {
        // First tap lasts 0.25 s; the second lands 0.35 s after the lift, 0.6 s after the first landing.
        var sim = Sim()
        #expect(sim.tap(p.x, p.y, duration: 0.25) == [])
        #expect(sim.tap(p.x, p.y, after: 0.35) == pair)
    }

    @Test func aThirdTapStartsAFreshPair() {
        var sim = Sim()
        #expect(sim.tap(p.x, p.y) == [])
        #expect(sim.tap(p.x, p.y, after: 0.1) == pair)
        #expect(sim.tap(p.x, p.y, after: 0.1) == []) // third: a new first tap
        #expect(sim.tap(p.x, p.y, after: 0.1) == pair) // fourth completes the second pair
        #expect(sim.tap(p.x, p.y, after: 0.1) == [])
    }

    @Test func firstTapHeldTooLongDoesNotCount() {
        var sim = Sim()
        #expect(sim.tap(p.x, p.y, duration: 0.31) == [])
        #expect(sim.tap(p.x, p.y, after: 0.1) == []) // so this one is a first tap
        #expect(sim.tap(p.x, p.y, after: 0.1) == pair)

        sim = Sim()
        #expect(sim.tap(p.x, p.y, duration: 0.29) == [])
        #expect(sim.tap(p.x, p.y, after: 0.1) == pair)
    }

    @Test func aFirstTapWhoseLiftArrivesLateDoesNotCount() {
        // No frame showed the finger down past the limit; the lift frame itself is too late.
        var sim = Sim()
        sim.frame(at: 0, [finger(p.x, p.y)])
        sim.frame(at: 0.296, [finger(p.x, p.y)])
        #expect(sim.frame(at: 0.31, []) == [])
        #expect(sim.frame(at: 0.41, [finger(p.x, p.y)]) == [])

        // A lift at exactly the limit still counts.
        sim = Sim()
        sim.frame(at: 0, [finger(p.x, p.y)])
        #expect(sim.frame(at: 0.30, []) == [])
        #expect(sim.frame(at: 0.40, [finger(p.x, p.y)]) == [.cornerTouchBegan(.topLeft)])
    }

    @Test func firstTapThatStraysDoesNotCount() {
        var sim = Sim()
        #expect(sim.touch(p.x, p.y) == [])
        #expect(sim.touch(p.x + mmX(2.6), p.y) == [])
        #expect(sim.touch(p.x, p.y) == [])
        #expect(sim.lift() == [])
        #expect(sim.tap(p.x, p.y, after: 0.1) == [])
        #expect(sim.tap(p.x, p.y, after: 0.1) == pair)

        sim = Sim()
        #expect(sim.touch(p.x, p.y) == [])
        #expect(sim.touch(p.x + mmX(2.4), p.y) == [])
        #expect(sim.lift() == [])
        #expect(sim.tap(p.x, p.y, after: 0.1) == pair)
    }

    @Test func aFailedFirstTapSaysNothingAtAll() {
        var sim = Sim()
        #expect(sim.touch(p.x, p.y) == [])
        #expect(sim.hold(p.x, p.y, seconds: 0.6) == [])
        #expect(sim.glide(from: p, to: (0.5, 0.5), frames: 20) == [])
        #expect(sim.lift() == [])
    }

    @Test func firstTapInterruptedByASecondFingerDoesNotCount() {
        var sim = Sim()
        #expect(sim.touch(p.x, p.y) == [])
        #expect(sim.frame([finger(p.x, p.y), finger(0.5, 0.5, id: 2)]) == [])
        #expect(sim.lift() == [])
        #expect(sim.tap(p.x, p.y, after: 0.1) == [])
        #expect(sim.tap(p.x, p.y, after: 0.1) == pair)
    }

    @Test func secondTapMustLandInTheSameCorner() {
        var sim = Sim(allDoubleCorners())
        let tl = cornerOnly(.topLeft), tr = cornerOnly(.topRight)
        #expect(sim.tap(tl.x, tl.y) == [])
        #expect(sim.tap(tr.x, tr.y, after: 0.1) == []) // a first tap in the other corner
        #expect(sim.tap(tl.x, tl.y, after: 0.1) == []) // and the first top-left tap is forgotten
        #expect(sim.tap(tl.x, tl.y, after: 0.1) == [.cornerTouchBegan(.topLeft), .cornerTapped(.topLeft, action: .playPause)])
    }

    @Test func aTouchElsewhereBetweenTheTapsBreaksThePair() {
        var sim = Sim()
        #expect(sim.tap(p.x, p.y) == [])
        #expect(sim.tap(0.5, 0.5, duration: 0.03) == [])
        // Well inside 0.40 s of the first lift, but a finger landed elsewhere in between.
        #expect(sim.tap(p.x, p.y, after: 0.05) == [])
        #expect(sim.tap(p.x, p.y, after: 0.1) == pair)
    }

    @Test func twoFingersLandingBetweenTheTapsBreakThePair() {
        var sim = Sim()
        #expect(sim.tap(p.x, p.y) == [])
        #expect(sim.frame([finger(0.4, 0.5, id: 3), finger(0.6, 0.5, id: 4)], after: 0.05) == [])
        #expect(sim.lift() == [])
        #expect(sim.tap(p.x, p.y, after: 0.05) == [])
    }

    @Test func secondTapHeldTooLongIsCancelledAndThePairIsSpent() {
        var sim = Sim()
        #expect(sim.tap(p.x, p.y) == [])
        #expect(sim.tap(p.x, p.y, duration: 0.31, after: 0.1) == [.cornerTouchBegan(.topLeft), .cornerTouchCancelled(.topLeft)])
        // The failed second tap is not a first tap either.
        #expect(sim.tap(p.x, p.y, after: 0.1) == [])
        #expect(sim.tap(p.x, p.y, after: 0.1) == pair)
    }

    @Test func secondTapThatStraysIsCancelled() {
        var sim = Sim()
        #expect(sim.tap(p.x, p.y) == [])
        #expect(sim.touch(p.x, p.y, after: 0.1) == [.cornerTouchBegan(.topLeft)])
        #expect(sim.touch(p.x, p.y - mmY(2.6)) == [.cornerTouchCancelled(.topLeft)])
        #expect(sim.lift() == [])
        #expect(sim.tap(p.x, p.y, after: 0.1) == [])
    }

    @Test func secondTapInterruptedByASecondFingerIsCancelled() {
        var sim = Sim()
        #expect(sim.tap(p.x, p.y) == [])
        #expect(sim.touch(p.x, p.y, after: 0.1) == [.cornerTouchBegan(.topLeft)])
        #expect(sim.frame([finger(p.x, p.y), finger(0.5, 0.5, id: 2)]) == [.cornerTouchCancelled(.topLeft)])
        #expect(sim.lift() == [])
        #expect(sim.tap(p.x, p.y, after: 0.1) == [])
    }

    @Test func theTwoTapsMayUseDifferentPathIds() {
        var sim = Sim()
        #expect(sim.tap(p.x, p.y, id: 4) == [])
        #expect(sim.tap(p.x, p.y, id: 9, after: 0.1) == pair)
    }

    @Test func theSecondTapNeedOnlyLandInTheSameSquare() {
        var sim = Sim()
        let a = point(in: .topLeft, fromSideMM: 8, fromEndMM: 3)
        let b = point(in: .topLeft, fromSideMM: 13, fromEndMM: 12)
        #expect(sim.tap(a.x, a.y) == [])
        #expect(sim.tap(b.x, b.y, after: 0.1) == pair)
    }

    @Test func singleAndDoubleCornersDoNotMix() {
        // Top right is single, top left is double (the defaults).
        var sim = Sim()
        let tr = cornerOnly(.topRight)
        #expect(sim.tap(p.x, p.y) == [])
        #expect(sim.tap(tr.x, tr.y, after: 0.1) == [.cornerTouchBegan(.topRight), .cornerTapped(.topRight, action: .mute)])
        // The single tap in the other corner broke the pair.
        #expect(sim.tap(p.x, p.y, after: 0.1) == [])
        #expect(sim.tap(p.x, p.y, after: 0.1) == pair)
    }
}

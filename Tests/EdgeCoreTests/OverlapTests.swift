import Testing
@testable import EdgeCore

// Rule 9: a finger landing where a corner square overlaps the end of an edge strip.
// These tests land 3 mm from the side and 7 mm from the end: inside both zones.

private func action(of corner: Corner) -> CornerAction {
    allSingleCorners().binding(for: corner).action
}

/// +1 when moving towards the middle of the pad means y goes up (bottom corners), -1 for top corners.
private func towardsMiddle(_ corner: Corner) -> Double {
    switch corner {
    case .topLeft, .topRight: return -1
    case .bottomLeft, .bottomRight: return 1
    }
}

/// +1 when moving into the pad means x goes up (left corners), -1 for right corners.
private func inward(_ corner: Corner) -> Double { edge(of: corner) == .left ? 1 : -1 }

@Suite struct SingleCornerOverlapTests {
    @Test(arguments: Corner.allCases)
    func landingOpensTheEdgeThenTheCorner(corner: Corner) {
        var sim = Sim(allSingleCorners())
        let p = cornerInStrip(corner)
        #expect(sim.touch(p.x, p.y) == [.edgeTouchBegan(edge(of: corner)), .cornerTouchBegan(corner)])
    }

    @Test(arguments: Corner.allCases)
    func aTapCancelsTheEdgeThenFiresTheCorner(corner: Corner) {
        var sim = Sim(allSingleCorners())
        let p = cornerInStrip(corner)
        sim.touch(p.x, p.y)
        #expect(sim.hold(p.x, p.y, seconds: 0.05) == [])
        #expect(sim.lift() == [.edgeTouchCancelled(edge(of: corner)), .cornerTapped(corner, action: action(of: corner))])
        // Both sequences are closed: the strip is usable straight away.
        #expect(sim.touch(p.x, 0.5) == [.edgeTouchBegan(edge(of: corner))])
    }

    @Test(arguments: Corner.allCases)
    func becomingASlideCancelsTheCornerThenBeginsTheSlide(corner: Corner) {
        var sim = Sim(allSingleCorners())
        let p = cornerInStrip(corner)
        sim.touch(p.x, p.y)
        // 4 mm along the edge in a single frame: both happen on the same frame, corner first.
        let y = p.y + towardsMiddle(corner) * mmY(4)
        #expect(sim.touch(p.x, y) == [.cornerTouchCancelled(corner), .slideBegan(edge(of: corner))])
        #expect(sim.recognizer.isSliding)
        // And the slide reports normally from there.
        let events = sim.touch(p.x, y + towardsMiddle(corner) * 0.08)
        #expect(events.count == 1)
        #expect(isClose(delta(events), towardsMiddle(corner) * 0.1))
        #expect(sim.lift() == [.slideEnded(edge(of: corner))])
    }

    @Test(arguments: Corner.allCases)
    func aGradualSlideCancelsTheCornerEarlierThanTheSlideBegins(corner: Corner) {
        var sim = Sim(allSingleCorners())
        let p = cornerInStrip(corner)
        let direction = towardsMiddle(corner)
        sim.touch(p.x, p.y)
        #expect(sim.touch(p.x, p.y + direction * mmY(2.4)) == [])
        // Past the 2.5 mm tap limit but short of the 3 mm slide threshold.
        #expect(sim.touch(p.x, p.y + direction * mmY(2.6)) == [.cornerTouchCancelled(corner)])
        #expect(sim.touch(p.x, p.y + direction * mmY(2.9)) == [])
        #expect(sim.touch(p.x, p.y + direction * mmY(3.1)) == [.slideBegan(edge(of: corner))])
    }

    @Test func holdingTooLongCancelsTheCornerAndTheEdgeCarriesOn() {
        var sim = Sim()
        let p = cornerInStrip(.topRight)
        #expect(sim.touch(p.x, p.y) == [.edgeTouchBegan(.right), .cornerTouchBegan(.topRight)])
        #expect(sim.hold(p.x, p.y, seconds: 0.4) == [.cornerTouchCancelled(.topRight)])
        #expect(!sim.recognizer.isSliding)
        // The edge candidate is still alive and can become a slide.
        #expect(sim.touch(p.x, p.y - mmY(3.1)) == [.slideBegan(.right)])
        #expect(sim.lift() == [.slideEnded(.right)])
    }

    @Test func holdingTooLongThenLiftingCancelsOnlyTheEdgeAtTheLift() {
        var sim = Sim()
        let p = cornerInStrip(.topRight)
        sim.touch(p.x, p.y)
        #expect(sim.hold(p.x, p.y, seconds: 0.4) == [.cornerTouchCancelled(.topRight)])
        #expect(sim.lift() == [.edgeTouchCancelled(.right)])
    }

    @Test func aLateLiftCancelsTheCornerThenTheEdge() {
        // No frame showed the finger down past the limit, so both close on the lift frame.
        var sim = Sim()
        let p = cornerInStrip(.topRight)
        sim.frame(at: 0, [finger(p.x, p.y)])
        #expect(sim.frame(at: 0.29, [finger(p.x, p.y)]) == [])
        #expect(sim.frame(at: 0.31, []) == [.cornerTouchCancelled(.topRight), .edgeTouchCancelled(.right)])
    }

    @Test(arguments: Corner.allCases)
    func strayingSidewaysCancelsTheCornerThenLaterTheEdge(corner: Corner) {
        var sim = Sim(allSingleCorners())
        let p = cornerInStrip(corner)
        sim.touch(p.x, p.y)
        #expect(sim.touch(p.x + inward(corner) * mmX(2.6), p.y) == [.cornerTouchCancelled(corner)])
        #expect(sim.touch(p.x + inward(corner) * mmX(2.9), p.y) == [])
        #expect(sim.touch(p.x + inward(corner) * mmX(3.1), p.y) == [.edgeTouchCancelled(edge(of: corner))])
        #expect(sim.lift() == [])
    }

    @Test func aSidewaysJumpCancelsTheCornerThenTheEdgeOnOneFrame() {
        var sim = Sim()
        let p = cornerInStrip(.topRight)
        sim.touch(p.x, p.y)
        #expect(sim.touch(p.x - mmX(4), p.y) == [.cornerTouchCancelled(.topRight), .edgeTouchCancelled(.right)])
    }

    @Test func aSecondFingerCancelsTheCornerThenTheEdge() {
        var sim = Sim()
        let p = cornerInStrip(.topRight)
        sim.touch(p.x, p.y)
        #expect(sim.frame([finger(p.x, p.y), finger(0.5, 0.5, id: 2)]) == [.cornerTouchCancelled(.topRight), .edgeTouchCancelled(.right)])
        #expect(sim.lift() == [])
    }

    @Test func cornerArmedButStripUnarmedOnlyOpensTheCorner() {
        var settings = Settings()
        settings.rightEdge = .none
        var sim = Sim(settings)
        let p = cornerInStrip(.topRight)
        #expect(sim.touch(p.x, p.y) == [.cornerTouchBegan(.topRight)])
        #expect(sim.lift() == [.cornerTapped(.topRight, action: .mute)])
        // And a slide attempt from there is just a cancelled tap.
        #expect(sim.touch(p.x, p.y) == [.cornerTouchBegan(.topRight)])
        #expect(sim.touch(p.x, p.y - mmY(4)) == [.cornerTouchCancelled(.topRight)])
        #expect(sim.glide(from: (p.x, p.y - mmY(4)), to: (p.x, 0.3), frames: 20) == [])
    }

    @Test func stripArmedButCornerUnarmedOnlyOpensTheEdge() {
        // Defaults: the bottom right corner has no action, the right edge does.
        var sim = Sim()
        let p = cornerInStrip(.bottomRight)
        #expect(sim.touch(p.x, p.y) == [.edgeTouchBegan(.right)])
        #expect(sim.lift() == [.edgeTouchCancelled(.right)])
        #expect(sim.touch(p.x, p.y) == [.edgeTouchBegan(.right)])
        #expect(sim.touch(p.x, p.y + mmY(3.1)) == [.slideBegan(.right)])
    }
}

@Suite struct DoubleCornerOverlapTests {
    @Test(arguments: Corner.allCases)
    func aDoubleTapInTheStripOpensTheEdgeBothTimes(corner: Corner) {
        var sim = Sim(allDoubleCorners())
        let p = cornerInStrip(corner)
        let e = edge(of: corner)
        // First tap: silent for the corner, but the edge candidate opens and closes normally.
        #expect(sim.touch(p.x, p.y) == [.edgeTouchBegan(e)])
        #expect(sim.hold(p.x, p.y, seconds: 0.05) == [])
        #expect(sim.lift() == [.edgeTouchCancelled(e)])
        // Second tap: both open, edge first; the tap cancels the edge, then fires.
        #expect(sim.touch(p.x, p.y, after: 0.1) == [.edgeTouchBegan(e), .cornerTouchBegan(corner)])
        #expect(sim.hold(p.x, p.y, seconds: 0.05) == [])
        #expect(sim.lift() == [.edgeTouchCancelled(e), .cornerTapped(corner, action: action(of: corner))])
    }

    @Test func aFirstTapThatBecomesASlideIsNotAFirstTap() {
        var sim = Sim()
        let p = cornerInStrip(.topLeft)
        #expect(sim.touch(p.x, p.y) == [.edgeTouchBegan(.left)])
        // No corner events: none was open.
        #expect(sim.touch(p.x, p.y - mmY(4)) == [.slideBegan(.left)])
        #expect(sim.lift() == [.slideEnded(.left)])
        // Landing again in time is a first tap, not a second.
        #expect(sim.touch(p.x, p.y, after: 0.1) == [.edgeTouchBegan(.left)])
        #expect(sim.lift() == [.edgeTouchCancelled(.left)])
        #expect(sim.touch(p.x, p.y, after: 0.1) == [.edgeTouchBegan(.left), .cornerTouchBegan(.topLeft)])
    }

    @Test func aSilentFirstTapThatIsHeldTooLongLeavesTheEdgeCandidateAlone() {
        var sim = Sim()
        let p = cornerInStrip(.topLeft)
        #expect(sim.touch(p.x, p.y) == [.edgeTouchBegan(.left)])
        #expect(sim.hold(p.x, p.y, seconds: 0.5) == [])
        #expect(sim.touch(p.x, p.y - mmY(3.1)) == [.slideBegan(.left)])
        #expect(sim.lift() == [.slideEnded(.left)])
    }

    @Test func aFirstTapLiftedLateDoesNotCount() {
        var sim = Sim()
        let p = cornerInStrip(.topLeft)
        #expect(sim.tap(p.x, p.y, duration: 0.31) == [.edgeTouchBegan(.left), .edgeTouchCancelled(.left)])
        #expect(sim.tap(p.x, p.y, after: 0.1) == [.edgeTouchBegan(.left), .edgeTouchCancelled(.left)])
        #expect(sim.tap(p.x, p.y, after: 0.1) == [
            .edgeTouchBegan(.left), .cornerTouchBegan(.topLeft),
            .edgeTouchCancelled(.left), .cornerTapped(.topLeft, action: .playPause),
        ])
    }

    @Test func aFirstTapThatStraysSidewaysDoesNotCount() {
        var sim = Sim()
        let p = cornerInStrip(.topLeft)
        #expect(sim.touch(p.x, p.y) == [.edgeTouchBegan(.left)])
        #expect(sim.touch(p.x + mmX(2.6), p.y) == [])
        #expect(sim.lift() == [.edgeTouchCancelled(.left)])
        #expect(sim.touch(p.x, p.y, after: 0.1) == [.edgeTouchBegan(.left)])
    }

    @Test func aSecondTapThatBecomesASlideCancelsTheCornerFirst() {
        var sim = Sim()
        let p = cornerInStrip(.topLeft)
        sim.tap(p.x, p.y)
        #expect(sim.touch(p.x, p.y, after: 0.1) == [.edgeTouchBegan(.left), .cornerTouchBegan(.topLeft)])
        #expect(sim.touch(p.x, p.y - mmY(4)) == [.cornerTouchCancelled(.topLeft), .slideBegan(.left)])
        #expect(sim.lift() == [.slideEnded(.left)])
    }

    @Test func aSecondTapHeldTooLongCancelsTheCornerAndTheEdgeCarriesOn() {
        var sim = Sim()
        let p = cornerInStrip(.topLeft)
        sim.tap(p.x, p.y)
        #expect(sim.touch(p.x, p.y, after: 0.1) == [.edgeTouchBegan(.left), .cornerTouchBegan(.topLeft)])
        #expect(sim.hold(p.x, p.y, seconds: 0.4) == [.cornerTouchCancelled(.topLeft)])
        #expect(sim.lift() == [.edgeTouchCancelled(.left)])
    }

    @Test func thePairMaySpanTheStripAndTheRestOfTheSquare() {
        // First tap in the overlap, second in the part of the square outside the strip, and the reverse.
        var sim = Sim()
        let inStrip = cornerInStrip(.topLeft), outside = cornerOnly(.topLeft)
        #expect(sim.tap(inStrip.x, inStrip.y) == [.edgeTouchBegan(.left), .edgeTouchCancelled(.left)])
        #expect(sim.tap(outside.x, outside.y, after: 0.1) == [.cornerTouchBegan(.topLeft), .cornerTapped(.topLeft, action: .playPause)])

        #expect(sim.tap(outside.x, outside.y, after: 0.5) == [])
        #expect(sim.tap(inStrip.x, inStrip.y, after: 0.1) == [
            .edgeTouchBegan(.left), .cornerTouchBegan(.topLeft),
            .edgeTouchCancelled(.left), .cornerTapped(.topLeft, action: .playPause),
        ])
    }

    @Test func aSecondFingerDuringTheSilentFirstTapOnlyCancelsTheEdge() {
        var sim = Sim()
        let p = cornerInStrip(.topLeft)
        #expect(sim.touch(p.x, p.y) == [.edgeTouchBegan(.left)])
        #expect(sim.frame([finger(p.x, p.y), finger(0.5, 0.5, id: 2)]) == [.edgeTouchCancelled(.left)])
        #expect(sim.lift() == [])
        // It was not a valid first tap.
        #expect(sim.touch(p.x, p.y, after: 0.1) == [.edgeTouchBegan(.left)])
    }
}

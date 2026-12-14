import Testing
@testable import EdgeCore

// A contact larger than `Tuning.maxFingerSize` is a palm or the side of a hand, never a finger.

private func contact(_ x: Double, _ y: Double, size: Double, id: Int32 = 1) -> TouchPoint {
    TouchPoint(id: id, x: x, y: y, isTouching: true, size: size)
}

@Suite struct PalmTests {
    @Test func aPalmLandingInAStripStartsNothing() {
        var sim = Sim()
        #expect(sim.frame([contact(0.98, 0.5, size: 2.01)]) == [])
        // Even if it then moves like a slide, and even if it later reads as small as a finger.
        for step in 1...20 {
            #expect(sim.frame([contact(0.98, 0.5 + Double(step) * 0.01, size: step < 10 ? 3 : 0.4)]) == [])
        }
        #expect(sim.lift() == [])
        #expect(sim.touch(0.98, 0.5) == [.edgeTouchBegan(.right)])
    }

    @Test func aPalmLandingInACornerIsNotATap() {
        var sim = Sim(allSingleCorners())
        let p = cornerOnly(.topRight)
        #expect(sim.frame([contact(p.x, p.y, size: 3)]) == [])
        #expect(sim.lift() == [])
    }

    @Test func aPalmIsNotTheFirstHalfOfADoubleTap() {
        var sim = Sim(allDoubleCorners())
        let p = cornerOnly(.topLeft)
        #expect(sim.frame([contact(p.x, p.y, size: 3)]) == [])
        #expect(sim.lift() == [])
        // A real tap straight after is a first tap, not a second.
        #expect(sim.tap(p.x, p.y) == [])
    }

    @Test func theCutoffItselfIsStillAFinger() {
        var sim = Sim()
        #expect(sim.frame([contact(0.98, 0.5, size: Tuning.maxFingerSize)]) == [.edgeTouchBegan(.right)])
    }

    @Test func aContactWithNoSizeCountsAsAFinger() {
        var sim = Sim()
        #expect(sim.frame([contact(0.98, 0.5, size: .nan)]) == [.edgeTouchBegan(.right)])
    }

    @Test func aCandidateThatGrowsIntoAPalmIsCancelledAndBlocked() {
        var sim = Sim(allSingleCorners())
        let p = cornerInStrip(.topRight)
        #expect(sim.frame([contact(p.x, p.y, size: 0.5)]) == [.edgeTouchBegan(.right), .cornerTouchBegan(.topRight)])
        #expect(sim.frame([contact(p.x, p.y, size: 2.5)]) == [.cornerTouchCancelled(.topRight), .edgeTouchCancelled(.right)])
        #expect(sim.frame([contact(p.x, p.y - 0.2, size: 0.5)]) == [])
        #expect(sim.lift() == [])
    }

    @Test func aSilentFirstTapThatGrowsIntoAPalmDoesNotCount() {
        var sim = Sim(edgesOff(allDoubleCorners()))
        let p = cornerOnly(.topLeft)
        #expect(sim.frame([contact(p.x, p.y, size: 0.5)]) == [])
        #expect(sim.frame([contact(p.x, p.y, size: 2.5)]) == [])
        #expect(sim.lift() == [])
        #expect(sim.tap(p.x, p.y) == [])
    }

    @Test func pressingHardDuringASlideDoesNotEndIt() {
        var sim = Sim()
        let start = sim.beginSlide(.right)
        let events = sim.frame([contact(0.98, start + 0.08, size: 3)])
        #expect(isClose(delta(events), 0.1))
        #expect(sim.recognizer.isSliding)
    }
}

import Testing
@testable import EdgeCore

// Rules 3, 4 and 5: edge strips, becoming a slide, and what a slide reports.

@Suite struct EdgeStripTests {
    @Test(arguments: Edge.allCases)
    func landingInAnArmedStripOpensACandidate(edge: Edge) {
        var sim = Sim()
        let x = edge == .left ? 0.02 : 0.98
        #expect(sim.touch(x, 0.5) == [.edgeTouchBegan(edge)])
        #expect(!sim.recognizer.isSliding)
        #expect(sim.lift() == [.edgeTouchCancelled(edge)])
    }

    @Test func stripBoundariesAreInclusive() {
        // Default width 0.05: the left strip is x <= 0.05, the right strip is x >= 0.95.
        var sim = Sim()
        #expect(sim.touch(0.05, 0.5) == [.edgeTouchBegan(.left)])
        #expect(sim.lift() == [.edgeTouchCancelled(.left)])
        #expect(sim.touch(0.0, 0.5) == [.edgeTouchBegan(.left)])
        #expect(sim.lift() == [.edgeTouchCancelled(.left)])
        #expect(sim.touch(0.95, 0.5) == [.edgeTouchBegan(.right)])
        #expect(sim.lift() == [.edgeTouchCancelled(.right)])
        #expect(sim.touch(1.0, 0.5) == [.edgeTouchBegan(.right)])
        #expect(sim.lift() == [.edgeTouchCancelled(.right)])
    }

    @Test(arguments: [0.0501, 0.06, 0.5, 0.94, 0.9499])
    func landingJustOutsideAStripDoesNothing(x: Double) {
        var sim = Sim()
        #expect(sim.touch(x, 0.5) == [])
        // A perfectly vertical move that would be a slide inside the strip.
        #expect(sim.glide(from: (x, 0.5), to: (x, 0.7), frames: 20) == [])
        #expect(sim.lift() == [])
    }

    @Test(arguments: [0.0499, 0.9501])
    func landingJustInsideAStripOpensACandidate(x: Double) {
        var sim = Sim()
        #expect(sim.touch(x, 0.5).count == 1)
        #expect(sim.glide(from: (x, 0.5), to: (x, 0.7), frames: 20).first == .slideBegan(x < 0.5 ? .left : .right))
    }

    @Test func edgeWidthSettingMovesTheBoundary() {
        var wide = Settings()
        wide.edgeWidth = 0.10
        var sim = Sim(wide)
        #expect(sim.touch(0.91, 0.5) == [.edgeTouchBegan(.right)])
        #expect(sim.lift() == [.edgeTouchCancelled(.right)])
        #expect(sim.touch(0.09, 0.5) == [.edgeTouchBegan(.left)])
        #expect(sim.lift() == [.edgeTouchCancelled(.left)])
        #expect(sim.touch(0.89, 0.5) == [])
        #expect(sim.lift() == [])
        #expect(sim.touch(0.11, 0.5) == [])
        #expect(sim.lift() == [])

        var narrow = Settings()
        narrow.edgeWidth = 0.02
        sim = Sim(narrow)
        #expect(sim.touch(0.97, 0.5) == [])
        #expect(sim.lift() == [])
        #expect(sim.touch(0.985, 0.5) == [.edgeTouchBegan(.right)])
        #expect(sim.lift() == [.edgeTouchCancelled(.right)])
    }

    @Test func aStripWithNoActionIsNotArmed() {
        var settings = Settings()
        settings.leftEdge = .none
        var sim = Sim(settings)
        #expect(sim.touch(0.02, 0.5) == [])
        #expect(sim.glide(from: (0.02, 0.5), to: (0.02, 0.8), frames: 20) == [])
        #expect(sim.lift() == [])
        // The other strip still works.
        #expect(sim.touch(0.98, 0.5) == [.edgeTouchBegan(.right)])
        #expect(sim.lift() == [.edgeTouchCancelled(.right)])
    }

    @Test func draggingIntoAStripFromTheMiddleDoesNothing() {
        var sim = Sim()
        #expect(sim.touch(0.5, 0.5) == [])
        #expect(sim.glide(from: (0.5, 0.5), to: (0.98, 0.5), frames: 30) == [])
        #expect(sim.glide(from: (0.98, 0.5), to: (0.98, 0.9), frames: 30) == [])
        #expect(sim.lift() == [])
        // Once everything has lifted the strip works again.
        #expect(sim.touch(0.98, 0.5) == [.edgeTouchBegan(.right)])
    }

    @Test func aCandidateThatLiftsIsCancelled() {
        var sim = Sim()
        #expect(sim.touch(0.98, 0.5) == [.edgeTouchBegan(.right)])
        #expect(sim.hold(0.98, 0.5, seconds: 0.1) == [])
        #expect(sim.lift() == [.edgeTouchCancelled(.right)])
        #expect(sim.lift() == [])
    }

    @Test func aCandidateThatStopsTouchingIsCancelled() {
        var sim = Sim()
        #expect(sim.touch(0.98, 0.5) == [.edgeTouchBegan(.right)])
        // The contact is still reported, but no longer pressed on the glass.
        #expect(sim.frame([hover(0.98, 0.5)]) == [.edgeTouchCancelled(.right)])
        #expect(sim.frame([hover(0.98, 0.6)]) == [])
        #expect(sim.lift() == [])
    }
}

@Suite struct BecomingASlideTests {
    @Test(arguments: Edge.allCases, [1.0, -1.0])
    func threeMillimetresOfVerticalTravelBeginsASlide(edge: Edge, direction: Double) {
        let x = edge == .left ? 0.02 : 0.98
        var sim = Sim()
        #expect(sim.touch(x, 0.5) == [.edgeTouchBegan(edge)])
        #expect(sim.touch(x, 0.5 + direction * mmY(2.9)) == [])
        #expect(!sim.recognizer.isSliding)
        #expect(sim.touch(x, 0.5 + direction * mmY(3.1)) == [.slideBegan(edge)])
        #expect(sim.recognizer.isSliding)
    }

    @Test func thresholdIsMeasuredInMillimetresOnTheRealPad() {
        var sim = Sim(surface: realSurface)
        #expect(sim.touch(0.98, 0.5) == [.edgeTouchBegan(.right)])
        #expect(sim.touch(0.98, 0.5 + mmY(2.9, on: realSurface)) == [])
        #expect(sim.touch(0.98, 0.5 + mmY(3.1, on: realSurface)) == [.slideBegan(.right)])
    }

    @Test func slowTravelStillBeginsASlideAtTheThreshold() {
        var sim = Sim()
        sim.touch(0.98, 0.5)
        // 0.1 mm per frame: the slide must begin on the 30th or 31st frame, never earlier.
        var beganAt: Int?
        for step in 1...40 {
            let events = sim.touch(0.98, 0.5 + mmY(0.1 * Double(step)))
            if events == [.slideBegan(.right)] { beganAt = step; break }
            #expect(events == [])
        }
        #expect(beganAt == 30 || beganAt == 31)
    }

    @Test func aRestingFingerMaySlideLater() {
        // There is no time limit on a candidate.
        var sim = Sim()
        #expect(sim.touch(0.98, 0.5) == [.edgeTouchBegan(.right)])
        #expect(sim.hold(0.98, 0.5, seconds: 5) == [])
        #expect(sim.touch(0.98, 0.5 + mmY(3.1)) == [.slideBegan(.right)])
    }

    @Test func verticalTravelMustBeOneAndAHalfTimesTheHorizontal() {
        // 4 mm up and 2.6 mm sideways: ratio 1.54, a slide.
        var sim = Sim()
        sim.touch(0.98, 0.5)
        #expect(sim.touch(0.98 - mmX(2.6), 0.5 + mmY(4)) == [.slideBegan(.right)])

        // 4 mm up and 2.8 mm sideways: ratio 1.43, not a slide, and not cancelled (sideways is under 3 mm).
        sim = Sim()
        sim.touch(0.98, 0.5)
        #expect(sim.touch(0.98 - mmX(2.8), 0.5 + mmY(4)) == [])
        // Straightening up past the ratio then begins the slide.
        #expect(sim.touch(0.98 - mmX(2.8), 0.5 + mmY(4.3)) == [.slideBegan(.right)])
    }

    @Test func thresholdsAreTight() {
        // Slide start: 2.98 mm is not enough, 3.02 mm is.
        var sim = Sim()
        sim.touch(0.98, 0.5)
        #expect(sim.touch(0.98, 0.5 + mmY(2.98)) == [])
        #expect(sim.touch(0.98, 0.5 + mmY(3.02)) == [.slideBegan(.right)])

        // Ratio: with 6 mm along the edge, 4.05 mm sideways is 1.481 (not a slide, and not cancelled
        // because the vertical travel is larger), 3.95 mm sideways is 1.519 (a slide).
        sim = Sim()
        sim.touch(0.98, 0.5)
        #expect(sim.touch(0.98 - mmX(4.05), 0.5 + mmY(6)) == [])
        #expect(sim.touch(0.98 - mmX(3.95), 0.5 + mmY(6)) == [.slideBegan(.right)])

        // Sideways cancel: 2.98 mm is not enough, 3.02 mm is.
        sim = Sim()
        sim.touch(0.98, 0.5)
        #expect(sim.touch(0.98 - mmX(2.98), 0.5) == [])
        #expect(sim.touch(0.98 - mmX(3.02), 0.5) == [.edgeTouchCancelled(.right)])

        // Sideways cancel needs the sideways travel to exceed the vertical: 3.5 mm against 3.45 and 3.55.
        sim = Sim()
        sim.touch(0.98, 0.5)
        #expect(sim.touch(0.98 - mmX(3.5), 0.5 + mmY(3.55)) == [])
        #expect(sim.touch(0.98 - mmX(3.5), 0.5 + mmY(3.45)) == [.edgeTouchCancelled(.right)])
    }

    @Test func ratioAppliesOnTheLeftEdgeToo() {
        var sim = Sim()
        sim.touch(0.02, 0.5)
        #expect(sim.touch(0.02 + mmX(2.8), 0.5 - mmY(4)) == [])
        #expect(sim.touch(0.02 + mmX(2.6), 0.5 - mmY(4)) == [.slideBegan(.left)])
    }

    @Test func diagonalTravelIsNeitherASlideNorCancelledUntilItResolves() {
        // 3.5 mm sideways and 4 mm up: more vertical than horizontal, so not cancelled; ratio 1.14, so not a slide.
        var sim = Sim()
        sim.touch(0.98, 0.5)
        #expect(sim.touch(0.98 - mmX(3.5), 0.5 + mmY(4)) == [])
        // 6 mm up with the same 3.5 mm sideways: ratio 1.71, a slide.
        #expect(sim.touch(0.98 - mmX(3.5), 0.5 + mmY(6)) == [.slideBegan(.right)])
    }

    @Test(arguments: Edge.allCases)
    func horizontalTravelOverThreeMillimetresCancels(edge: Edge) {
        let x = edge == .left ? 0.02 : 0.98
        let inward: Double = edge == .left ? 1 : -1
        var sim = Sim()
        #expect(sim.touch(x, 0.5) == [.edgeTouchBegan(edge)])
        #expect(sim.touch(x + inward * mmX(2.9), 0.5) == [])
        #expect(sim.touch(x + inward * mmX(3.1), 0.5) == [.edgeTouchCancelled(edge)])
        // Cancelled for good: a vertical move afterwards is not a slide, and the lift says nothing.
        #expect(sim.glide(from: (x + inward * mmX(3.1), 0.5), to: (x, 0.8), frames: 20) == [])
        #expect(sim.lift() == [])
    }

    @Test func horizontalTravelOnlyCancelsWhenItExceedsTheVertical() {
        // 3.5 mm sideways, 3.4 mm up: sideways wins, cancelled.
        var sim = Sim()
        sim.touch(0.98, 0.5)
        #expect(sim.touch(0.98 - mmX(3.5), 0.5 + mmY(3.4)) == [.edgeTouchCancelled(.right)])

        // 3.5 mm sideways, 3.6 mm up: vertical wins, still a candidate.
        sim = Sim()
        sim.touch(0.98, 0.5)
        #expect(sim.touch(0.98 - mmX(3.5), 0.5 + mmY(3.6)) == [])
        #expect(sim.lift() == [.edgeTouchCancelled(.right)])
    }

    @Test func travelIsMeasuredFromTheLandingPointNotAlongThePath() {
        // Wandering 2 mm up and back many times never adds up to a slide.
        var sim = Sim()
        sim.touch(0.98, 0.5)
        for _ in 0..<20 {
            #expect(sim.touch(0.98, 0.5 + mmY(2)) == [])
            #expect(sim.touch(0.98, 0.5) == [])
        }
        #expect(sim.lift() == [.edgeTouchCancelled(.right)])
    }

    @Test func aCandidateMayLeaveTheStripAndStillSlide() {
        // Only the travel rules decide. 2.5 mm inward takes x from 0.955 to outside the 0.95 boundary.
        var sim = Sim()
        #expect(sim.touch(0.955, 0.5) == [.edgeTouchBegan(.right)])
        #expect(sim.touch(0.955 - mmX(2.5), 0.5 + mmY(1)) == [])
        #expect(sim.touch(0.955 - mmX(2.5), 0.5 + mmY(4)) == [.slideBegan(.right)])
    }
}

@Suite struct SlideTests {
    @Test func noChangeIsReportedOnTheFrameTheSlideBegins() {
        var sim = Sim()
        sim.touch(0.98, 0.5)
        // A 20 mm jump in one frame: only slideBegan, the jump itself is not reported.
        #expect(sim.touch(0.98, 0.5 + mmY(20)) == [.slideBegan(.right)])
    }

    @Test func travelSpentReachingTheThresholdIsNotCounted() {
        var sim = Sim()
        sim.touch(0.98, 0.2)
        #expect(sim.touch(0.98, 0.26) == [.slideBegan(.right)]) // 4.8 mm up
        let events = sim.touch(0.98, 0.36)
        #expect(events.count == 1)
        // 0.10 of the height from the reference at 0.26, not 0.16 from the landing at 0.2.
        #expect(isClose(delta(events), 0.10 / 0.8))

        // The same through a gradual approach: 2 mm per frame, so the slide begins on the second frame
        // (4 mm, y 0.25) and only the travel after that is reported.
        sim = Sim()
        sim.touch(0.98, 0.2)
        let glide = sim.glide(from: (0.98, 0.2), to: (0.98, 0.3), frames: 4)
        #expect(glide.first == .slideBegan(.right))
        #expect(deltas(glide).count == 2)
        #expect(isClose(deltas(glide).reduce(0, +), 0.05 / 0.8))
    }

    @Test(arguments: Edge.allCases)
    func deltaIsMovementOverTravelForFullRange(edge: Edge) {
        var sim = Sim()
        let x = edge == .left ? 0.02 : 0.98
        let start = sim.beginSlide(edge)
        var events = sim.touch(x, start + 0.04)
        #expect(events == [.slideChanged(edge, delta: delta(events))])
        #expect(isClose(delta(events), 0.05))
        events = sim.touch(x, start + 0.04 - 0.08)
        #expect(events == [.slideChanged(edge, delta: delta(events))])
        #expect(isClose(delta(events), -0.10))
    }

    @Test(arguments: [0.3, 0.4, 0.8, 1.6, 2.0])
    func travelSettingScalesDeltas(travel: Double) {
        var settings = Settings()
        settings.travelForFullRange = travel
        var sim = Sim(settings)
        let start = sim.beginSlide(.right)
        let events = sim.touch(0.98, start + 0.12)
        #expect(isClose(delta(events), 0.12 / travel))
    }

    @Test func slidingTheFullTravelAddsUpToOne() {
        var settings = Settings()
        settings.travelForFullRange = 0.5
        var sim = Sim(settings)
        sim.touch(0.98, 0.2)
        #expect(sim.touch(0.98, 0.25) == [.slideBegan(.right)])
        let events = sim.glide(from: (0.98, 0.25), to: (0.98, 0.75), frames: 100)
        #expect(isClose(deltas(events).reduce(0, +), 1.0))
    }

    @Test func invertNegatesDeltas() {
        var settings = Settings()
        settings.invertDirection = true
        var sim = Sim(settings)
        let start = sim.beginSlide(.right)
        #expect(isClose(delta(sim.touch(0.98, start + 0.04)), -0.05))
        #expect(isClose(delta(sim.touch(0.98, start)), 0.05))
    }

    @Test func slidingDownBeginsASlideAndReportsNegativeDeltas() {
        var sim = Sim()
        sim.touch(0.02, 0.5)
        #expect(sim.touch(0.02, 0.5 - mmY(4)) == [.slideBegan(.left)])
        let events = sim.touch(0.02, 0.5 - mmY(4) - 0.08)
        #expect(isClose(delta(events), -0.1))
    }

    @Test func jitterOnAStillFingerReportsNothing() {
        var sim = Sim()
        let start = sim.beginSlide(.right)
        // Ten times the measured jitter of 0.0002 would be needed to get through.
        for i in 0..<2000 {
            let wobbleY = [0.0002, -0.0002, 0.0001, 0][i % 4]
            let wobbleX = [-0.0002, 0.0002, 0][i % 3]
            #expect(sim.touch(0.98 + wobbleX, start + wobbleY) == [])
        }
        #expect(sim.recognizer.isSliding)
    }

    @Test func deadbandBoundary() {
        var sim = Sim()
        let start = sim.beginSlide(.right)
        #expect(sim.touch(0.98, start + 0.0019) == [])
        #expect(sim.touch(0.98, start - 0.0019) == [])
        let events = sim.touch(0.98, start + 0.0021)
        #expect(events.count == 1)
        #expect(isClose(delta(events), 0.0021 / 0.8))
    }

    @Test func deadbandBoundaryIsTight() {
        var sim = Sim()
        let start = sim.beginSlide(.right)
        #expect(sim.touch(0.98, start + 0.00199) == [])
        #expect(sim.touch(0.98, start + 0.00201).count == 1)
        #expect(sim.touch(0.98, start + 0.00201 - 0.00199) == [])
        #expect(sim.touch(0.98, start + 0.00201 - 0.00201).count == 1)
    }

    @Test func movementBelowTheDeadbandIsCarriedForwardNotLost() {
        var sim = Sim()
        let start = sim.beginSlide(.right)
        var all: [GestureEvent] = []
        // Steps of 0.0007: two are under the deadband (0.0014), the third gets through (0.0021).
        for step in 1...31 {
            let events = sim.touch(0.98, start + 0.0007 * Double(step))
            #expect(events.count == (step % 3 == 0 ? 1 : 0))
            all += events
        }
        #expect(deltas(all).count == 10)
        for delta in deltas(all) { #expect(isClose(delta, 0.0021 / 0.8)) }
        // 31 steps were made, 30 were reported: one step (0.0007, under the deadband) is still unreported.
        #expect(isClose(deltas(all).reduce(0, +), 0.0210 / 0.8))
        // Two more steps and the carried step comes out with them.
        #expect(sim.touch(0.98, start + 0.0007 * 32) == [])
        let last = sim.touch(0.98, start + 0.0007 * 33)
        #expect(isClose(delta(last), 0.0021 / 0.8))
    }

    @Test func aStillFingerNearTheDeadbandDoesNotChatter() {
        var sim = Sim()
        let start = sim.beginSlide(.right)
        // Jitter that crosses the deadband once reports once, then the jitter back is under the deadband.
        #expect(sim.touch(0.98, start + 0.0019) == [])
        #expect(sim.touch(0.98, start + 0.0021).count == 1)
        for _ in 0..<200 {
            #expect(sim.touch(0.98, start + 0.0019) == [])
            #expect(sim.touch(0.98, start + 0.0021) == [])
        }
    }

    @Test func deltasAlwaysAddUpToTheTravelFromTheReference() {
        // A seeded random walk: at every frame the reported sum is within the deadband of the true travel.
        var rng = SplitMix64(seed: 0xED6E)
        var settings = Settings()
        settings.travelForFullRange = 0.6
        var sim = Sim(settings)
        let start = sim.beginSlide(.left)
        var y = start
        var sum = 0.0
        for _ in 0..<20_000 {
            y += Double.random(in: -0.004...0.004, using: &rng)
            y = min(max(y, 0), 1)
            let x = Double.random(in: 0...0.15, using: &rng) // wandering up to 18 mm sideways changes nothing
            sum += deltas(sim.touch(x, y)).reduce(0, +)
            #expect(abs(sum * 0.6 - (y - start)) < Tuning.slideDeadband + 1e-9)
        }
        #expect(sim.lift() == [.slideEnded(.left)])
    }

    @Test func aSlideKeepsGoingWhileTheFingerWandersALittleSideways() {
        var sim = Sim()
        let start = sim.beginSlide(.right)
        // 18 mm in from where it landed, well outside the strip, and up to the top.
        var events = sim.glide(from: (0.98, start), to: (0.98 - mmX(18), 0.99), frames: 50)
        #expect(events.count == deltas(events).count)
        #expect(isClose(deltas(events).reduce(0, +), (0.99 - start) / 0.8))
        #expect(sim.recognizer.isSliding)
        // Purely sideways movement reports nothing.
        events = sim.glide(from: (0.98 - mmX(18), 0.99), to: (0.98, 0.99), frames: 50)
        #expect(events == [])
        #expect(sim.lift() == [.slideEnded(.right)])
        #expect(!sim.recognizer.isSliding)
    }

    @Test func aSlideEndsOnceTheFingerLeavesTheEdgeForTheMiddleOfThePad() {
        // The finger is moving the pointer now, so the slide ends and the cursor is given back.
        for edge in Edge.allCases {
            var sim = Sim()
            let start = sim.beginSlide(edge)
            let landX = edge == .right ? 0.98 : 0.02
            let inward: Double = edge == .right ? -1 : 1
            #expect(sim.touch(landX + inward * mmX(19.9), start) == [])
            #expect(sim.recognizer.isSliding)
            #expect(sim.touch(landX + inward * mmX(20.1), start) == [.slideEnded(edge)])
            #expect(!sim.recognizer.isSliding)
            // Nothing more from this finger, wherever it goes, including back to the edge.
            #expect(sim.glide(from: (landX + inward * mmX(20.1), start), to: (landX, 0.9), frames: 20) == [])
            #expect(sim.lift() == [])
            // The next touch is a fresh landing.
            #expect(sim.touch(landX, 0.5) == [.edgeTouchBegan(edge)])
        }
    }

    @Test func aCandidateIsCancelledAfterSixMillimetresSidewaysHoweverFarItWentUp() {
        // 8 mm up and 5.9 mm sideways: ratio 1.36, so not a slide, and vertical is larger, so the old rule
        // alone would keep it a candidate for ever. Past 6 mm sideways it is a pointer move.
        var sim = Sim()
        #expect(sim.touch(0.98, 0.5) == [.edgeTouchBegan(.right)])
        #expect(sim.touch(0.98 - mmX(5.9), 0.5 + mmY(8)) == [])
        #expect(sim.touch(0.98 - mmX(6.1), 0.5 + mmY(8)) == [.edgeTouchCancelled(.right)])
        // Bending upward afterwards starts nothing.
        #expect(sim.glide(from: (0.98 - mmX(6.1), 0.5 + mmY(8)), to: (0.98 - mmX(6.1), 0.95), frames: 20) == [])
        #expect(sim.lift() == [])
    }

    @Test func aSlideEndsWhenTheFingerLifts() {
        var sim = Sim()
        sim.beginSlide(.right)
        #expect(sim.lift() == [.slideEnded(.right)])
        #expect(!sim.recognizer.isSliding)
        #expect(sim.lift() == [])
    }

    @Test func aSlideEndsWhenTheFingerStopsTouching() {
        var sim = Sim()
        let start = sim.beginSlide(.right)
        // Lifting contacts keep arriving with a position; none of it may be reported.
        #expect(sim.frame([hover(0.98, start + 0.1)]) == [.slideEnded(.right)])
        #expect(sim.frame([hover(0.98, start + 0.2)]) == [])
        #expect(sim.lift() == [])
    }

    @Test func aSlideEndsWhenTheFingerGoesMissing() {
        var sim = Sim()
        sim.beginSlide(.right, id: 7)
        // No lifting frames and no empty frame: the id is just gone, another hovering contact is reported.
        #expect(sim.frame([hover(0.5, 0.5, id: 9)]) == [.slideEnded(.right)])
    }

    @Test func aHoveringSecondContactDoesNotInterruptASlide() {
        var sim = Sim()
        let start = sim.beginSlide(.right)
        let events = sim.frame([finger(0.98, start + 0.04), hover(0.4, 0.4, id: 2)])
        #expect(isClose(delta(events), 0.05))
        #expect(sim.recognizer.isSliding)
    }

    @Test func isSlidingIsTrueExactlyBetweenBeganAndEnded() {
        var sim = Sim()
        #expect(!sim.recognizer.isSliding)
        sim.touch(0.98, 0.5)
        #expect(!sim.recognizer.isSliding)
        sim.touch(0.98, 0.5 + mmY(2.9))
        #expect(!sim.recognizer.isSliding)
        sim.touch(0.98, 0.5 + mmY(3.1))
        #expect(sim.recognizer.isSliding)
        sim.touch(0.98, 0.7)
        #expect(sim.recognizer.isSliding)
        sim.lift()
        #expect(!sim.recognizer.isSliding)
    }

    @Test func slideAfterSlideStartsFromANewReference() {
        var sim = Sim()
        var start = sim.beginSlide(.right)
        sim.touch(0.98, start + 0.1)
        #expect(sim.lift() == [.slideEnded(.right)])
        start = sim.beginSlide(.left)
        #expect(isClose(delta(sim.touch(0.02, start + 0.04)), 0.05))
        #expect(sim.lift() == [.slideEnded(.left)])
    }
}

/// A small, fast, seedable generator so the random tests are the same on every run.
struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

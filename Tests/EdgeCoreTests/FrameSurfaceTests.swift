import Testing
@testable import EdgeCore

// Two trackpads of different sizes (the built-in one and a Magic Trackpad) feed one recognizer. Each frame
// carries the size of the trackpad it came from, and millimetre rules are measured on that trackpad.

@Suite struct FrameSurfaceTests {
    /// A recognizer that starts out believing in the built-in trackpad, as the app's does.
    private func simOnBuiltIn(_ settings: Settings = allSingleCorners()) -> Sim {
        Sim(settings, surface: realSurface)
    }

    @Test func aCornerSquareIsFourteenMillimetresOnTheMagicTrackpad() {
        var sim = simOnBuiltIn(edgesOff(allSingleCorners()))
        sim.carried = magicSurface
        // 16 mm in from both sides is outside a 14 mm square. Measured with the built-in trackpad's size
        // it would read as 12.5 mm and count as inside.
        let outside = point(in: .topRight, fromSideMM: 16, fromEndMM: 16, on: magicSurface)
        #expect(sim.tap(outside.x, outside.y) == [])
        let inside = point(in: .topRight, fromSideMM: 12, fromEndMM: 12, on: magicSurface)
        #expect(sim.tap(inside.x, inside.y) == [.cornerTouchBegan(.topRight), .cornerTapped(.topRight, action: .mute)])
    }

    @Test func aSlideStartsAfterThreeMillimetresOnTheMagicTrackpad() {
        var sim = simOnBuiltIn(Settings())
        sim.carried = magicSurface
        #expect(sim.touch(0.98, 0.5) == [.edgeTouchBegan(.right)])
        #expect(sim.touch(0.98, 0.5 + mmY(2.5, on: magicSurface)) == [])
        // 3.5 mm of real travel. Measured with the built-in trackpad's height it would read as 2.3 mm.
        #expect(sim.touch(0.98, 0.5 + mmY(3.5, on: magicSurface)).first == .slideBegan(.right))
        #expect(sim.recognizer.isSliding)
    }

    @Test func theRecognizerRemembersTheSizeAFrameCarried() {
        var sim = simOnBuiltIn()
        sim.carried = magicSurface
        sim.touch(0.5, 0.5)
        #expect(sim.recognizer.surface == magicSurface)
        // Frames that carry no size (the empty frame that closes a touch) leave it alone.
        sim.carried = nil
        sim.lift()
        #expect(sim.recognizer.surface == magicSurface)
    }

    @Test func movingFromOneTrackpadToTheOtherBetweenTouchesLosesNothing() {
        var sim = simOnBuiltIn(edgesOff(allSingleCorners()))
        sim.carried = realSurface
        let onBuiltIn = cornerOnly(.topRight, on: realSurface)
        #expect(sim.tap(onBuiltIn.x, onBuiltIn.y) == [.cornerTouchBegan(.topRight), .cornerTapped(.topRight, action: .mute)])
        // The very next touch is on the Magic Trackpad. It is a landing like any other.
        sim.carried = magicSurface
        let onMagic = cornerOnly(.topRight, on: magicSurface)
        #expect(sim.tap(onMagic.x, onMagic.y, after: 0.5) == [.cornerTouchBegan(.topRight), .cornerTapped(.topRight, action: .mute)])
        // And back again.
        sim.carried = realSurface
        #expect(sim.tap(onBuiltIn.x, onBuiltIn.y, after: 0.5) == [.cornerTouchBegan(.topRight), .cornerTapped(.topRight, action: .mute)])
    }

    @Test func aSlideOnEachTrackpadInTurn() {
        var sim = simOnBuiltIn(Settings())
        for surface in [magicSurface, realSurface, magicSurface] {
            sim.carried = surface
            #expect(sim.touch(0.98, 0.3, after: 0.5) == [.edgeTouchBegan(.right)])
            let events = sim.glide(from: (0.98, 0.3), to: (0.98, 0.7), frames: 30)
            #expect(events.first == .slideBegan(.right))
            var total = 0.0
            for case .slideChanged(.right, let delta) in events { total += delta }
            // 0.4 of the height, less the 3 mm used up starting, over the 0.8 that is the full range.
            let expected = (0.4 - mmY(3, on: surface)) / 0.8
            #expect(abs(total - expected) < 0.02, "slid \(total), expected about \(expected)")
            #expect(sim.lift() == [.slideEnded(.right)])
        }
    }

    @Test func theFirstTapOnOneTrackpadIsNotHalfADoubleTapOnTheOther() {
        var sim = simOnBuiltIn(edgesOff(allDoubleCorners()))
        sim.carried = realSurface
        let onBuiltIn = cornerOnly(.topLeft, on: realSurface)
        #expect(sim.tap(onBuiltIn.x, onBuiltIn.y) == [])
        sim.carried = magicSurface
        let onMagic = cornerOnly(.topLeft, on: magicSurface)
        // In time for a double tap, but on another trackpad: a first tap again, silent.
        #expect(sim.tap(onMagic.x, onMagic.y, after: 0.15) == [])
        // The second tap on the same trackpad completes the pair.
        #expect(sim.tap(onMagic.x, onMagic.y, after: 0.15).last == .cornerTapped(.topLeft, action: allDoubleCorners().binding(for: .topLeft).action))
    }

    @Test func aSizeThatChangesUnderAFingerClosesTheGesture() {
        // The touch source never does this (an empty frame separates two trackpads), but the recognizer
        // must stay legal if it happens.
        var sim = simOnBuiltIn(Settings())
        sim.carried = realSurface
        sim.touch(0.98, 0.5)
        sim.carried = magicSurface
        #expect(sim.touch(0.98, 0.5) == [.edgeTouchCancelled(.right)])
        #expect(sim.glide(from: (0.98, 0.5), to: (0.98, 0.9), frames: 20) == [])
        #expect(sim.lift() == [])
        #expect(sim.touch(0.98, 0.5) == [.edgeTouchBegan(.right)])
    }

    @Test(arguments: [SurfaceSize(widthMM: 0, heightMM: 110), SurfaceSize(widthMM: .nan, heightMM: 110),
                      SurfaceSize(widthMM: 156, heightMM: -1), SurfaceSize(widthMM: .infinity, heightMM: 110)])
    func aSizeThatCannotBeUsedIsNotAdopted(bad: SurfaceSize) {
        var sim = simOnBuiltIn(Settings())
        sim.carried = realSurface
        let start = sim.beginSlide(.right)
        sim.carried = bad
        // The slide carries on, measured as before.
        #expect(sim.touch(0.98, start + 0.04).count == 1)
        #expect(sim.recognizer.isSliding)
        #expect(sim.recognizer.surface == realSurface)
        #expect(sim.lift() == [.slideEnded(.right)])
    }

    /// A frame that carries a size must behave exactly as assigning `surface` and then sending the frame
    /// without one, whatever the input.
    @Test(arguments: [UInt64(1), 2, 3, 4])
    func carryingASizeIsTheSameAsAssigningIt(seed: UInt64) {
        var rng = SplitMix(seed: seed)
        let settings = allSingleCorners()
        var carrying = GestureRecognizer(settings: settings, surface: realSurface)
        var assigning = GestureRecognizer(settings: settings, surface: realSurface)
        let sizes = [realSurface, magicSurface, testSurface]
        var size = realSurface
        var time = 10.0
        var position = (x: 0.98, y: 0.5)
        var down = false
        for _ in 0..<40_000 {
            time += 0.008
            let roll = Double.random(in: 0..<1, using: &rng)
            if roll < 0.01 { size = sizes[Int.random(in: 0..<sizes.count, using: &rng)] }
            if roll > 0.97 { down.toggle() }
            if down, roll > 0.9 {
                // A new landing somewhere the rules care about, or anywhere.
                let spots: [(Double, Double)] = [(0.98, 0.5), (0.02, 0.5), (0.95, 0.95), (0.05, 0.95), (0.5, 0.5)]
                position = roll > 0.93 ? spots[Int.random(in: 0..<spots.count, using: &rng)]
                                       : (Double.random(in: 0...1, using: &rng), Double.random(in: 0...1, using: &rng))
            } else if down {
                position.x = min(max(position.x + Double.random(in: -0.004...0.004, using: &rng), 0), 1)
                position.y = min(max(position.y + Double.random(in: -0.02...0.02, using: &rng), 0), 1)
            }
            let touches = down ? [finger(position.x, position.y)] : []
            let withSize = carrying.process(TouchFrame(timestamp: time, touches: touches, surface: size))
            assigning.surface = size
            let assigned = assigning.process(TouchFrame(timestamp: time, touches: touches))
            #expect(withSize == assigned)
            if withSize != assigned { return }
        }
    }
}

/// A small seeded generator so a failure can be replayed.
private struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed &* 0x9E3779B97F4A7C15 &+ 0xD1B54A32D192ED03 }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

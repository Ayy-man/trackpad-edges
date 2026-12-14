// `TrackpadEdges --watch [--seconds N]`: a dry run on the real trackpads. The real gesture engine reads the
// real frames with the saved settings and one line is printed per touch saying what it made of it. Nothing
// is changed (no volume, no brightness, no keys, no cursor) and no permission is needed. The app's own
// extra filters (typing just now, the button held down) are not part of this.

import Foundation
import EdgeCore
import EdgeSystem

enum Watch {
    /// One touch, from the first finger down to the pad being empty again.
    private struct Touch {
        var start: TimeInterval
        var surface: SurfaceSize
        var firstID: Int32
        var landX: Double
        var landY: Double
        var lastX: Double
        var lastY: Double
        var peakSize: Double
        var mostFingers: Int
        var events: [String] = []
        var slideTotal: [Edge: Double] = [:]
    }

    /// What one trackpad reported over the whole run.
    private struct PadTotals {
        var frames = 0
        var touches = 0
        var minX = 1.0, maxX = 0.0, minY = 1.0, maxY = 0.0
        var firstTime: TimeInterval?
        var lastTime: TimeInterval = 0
    }

    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var recognizer: GestureRecognizer
        var surface: SurfaceSize
        var touch: Touch?
        var origin: TimeInterval?
        var pads: [String: PadTotals] = [:]
        var eventCount = 0

        init(settings: Settings, surface: SurfaceSize) {
            recognizer = GestureRecognizer(settings: settings, surface: surface)
            self.surface = surface
        }
    }

    static func run(arguments: [String]) -> Never {
        var seconds = 30.0
        if let index = arguments.firstIndex(of: "--seconds"), index + 1 < arguments.count,
           let value = Double(arguments[index + 1]), value > 0 {
            seconds = min(value, 600)
        }
        setvbuf(stdout, nil, _IOLBF, 0)

        let settings = SettingsStore(defaults: .standard).load()
        let source = SystemServices.live().touch
        let state = State(settings: settings, surface: source.surface ?? .fallback)

        print("Trackpad Edges dry run: \(Int(seconds)) s, nothing is changed.")
        print("  left edge \(settings.leftEdge), right edge \(settings.rightEdge), edge strip \(String(format: "%.0f", settings.edgeWidth * 100))% of the width, corners \(String(format: "%.0f", settings.cornerSizeMM)) mm")
        print("  top left \(describe(settings.topLeft)), top right \(describe(settings.topRight)), bottom left \(describe(settings.bottomLeft)), bottom right \(describe(settings.bottomRight))")

        source.onFrame = { frame in handle(frame, state: state) }
        guard source.start() else {
            print("No trackpad could be started.")
            exit(1)
        }
        Thread.sleep(forTimeInterval: seconds)
        source.stop()
        source.onFrame = nil

        state.lock.lock()
        if let touch = state.touch { report(touch, end: nil, state: state) }
        print("")
        if state.pads.isEmpty { print("No touches during the run.") }
        for (name, pad) in state.pads.sorted(by: { $0.key < $1.key }) {
            let span = max((pad.lastTime - (pad.firstTime ?? pad.lastTime)), 0)
            print("\(name): \(pad.touches) touches, \(pad.frames) frames with a finger down"
                  + String(format: ", x from %.3f to %.3f, y from %.3f to %.3f", pad.minX, pad.maxX, pad.minY, pad.maxY)
                  + (span > 0 ? String(format: " (over %.0f s)", span) : ""))
        }
        print("\(state.eventCount) gesture events in all.")
        state.lock.unlock()
        exit(0)
    }

    private static func describe(_ binding: CornerBinding) -> String {
        binding.action == .none ? "none" : "\(binding.action) on a \(binding.tap) tap"
    }

    private static func name(_ surface: SurfaceSize) -> String {
        String(format: "pad %.0f x %.0f mm", surface.widthMM, surface.heightMM)
    }

    private static func handle(_ frame: TouchFrame, state: State) {
        state.lock.lock()
        defer { state.lock.unlock() }
        if let size = frame.surface { state.surface = size }
        let surface = state.surface
        if state.origin == nil { state.origin = frame.timestamp }
        let fingers = frame.touches.filter(\.isTouching)

        if !fingers.isEmpty {
            var pad = state.pads[name(surface), default: PadTotals()]
            pad.frames += 1
            if pad.firstTime == nil { pad.firstTime = frame.timestamp }
            pad.lastTime = frame.timestamp
            for finger in fingers {
                pad.minX = min(pad.minX, finger.x); pad.maxX = max(pad.maxX, finger.x)
                pad.minY = min(pad.minY, finger.y); pad.maxY = max(pad.maxY, finger.y)
            }
            if state.touch == nil {
                pad.touches += 1
                let first = fingers[0]
                state.touch = Touch(start: frame.timestamp, surface: surface, firstID: first.id,
                                    landX: first.x, landY: first.y, lastX: first.x, lastY: first.y,
                                    peakSize: first.size, mostFingers: fingers.count)
            }
            state.pads[name(surface)] = pad
            if var touch = state.touch {
                touch.mostFingers = max(touch.mostFingers, fingers.count)
                if let first = fingers.first(where: { $0.id == touch.firstID }) {
                    touch.lastX = first.x; touch.lastY = first.y
                    touch.peakSize = max(touch.peakSize, first.size)
                }
                state.touch = touch
            }
        }

        let events = state.recognizer.process(frame)
        state.eventCount += events.count
        var loose: [String] = []
        for event in events {
            if case .slideChanged(let edge, let delta) = event {
                state.touch?.slideTotal[edge, default: 0] += delta
                continue
            }
            if state.touch != nil { state.touch?.events.append("\(event)") } else { loose.append("\(event)") }
        }
        if !loose.isEmpty { print("          (between touches) " + loose.joined(separator: ", ")) }

        if fingers.isEmpty, let touch = state.touch {
            report(touch, end: frame.timestamp, state: state)
            state.touch = nil
        }
    }

    /// Call with the lock held.
    private static func report(_ touch: Touch, end: TimeInterval?, state: State) {
        let width = touch.surface.widthMM, height = touch.surface.heightMM
        let fromLeft = touch.landX * width, fromRight = (1 - touch.landX) * width
        let fromBottom = touch.landY * height, fromTop = (1 - touch.landY) * height
        let side = fromLeft <= fromRight ? String(format: "%.1f mm from the left", fromLeft) : String(format: "%.1f mm from the right", fromRight)
        let end2 = fromBottom <= fromTop ? String(format: "%.1f mm from the bottom", fromBottom) : String(format: "%.1f mm from the top", fromTop)
        let duration = end.map { String(format: "%.2f s", $0 - touch.start) } ?? "still down"
        let moved = String(format: "moved %+.1f across, %+.1f up (mm)", (touch.lastX - touch.landX) * width, (touch.lastY - touch.landY) * height)
        var outcome = touch.events
        for (edge, total) in touch.slideTotal.sorted(by: { "\($0.key)" < "\($1.key)" }) {
            outcome.append(String(format: "%@ slide total %+.0f%%", "\(edge)", total * 100))
        }
        let at = String(format: "%6.2f s", touch.start - (state.origin ?? touch.start))
        print("\(at)  \(name(touch.surface))  landed \(side), \(end2)  \(duration)  \(moved)  size \(String(format: "%.2f", touch.peakSize))"
              + (touch.mostFingers > 1 ? "  \(touch.mostFingers) fingers" : ""))
        print("          -> " + (outcome.isEmpty ? "nothing" : outcome.joined(separator: ", ")))
    }
}

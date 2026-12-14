// OWNER: system agent. This stub only lets the other targets compile; replace all of it.

import Foundation
import CoreGraphics
import EdgeCore

extension SystemServices {
    /// The real machine.
    public static func live() -> SystemServices {
        let s = Stub()
        return SystemServices(touch: s, volume: s, brightness: s, mediaKeys: s, cursor: s, haptics: s)
    }
}

/// Command line checks of the system layer, run as `TrackpadEdges --diagnose`.
/// Prints what it finds and returns a process exit code (0 = every check passed).
public func runDiagnostics(arguments: [String]) -> Int32 {
    print("diagnostics not built yet")
    return 1
}

private final class Stub: TouchSourcing, VolumeControlling, BrightnessControlling, MediaKeySending, CursorGuarding, HapticTicking {
    var onFrame: ((TouchFrame) -> Void)?
    var surface: SurfaceSize? { nil }
    var isRunning: Bool { false }
    func start() -> Bool { false }
    func stop() {}
    func restart() -> Bool { false }
    var volume: Double? { nil }
    func setVolume(_ value: Double) -> Double? { nil }
    var isMuted: Bool? { nil }
    func setMuted(_ muted: Bool) -> Bool? { nil }
    var brightness: Double? { nil }
    func setBrightness(_ value: Double) -> Double? { nil }
    var displayID: CGDirectDisplayID? { nil }
    func send(_ key: MediaKey) -> Bool { false }
    var isTrusted: Bool { false }
    func requestTrust() {}
    func activate() {}
    func noteAnchor() {}
    func beginFreeze() {}
    func holdFreeze() {}
    func endFreeze() {}
    func beginClickHold(timeout seconds: TimeInterval) {}
    func endClickHold(grace: TimeInterval) {}
    func tick() {}
}

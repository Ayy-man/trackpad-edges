// OWNER: gesture agent. This stub only fixes the public surface so the other targets compile.

import Foundation

/// Turns touch frames into gesture events. A value type with no timers and no clock of its own:
/// time only advances through the timestamps of the frames it is fed, so it is fully deterministic.
public struct GestureRecognizer: Sendable {
    public var settings: Settings
    public var surface: SurfaceSize

    public init(settings: Settings = Settings(), surface: SurfaceSize = .fallback) {
        self.settings = settings.clamped()
        self.surface = surface
    }

    /// True between `slideBegan` and `slideEnded`.
    public var isSliding: Bool { false }

    /// Feed every frame, in order, including empty ones.
    public mutating func process(_ frame: TouchFrame) -> [GestureEvent] { [] }

    /// Drop any gesture in progress and return the events that close it (`slideEnded`, `...Cancelled`).
    /// Call when the app is disabled, the settings change, or the Mac sleeps.
    public mutating func reset() -> [GestureEvent] { [] }

    /// Replace the settings. Closes any gesture in progress, like `reset()`.
    public mutating func update(settings: Settings) -> [GestureEvent] {
        self.settings = settings.clamped()
        return reset()
    }
}

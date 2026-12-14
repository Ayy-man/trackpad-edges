// The system layer's public surface. The app target uses only what is declared here.
// FROZEN: do not change this file without the lead's say-so.

import Foundation
import CoreGraphics
import EdgeCore

/// Raw trackpad frames from the built-in trackpad (and any Magic Trackpad).
public protocol TouchSourcing: AnyObject {
    /// Called for every frame, on a background thread, in order. Set before `start()`.
    var onFrame: ((TouchFrame) -> Void)? { get set }
    /// Size of the built-in trackpad (else the first one found), or nil if there is none. Only a starting
    /// value: each frame carries the size of the trackpad it came from.
    var surface: SurfaceSize? { get }
    /// True if at least one trackpad is streaming.
    var isRunning: Bool { get }
    /// Starts streaming. Returns false if no trackpad could be started. Safe to call twice.
    @discardableResult func start() -> Bool
    func stop()
    /// Stop, look for devices again, start. Call after wake from sleep and when devices change.
    @discardableResult func restart() -> Bool
}

/// The default output device's volume. All calls on the main thread.
public protocol VolumeControlling: AnyObject {
    /// 0...1, or nil if the current output device has no software volume (HDMI, some DACs).
    var volume: Double? { get }
    /// Clamps to 0...1. Returns the value now in effect, or nil if it could not be set.
    @discardableResult func setVolume(_ value: Double) -> Double?
    /// nil if the device has no mute control.
    var isMuted: Bool? { get }
    /// Returns the new state, or nil if it could not be set.
    @discardableResult func setMuted(_ muted: Bool) -> Bool?
}

/// One display's brightness: the built-in display until `aim(at:)` picks another. All calls on the main thread.
public protocol BrightnessControlling: AnyObject {
    /// 0...1, or nil if the display aimed at has no brightness the software can change.
    var brightness: Double? { get }
    /// Clamps to 0...1. Returns the value now in effect, or nil if it could not be set.
    @discardableResult func setBrightness(_ value: Double) -> Double?
    /// The display being controlled, so the level pill can appear on it.
    var displayID: CGDirectDisplayID? { get }
    /// Picks the display the calls above act on: the one that contains `point` (global display coordinates
    /// with the origin at the top left, as a `CGEvent` location), or the built-in display for nil. It stays
    /// picked until the next call. The first call also starts the search for external monitors.
    func aim(at point: CGPoint?)
}

public extension BrightnessControlling {
    func aim(at point: CGPoint?) {}
}

public enum MediaKey: Sendable { case playPause, nextTrack, previousTrack }

public protocol MediaKeySending: AnyObject {
    /// Presses and releases the media key, exactly as the keyboard's key would. Needs Accessibility.
    /// Returns false if the event could not be posted.
    @discardableResult func send(_ key: MediaKey) -> Bool
}

/// Keeps the cursor and stray clicks out of the way while a gesture is running.
/// Every method is safe to call from any thread and returns at once.
public protocol CursorGuarding: AnyObject {
    /// True if the app has the Accessibility permission. Without it the freeze still works by putting
    /// the cursor back, but apps still see the movement, and clicks cannot be held back.
    var isTrusted: Bool { get }
    /// Shows the system prompt that sends the user to Privacy & Security > Accessibility.
    func requestTrust()
    /// Installs the event tap if trusted. Safe to call again after the permission is granted.
    func activate()

    /// Remember where the cursor is now. Called on `edgeTouchBegan`.
    func noteAnchor()
    /// Put the cursor back at the anchor and hold it there until `endFreeze()`. Called on `slideBegan`.
    func beginFreeze()
    /// Call for every touch frame while frozen, so the hold stays tight.
    func holdFreeze()
    /// Let the cursor go. Called on `slideEnded`. Must leave the cursor responsive at once.
    func endFreeze()

    /// Swallow left clicks until `endClickHold()` or until `seconds` pass, whichever is first.
    /// Called on `cornerTouchBegan`. A button-down that was swallowed always has its button-up swallowed.
    func beginClickHold(timeout seconds: TimeInterval)
    /// Stop swallowing clicks after `grace` more seconds (covers a click that arrives just after the lift).
    func endClickHold(grace: TimeInterval)
}

public protocol HapticTicking: AnyObject {
    /// One light tick on the trackpad. Call on the main thread.
    func tick()
}

/// Everything the app needs from the machine.
public struct SystemServices {
    public var touch: TouchSourcing
    public var volume: VolumeControlling
    public var brightness: BrightnessControlling
    public var mediaKeys: MediaKeySending
    public var cursor: CursorGuarding
    public var haptics: HapticTicking

    public init(touch: TouchSourcing, volume: VolumeControlling, brightness: BrightnessControlling,
                mediaKeys: MediaKeySending, cursor: CursorGuarding, haptics: HapticTicking) {
        self.touch = touch; self.volume = volume; self.brightness = brightness
        self.mediaKeys = mediaKeys; self.cursor = cursor; self.haptics = haptics
    }
}

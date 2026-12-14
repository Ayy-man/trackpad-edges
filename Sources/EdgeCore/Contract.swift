// The shared contract. Every target codes against these types.
// FROZEN: do not change this file without the lead's say-so.

import Foundation

/// One contact on the trackpad surface in one frame.
public struct TouchPoint: Equatable, Sendable {
    /// Stable for the life of the contact (the driver's path id).
    public var id: Int32
    /// 0 at the left edge, 1 at the right edge.
    public var x: Double
    /// 0 at the bottom edge (nearest the user), 1 at the top edge (nearest the keyboard).
    public var y: Double
    /// True while the finger is pressed on the glass. False for hovering, lifting and lingering contacts.
    public var isTouching: Bool
    /// The driver's contact size (zTotal). A fingertip reads roughly 0.2 to 0.8; a palm reads well above 1.
    public var size: Double

    public init(id: Int32, x: Double, y: Double, isTouching: Bool, size: Double = 0.4) {
        self.id = id; self.x = x; self.y = y; self.isTouching = isTouching; self.size = size
    }
}

/// Every contact the trackpad reported at one instant. An empty `touches` means nothing is on the pad.
public struct TouchFrame: Equatable, Sendable {
    /// Seconds, monotonic. Only differences matter.
    public var timestamp: TimeInterval
    public var touches: [TouchPoint]
    /// Size of the trackpad this frame came from, or nil if the source does not say. With a Magic Trackpad
    /// next to the built-in one, each frame carries its own trackpad's size.
    public var surface: SurfaceSize?

    public init(timestamp: TimeInterval, touches: [TouchPoint], surface: SurfaceSize? = nil) {
        self.timestamp = timestamp; self.touches = touches; self.surface = surface
    }
}

public enum Edge: String, Codable, CaseIterable, Sendable { case left, right }

public enum Corner: String, Codable, CaseIterable, Sendable { case topLeft, topRight, bottomLeft, bottomRight }

public enum EdgeAction: String, Codable, CaseIterable, Sendable { case none, volume, brightness }

public enum CornerAction: String, Codable, CaseIterable, Sendable { case none, playPause, mute, nextTrack, previousTrack }

public enum TapKind: String, Codable, CaseIterable, Sendable { case single, double }

public struct CornerBinding: Codable, Equatable, Sendable {
    public var action: CornerAction
    public var tap: TapKind
    public init(action: CornerAction = .none, tap: TapKind = .single) { self.action = action; self.tap = tap }
}

/// Everything the user can change. Stored as JSON in UserDefaults under `Settings.defaultsKey`.
public struct Settings: Codable, Equatable, Sendable {
    public static let defaultsKey = "settings.v1"

    public var enabled: Bool = true
    public var leftEdge: EdgeAction = .brightness
    public var rightEdge: EdgeAction = .volume
    public var topLeft: CornerBinding = CornerBinding(action: .playPause, tap: .double)
    public var topRight: CornerBinding = CornerBinding(action: .mute, tap: .single)
    public var bottomLeft: CornerBinding = CornerBinding()
    public var bottomRight: CornerBinding = CornerBinding()

    /// Width of each edge strip as a fraction of the trackpad's width. Allowed range 0.02...0.15.
    public var edgeWidth: Double = 0.05
    /// Side of each corner square in millimetres. Allowed range 6...25.
    public var cornerSizeMM: Double = 14
    /// Fraction of the trackpad's height a finger travels to go from 0% to 100%. Allowed range 0.3...2.0.
    public var travelForFullRange: Double = 0.8
    /// False: sliding up raises the level. True: sliding up lowers it.
    public var invertDirection: Bool = false
    public var showLevelPill: Bool = true
    public var hapticFeedback: Bool = true

    public init() {}

    public func action(for edge: Edge) -> EdgeAction {
        switch edge { case .left: return leftEdge; case .right: return rightEdge }
    }

    public func binding(for corner: Corner) -> CornerBinding {
        switch corner {
        case .topLeft: return topLeft
        case .topRight: return topRight
        case .bottomLeft: return bottomLeft
        case .bottomRight: return bottomRight
        }
    }

    public mutating func setBinding(_ binding: CornerBinding, for corner: Corner) {
        switch corner {
        case .topLeft: topLeft = binding
        case .topRight: topRight = binding
        case .bottomLeft: bottomLeft = binding
        case .bottomRight: bottomRight = binding
        }
    }

    /// The same settings with every number pulled into its allowed range.
    public func clamped() -> Settings {
        var s = self
        s.edgeWidth = min(max(s.edgeWidth, 0.02), 0.15)
        s.cornerSizeMM = min(max(s.cornerSizeMM, 6), 25)
        s.travelForFullRange = min(max(s.travelForFullRange, 0.3), 2.0)
        return s
    }
}

/// Physical size of the trackpad surface, needed to compare sideways and vertical travel in millimetres.
public struct SurfaceSize: Equatable, Sendable {
    public var widthMM: Double
    public var heightMM: Double
    public init(widthMM: Double, heightMM: Double) { self.widthMM = widthMM; self.heightMM = heightMM }
    /// A 14 or 16 inch MacBook Pro reports about 122 x 74 mm.
    public static let fallback = SurfaceSize(widthMM: 122, heightMM: 74)
}

/// What the recognizer reports. Events for one touch always arrive in a legal order:
///
///   edgeTouchBegan -> (edgeTouchCancelled | slideBegan -> slideChanged* -> slideEnded)
///   cornerTouchBegan -> (cornerTouchCancelled | cornerTapped)
///
/// A touch that lands where a corner square overlaps an edge strip may open both sequences at once.
/// When it turns into a slide the corner sequence is cancelled first, and the other way round.
public enum GestureEvent: Equatable, Sendable {
    /// A lone finger landed in an edge strip that has an action. It may become a slide.
    /// The app records the cursor position here so it can put the cursor back if a slide starts.
    case edgeTouchBegan(Edge)
    /// That finger did not become a slide (it lifted, wandered inward, or another finger landed).
    case edgeTouchCancelled(Edge)
    /// The finger has travelled far enough along the edge. From here the cursor is frozen.
    case slideBegan(Edge)
    /// `delta` is the signed change since the previous slide event, as a fraction of the full 0...1 range.
    /// It already includes `travelForFullRange` and `invertDirection`. Positive raises the level.
    /// The travel that was used up reaching the start threshold is not included.
    case slideChanged(Edge, delta: Double)
    case slideEnded(Edge)
    /// A lone finger landed in a corner square that has an action. Clicks should be held back from now.
    /// For a `.double` corner the first tap of the pair is silent (no events at all, so its click still
    /// goes through); this fires when the second finger-down lands in the same corner in time.
    case cornerTouchBegan(Corner)
    /// It was not a tap: held too long, moved too far, or another finger landed.
    case cornerTouchCancelled(Corner)
    /// The tap (or the second tap of a double tap) completed. Fired on the frame the finger lifts.
    case cornerTapped(Corner, action: CornerAction)
}

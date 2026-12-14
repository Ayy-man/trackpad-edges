// OWNER: gesture agent. Every magic number the gesture engine uses lives here.

import Foundation

enum Tuning {
    /// Vertical travel from the landing point, in millimetres, at which an edge candidate becomes a slide.
    static let slideStartVerticalMM: Double = 3.0

    /// To become a slide, the vertical travel (mm) must be at least this many times the horizontal travel (mm).
    /// Keeps a diagonal swipe into the pad from being read as a slide along the edge.
    static let slideVerticalToHorizontalRatio: Double = 1.5

    /// An edge candidate is cancelled once its horizontal travel from the landing point exceeds this many
    /// millimetres and also exceeds its vertical travel: the finger is heading into the pad, not along the edge.
    static let edgeCancelHorizontalMM: Double = 3.0

    /// An edge candidate is also cancelled once it has travelled this many millimetres sideways, however far
    /// it has gone vertically. Without this a diagonal pointer move (too steep to cancel, too shallow to
    /// slide) stays a candidate indefinitely and can turn into a slide far from the edge.
    static let edgeCancelSidewaysMM: Double = 6.0

    /// A running slide ends once the finger is this many millimetres sideways from where it landed: the
    /// finger has left the edge and is moving the pointer, so the cursor must be given back.
    static let slideMaxSidewaysMM: Double = 20.0

    /// A contact larger than this (the driver's size figure) is a palm or the side of a hand, not a
    /// fingertip. A resting fingertip measured 0.44 on this hardware; the cutoff is set well above any
    /// fingertip so that a firm press or a thumb still counts. Not measured against real palms.
    static let maxFingerSize: Double = 2.0

    /// Unreported vertical movement, as a fraction of the pad's height, needed before `slideChanged` is emitted.
    /// Ten times the roughly 0.0002 jitter measured on a resting fingertip, so a still finger emits nothing.
    static let slideDeadband: Double = 0.002

    /// Longest time, in seconds, between a finger landing and lifting for the touch to count as a tap.
    static let tapMaxDuration: TimeInterval = 0.30

    /// Farthest, in millimetres (straight line), a finger may stray from its landing point and still be a tap.
    static let tapMaxStrayMM: Double = 2.5

    /// Longest time, in seconds, between the lift of a valid first tap and the landing of the second tap
    /// for the pair to count as a double tap.
    static let doubleTapMaxGap: TimeInterval = 0.40

    /// A gap between two frames longer than this, in seconds, while a sequence is open means frames were lost
    /// (the pad sends a frame every 8 ms while touched): the open sequence is closed and the frame starts fresh.
    static let maxFrameGap: TimeInterval = 1.0
}

// The real machine behind the protocols in Interfaces.swift.
//
//   TouchSource.swift   trackpad frames (MultitouchSupport)
//   Volume.swift        default output volume and mute (CoreAudio)
//   Brightness.swift    display brightness (DisplayServices)
//   MediaKeys.swift     media keys and the haptic tick (AppKit)
//   CursorGuard.swift   cursor freeze and click hold (CoreGraphics, event tap)
//   Diagnostics.swift   `TrackpadEdges --diagnose`

import Foundation
import EdgeCore

extension SystemServices {
    /// The real machine. The touch source and the cursor guard each wrap one process-wide object, so calling
    /// this more than once gives services that share the same trackpad stream and the same cursor state.
    public static func live() -> SystemServices {
        SystemServices(
            touch: LiveTouchSource(),
            volume: LiveVolume(),
            brightness: LiveBrightness(),
            mediaKeys: LiveMediaKeys(),
            cursor: LiveCursorGuard(),
            haptics: LiveHaptics())
    }
}

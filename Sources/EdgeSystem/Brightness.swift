// Display brightness. The built-in display and Apple's monitors go through the private DisplayServices
// framework (looked up with dlsym at run time); other monitors go through Monitors.swift.
//
// Signatures, read from the framework's code on macOS 27.3:
//   int  DisplayServicesGetBrightness(CGDirectDisplayID, float *)   writes a 32-bit float, 0 on success
//   int  DisplayServicesSetBrightness(CGDirectDisplayID, float)     takes a 32-bit float, 0 on success
//   bool DisplayServicesCanChangeBrightness(CGDirectDisplayID)

import Foundation
import CoreGraphics

struct DisplayServicesAPI {
    typealias Get = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    typealias Set = @convention(c) (CGDirectDisplayID, Float) -> Int32
    typealias CanChange = @convention(c) (CGDirectDisplayID) -> Bool

    static let path = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"

    let get: Get
    let set: Set
    let canChange: CanChange?

    /// nil if the framework, or its get or set function, is missing.
    static let shared: DisplayServicesAPI? = {
        guard let handle = dlopen(path, RTLD_NOW),
              let get = loadSymbol(handle, "DisplayServicesGetBrightness", as: Get.self),
              let set = loadSymbol(handle, "DisplayServicesSetBrightness", as: Set.self)
        else { return nil }
        return DisplayServicesAPI(get: get, set: set,
                                  canChange: loadSymbol(handle, "DisplayServicesCanChangeBrightness", as: CanChange.self))
    }()
}

/// Reads and writes on one named display.
enum DisplayBrightness {
    static func onlineDisplays() -> [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(UInt32(ids.count), &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(min(count, UInt32(ids.count)))))
    }

    /// The built-in display when it is online; otherwise the first online display whose brightness can be
    /// changed; otherwise nil. Worked out afresh on every call, because displays come and go.
    static func controlledDisplay() -> CGDirectDisplayID? {
        guard let api = DisplayServicesAPI.shared else { return nil }
        let online = onlineDisplays()
        if let builtIn = online.first(where: { CGDisplayIsBuiltin($0) != 0 }) { return builtIn }
        guard let canChange = api.canChange else { return nil }
        return online.first(where: { canChange($0) })
    }

    /// True for a display macOS itself can set the brightness of: the built-in one and Apple's own.
    static func isNative(_ display: CGDirectDisplayID) -> Bool {
        if CGDisplayIsBuiltin(display) != 0 { return true }
        return DisplayServicesAPI.shared?.canChange?(display) ?? false
    }

    /// The display that contains `point` (global coordinates, origin at the top left), if any.
    static func display(at point: CGPoint) -> CGDirectDisplayID? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 8)
        var count: UInt32 = 0
        guard CGGetDisplaysWithPoint(point, UInt32(ids.count), &ids, &count) == .success, count > 0 else { return nil }
        return ids[0]
    }

    /// The exact value the display reports, or nil if it could not be read.
    static func raw(of display: CGDirectDisplayID) -> Float? {
        guard let api = DisplayServicesAPI.shared else { return nil }
        var value: Float = 0
        guard api.get(display, &value) == 0, !value.isNaN else { return nil }
        return value
    }

    static func setRaw(_ value: Float, on display: CGDirectDisplayID) -> Bool {
        guard let api = DisplayServicesAPI.shared, !value.isNaN else { return false }
        return api.set(display, min(max(value, 0), 1)) == 0
    }
}

/// `BrightnessControlling` on the real displays: macOS's own call for the built-in display and Apple's
/// monitors, the monitor's control channel (Monitors.swift) for every other one.
final class LiveBrightness: BrightnessControlling {
    /// The display `aim(at:)` picked, or nil for the default.
    private var aimed: CGDirectDisplayID?

    private enum Target {
        case native(CGDirectDisplayID)
        case monitor(DDCMonitor)
        /// An external monitor with no control channel, or one that has not been found yet.
        case unreachable(CGDirectDisplayID)
    }

    /// Worked out afresh on every call, because displays come and go.
    private func target() -> Target? {
        if let aimed, DisplayBrightness.onlineDisplays().contains(aimed) {
            if DisplayBrightness.isNative(aimed) { return .native(aimed) }
            if let monitor = DDCMonitors.shared.monitor(for: aimed) { return .monitor(monitor) }
            return .unreachable(aimed)
        }
        return DisplayBrightness.controlledDisplay().map { .native($0) }
    }

    func aim(at point: CGPoint?) {
        DDCMonitors.shared.startIfNeeded()
        aimed = point.flatMap { DisplayBrightness.display(at: $0) }
        // Its own buttons or another app may have moved it since it was last asked.
        if case .monitor(let monitor)? = target() { monitor.refresh() }
    }

    var displayID: CGDirectDisplayID? {
        switch target() {
        case .native(let display)?, .unreachable(let display)?: return display
        case .monitor(let monitor)?: return monitor.displayID
        case nil: return nil
        }
    }

    var brightness: Double? {
        switch target() {
        case .native(let display)?:
            guard let value = DisplayBrightness.raw(of: display) else { return nil }
            return Double(min(max(value, 0), 1))
        case .monitor(let monitor)?:
            return monitor.brightness
        case .unreachable?, nil:
            return nil
        }
    }

    @discardableResult func setBrightness(_ value: Double) -> Double? {
        guard let wanted = unitClamped(value) else { return nil }
        switch target() {
        case .native(let display)?:
            guard DisplayBrightness.setRaw(Float(wanted), on: display) else { return nil }
            guard let now = DisplayBrightness.raw(of: display) else { return wanted }
            return Double(min(max(now, 0), 1))
        case .monitor(let monitor)?:
            return monitor.set(wanted)
        case .unreachable?, nil:
            return nil
        }
    }
}

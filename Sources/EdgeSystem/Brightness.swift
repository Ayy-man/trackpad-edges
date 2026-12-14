// Display brightness, through the private DisplayServices framework (looked up with dlsym at run time).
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

/// `BrightnessControlling` on the real display.
final class LiveBrightness: BrightnessControlling {
    var displayID: CGDirectDisplayID? { DisplayBrightness.controlledDisplay() }

    var brightness: Double? {
        guard let display = DisplayBrightness.controlledDisplay(), let value = DisplayBrightness.raw(of: display) else { return nil }
        return Double(min(max(value, 0), 1))
    }

    @discardableResult func setBrightness(_ value: Double) -> Double? {
        guard let target = unitClamped(value), let display = DisplayBrightness.controlledDisplay() else { return nil }
        guard DisplayBrightness.setRaw(Float(target), on: display) else { return nil }
        guard let now = DisplayBrightness.raw(of: display) else { return target }
        return Double(min(max(now, 0), 1))
    }
}

// Raw touch frames from the trackpads, through the private MultitouchSupport framework.
//
// Every private symbol is looked up with dlsym at run time, so there is no link-time dependency and a
// missing symbol turns into "no trackpad" instead of a crash.
//
// What the framework does, read from its code on macOS 27.3 (arm64e):
//   - MTDeviceStart(device, 0) opens the device and makes its own thread (mt_ThreadedMTEntry) with its own
//     run loop. The frame callback runs on that thread, whichever thread called MTDeviceStart.
//   - MTDeviceStop(device) asks that thread's run loop to stop and waits, polling every millisecond, until
//     it has. So it must never be called from inside the callback, and it cannot return while the callback
//     is still running: a frame handler that blocks holds up MTDeviceStop for as long as it blocks.
//   - A device holds at most four callbacks, MTRegisterContactFrameCallback does not check for duplicates,
//     and MTUnregisterContactFrameCallback removes one matching entry. So every register here is preceded
//     by removing any entry left behind.

import Foundation
import IOKit
import EdgeCore

typealias MTDeviceRef = UnsafeMutableRawPointer

/// `int callback(MTDeviceRef device, MTTouch *touches, int count, double timestamp, int frame)`
typealias MTContactCallback = @convention(c) (MTDeviceRef?, UnsafeMutableRawPointer?, Int32, Double, Int32) -> Int32

/// The MultitouchSupport functions this layer uses.
struct MultitouchAPI {
    typealias CreateList = @convention(c) () -> Unmanaged<CFArray>?
    typealias Register = @convention(c) (MTDeviceRef, MTContactCallback) -> Bool
    typealias Start = @convention(c) (MTDeviceRef, Int32) -> Int32
    typealias Stop = @convention(c) (MTDeviceRef) -> Int32
    typealias DeviceFlag = @convention(c) (MTDeviceRef) -> Bool
    typealias Dimensions = @convention(c) (MTDeviceRef, UnsafeMutablePointer<Int32>, UnsafeMutablePointer<Int32>) -> Int32
    typealias FamilyID = @convention(c) (MTDeviceRef, UnsafeMutablePointer<Int32>) -> Int32

    static let path = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"

    // Needed to stream at all. Without a way to stop a device it is never started.
    let createList: CreateList
    let register: Register
    let unregister: Register
    let start: Start
    let stop: Stop
    // Nice to have.
    let isRunning: DeviceFlag?
    let isBuiltIn: DeviceFlag?
    let dimensions: Dimensions?
    let familyID: FamilyID?

    /// nil if the framework or one of the needed symbols is missing. `loadFailure` says which.
    static let shared: MultitouchAPI? = load()
    nonisolated(unsafe) private(set) static var loadFailure: String?

    private static func load() -> MultitouchAPI? {
        guard let handle = dlopen(path, RTLD_NOW) else {
            loadFailure = "could not open MultitouchSupport"
            return nil
        }
        guard let createList = loadSymbol(handle, "MTDeviceCreateList", as: CreateList.self) else { loadFailure = "MTDeviceCreateList is missing"; return nil }
        guard let register = loadSymbol(handle, "MTRegisterContactFrameCallback", as: Register.self) else { loadFailure = "MTRegisterContactFrameCallback is missing"; return nil }
        guard let unregister = loadSymbol(handle, "MTUnregisterContactFrameCallback", as: Register.self) else { loadFailure = "MTUnregisterContactFrameCallback is missing"; return nil }
        guard let start = loadSymbol(handle, "MTDeviceStart", as: Start.self) else { loadFailure = "MTDeviceStart is missing"; return nil }
        guard let stop = loadSymbol(handle, "MTDeviceStop", as: Stop.self) else { loadFailure = "MTDeviceStop is missing"; return nil }
        return MultitouchAPI(
            createList: createList, register: register, unregister: unregister, start: start, stop: stop,
            isRunning: loadSymbol(handle, "MTDeviceIsRunning", as: DeviceFlag.self),
            isBuiltIn: loadSymbol(handle, "MTDeviceIsBuiltIn", as: DeviceFlag.self),
            dimensions: loadSymbol(handle, "MTDeviceGetSensorSurfaceDimensions", as: Dimensions.self),
            familyID: loadSymbol(handle, "MTDeviceGetFamilyID", as: FamilyID.self))
    }
}

/// Layout of one contact in the callback's array. Offsets checked on this machine; the struct is 96 bytes.
enum MTTouchLayout {
    static let stride = 96
    static let frame = 0        // Int32
    static let timestamp = 8    // Double
    static let pathID = 16      // Int32
    static let state = 20       // Int32
    static let x = 32           // Float, 0 at the left edge
    static let y = 36           // Float, 0 at the bottom edge
    static let size = 48        // Float (zTotal)
    /// The one state that means "finger on the glass".
    static let touchingState: Int32 = 4
    /// No trackpad reports anywhere near this many contacts; a larger count means the layout has changed.
    static let maxContacts = 32

    /// Reads the callback's contact array. Positions are pulled into 0...1; a contact whose position is not
    /// a number is left out. `count` in the result is how many array entries were looked at.
    static func read(_ touches: UnsafeRawPointer?, count: Int32) -> (points: [TouchPoint], anyTouching: Bool, count: Int) {
        guard let touches, count > 0 else { return ([], false, 0) }
        let contactCount = Int(min(count, Int32(maxContacts)))
        var points: [TouchPoint] = []
        points.reserveCapacity(contactCount)
        var anyTouching = false
        for index in 0..<contactCount {
            let contact = touches + index * stride
            let x = contact.loadUnaligned(fromByteOffset: MTTouchLayout.x, as: Float.self)
            let y = contact.loadUnaligned(fromByteOffset: MTTouchLayout.y, as: Float.self)
            guard x.isFinite, y.isFinite else { continue }
            let size = contact.loadUnaligned(fromByteOffset: MTTouchLayout.size, as: Float.self)
            let isTouching = contact.loadUnaligned(fromByteOffset: state, as: Int32.self) == touchingState
            anyTouching = anyTouching || isTouching
            points.append(TouchPoint(
                id: contact.loadUnaligned(fromByteOffset: pathID, as: Int32.self),
                x: Double(min(max(x, 0), 1)),
                y: Double(min(max(y, 0), 1)),
                isTouching: isTouching,
                size: size.isFinite ? Double(max(size, 0)) : 0))
        }
        return (points, anyTouching, contactCount)
    }
}

/// What is known about one multitouch device. Holds no pointer, so it is safe to keep and pass around.
struct MultitouchDeviceInfo {
    let builtIn: Bool
    let family: Int32?
    /// 0 when the framework would not say.
    let widthMM: Double
    let heightMM: Double
    /// nil for a trackpad; otherwise why this device is left alone.
    let ignoredBecause: String?
    var started = false

    var isTrackpad: Bool { ignoredBecause == nil }

    var surface: SurfaceSize? {
        widthMM > 0 && heightMM > 0 ? SurfaceSize(widthMM: widthMM, heightMM: heightMM) : nil
    }

    /// The framework lists every multitouch surface: trackpads, but also a Magic Mouse and the Touch Bar.
    /// Only trackpads may drive edge gestures.
    static func reasonToIgnore(family: Int32?, widthMM: Double, heightMM: Double) -> String? {
        if let family, family == 112 || family == 113 { return "Magic Mouse" }
        if widthMM > 0, heightMM > 0 {
            if widthMM < 60 || heightMM < 40 { return "surface too small to be a trackpad" }
            let aspect = widthMM / heightMM
            if aspect < 1.0 || aspect > 2.5 { return "surface is not trackpad shaped" }
        }
        return nil
    }
}

/// A device and the framework's object for it. `ref` is only valid while the list it came from is held.
private struct MultitouchDevice {
    let ref: MTDeviceRef
    var info: MultitouchDeviceInfo
}

/// Decides which frames reach the handler and with what timestamp. Pure bookkeeping, no hardware.
///
/// Rules:
///   - One trackpad feeds frames at a time (the owner). Another takes over only when the owner's last frame
///     had no finger down, or the owner has said nothing for `ownerSilenceNanos`.
///   - Whenever the stream changes hands or stops while the last frame still listed contacts, an empty frame
///     goes out first, so the handler never sees one trackpad's contacts turn into another's.
///   - Timestamps handed out never go backwards, across a change of trackpad or a restart.
struct FrameArbiter {
    struct Admission: Equatable {
        /// If set, an empty frame with this timestamp goes out before the frame itself.
        var closingTimestamp: TimeInterval?
        var timestamp: TimeInterval
    }

    /// An owner silent for this long has lost its touch (a Magic Trackpad that switched off under a finger).
    static let ownerSilenceNanos: UInt64 = 500_000_000

    private(set) var owner: UnsafeMutableRawPointer?
    private var ownerTouching = false
    private var ownerSeenNanos: UInt64 = 0
    private var lastTimestamp: TimeInterval = 0
    private var lastHadContacts = false
    private var timestampOffset: TimeInterval = 0

    /// A frame arrived from `device`. nil means drop it: another trackpad has a finger down.
    mutating func admit(device: UnsafeMutableRawPointer, rawTimestamp: TimeInterval, hasContacts: Bool,
                        anyTouching: Bool, now: UInt64) -> Admission? {
        var closingTimestamp: TimeInterval?
        if owner != device {
            if owner != nil, ownerTouching, nanosBetween(ownerSeenNanos, now) < FrameArbiter.ownerSilenceNanos {
                return nil
            }
            closingTimestamp = closeOpenTouch()
            owner = device
            timestampOffset = rawTimestamp <= lastTimestamp ? lastTimestamp - rawTimestamp + 0.001 : 0
        }
        let adjusted = max(rawTimestamp + timestampOffset, lastTimestamp)
        lastTimestamp = adjusted
        lastHadContacts = hasContacts
        ownerTouching = anyTouching
        ownerSeenNanos = now
        return Admission(closingTimestamp: closingTimestamp, timestamp: adjusted)
    }

    /// The timestamp for an empty frame, if the last frame handed out still listed contacts.
    mutating func closeOpenTouch() -> TimeInterval? {
        guard lastHadContacts else { return nil }
        lastHadContacts = false
        lastTimestamp += 0.001
        return lastTimestamp
    }

    /// The devices stopped. Whichever starts next becomes the owner.
    mutating func forgetOwner() {
        owner = nil
        ownerTouching = false
    }
}

private let contactFrameCallback: MTContactCallback = { device, touches, count, timestamp, _ in
    TouchHub.shared.receive(device: device, touches: touches, count: count, timestamp: timestamp)
    return 0
}

private let deviceSetCallback: IOServiceMatchingCallback = { _, iterator in
    TouchHub.drain(iterator)
    TouchHub.shared.deviceSetChangedOnControl()
}

/// The one place frames arrive. The driver's callback has no context pointer, so this is process-wide.
final class TouchHub: @unchecked Sendable {
    static let shared = TouchHub()

    /// Every call into MultitouchSupport that starts, stops or lists devices happens on this queue.
    private let control = DispatchQueue(label: "trackpad-edges.touch.control")
    private static let controlKey = DispatchSpecificKey<Bool>()
    /// Guards the fields marked "state". Never held while calling the frame handler or the framework.
    private let state = UnfairLock()
    /// Held while a frame is handed to the handler, so frames arrive one at a time and in order.
    private let delivery = NSLock()

    // state
    private var handler: ((TouchFrame) -> Void)?
    private var rawObserver: ((MTDeviceRef, UnsafeRawPointer?, Int, Double) -> Void)?
    private var accepting = false
    private var running = false
    private var activeRefs: [MTDeviceRef] = []
    /// The size of each trackpad that may deliver frames, so every frame can carry its own trackpad's size.
    private var activeSurfaces: [MTDeviceRef: SurfaceSize] = [:]
    private var cachedSurface: SurfaceSize?
    private var surfaceKnown = false
    private var arbiter = FrameArbiter()
    private var deliveringThread: pthread_t?

    // control queue only
    private var deviceList: CFArray?
    private var devices: [MultitouchDevice] = []
    private var wantRunning = false
    private var notificationPort: IONotificationPortRef?
    private var notificationIterators: [io_iterator_t] = []
    private var changeGeneration: UInt64 = 0
    private var automaticRestarts: [UInt64] = []

    /// How long a caller waits for the control queue before carrying on without the answer.
    private static let controlWait: TimeInterval = 3

    private init() {
        control.setSpecific(key: TouchHub.controlKey, value: true)
    }

    // MARK: What the touch source exposes

    var onFrame: ((TouchFrame) -> Void)? {
        get { state.withLock { handler } }
        set { state.withLock { handler = newValue } }
    }

    var isRunning: Bool { state.withLock { running } }

    var surface: SurfaceSize? {
        let (known, cached) = state.withLock { (surfaceKnown, cachedSurface) }
        if known { return cached }
        // Asked before the first start: look once, without starting anything.
        _ = onControl { self.refreshSurfaceOnControl(); return true }
        return state.withLock { cachedSurface }
    }

    func start() -> Bool {
        onControl { self.wantRunning = true; return self.startOnControl() } ?? isRunning
    }

    func stop() {
        _ = onControl { self.wantRunning = false; self.stopOnControl(); return true }
    }

    func restart() -> Bool {
        onControl { self.wantRunning = true; self.stopOnControl(); return self.startOnControl() } ?? isRunning
    }

    /// Diagnostics only: sees every callback's raw contact array while it is still valid.
    func setRawObserver(_ observer: ((MTDeviceRef, UnsafeRawPointer?, Int, Double) -> Void)?) {
        state.withLock { rawObserver = observer }
    }

    /// Diagnostics and tests only: hands a made-up contact array to the same path the driver's callback uses,
    /// on the calling thread, as if it came from the first started trackpad. False if nothing is started.
    func injectFrame(_ touches: UnsafeMutableRawPointer?, count: Int32, timestamp: Double) -> Bool {
        guard let device = state.withLock({ activeRefs.first }) else { return false }
        receive(device: device, touches: touches, count: count, timestamp: timestamp)
        return true
    }

    /// Diagnostics only: every multitouch device, started or not, trackpad or not.
    func listDevices() -> [MultitouchDeviceInfo] {
        let result = InfoBox()
        let done = onControl {
            // When nothing is running the list is only read here, and let go before this returns.
            let current = self.devices.isEmpty ? (self.enumerateOnControl()?.devices ?? []) : self.devices
            result.value = current.map(\.info)
            return true
        }
        return done == nil ? [] : result.value
    }

    private final class InfoBox: @unchecked Sendable { var value: [MultitouchDeviceInfo] = [] }

    /// Diagnostics only: true while the framework itself says a started device is running.
    func frameworkReportsRunning() -> Bool? {
        guard let isRunning = MultitouchAPI.shared?.isRunning else { return nil }
        return onControl { self.devices.contains { $0.info.started && isRunning($0.ref) } }
    }

    // MARK: Getting onto the control queue

    /// Runs `work` on the control queue and waits for it, except when called from inside the frame handler.
    /// The handler runs on a device's own thread (MTDeviceStop would wait for the very thread that is
    /// asking) or, for the empty frame that closes a touch at a stop, on the control queue itself. In both
    /// places the work is queued and nil comes back. nil also comes back if the control queue is still busy
    /// after `controlWait`, which only happens when a frame handler is blocking; the work still runs later.
    private func onControl(_ work: @escaping () -> Bool) -> Bool? {
        let current = pthread_self()
        let insideHandler: Bool = state.withLock {
            guard let thread = deliveringThread else { return false }
            return pthread_equal(thread, current) != 0
        }
        if insideHandler || DispatchQueue.getSpecific(key: TouchHub.controlKey) == true {
            control.async { _ = work() }
            return nil
        }
        let finished = DispatchSemaphore(value: 0)
        let result = ResultBox()
        control.async {
            result.value = work()
            finished.signal()
        }
        if finished.wait(timeout: .now() + TouchHub.controlWait) == .timedOut { return nil }
        return result.value
    }

    private final class ResultBox: @unchecked Sendable { var value = false }

    // MARK: Devices (control queue)

    private func enumerateOnControl() -> (list: CFArray, devices: [MultitouchDevice])? {
        guard let api = MultitouchAPI.shared, let list = api.createList()?.takeRetainedValue() else { return nil }
        var found: [MultitouchDevice] = []
        for index in 0..<CFArrayGetCount(list) {
            guard let raw = CFArrayGetValueAtIndex(list, index) else { continue }
            let ref = MTDeviceRef(mutating: raw)
            var width: Int32 = 0, height: Int32 = 0
            if let dimensions = api.dimensions, dimensions(ref, &width, &height) != 0 { width = 0; height = 0 }
            var family: Int32 = 0
            var familyKnown = false
            if let familyID = api.familyID { familyKnown = familyID(ref, &family) == 0 }
            // The framework reports hundredths of a millimetre.
            let widthMM = width > 0 ? Double(width) / 100 : 0
            let heightMM = height > 0 ? Double(height) / 100 : 0
            found.append(MultitouchDevice(ref: ref, info: MultitouchDeviceInfo(
                builtIn: api.isBuiltIn?(ref) ?? false,
                family: familyKnown ? family : nil,
                widthMM: widthMM, heightMM: heightMM,
                ignoredBecause: MultitouchDeviceInfo.reasonToIgnore(family: familyKnown ? family : nil, widthMM: widthMM, heightMM: heightMM))))
        }
        return (list, found)
    }

    /// The built-in trackpad's size if there is one, else the first trackpad's.
    private static func surface(of devices: [MultitouchDevice]) -> SurfaceSize? {
        let trackpads = devices.map(\.info).filter(\.isTrackpad)
        return trackpads.first(where: { $0.builtIn && $0.surface != nil })?.surface
            ?? trackpads.first(where: { $0.surface != nil })?.surface
    }

    private func refreshSurfaceOnControl() {
        guard devices.isEmpty else { return }
        let found = enumerateOnControl()?.devices ?? []
        state.withLock {
            cachedSurface = TouchHub.surface(of: found)
            surfaceKnown = true
        }
    }

    private func removeCallback(_ api: MultitouchAPI, from ref: MTDeviceRef) {
        // A device has four callback slots, so four removals clear every copy.
        for _ in 0..<4 {
            if !api.unregister(ref, contactFrameCallback) { break }
        }
    }

    private func startOnControl() -> Bool {
        if state.withLock({ running }) { return true }
        // Watch for devices even when none can be started now, so a trackpad that turns up later is picked up.
        watchDeviceSetOnControl()
        guard let api = MultitouchAPI.shared, let found = enumerateOnControl() else {
            state.withLock { cachedSurface = nil; surfaceKnown = true }
            return false
        }
        var candidates = found.devices
        let trackpadRefs = candidates.filter(\.info.isTrackpad).map(\.ref)
        var surfaces: [MTDeviceRef: SurfaceSize] = [:]
        for device in candidates where device.info.isTrackpad { surfaces[device.ref] = device.info.surface }
        state.withLock {
            cachedSurface = TouchHub.surface(of: candidates)
            surfaceKnown = true
            // Open the gate before the first device starts so its very first frame is not lost.
            activeRefs = trackpadRefs
            activeSurfaces = surfaces
            accepting = !trackpadRefs.isEmpty
        }
        var startedRefs: [MTDeviceRef] = []
        for index in candidates.indices where candidates[index].info.isTrackpad {
            let ref = candidates[index].ref
            removeCallback(api, from: ref)
            guard api.register(ref, contactFrameCallback) else { continue }
            if api.start(ref, 0) == 0 {
                candidates[index].info.started = true
                startedRefs.append(ref)
            } else {
                removeCallback(api, from: ref)
            }
        }
        let anyStarted = !startedRefs.isEmpty
        state.withLock {
            activeRefs = startedRefs
            accepting = anyStarted
            running = anyStarted
        }
        if anyStarted {
            // Hold the list for as long as its devices are running.
            deviceList = found.list
            devices = candidates
        }
        return anyStarted
    }

    private func stopOnControl() {
        let stopping = devices
        let oldList = deviceList
        devices = []
        deviceList = nil
        if let api = MultitouchAPI.shared {
            for device in stopping where device.info.started {
                removeCallback(api, from: device.ref)
                // Waits for the device's thread to leave its run loop, so no callback is in flight afterwards.
                if api.isRunning?(device.ref) ?? true { _ = api.stop(device.ref) }
            }
        }
        state.withLock {
            accepting = false
            running = false
            activeRefs = []
            activeSurfaces = [:]
            arbiter.forgetOwner()
        }
        closeOpenTouchOnControl()
        if let oldList {
            // Let the device objects outlive the stop by a moment in case the framework still touches them.
            control.asyncAfter(deadline: .now() + 2) { withExtendedLifetime(oldList) {} }
        }
    }

    /// If the last frame the handler saw still had contacts, it gets an empty one, so a gesture that was
    /// under way when the stream stopped is closed instead of left hanging.
    private func closeOpenTouchOnControl() {
        guard delivery.lock(before: Date().addingTimeInterval(0.25)) else {
            // The handler is busy. The next real frame will be preceded by the empty one (see `receive`).
            return
        }
        defer { delivery.unlock() }
        let pending: (handler: ((TouchFrame) -> Void)?, timestamp: TimeInterval)? = state.withLock {
            guard let timestamp = arbiter.closeOpenTouch() else { return nil }
            return (handler, timestamp)
        }
        if let pending { pending.handler?(TouchFrame(timestamp: pending.timestamp, touches: [])) }
    }

    // MARK: Devices coming and going (control queue)

    private func watchDeviceSetOnControl() {
        guard notificationPort == nil, let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        IONotificationPortSetDispatchQueue(port, control)
        notificationPort = port
        for kind in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            var iterator: io_iterator_t = 0
            let result = IOServiceAddMatchingNotification(
                port, kind, IOServiceMatching("AppleMultitouchDevice"), deviceSetCallback, nil, &iterator)
            guard result == KERN_SUCCESS else { continue }
            // Reading the iterator to its end arms the notification. What it holds now is already known.
            TouchHub.drain(iterator)
            notificationIterators.append(iterator)
        }
    }

    fileprivate static func drain(_ iterator: io_iterator_t) {
        while true {
            let object = IOIteratorNext(iterator)
            if object == 0 { break }
            IOObjectRelease(object)
        }
    }

    /// A multitouch device appeared or went away. Wait for the burst to finish, then start over.
    fileprivate func deviceSetChangedOnControl() {
        changeGeneration &+= 1
        restartForDeviceChangeOnControl(generation: changeGeneration, after: 1.5)
    }

    private func restartForDeviceChangeOnControl(generation: UInt64, after delay: TimeInterval) {
        control.asyncAfter(deadline: .now() + delay) {
            // A newer change has its own restart coming; a stop() in between cancels this one.
            guard generation == self.changeGeneration, self.wantRunning else { return }
            // At most three of these in thirty seconds, so nothing can turn into a restart loop.
            // One that is over the limit waits its turn instead of being lost.
            let now = uptimeNanos()
            self.automaticRestarts.removeAll { nanosBetween($0, now) > 30_000_000_000 }
            guard self.automaticRestarts.count < 3 else {
                self.restartForDeviceChangeOnControl(generation: generation, after: 10)
                return
            }
            self.automaticRestarts.append(now)
            self.stopOnControl()
            _ = self.startOnControl()
        }
    }

    // MARK: Frames (the device's own thread)

    fileprivate func receive(device: MTDeviceRef?, touches: UnsafeMutableRawPointer?, count: Int32, timestamp: Double) {
        guard let device else { return }
        let (points, anyTouching, contactCount) = MTTouchLayout.read(UnsafeRawPointer(touches), count: count)
        let rawTimestamp = timestamp.isFinite ? timestamp : ProcessInfo.processInfo.systemUptime
        let now = uptimeNanos()

        delivery.lock()
        defer { delivery.unlock() }

        struct Delivery {
            var handler: ((TouchFrame) -> Void)?
            var observer: ((MTDeviceRef, UnsafeRawPointer?, Int, Double) -> Void)?
            var closingTimestamp: TimeInterval?
            var timestamp: TimeInterval
            var surface: SurfaceSize?
        }
        let decided: Delivery? = state.withLock {
            guard accepting, activeRefs.contains(device) else { return nil }
            guard let admission = arbiter.admit(device: device, rawTimestamp: rawTimestamp, hasContacts: !points.isEmpty,
                                                anyTouching: anyTouching, now: now) else { return nil }
            deliveringThread = pthread_self()
            return Delivery(handler: handler, observer: rawObserver,
                            closingTimestamp: admission.closingTimestamp, timestamp: admission.timestamp,
                            surface: activeSurfaces[device])
        }
        guard let decided else { return }
        defer { state.withLock { deliveringThread = nil } }

        decided.observer?(device, UnsafeRawPointer(touches), contactCount, rawTimestamp)
        guard let handler = decided.handler else { return }
        if let closingTimestamp = decided.closingTimestamp {
            // The frame that closes the other trackpad's touch carries no size: it belongs to neither.
            handler(TouchFrame(timestamp: closingTimestamp, touches: []))
        }
        handler(TouchFrame(timestamp: decided.timestamp, touches: points, surface: decided.surface))
    }
}

/// `TouchSourcing` on the real trackpads. Every instance shares the one hub.
final class LiveTouchSource: TouchSourcing {
    var onFrame: ((TouchFrame) -> Void)? {
        get { TouchHub.shared.onFrame }
        set { TouchHub.shared.onFrame = newValue }
    }

    var surface: SurfaceSize? { TouchHub.shared.surface }
    var isRunning: Bool { TouchHub.shared.isRunning }

    @discardableResult func start() -> Bool { TouchHub.shared.start() }
    func stop() { TouchHub.shared.stop() }
    @discardableResult func restart() -> Bool { TouchHub.shared.restart() }
}

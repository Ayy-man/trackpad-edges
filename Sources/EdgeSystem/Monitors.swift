// Brightness of external monitors, over DDC/CI: the control channel a display cable carries next to the
// picture, the same one the monitor's own buttons sit behind. On Apple silicon it is reached through
// IOKit's IOAVService calls (looked up with dlsym at run time; they are not in the public headers).
//
//   IOAVServiceRef IOAVServiceCreateWithService(CFAllocatorRef, io_service_t)
//   IOReturn IOAVServiceWriteI2C(IOAVServiceRef, uint32_t chip, uint32_t dataAddress, void *in, uint32_t size)
//   IOReturn IOAVServiceReadI2C(IOAVServiceRef, uint32_t chip, uint32_t offset, void *out, uint32_t size)
//
// Checked on macOS 27.3 against two monitors. One answers reads (brightness came back as 25 of 100, a set
// to 26 read back as 26). The other accepts commands and never answers a read: each read fails after six
// seconds. So a monitor is asked once, off the main thread, and one that stays silent is driven from a
// remembered level instead.

import Foundation
import AppKit
import CoreGraphics
import IOKit

struct AVServiceAPI {
    typealias Create = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    typealias Transfer = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> Int32

    let create: Create
    let read: Transfer
    let write: Transfer

    /// nil if IOKit no longer has these calls.
    static let shared: AVServiceAPI? = {
        guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW),
              let create = loadSymbol(handle, "IOAVServiceCreateWithService", as: Create.self),
              let read = loadSymbol(handle, "IOAVServiceReadI2C", as: Transfer.self),
              let write = loadSymbol(handle, "IOAVServiceWriteI2C", as: Transfer.self)
        else { return nil }
        return AVServiceAPI(create: create, read: read, write: write)
    }()
}

/// The bytes on the wire. No hardware here, so the system check can test it without a monitor.
enum DDCPacket {
    static let monitorAddress: UInt32 = 0x37
    static let hostAddress: UInt32 = 0x51
    static let edidAddress: UInt32 = 0x50
    /// The control code for brightness ("luminance" in the standard).
    static let brightness: UInt8 = 0x10

    /// "Tell me this control's value." `standardChecksum` is the checksum the standard describes. Other Mac
    /// tools leave the host address out of it, and monitors answer that form too, so it is the second try.
    static func getRequest(code: UInt8, standardChecksum: Bool = true) -> [UInt8] {
        var packet: [UInt8] = [0x82, 0x01, code]
        packet.append(packet.reduce(standardChecksum ? 0x6E ^ 0x51 : 0x6E, ^))
        return packet
    }

    /// "Set this control to this value."
    static func setRequest(code: UInt8, value: UInt16) -> [UInt8] {
        var packet: [UInt8] = [0x84, 0x03, code, UInt8(value >> 8), UInt8(value & 0xFF)]
        packet.append(packet.reduce(0x6E ^ 0x51, ^))
        return packet
    }

    /// Reads the eleven-byte answer to a get. nil unless it is a clean answer about `code`.
    static func parseGetReply(_ reply: [UInt8], code: UInt8) -> (current: Int, maximum: Int)? {
        guard reply.count >= 11, reply[2] == 0x02, reply[3] == 0x00, reply[4] == code else { return nil }
        // The monitor's checksum covers its length byte, 0x88. On this Mac that byte arrives as something
        // else (0x00, or the offset that was asked for), so the sum is tried with 0x88 put back as well.
        let rest = reply[2...9].reduce(0x50 ^ reply[0], ^)
        guard rest ^ 0x88 == reply[10] || rest ^ reply[1] == reply[10] else { return nil }
        let maximum = Int(reply[6]) << 8 | Int(reply[7])
        let current = Int(reply[8]) << 8 | Int(reply[9])
        guard maximum > 0 else { return nil }
        return (min(current, maximum), maximum)
    }

    /// Who made the monitor, from the first sixteen bytes of its EDID. The same three numbers
    /// CoreGraphics reports for a display, which is how a control channel is matched to a screen.
    static func identity(fromEDID bytes: [UInt8]) -> MonitorIdentity? {
        guard bytes.count >= 16, Array(bytes[0..<8]) == [0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00] else { return nil }
        return MonitorIdentity(
            vendor: UInt32(bytes[8]) << 8 | UInt32(bytes[9]),
            product: UInt32(bytes[10]) | UInt32(bytes[11]) << 8,
            serial: UInt32(bytes[12]) | UInt32(bytes[13]) << 8 | UInt32(bytes[14]) << 16 | UInt32(bytes[15]) << 24)
    }
}

struct MonitorIdentity: Equatable {
    var vendor: UInt32
    var product: UInt32
    var serial: UInt32

    init(vendor: UInt32, product: UInt32, serial: UInt32) {
        self.vendor = vendor; self.product = product; self.serial = serial
    }

    init(display: CGDirectDisplayID) {
        self.init(vendor: CGDisplayVendorNumber(display), product: CGDisplayModelNumber(display),
                  serial: CGDisplaySerialNumber(display))
    }

    var key: String { "\(vendor)-\(product)-\(serial)" }
}

/// One external monitor's brightness. Every exchange with the monitor happens on this object's own queue;
/// the main thread only ever reads and writes the level held here, so it never waits for a monitor.
final class DDCMonitor: @unchecked Sendable {
    let displayID: CGDirectDisplayID
    let identity: MonitorIdentity

    /// What `probe` found out. Diagnostics read it.
    enum Answering: Equatable { case unknown, yes, no }

    private let service: CFTypeRef
    private let queue: DispatchQueue
    private let lock = UnfairLock()

    // Guarded by `lock`.
    private var level: Double?
    private var maximum = 100
    private var answering = Answering.unknown
    private var pending: Double?
    private var draining = false
    /// How many times a level has been set. A read that was under way while this moved is thrown away.
    private var sets: UInt64 = 0
    private var lastSent: Int?
    private var lastExchange: UInt64 = 0

    /// After each command, before the next. Monitors drop commands that come faster than they apply them.
    private static let pauseAfterWrite: useconds_t = 30_000
    /// How long a monitor is given to finish before the last level is repeated and checked.
    private static let settleTime: useconds_t = 80_000
    private static let refreshAfterQuiet: UInt64 = 1_500_000_000
    /// A read that takes this long was a monitor that does not answer, not a garbled answer.
    private static let silenceNanos: UInt64 = 1_000_000_000

    /// `believed` is the level to go on until the monitor has been asked: what the last object for this
    /// monitor knew, or what was remembered for a monitor that never answers.
    init(displayID: CGDirectDisplayID, identity: MonitorIdentity, service: CFTypeRef, believed: Double?) {
        self.displayID = displayID
        self.identity = identity
        self.service = service
        self.level = believed
        queue = DispatchQueue(label: "trackpad-edges.monitor.\(displayID)", qos: .userInitiated)
        queue.async { self.probe() }
    }

    // MARK: Main thread

    /// 0...1, or nil while nothing is known yet. For a monitor that never answers this is the level last
    /// set from here, and one half before the first time.
    var brightness: Double? {
        lock.withLock { level ?? (answering == .no ? 0.5 : nil) }
    }

    var state: (answering: Answering, maximum: Int) {
        lock.withLock { (answering, maximum) }
    }

    /// Takes the level at once and sends it from the queue. Slides produce levels faster than a monitor
    /// accepts them, so only the newest waiting level is ever sent.
    @discardableResult func set(_ value: Double) -> Double? {
        let start: Bool? = lock.withLock {
            guard level != nil || answering == .no else { return nil }
            level = value
            pending = value
            sets &+= 1
            if draining { return false }
            draining = true
            return true
        }
        guard let start else { return nil }
        if start { queue.async { self.drain() } }
        return value
    }

    /// Asks the monitor again, in case its own buttons or another app moved it. Skipped while this app is
    /// moving it, and for a monitor that does not answer.
    func refresh() {
        let now = uptimeNanos()
        let stamp: UInt64? = lock.withLock {
            guard answering == .yes, !draining, pending == nil,
                  nanosBetween(lastExchange, now) > DDCMonitor.refreshAfterQuiet else { return nil }
            lastExchange = now
            return sets
        }
        guard let stamp else { return }
        queue.async {
            guard let reading = self.read() else { return }
            self.lock.withLock {
                guard self.sets == stamp else { return }
                self.maximum = reading.maximum
                self.level = Double(reading.current) / Double(reading.maximum)
                self.lastSent = reading.current
            }
        }
    }

    // MARK: Diagnostics

    /// Waits for everything queued so far, the first probe included.
    func waitUntilIdle() { queue.sync {} }

    /// Asks the monitor now and waits for the answer. Never for the main thread of the app.
    func readNow() -> (current: Int, maximum: Int)? { queue.sync { self.read() } }

    // MARK: The monitor's queue

    private func probe() {
        let stamp = lock.withLock { sets }
        let reading = read()
        lock.withLock {
            answering = reading == nil ? .no : .yes
            guard let reading else { return }
            maximum = reading.maximum
            if sets == stamp {
                level = Double(reading.current) / Double(reading.maximum)
                lastSent = reading.current
            }
        }
    }

    /// Asks up to four times. Monitors garble the odd answer, more so when another program is talking to
    /// them at the same moment. A monitor that says nothing at all is not asked again: each silence costs
    /// seconds.
    private func read() -> (current: Int, maximum: Int)? {
        let started = uptimeNanos()
        var reading = readOnce(standardChecksum: true)
        for attempt in 0..<3 where reading == nil {
            guard nanosBetween(started, uptimeNanos()) < DDCMonitor.silenceNanos else { break }
            usleep(20_000)
            reading = readOnce(standardChecksum: attempt % 2 == 1)
        }
        return reading
    }

    private func readOnce(standardChecksum: Bool) -> (current: Int, maximum: Int)? {
        guard let api = AVServiceAPI.shared else { return nil }
        var request = DDCPacket.getRequest(code: DDCPacket.brightness, standardChecksum: standardChecksum)
        var sent = false
        // Twice, a moment apart: monitors miss the odd command, and asking again costs nothing.
        for _ in 0..<2 {
            usleep(10_000)
            sent = api.write(service, DDCPacket.monitorAddress, DDCPacket.hostAddress, &request, UInt32(request.count)) == 0 || sent
        }
        guard sent else { return nil }
        usleep(50_000)
        var reply = [UInt8](repeating: 0, count: 11)
        guard api.read(service, DDCPacket.monitorAddress, 0, &reply, UInt32(reply.count)) == 0 else { return nil }
        lock.withLock { lastExchange = uptimeNanos() }
        return DDCPacket.parseGetReply(reply, code: DDCPacket.brightness)
    }

    private func write(raw: Int) -> Bool {
        guard let api = AVServiceAPI.shared else { return false }
        var request = DDCPacket.setRequest(code: DDCPacket.brightness, value: UInt16(clamping: raw))
        var sent = false
        for _ in 0..<2 {
            usleep(10_000)
            sent = api.write(service, DDCPacket.monitorAddress, DDCPacket.hostAddress, &request, UInt32(request.count)) == 0 || sent
        }
        return sent
    }

    /// Sends levels until none is waiting, then makes sure the last one took. A monitor that is still
    /// busy with one command drops the next, so the end of a fast slide could be left a few steps short:
    /// seen on a real monitor, which rested on 97 after being sent 98, 99 and 100.
    private func drain() {
        var failed = false
        while true {
            // Everything that is waiting, newest only.
            while true {
                let next: (raw: Int, isNew: Bool)? = lock.withLock {
                    guard let value = pending else { return nil }
                    pending = nil
                    let raw = Int((min(max(value, 0), 1) * Double(maximum)).rounded())
                    return (raw, raw != lastSent)
                }
                guard let next else { break }
                guard next.isNew else { continue }
                if write(raw: next.raw) {
                    lock.withLock {
                        lastSent = next.raw
                        lastExchange = uptimeNanos()
                    }
                } else {
                    failed = true
                }
                usleep(DDCMonitor.pauseAfterWrite)
            }

            // The finger has stopped, or is between two movements. Let the monitor finish, then say the
            // last level again, and where the monitor answers, look and correct it.
            usleep(DDCMonitor.settleTime)
            let resting: (raw: Int, answers: Bool)? = lock.withLock {
                guard pending == nil, let raw = lastSent else { return nil }
                return (raw, answering == .yes)
            }
            if let resting, !failed {
                _ = write(raw: resting.raw)
                if resting.answers {
                    for _ in 0..<2 {
                        usleep(DDCMonitor.settleTime)
                        guard lock.withLock({ pending == nil }),
                              let reading = read(), reading.current != resting.raw else { break }
                        _ = write(raw: resting.raw)
                    }
                }
            }

            let finished: Bool = lock.withLock {
                guard pending == nil else { return false }
                draining = false
                lastExchange = uptimeNanos()
                return true
            }
            if finished { break }
        }
        let remember: Double? = lock.withLock { answering == .no ? level : nil }
        if let remember { MonitorMemory.store(remember, for: identity) }
        // A command that would not go out usually means the monitor was unplugged or the Mac slept.
        if failed { DDCMonitors.shared.rediscover(after: 1) }
    }
}

/// The level last set on a monitor that cannot be asked for it.
enum MonitorMemory {
    private static func key(_ identity: MonitorIdentity) -> String { "monitorLevel." + identity.key }

    static func level(for identity: MonitorIdentity) -> Double? {
        guard let number = UserDefaults.standard.object(forKey: key(identity)) as? NSNumber else { return nil }
        return unitClamped(number.doubleValue)
    }

    static func store(_ level: Double, for identity: MonitorIdentity) {
        guard let level = unitClamped(level) else { return }
        UserDefaults.standard.set(level, forKey: key(identity))
    }
}

/// Every external monitor that can be reached, by display. Found again whenever the displays change.
final class DDCMonitors: @unchecked Sendable {
    static let shared = DDCMonitors()

    private let lock = UnfairLock()
    private var monitors: [CGDirectDisplayID: DDCMonitor] = [:]
    private var started = false
    private var searches: UInt64 = 0
    private let work = DispatchQueue(label: "trackpad-edges.monitors", qos: .utility)

    private init() {}

    /// The monitor behind `display`, or nil if it has no control channel (or none has been found yet).
    func monitor(for display: CGDirectDisplayID) -> DDCMonitor? {
        lock.withLock { monitors[display] }
    }

    /// Starts looking, once, and keeps the list fresh from then on. Main thread.
    func startIfNeeded() {
        let first: Bool = lock.withLock {
            if started { return false }
            started = true
            return true
        }
        guard first else { return }
        CGDisplayRegisterReconfigurationCallback({ _, flags, _ in
            guard !flags.contains(.beginConfigurationFlag) else { return }
            DDCMonitors.shared.rediscover(after: 2)
        }, nil)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { _ in
            DDCMonitors.shared.rediscover(after: 3)
        }
        rediscover(after: 0)
    }

    /// Looks again after `delay`. Calls in a burst collapse into the last one.
    func rediscover(after delay: TimeInterval) {
        let mine: UInt64 = lock.withLock {
            searches &+= 1
            return searches
        }
        work.asyncAfter(deadline: .now() + delay) {
            guard self.lock.withLock({ self.searches == mine }) else { return }
            self.discover()
        }
    }

    /// Diagnostics: look now and wait for the list (not for each monitor's first answer).
    func discoverNow() -> [DDCMonitor] {
        // Counts as a search, so one that was waiting its turn does not replace this one's list afterwards.
        lock.withLock { searches &+= 1 }
        work.sync { self.discover() }
        return lock.withLock { monitors.values.sorted { $0.displayID < $1.displayID } }
    }

    /// External displays whose brightness macOS itself cannot change.
    static func candidates() -> [CGDirectDisplayID] {
        DisplayBrightness.onlineDisplays().filter { !DisplayBrightness.isNative($0) }
    }

    private func discover() {
        var displays = DDCMonitors.candidates()
        guard !displays.isEmpty, let api = AVServiceAPI.shared else {
            lock.withLock { monitors = [:] }
            return
        }

        // Every control channel on an external port, with the monitor's identity where it can be read.
        var channels: [(service: CFTypeRef, identity: MonitorIdentity?)] = []
        var iterator: io_iterator_t = 0
        if IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &iterator) == KERN_SUCCESS {
            while case let entry = IOIteratorNext(iterator), entry != 0 {
                defer { IOObjectRelease(entry) }
                let location = IORegistryEntryCreateCFProperty(entry, "Location" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
                guard location == "External", let service = api.create(kCFAllocatorDefault, entry)?.takeRetainedValue() else { continue }
                var edid = [UInt8](repeating: 0, count: 16)
                let readable = api.read(service, DDCPacket.edidAddress, 0, &edid, UInt32(edid.count)) == 0
                channels.append((service, readable ? DDCPacket.identity(fromEDID: edid) : nil))
            }
            IOObjectRelease(iterator)
        }

        // Pair each channel with a display: maker, model and serial first, then maker and model, and
        // whatever single pair is left over at the end.
        var pairs: [(display: CGDirectDisplayID, service: CFTypeRef)] = []
        func take(where matches: (MonitorIdentity, MonitorIdentity) -> Bool) {
            var index = 0
            while index < channels.count {
                if let identity = channels[index].identity,
                   let at = displays.firstIndex(where: { matches(identity, MonitorIdentity(display: $0)) }) {
                    pairs.append((displays.remove(at: at), channels.remove(at: index).service))
                } else {
                    index += 1
                }
            }
        }
        take { $0 == $1 }
        take { $0.vendor == $1.vendor && $0.product == $1.product }
        if displays.count == 1, channels.count == 1 {
            pairs.append((displays[0], channels[0].service))
        }

        let old = lock.withLock { monitors }
        var found: [CGDirectDisplayID: DDCMonitor] = [:]
        for pair in pairs {
            let identity = MonitorIdentity(display: pair.display)
            // A fresh object each time: the channel behind the old one may have gone with a sleep or a
            // replug. What the old one knew carries over until the monitor has been asked again.
            let known = old[pair.display].flatMap { $0.identity == identity ? $0.brightness : nil }
            found[pair.display] = DDCMonitor(displayID: pair.display, identity: identity, service: pair.service,
                                             believed: known ?? MonitorMemory.level(for: identity))
        }
        lock.withLock { monitors = found }
    }
}

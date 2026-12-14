// Small shared pieces of the system layer: a lock, a clock, and safe number handling.

import Foundation

/// A plain unfair lock. Not recursive: never call out of the system layer while holding one.
final class UnfairLock: @unchecked Sendable {
    private let pointer: UnsafeMutablePointer<os_unfair_lock>

    init() {
        pointer = .allocate(capacity: 1)
        pointer.initialize(to: os_unfair_lock())
    }

    deinit {
        pointer.deinitialize(count: 1)
        pointer.deallocate()
    }

    @inline(__always) func lock() { os_unfair_lock_lock(pointer) }
    @inline(__always) func unlock() { os_unfair_lock_unlock(pointer) }

    @inline(__always) func withLock<T>(_ body: () throws -> T) rethrows -> T {
        os_unfair_lock_lock(pointer)
        defer { os_unfair_lock_unlock(pointer) }
        return try body()
    }
}

/// Monotonic nanoseconds since boot. Does not advance while the machine sleeps.
@inline(__always) func uptimeNanos() -> UInt64 {
    clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
}

/// Nanoseconds from `earlier` to `later`, or 0 if `earlier` is the later one. Never traps.
@inline(__always) func nanosBetween(_ earlier: UInt64, _ later: UInt64) -> UInt64 {
    later >= earlier ? later - earlier : 0
}

/// Seconds as nanoseconds, with NaN and negative values read as 0 and anything above `maxSeconds` cut to it.
func nanos(fromSeconds seconds: TimeInterval, maxSeconds: TimeInterval) -> UInt64 {
    guard seconds.isFinite || seconds == .infinity else { return 0 }
    let bounded = min(max(seconds, 0), maxSeconds)
    guard bounded.isFinite, bounded > 0 else { return 0 }
    return UInt64(bounded * 1_000_000_000)
}

/// `value` pulled into 0...1, or nil if it is not a number.
func unitClamped(_ value: Double) -> Double? {
    guard !value.isNaN else { return nil }
    return min(max(value, 0), 1)
}

/// Looks a C symbol up in a library opened with `dlopen` and gives it the function type the caller names.
/// Returns nil when the symbol is not there, so every caller has to handle its absence.
func loadSymbol<T>(_ handle: UnsafeMutableRawPointer, _ name: String, as type: T.Type) -> T? {
    guard let pointer = dlsym(handle, name) else { return nil }
    return unsafeBitCast(pointer, to: T.self)
}

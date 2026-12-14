// Makes sure only one copy of the app runs.

import AppKit

enum SingleInstance {
    /// Kept open for the life of the process; the lock goes when the process does, however it ends.
    private static var lockDescriptor: Int32 = -1

    /// False if another copy is already running, in which case this one should exit quietly.
    static func claim() -> Bool {
        // Another running app with the same bundle id. If two start at the same moment, only the
        // later one gives way, so they cannot both quit.
        if let bundleID = Bundle.main.bundleIdentifier {
            let me = NSRunningApplication.current
            let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .filter { $0.processIdentifier != me.processIdentifier && !$0.isTerminated }
            for other in others {
                let mine = me.launchDate ?? Date()
                let theirs = other.launchDate ?? .distantPast
                if theirs < mine || (theirs == mine && other.processIdentifier < me.processIdentifier) {
                    return false
                }
            }
        }

        // The bare binary from `swift build` has no bundle id, so the check above cannot see it (or be
        // seen by it). A lock file in the user's temporary folder covers every way of starting the app.
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let length = confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count)
        guard length > 0, length <= buffer.count else { return true }
        let path = String(cString: buffer) + "local.trackpad-edges.lock"
        let descriptor = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return true } // cannot tell: better to run than to refuse
        if flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            let busy = errno == EWOULDBLOCK
            close(descriptor)
            return !busy
        }
        lockDescriptor = descriptor
        return true
    }
}

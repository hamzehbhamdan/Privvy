// The per-profile locks beside the CLI's socket (CLINames): `finances` takes the launch lock while it starts Finances,
// and Finances holds the instance lock for as long as it runs. Both are `flock` locks on small files in the group
// container.
#if os(macOS)
import Darwin
import Foundation
import Synchronization

/// An exclusive advisory lock (`flock`) on a file. The file is made (mode 0600) when it's missing and never deleted:
/// deleting a lock file someone holds would let a second holder in on a new file. A link at the name is never
/// followed. The lock belongs to the open file, so it ends on `release()`, when this object goes, or when the process
/// ends, however it ends.
public final class CLIFileLock: Sendable {
    public enum Outcome: Sendable {
        case acquired(CLIFileLock)
        /// Someone else holds it.
        case held
        /// Anything else, with its `errno`. Callers go on without the lock (fail open).
        case failed(Int32)
    }

    private let fd: Mutex<Int32>

    private init(fd: Int32) {
        self.fd = Mutex(fd)
    }

    deinit { release() }

    /// Takes the lock at `path` without blocking the process for good: at once, or by trying again every 20 ms until
    /// `deadline`.
    public static func acquire(path: String, waitingUntil deadline: ContinuousClock.Instant? = nil) -> Outcome {
        let fd = open(path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return .failed(errno) }
        while true {
            if flock(fd, LOCK_EX | LOCK_NB) == 0 { return .acquired(CLIFileLock(fd: fd)) }
            let error = errno
            if error == EINTR { continue }
            guard error == EWOULDBLOCK else {
                Darwin.close(fd)
                return .failed(error)
            }
            guard let deadline, ContinuousClock.now < deadline else {
                Darwin.close(fd)
                return .held
            }
            usleep(20_000)
        }
    }

    /// Whether someone holds the lock at `path` right now. It takes the lock for an instant to find out and lets go at
    /// once, and never makes the file. False when there's no file, or it can't be checked.
    public static func isHeld(path: String) -> Bool {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 {
            flock(fd, LOCK_UN)
            return false
        }
        return errno == EWOULDBLOCK
    }

    /// Lets go. Calling it again does nothing. The file stays.
    public func release() {
        fd.withLock { fd in
            guard fd >= 0 else { return }
            Darwin.close(fd)
            fd = -1
        }
    }
}
#endif

#if os(macOS)
import Darwin
import Foundation
import FujiKit

/// Pin each parent while walking it. A concurrent creator can win, but we never
/// follow a substituted symlink or change the permissions of an existing directory.
func savePrivateDurable(_ data: Data, to path: String) throws {
    let expanded = (path as NSString).expandingTildeInPath
    guard !expanded.isEmpty, !expanded.utf8.contains(0), !expanded.hasSuffix("/") else {
        throw CameraError.invalid("Invalid backup path.")
    }
    // macOS aliases for temporary directories. Do not resolve user-supplied symlinks.
    let absolute = expanded.hasPrefix("/tmp/") || expanded.hasPrefix("/var/") ? "/private" + expanded : expanded
    var parts = (absolute as NSString).pathComponents.filter { $0 != "/" }
    guard let file = parts.popLast(), file != ".", file != ".." else { throw CameraError.invalid("Invalid backup filename.") }
    func failure(_ operation: String) -> CameraError {
        .invalid("Could not \(operation) \(expanded) (\(String(cString: strerror(errno)))).")
    }
    let directoryFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
    var parent = open(absolute.hasPrefix("/") ? "/" : ".", directoryFlags)
    guard parent >= 0 else { throw failure("open backup directory for") }
    defer { close(parent) }
    for part in parts where part != "." {
        var next = openat(parent, part, directoryFlags)
        if next < 0, errno == ENOENT {
            let created = mkdirat(parent, part, 0o700) == 0
            guard created || errno == EEXIST else { throw failure("create directory for") }
            next = openat(parent, part, directoryFlags)
            if created, next >= 0 {
                guard fchmod(next, 0o700) == 0 else {
                    let error = failure("secure directory for")
                    close(next)
                    throw error
                }
                _ = fsync(parent)
            }
        }
        guard next >= 0 else { throw failure("open directory for") }
        close(parent)
        parent = next
    }

    let fd = openat(parent, file, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw failure("create new backup") }
    var written = stat()
    do {
        guard fchmod(fd, 0o600) == 0 else { throw failure("secure") }
        try data.withUnsafeBytes { bytes in
            guard let start = bytes.baseAddress else { return }
            var offset = 0
            while offset < bytes.count {
                let n = Darwin.write(fd, start.advanced(by: offset), bytes.count - offset)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw failure("write") }
                offset += n
            }
        }
        guard fsync(fd) == 0, fstat(fd, &written) == 0 else { throw failure("sync") }
    } catch {
        close(fd)
        throw error
    }
    guard close(fd) == 0 else { throw failure("close") }
    // Verify the same inode through a read-only descriptor, never reopen for writing.
    let readFD = openat(parent, file, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    guard readFD >= 0 else { throw failure("read back") }
    let handle = FileHandle(fileDescriptor: readFD, closeOnDealloc: true)
    var check = stat()
    guard fstat(readFD, &check) == 0, check.st_ino == written.st_ino, check.st_dev == written.st_dev,
          try (handle.readToEnd() ?? Data()) == data else {
        throw CameraError.invalid("Backup verification failed for \(expanded).")
    }
    try handle.close()
    _ = fsync(parent) // Directory fsync is best-effort on APFS.
}
#endif

import Darwin
import Foundation

/// Pin a local directory without following links, including during creation.
package final class ImportDirectory: Sendable {
    package let fd: Int32
    private init(fd: Int32) { self.fd = fd }
    deinit { close(fd) }

    private static let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC

    // URL.path leaves encoded NULs and slashes escaped. Decode one component at
    // a time so neither can change what the kernel sees. Do not standardize "..".
    static func components(_ url: URL) throws -> [String] {
        let absolute = url.absoluteURL
        let path = absolute.path(percentEncoded: true)
        guard absolute.isFileURL, path.hasPrefix("/"),
              (absolute.host ?? "").isEmpty || absolute.host?.lowercased() == "localhost" else {
            throw ImportError.invalid("Expected a local file URL.")
        }
        var names = try path.split(separator: "/").map { part in
            guard let name = part.removingPercentEncoding else {
                throw ImportError.invalid("Invalid file path.")
            }
            try checkName(name)
            return name
        }
        // Only the three fixed Darwin aliases, never realpath on an arbitrary path.
        if let first = names.first, ["var", "tmp", "etc"].contains(first) { names.insert("private", at: 0) }
        return names
    }

    static func existing(_ url: URL, create: Bool = false, durable: Bool = false) throws -> ImportDirectory? {
        let names = try components(url)
        // A sandbox can grant traversal through /private without granting a
        // read-open of /private. Only back up on ENOENT, and only for creation.
        var prefix = names[...]
        while true {
            let path = "/" + prefix.joined(separator: "/")
            let handle = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
            if handle >= 0 {
                var directory = ImportDirectory(fd: handle)
                for name in names.dropFirst(prefix.count) {
                    directory = try directory.createChild(name, durable: durable)
                }
                return directory
            }
            let code = errno
            guard code == ENOENT, !prefix.isEmpty else {
                throw ImportError.invalid("Cannot safely open the folder. \(String(cString: strerror(code))).")
            }
            guard create else { return nil }
            prefix = prefix.dropLast()
        }
    }

    // Another creator may win after lookup. Open even an EEXIST winner
    // relative to the pinned parent and never follow a substituted link.
    func createChild(_ name: String, exclusive: Bool = false, durable: Bool = false) throws -> ImportDirectory {
        try Self.checkName(name)
        let created = mkdirat(fd, name, 0o700) == 0
        guard created || (!exclusive && errno == EEXIST) else {
            throw ImportError.invalid("Cannot create the folder.")
        }
        let child = openat(fd, name, Self.flags)
        guard child >= 0 else { throw ImportError.invalid("Cannot safely open the new folder.") }
        if created && durable { _ = fsync(fd) }
        return ImportDirectory(fd: child)
    }

    package static func pin(_ url: URL, create: Bool = false, durable: Bool = false) throws -> ImportDirectory {
        guard let directory = try existing(url, create: create, durable: durable) else {
            throw ImportError.invalid("Missing import folder.")
        }
        return directory
    }

    package static func checkName(_ name: String) throws {
        guard !name.isEmpty, name != ".", name != "..", !name.utf8.contains(0x2f), !name.utf8.contains(0) else {
            throw ImportError.invalid("Invalid import path component.")
        }
    }

    package func verify(_ url: URL) throws {
        let current = try Self.pin(url)
        var a = stat(), b = stat()
        guard fstat(fd, &a) == 0, fstat(current.fd, &b) == 0,
              a.st_dev == b.st_dev, a.st_ino == b.st_ino else {
            throw ImportError.invalid("The import folder changed.")
        }
    }

    func visibleNames() throws -> [String] {
        let listing = openat(fd, ".", Self.flags)
        guard listing >= 0, let stream = fdopendir(listing) else {
            if listing >= 0 { close(listing) }
            throw ImportError.invalid("Cannot list the import folder.")
        }
        defer { closedir(stream) }
        var names: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                guard errno == 0 else { throw ImportError.invalid("Incomplete directory listing.") }
                return names
            }
            let count = Int(entry.pointee.d_namlen)
            let name = withUnsafeBytes(of: entry.pointee.d_name) { String(bytes: $0.prefix(count), encoding: .utf8) }
            if let name, !name.hasPrefix(".") { names.append(name) }
        }
    }

    func info(_ name: String) throws -> stat? {
        try Self.checkName(name)
        var value = stat()
        if fstatat(fd, name, &value, AT_SYMLINK_NOFOLLOW) == 0 { return value }
        if errno == ENOENT { return nil }
        throw ImportError.invalid("Cannot inspect \(name).")
    }

    func readFile(_ name: String) throws -> FileHandle {
        try Self.checkName(name)
        let input = openat(fd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        return try Self.checkedFile(input)
    }

    static func regularFile(at url: URL) throws -> FileHandle {
        let path = "/" + (try components(url)).joined(separator: "/")
        return try checkedFile(open(path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC))
    }

    private static func checkedFile(_ input: Int32) throws -> FileHandle {
        guard input >= 0 else { throw ImportError.invalid("Cannot open the file.") }
        var value = stat()
        guard fstat(input, &value) == 0, value.st_mode & S_IFMT == S_IFREG else {
            close(input)
            throw ImportError.invalid("Expected a regular file.")
        }
        return FileHandle(fileDescriptor: input, closeOnDealloc: true)
    }

    static func readFile(at url: URL) throws -> FileHandle {
        try regularFile(at: url)
    }

    func replace(_ name: String, with data: Data) throws {
        try Self.checkName(name)
        let temp = ".fujikit-\(UUID().uuidString)"
        let output = openat(fd, temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard output >= 0 else { throw ImportError.invalid("Cannot create temporary file.") }
        let file = FileHandle(fileDescriptor: output, closeOnDealloc: true)
        do {
            try file.write(contentsOf: data)
            try file.close()
            guard renameat(fd, temp, fd, name) == 0 else { throw ImportError.invalid("Cannot publish \(name).") }
        } catch {
            unlinkat(fd, temp, 0)
            throw error
        }
    }
}

/// Non-resumable sources write inside a private sibling directory. Only a
/// complete regular file may be published, and a competing writer always wins.
final class SourceDownload: Sendable {
    let directory: URL
    let file: URL
    private let parentDirectory: ImportDirectory
    private let directoryFD: Int32

    static func checkRange(offset: Int, length: Int) throws {
        guard offset >= 0, length > 0, length <= Int(UInt32.max), offset <= Int.max - length else {
            throw ImportError.invalid("The requested photo byte range is invalid.")
        }
    }

    static func requireUnused(_ destination: URL) throws {
        let name = destination.lastPathComponent
        guard destination.isFileURL, !destination.hasDirectoryPath, try ImportDirectory.components(destination).last == name,
              !name.isEmpty, name != ".", name != "..", !name.utf8.contains(0x2f), !name.utf8.contains(0x5c),
              try ImportDirectory.existing(destination.deletingLastPathComponent())?.info(name) == nil else {
            throw ImportError.invalid("Choose a new file for the download.")
        }
    }

    init(destination: URL) throws {
        try Task.checkCancellation()
        try Self.requireUnused(destination)
        let parent = destination.deletingLastPathComponent()
        parentDirectory = try ImportDirectory.pin(parent, create: true)
        let dir = ".fujikit-\(UUID().uuidString)"
        directory = parent.appendingPathComponent(dir, isDirectory: true)
        file = directory.appendingPathComponent(destination.lastPathComponent, isDirectory: false)
        let parentHandle = parentDirectory.fd
        guard mkdirat(parentHandle, dir, 0o700) == 0 else {
            throw ImportError.invalid("Cannot create a private download folder.")
        }
        let handle = openat(parentHandle, dir, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard handle >= 0 else {
            unlinkat(parentHandle, dir, AT_REMOVEDIR)
            throw ImportError.invalid("Cannot open the private download folder.")
        }
        directoryFD = handle
    }

    deinit {
        // Never recursively remove a directory, even if a provider misbehaves.
        unlinkat(directoryFD, file.lastPathComponent, 0)
        close(directoryFD)
        unlinkat(parentDirectory.fd, directory.lastPathComponent, AT_REMOVEDIR)
    }

    func createFile() throws -> FileHandle {
        let fd = openat(directoryFD, file.lastPathComponent, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ImportError.invalid("Cannot create a temporary photo file.") }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    func publish(savedAs name: String? = nil, expectedSize: Int? = nil) throws -> Int {
        try Task.checkCancellation()
        let target = file.lastPathComponent
        let saved = name ?? target
        var info = stat()
        guard !saved.isEmpty, saved != ".", saved != "..", !saved.utf8.contains(0x2f),
              !saved.utf8.contains(0x5c), !saved.utf8.contains(0),
              fstatat(directoryFD, saved, &info, AT_SYMLINK_NOFOLLOW) == 0,
              info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, info.st_size > 0 else {
            throw ImportError.incomplete("The provider did not return a regular photo file.")
        }
        defer { if saved != target { unlinkat(directoryFD, saved, 0) } }
        if let expectedSize, info.st_size != expectedSize {
            throw ImportError.incomplete("The photo's size changed. Refresh the listing and try again.")
        }
        try parentDirectory.verify(directory.deletingLastPathComponent())
        guard renameatx_np(directoryFD, saved, parentDirectory.fd, target, UInt32(RENAME_EXCL)) == 0 else {
            throw ImportError.invalid("Cannot publish the photo. Choose a new destination.")
        }
        return Int(info.st_size)
    }
}

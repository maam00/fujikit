import Darwin
import Foundation

/// Pin a directory without following symlinks, including during directory creation.
final class ImportDirectory: Sendable {
    let fd: Int32
    private init(fd: Int32) { self.fd = fd }
    deinit { close(fd) }

    private static let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC

    static func existing(_ url: URL, create: Bool = false) throws -> ImportDirectory? {
        guard url.isFileURL, url.path.hasPrefix("/"), !url.path.utf8.contains(0) else {
            throw ImportError.invalid("Expected a local folder.")
        }
        var names = url.path.split(separator: "/").map(String.init)
        // Darwin's system aliases. Never resolve arbitrary paths with realpath.
        if names.first == "var" || names.first == "tmp" { names.insert("private", at: 0) }
        for name in names { try checkName(name) }

        // A sandbox may allow traversal through /private but deny opening it for reading.
        // Pin the deepest existing directory and reject symlinks anywhere in its path.
        var prefix = names[...]
        var current: Int32
        while true {
            let path = "/" + prefix.joined(separator: "/")
            current = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
            if current >= 0 { break }
            let code = errno
            guard code == ENOENT, !prefix.isEmpty else {
                throw ImportError.invalid("Cannot safely open folder \(prefix.last ?? "/") (errno \(code)).")
            }
            guard create else { return nil }
            prefix = prefix.dropLast()
        }
        defer { if current >= 0 { close(current) } }
        for name in names.dropFirst(prefix.count) {
            guard mkdirat(current, name, 0o700) == 0 || errno == EEXIST else {
                throw ImportError.invalid("Cannot create \(name).")
            }
            let next = openat(current, name, flags)
            guard next >= 0 else { throw ImportError.invalid("Cannot safely open folder \(name).") }
            close(current)
            current = next
        }
        let result = ImportDirectory(fd: current)
        current = -1
        return result
    }

    static func pin(_ url: URL, create: Bool = false) throws -> ImportDirectory {
        guard let directory = try existing(url, create: create) else { throw ImportError.invalid("Missing import folder.") }
        return directory
    }

    static func checkName(_ name: String) throws {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.utf8.contains(0) else {
            throw ImportError.invalid("Invalid import path component.")
        }
    }

    func verify(_ url: URL) throws {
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
        guard input >= 0 else { throw ImportError.invalid("Cannot open \(name).") }
        var value = stat()
        guard fstat(input, &value) == 0, value.st_mode & S_IFMT == S_IFREG else {
            close(input)
            throw ImportError.invalid("Expected a regular file.")
        }
        return FileHandle(fileDescriptor: input, closeOnDealloc: true)
    }

    static func readFile(at url: URL) throws -> FileHandle {
        try pin(url.deletingLastPathComponent()).readFile(url.lastPathComponent)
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
        guard destination.isFileURL, !destination.hasDirectoryPath, !destination.path.utf8.contains(0),
              !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\\"),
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
        guard !saved.isEmpty, saved != ".", saved != "..", !saved.contains("/"),
              !saved.contains("\\"), !saved.utf8.contains(0),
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

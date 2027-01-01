// Where imported photos land and how we remember them.
//
//   ~/Pictures/Dial In/2026-10-09/DSCF1802.JPG     original name, original bytes (EXIF untouched)
//   ~/Pictures/Dial In/2026-10-09/manifest.json    file, capture time, size, route, for every import
//   ~/Pictures/Dial In/2026-10-09/.thumbs/…        the camera's 160×120 previews (hidden: not photos)
//   ~/Pictures/Dial In/.incoming/…                 downloads in progress (resumable .part files)
//
// On iOS the root is the app's Documents/Dial In. Platform-neutral.
import CryptoKit
import Darwin
import Foundation

// A name from a camera, a provider or a saved manifest is exactly one component.
// Keep user-selected roots (including mounted libraries) separate from these names.
enum ImportPath {
    static func check(_ name: String) throws {
        guard !name.isEmpty, !name.hasPrefix("."), !name.utf8.contains(0x2f), !name.utf8.contains(0x5c),
              !name.utf8.contains(0), name.lowercased() != "manifest.json" else {
            throw ImportError.invalid("Expected a single photo name or day folder.")
        }
    }

    static func checkNode(_ url: URL, directory: Bool = false) throws {
        guard let info = try ImportDirectory.existing(url.deletingLastPathComponent())?.info(url.lastPathComponent) else { return }
        guard info.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG) else {
            throw ImportError.invalid("Unexpected file type for \(url.lastPathComponent).")
        }
    }
}

/// One day folder's record of what was imported. Written as `manifest.json` next to the photos.
public struct ImportManifest: Codable, Sendable, Equatable {
    public var version: Int
    public var day: String
    public var files: [Entry]

    public struct Entry: Codable, Sendable, Equatable {
        /// Name in the folder (the camera's name, unless a different file already had it).
        public var file: String
        /// The camera's file name.
        public var originalName: String
        /// Capture time, "2026-10-09T14:30:12" (+offset when known).
        public var captured: String?
        /// Bytes.
        public var size: Int
        /// usb | wifi | photos | folder
        public var route: String
        /// When we copied it (UTC, ISO 8601).
        public var importedAt: String
        /// "X100VI" when known.
        public var camera: String?
        /// The size the camera announced, when the file that arrived is smaller (a resized copy).
        public var listedSize: Int?
        /// Digest of a newly downloaded copy. Older manifests and adopted files can omit it.
        public var contentSHA256: String?

        public init(file: String, originalName: String, captured: String?, size: Int, route: String, importedAt: String, camera: String?,
                    listedSize: Int? = nil) {
            self.file = file
            self.originalName = originalName
            self.captured = captured
            self.size = size
            self.route = route
            self.importedAt = importedAt
            self.camera = camera
            self.listedSize = listedSize
        }
    }

    public init(day: String, files: [Entry] = []) {
        version = 1
        self.day = day
        self.files = files
    }

    /// Metadata match only. The default also recognizes an already downloaded resized
    /// copy by its listed size. Use the library to check the actual file before skipping.
    public func entry(matching item: ImportItem) -> Entry? {
        files.first { Self.matches($0, item: item, requireOriginal: false) }
    }

    fileprivate static func matches(_ e: Entry, item: ImportItem, requireOriginal: Bool) -> Bool {
        guard e.originalName.caseInsensitiveCompare(item.name) == .orderedSame else { return false }
        if requireOriginal {
            guard let size = item.size, size > 0, e.size == size,
                  e.listedSize == nil || e.listedSize == size, e.contentSHA256 != nil else { return false }
            if let t = item.captured, let stored = e.captured.flatMap(CaptureTime.parseISO), t != stored { return false }
            return true
        }
        if let size = item.size { return size == e.size || size == e.listedSize }
        guard let t = item.captured else { return true }
        return e.captured.flatMap(CaptureTime.parseISO) == t
    }
}

public actor ImportLibrary {
    public nonisolated let root: URL

    /// `~/Pictures/Dial In` on the Mac; `Documents/Dial In` in an iOS app.
    public static var defaultRoot: URL {
        #if os(macOS)
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures/Dial In", isDirectory: true)
        #else
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Dial In", isDirectory: true)
        #endif
    }

    public init(root: URL = ImportLibrary.defaultRoot) {
        self.root = root
    }

    public nonisolated func folder(for day: String) -> URL { root.appendingPathComponent(day, isDirectory: true) }
    public nonisolated func manifestURL(for day: String) -> URL { folder(for: day).appendingPathComponent("manifest.json") }
    public nonisolated var incoming: URL { root.appendingPathComponent(".incoming", isDirectory: true) }

    public func manifest(for day: String) throws -> ImportManifest {
        try ImportPath.check(day)
        return try manifest(for: day, in: ImportDirectory.existing(folder(for: day)))
    }

    private func manifest(for day: String, in directory: ImportDirectory?) throws -> ImportManifest {
        guard let directory, try directory.info("manifest.json") != nil else { return ImportManifest(day: day) }
        let url = manifestURL(for: day)
        do {
            let file = try directory.readFile("manifest.json")
            defer { try? file.close() }
            let manifest = try JSONDecoder().decode(ImportManifest.self, from: file.readToEnd() ?? Data())
            guard manifest.version == 1, manifest.day == day else {
                throw ImportError.invalid("Manifest version or day does not match this folder.")
            }
            for entry in manifest.files { try ImportPath.check(entry.file) }
            return manifest
        } catch {
            throw ImportError.invalid("\(url.path) is not a readable manifest (\(error)). Move it aside and run again.")
        }
    }

    public enum Status: Sendable, Equatable {
        /// Not here yet. Save it under this name.
        case new(fileName: String)
        /// The manifest already has it.
        case already(ImportManifest.Entry)
        /// Same name and size on disk but missing from the manifest (an interrupted run): recorded, not fetched.
        case adopted(ImportManifest.Entry)
    }

    /// Decide what to do with `item` in `day`'s folder. Adopting writes the manifest.
    public func status(of item: ImportItem, day: String, route: ImportRoute) throws -> Status {
        try status(of: item, day: day, route: route, recordAdoption: true)
    }

    func status(of item: ImportItem, day: String, route: ImportRoute, recordAdoption: Bool,
                requireOriginal: Bool = false, matchingDownload: URL? = nil) throws -> Status {
        try ImportPath.check(item.name)
        var m = try manifest(for: day)
        let dir = folder(for: day)
        // When EXIF changes the destination, both copies are already local. Never
        // discard a completed transfer based on matching name, size and date alone.
        var incomingDigest: String?
        func matchesBytes(_ url: URL, receipt: String? = nil) throws -> Bool {
            guard receipt != nil || matchingDownload != nil else { return true }
            let saved = try Self.digest(url)
            if let receipt, receipt != saved { return false }
            guard let matchingDownload else { return true }
            if incomingDigest == nil { incomingDigest = try Self.digest(matchingDownload) }
            return incomingDigest == saved
        }
        // A stale or resized first match must not hide a valid later copy.
        for e in m.files where ImportManifest.matches(e, item: item, requireOriginal: requireOriginal) {
            let url = dir.appendingPathComponent(e.file)
            try ImportPath.checkNode(url)
            guard e.size > 0, fileSize(url) == e.size,
                  item.kind != .jpeg || JPEGCheck.isComplete(url) else { continue }
            guard try matchesBytes(url, receipt: e.contentSHA256) else { continue }
            return .already(e)
        }
        let target = dir.appendingPathComponent(item.name)
        try ImportPath.checkNode(target)
        if let size = fileSize(target) {
            if !requireOriginal, let want = item.size, want == size, size > 0,
               item.kind != .jpeg || JPEGCheck.isComplete(target),
               !m.files.contains(where: { $0.file.caseInsensitiveCompare(item.name) == .orderedSame }),
               try matchesBytes(target) {
                let e = entry(file: item.name, item: item, size: size, route: route, captured: item.captured)
                if recordAdoption {
                    m.files.append(e)
                    try write(m)
                }
                return .adopted(e)
            }
            return .new(fileName: try freeName(for: item.name, in: ImportDirectory.existing(dir), manifest: m))
        }
        if m.files.contains(where: { $0.file.caseInsensitiveCompare(item.name) == .orderedSame }) {
            return .new(fileName: try freeName(for: item.name, in: ImportDirectory.existing(dir), manifest: m))
        }
        return .new(fileName: item.name)
    }

    /// Hidden staging path for a download in progress. Use one library per camera/card.
    public func stagingURL(for item: ImportItem) throws -> URL {
        try stagingURL(for: item, route: .usb, requireOriginal: false)
    }

    // The previous filename replaced punctuation with "_", so it cannot identify
    // the source reliably. Report it without moving, truncating or resuming it.
    func hasLegacyPartial(for item: ImportItem) throws -> Bool {
        try ImportPath.check(item.name)
        try ImportPath.checkNode(incoming, directory: true)
        let oldID = item.id.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? String($0) : "_" }.joined()
        let name = "\(oldID)-\(item.size ?? 0)-\(item.name).part"
        guard name.utf8.count <= 255 else { return false }
        return try ImportDirectory.existing(incoming)?.info(name) != nil
    }

    func stagingURL(for item: ImportItem, route: ImportRoute, requireOriginal: Bool, resized: Bool = false) throws -> URL {
        try ImportPath.check(item.name)
        try ImportPath.checkNode(incoming, directory: true)
        let staging = try ImportDirectory.pin(incoming, create: true)
        // Folder IDs contain whole paths. Do not splice them into a filename or collapse
        // distinct IDs such as file:a/b and file:a_b onto the same partial transfer.
        let key = try JSONEncoder().encode([item.id, item.size.map(String.init) ?? "", item.name,
                                            route.rawValue, item.captured?.iso ?? "", item.camera ?? "",
                                            requireOriginal ? "original" : (resized ? "resized" : "default")])
        let digest = Data(SHA256.hash(data: key)).hexString
        let ext = (item.name as NSString).pathExtension
        let url = incoming.appendingPathComponent(digest).appendingPathExtension(ext)
        try ImportPath.checkNode(url)
        // A completed transfer left by a cancelled commit may be the only copy.
        // Keep it and fetch to a fresh path. Only .part files are resumable.
        if try staging.info(url.lastPathComponent) != nil {
            return incoming.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
        }
        try ImportPath.checkNode(url.appendingPathExtension("part"))
        return url
    }

    /// The camera's preview, as `<day>/.thumbs/<name>.jpg`.
    public func saveThumbnail(_ data: Data, for item: ImportItem, day: String) throws -> URL {
        try saveThumbnail(data, for: item, day: day, byContent: false)
    }

    func saveThumbnail(_ data: Data, for item: ImportItem, day: String, byContent: Bool) throws -> URL {
        try ImportPath.check(item.name)
        try ImportPath.check(day)
        let dir = folder(for: day).appendingPathComponent(".thumbs", isDirectory: true)
        let directory = try ImportDirectory.pin(dir, create: true)
        // A gallery can contain multiple objects named DSCF0001.JPG on the same day.
        // Give cached previews stable URLs that survive the next thumbnail event.
        let key = byContent ? Data(SHA256.hash(data: data)).hexString : item.name
        let url = dir.appendingPathComponent(key + ".jpg")
        try directory.replace(url.lastPathComponent, with: data)
        return url
    }

    /// Move a finished download into `day` under `fileName`, then record it. Returns the final URL and entry.
    public func commit(staged: URL, item: ImportItem, fileName: String, day: String, captured: CaptureTime?,
                       route: ImportRoute, camera: String?) throws -> (URL, ImportManifest.Entry) {
        try ImportPath.check(item.name)
        try ImportPath.check(fileName)
        try ImportPath.check(day)
        let dir = folder(for: day)
        let output = try ImportDirectory.pin(dir, create: true)
        var m = try manifest(for: day, in: output)
        let source = try ImportDirectory.pin(staged.deletingLastPathComponent())
        let leaf = staged.lastPathComponent
        let file = try source.readFile(leaf)
        defer { try? file.close() }
        var opened = stat()
        guard fstat(file.fileDescriptor, &opened) == 0, opened.st_nlink == 1, opened.st_size > 0 else {
            throw ImportError.invalid("Expected a complete standalone photo.")
        }
        let digest = try Self.digest(file)
        try output.verify(dir)
        guard let current = try source.info(leaf), current.st_dev == opened.st_dev,
              current.st_ino == opened.st_ino, current.st_size == opened.st_size else {
            throw ImportError.invalid("The staged photo changed during import.")
        }
        let name = try output.info(fileName) == nil ? fileName : freeName(for: item.name, in: output, manifest: m)
        guard renameatx_np(source.fd, leaf, output.fd, name, UInt32(RENAME_EXCL)) == 0 else {
            throw ImportError.invalid("Could not safely publish the staged photo.")
        }
        let dest = dir.appendingPathComponent(name)
        let size = Int(opened.st_size)
        var stamped = item
        stamped.camera = camera ?? item.camera
        var e = entry(file: name, item: stamped, size: size, route: route, captured: captured)
        e.contentSHA256 = digest
        if let listed = item.size, listed != size { e.listedSize = listed }
        m.files.removeAll { $0.file == name }
        m.files.append(e)
        try write(m, in: output)
        return (dest, e)
    }

    /// Remove a single entry from `day`'s manifest (e.g. after deleting an imported file so it can be re-imported).
    /// Returns true if a matching entry was removed.
    @discardableResult
    public func removeEntry(file: String, day: String) throws -> Bool {
        var m = try manifest(for: day)
        let before = m.files.count
        m.files.removeAll { $0.file.caseInsensitiveCompare(file) == .orderedSame }
        guard m.files.count != before else { return false }
        try write(m)
        return true
    }

    /// Prune entries from `day`'s manifest whose files are no longer on disk. Returns the number of entries removed.
    @discardableResult
    public func reconcile(day: String) throws -> Int {
        var m = try manifest(for: day)
        let directory = try ImportDirectory.existing(folder(for: day))
        let before = m.files.count
        try m.files.removeAll { try directory?.info($0.file) == nil }
        let removed = before - m.files.count
        if removed > 0 { try write(m) }
        return removed
    }

    /// Reconcile every day folder under `root` that has a `manifest.json`. Returns total entries removed.
    @discardableResult
    public func reconcileAll() throws -> Int {
        guard let directory = try ImportDirectory.existing(root) else { return 0 }
        var total = 0
        for name in try directory.visibleNames() {
            guard let info = try directory.info(name), info.st_mode & S_IFMT == S_IFDIR else { continue }
            total += try reconcile(day: name)
        }
        return total
    }

    // MARK: Helpers

    private func entry(file: String, item: ImportItem, size: Int, route: ImportRoute, captured: CaptureTime?) -> ImportManifest.Entry {
        ImportManifest.Entry(file: file, originalName: item.name, captured: (captured ?? item.captured)?.iso, size: size,
                             route: route.rawValue, importedAt: Self.stamp(), camera: item.camera)
    }

    private func write(_ m: ImportManifest, in pinned: ImportDirectory? = nil) throws {
        var m = m
        try ImportPath.check(m.day)
        let directory = try pinned ?? ImportDirectory.pin(folder(for: m.day), create: true)
        m.files.sort { ($0.captured ?? "", $0.file) < ($1.captured ?? "", $1.file) }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try directory.replace("manifest.json", with: enc.encode(m))
    }

    /// "DSCF1802_2.JPG", "_3"… the first name neither on disk nor in the manifest.
    private func freeName(for name: String, in dir: ImportDirectory?, manifest m: ImportManifest) throws -> String {
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        var n = 2
        while true {
            let candidate = ext.isEmpty ? "\(stem)_\(n)" : "\(stem)_\(n).\(ext)"
            let taken = try dir?.info(candidate) != nil
                || m.files.contains { $0.file.caseInsensitiveCompare(candidate) == .orderedSame }
            if !taken { return candidate }
            n += 1
        }
    }

    /// Stream the contents to keep memory bounded even for large movies.
    private static func digest(_ url: URL) throws -> String {
        let handle = try ImportDirectory.readFile(at: url)
        defer { try? handle.close() }
        return try digest(handle)
    }

    private static func digest(_ handle: FileHandle) throws -> String {
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            try Task.checkCancellation()
            hash.update(data: chunk)
        }
        return Data(hash.finalize()).hexString
    }

    private nonisolated func fileSize(_ url: URL) -> Int? {
        guard let info = try? ImportDirectory.pin(url.deletingLastPathComponent()).info(url.lastPathComponent) else { return nil }
        return Int(info.st_size)
    }

    static func stamp(_ date: Date = Date()) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: date)
    }
}

/// A download streamed to `<destination>.part` and renamed when complete. A run that dies keeps what it got and
/// a matching source can resume on a 512-byte boundary. Ported from fuji-bridge FujiBridge/PartFile.swift (MIT, Copyright (c)
/// 2026 Thomas Marchand): "the body is ~40× slower from an unaligned offset" (measured on an X100VI over USB,
/// fuji-bridge docs/DEVELOPMENT.md "Measured on the body").
final class PartialFile {
    let destination: URL
    let partURL: URL
    private let handle: FileHandle
    private(set) var length: Int
    let resumedAt: Int

    private let parent: ImportDirectory
    private static let attribute = "com.fujikit.transfer.v1"

    // Acquire and revalidate in this order. A writer that opened the old
    // pathname before publication may now hold the completed photo's fd.
    static func lockPartial(_ fd: Int32, parent: ImportDirectory, name: String, target: String) throws -> stat {
        var opened = stat()
        guard flock(fd, LOCK_EX | LOCK_NB) == 0,
              fstat(fd, &opened) == 0, opened.st_mode & S_IFMT == S_IFREG, opened.st_nlink == 1,
              let path = try parent.info(name), path.st_mode & S_IFMT == S_IFREG,
              path.st_dev == opened.st_dev, path.st_ino == opened.st_ino,
              try parent.info(target) == nil else {
            throw ImportError.invalid("Partial transfer is busy, moved or not a standalone file.")
        }
        return opened
    }

    init(destination: URL, expected total: Int, identity: [String]) throws {
        try SourceDownload.requireUnused(destination)
        guard total > 0, !identity.isEmpty else { throw ImportError.invalid("Missing photo transfer identity.") }
        self.destination = destination
        let directory = try ImportDirectory.pin(destination.deletingLastPathComponent(), create: true)
        parent = directory
        let target = destination.lastPathComponent
        let key = try JSONEncoder().encode(identity + [target, String(total)])
        let primary = destination.appendingPathExtension("part")
        let alternate = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(Data(SHA256.hash(data: key)).hexString).part")
        for url in [primary, alternate] {
            let name = url.lastPathComponent
            let flags = O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK
            var fd = openat(directory.fd, name, flags | O_CREAT | O_EXCL, 0o600)
            let created = fd >= 0
            if !created, errno == EEXIST { fd = openat(directory.fd, name, flags) }
            guard fd >= 0 else { throw ImportError.invalid("Could not open partial transfer.") }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            var accepted = false
            defer { if !accepted { try? file.close() } }
            let info = try Self.lockPartial(fd, parent: directory, name: name, target: target)
            // A copied or stale xattr cannot authorize a different inode. If
            // xattrs are unavailable a new file is usable only for this attempt.
            let binding = "\(info.st_dev):\(info.st_ino):\(info.st_birthtimespec.tv_sec):\(info.st_birthtimespec.tv_nsec)"
            let owner = Data(SHA256.hash(data: key + Data(binding.utf8)))
            if created {
                _ = owner.withUnsafeBytes { fsetxattr(fd, Self.attribute, $0.baseAddress, $0.count, 0, XATTR_CREATE) }
            } else {
                var stored = Data(count: owner.count)
                let count = stored.withUnsafeMutableBytes { fgetxattr(fd, Self.attribute, $0.baseAddress, $0.count, 0, 0) }
                guard count == owner.count, stored == owner, info.st_size <= total else { continue }
            }
            let keep = Int(info.st_size) / 512 * 512
            if keep != info.st_size { try file.truncate(atOffset: UInt64(keep)) }
            try file.seek(toOffset: UInt64(keep))
            partURL = url
            handle = file
            length = keep
            resumedAt = keep
            accepted = true
            return
        }
        throw ImportError.invalid("Unrecognized partial transfers. Choose another destination.")
    }

    func append(_ data: Data) throws {
        guard !data.isEmpty else { return }
        try handle.write(contentsOf: data)
        length += data.count
    }

    func truncate(to offset: Int) throws {
        guard (0...length).contains(offset) else { throw ImportError.invalid("Invalid partial transfer offset.") }
        try handle.truncate(atOffset: UInt64(offset))
        try handle.seek(toOffset: UInt64(offset))
        length = offset
    }

    private var ownsPartial: Bool {
        var current = stat(), opened = stat()
        return fstat(handle.fileDescriptor, &opened) == 0 && fstatat(parent.fd, partURL.lastPathComponent, &current, AT_SYMLINK_NOFOLLOW) == 0
            && current.st_dev == opened.st_dev && current.st_ino == opened.st_ino && current.st_nlink == 1
    }

    func discard() {
        if ownsPartial { unlinkat(parent.fd, partURL.lastPathComponent, 0) }
        close()
    }

    func finish() throws {
        try handle.synchronize()
        guard ownsPartial else { throw ImportError.invalid("The partial transfer changed during download.") }
        // Hold the advisory lock through publication and refuse to replace an existing destination.
        try parent.verify(destination.deletingLastPathComponent())
        guard renameatx_np(parent.fd, partURL.lastPathComponent, parent.fd, destination.lastPathComponent, UInt32(RENAME_EXCL)) == 0 else {
            throw ImportError.invalid("Could not finalize transfer. Check the destination and retry.")
        }
        _ = fremovexattr(handle.fileDescriptor, Self.attribute, 0)
        try handle.close()
    }

    func close() { try? handle.close() }
}

/// Whole-JPEG check: starts FF D8, ends FF D9 (fuji-bridge keeps no JPEG that fails it; "a broken copy … looks like a
/// photo and is not one", fuji-bridge docs/DEVELOPMENT.md).
public enum JPEGCheck {
    public static func isComplete(_ url: URL) -> Bool {
        guard let h = try? ImportDirectory.readFile(at: url) else { return false }
        defer { try? h.close() }
        guard let head = try? h.read(upToCount: 2), head == Data([0xFF, 0xD8]),
              let end = try? h.seekToEnd(), end >= 4 else { return false }
        try? h.seek(toOffset: end - 2)
        return (try? h.read(upToCount: 2)) == Data([0xFF, 0xD9])
    }
}

/// A full-size JPEG must be complete and at least as large as the camera's advertised original.
/// Browse transfers deliberately accept smaller JPEGs; original downloads must not do that.
public enum OriginalJPEG {
    public static func isValid(_ url: URL, expectedSize: Int?) -> Bool {
        guard JPEGCheck.isComplete(url),
              let info = try? ImportDirectory.pin(url.deletingLastPathComponent()).info(url.lastPathComponent),
              info.st_mode & S_IFMT == S_IFREG, info.st_size >= (expectedSize ?? 4) else { return false }
        return true
    }

    /// Download to a private staging file, validate, then publish atomically. An interrupted copy never becomes
    /// an original. Existing valid originals are reused; an invalid old copy is retained under a quarantine name.
    public static func download(_ item: ImportItem, from camera: FujiWifiCamera, to destination: URL) async throws {
        try ImportPath.checkNode(destination)
        if isValid(destination, expectedSize: item.size) { return }
        let folder = destination.deletingLastPathComponent()
        let parent = try ImportDirectory.pin(folder, create: true)
        let name = destination.lastPathComponent
        let original = try parent.info(name)
        let staging = folder.appendingPathComponent(".original-\(UUID().uuidString).jpg")
        defer {
            unlinkat(parent.fd, staging.lastPathComponent, 0)
            unlinkat(parent.fd, staging.lastPathComponent + ".part", 0)
        }
        _ = try await PhotoImporter.download(item, from: camera, to: staging, requireOriginal: true, progress: { _, _ in })
        try Task.checkCancellation()
        guard isValid(staging, expectedSize: item.size) else {
            throw ImportError.invalid("The full-size photo did not arrive completely. Try downloading it again.")
        }
        try ImportPath.checkNode(destination)
        try parent.verify(folder)
        if let current = try parent.info(name) {
            guard let original, original.st_dev == current.st_dev, original.st_ino == current.st_ino,
                  !isValid(destination, expectedSize: item.size),
                  renameatx_np(parent.fd, name, parent.fd, name + ".incomplete-\(UUID().uuidString)", UInt32(RENAME_EXCL)) == 0 else {
                throw ImportError.invalid("The destination changed while downloading. Check the original before retrying.")
            }
        }
        guard renameatx_np(parent.fd, staging.lastPathComponent, parent.fd, name, UInt32(RENAME_EXCL)) == 0 else {
            throw ImportError.invalid("Could not publish the original.")
        }
    }
}

// Local persistence for DevelopBatch. No path from a manifest is ever opened.
import CryptoKit
import Darwin
import Foundation
import ImageIO

extension DevelopBatch {
    struct Manifest: Codable, Sendable, Equatable {
        static let schemaID = "fujikit.develop/2"
        struct Record: Codable, Sendable, Equatable {
            let raf, sourceSHA256, recipe, fingerprint, sha256: String
            let bytes, startValue: Int
            let rehearsal: Bool
        }
        var schema = schemaID
        var files: [String: Record] = [:]
    }

    package static func regularFile(_ url: URL) throws -> FileHandle {
        do { return try ImportDirectory.regularFile(at: url) }
        catch { throw CameraError.invalid("Cannot open the RAF as a regular file.") }
    }

    // Keep a directory descriptor throughout the run. Pin every output operation to it,
    // reject symlinks, and serialize writers even when two CLI processes start together.
    package final class Output: Sendable {
        private let directory: ImportDirectory
        private let url: URL
        private var fd: Int32 { directory.fd }

        package init?(_ url: URL, creating: Bool) throws {
            self.url = url
            do {
                guard let dir = try ImportDirectory.existing(url, create: creating) else { return nil }
                directory = dir
            } catch {
                throw CameraError.invalid("Choose a regular output directory, without a symlink.")
            }
            if creating, flock(fd, LOCK_EX | LOCK_NB) != 0 {
                throw CameraError.invalid("Cannot lock the output folder. Another batch may be running.")
            }
        }

        func verify() throws {
            do { try directory.verify(url) }
            catch { throw CameraError.invalid("Output directory changed. Stopping before camera cleanup.") }
        }

        package func requireUnused(_ name: String) throws {
            var info = stat()
            guard !name.contains("/"), !name.utf8.contains(0),
                  fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT else {
                throw CameraError.invalid("Cannot create \(name). Choose a fresh output directory.")
            }
        }

        /// Publish once and verify the exact bytes before a temporary camera object can be removed.
        package func saveNew(_ data: Data, as name: String) throws {
            try requireUnused(name)
            try publish(data, as: name)
            guard try read(name, limit: data.count) == data else {
                throw CameraError.invalid("Could not verify \(name) after saving.")
            }
            try verify()
        }

        /// A timing repeat may omit a second copy only after verifying the original again.
        /// A changed or missing first output is never silently replaced.
        package func saveRender(_ bytes: Data, as name: String, reusing previous: String? = nil) throws -> String {
            if RenderedImageKind(sniffing: bytes) == .jpeg { try DevelopBatch.validateJPEG(bytes) }
            if let previous, try read(previous, limit: Self.imageLimit) == bytes {
                try verify()
                return previous
            }
            try saveNew(bytes, as: name)
            return name
        }

        func read(_ name: String, limit: Int) throws -> Data? {
            try ImportDirectory.checkName(name)
            let handle = openat(fd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            if handle < 0, errno == ENOENT { return nil }
            guard handle >= 0 else { throw CameraError.invalid("Cannot open \(name). Check for links or permissions.") }
            let file = FileHandle(fileDescriptor: handle, closeOnDealloc: true)
            defer { try? file.close() }
            var st = stat()
            guard fstat(handle, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_size <= limit else {
                throw CameraError.invalid("Invalid file type or size for \(name).")
            }
            let data = try file.read(upToCount: Int(st.st_size) + 1) ?? Data()
            guard data.count == st.st_size else { throw CameraError.invalid("File changed while reading \(name).") }
            return data
        }

        static let ledgerLimit = 32 * 1024 * 1024
        static let imageLimit = 256 * 1024 * 1024

        func manifest() throws -> Manifest {
            guard let data = try read(manifestName, limit: Self.ledgerLimit) else { return Manifest() }
            // Only replace a ledger created in this exact format. Preserve unrelated or edited files.
            guard let ledger = try? JSONDecoder().decode(Manifest.self, from: data),
                  ledger.schema == Manifest.schemaID, !ledger.files.isEmpty,
                  try canonicalJSON(ledger) == data else {
                throw CameraError.invalid("Unknown or changed develop.json. Choose a new output folder.")
            }
            return ledger
        }

        func publish(_ data: Data, as name: String, replacing previous: Manifest? = nil) throws {
            try verify()
            try ImportDirectory.checkName(name)
            guard previous == nil || name == manifestName else {
                throw CameraError.invalid("Unsafe output name.")
            }
            let partial = ".develop-\(UUID().uuidString).partial"
            let handle = openat(fd, partial, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard handle >= 0 else { throw CameraError.invalid("Cannot create temporary output for \(name).") }
            defer { unlinkat(fd, partial, 0) }
            let file = FileHandle(fileDescriptor: handle, closeOnDealloc: true)
            try file.write(contentsOf: data)
            try file.synchronize()
            try file.close()
            if let previous, try manifest() != previous {
                throw CameraError.invalid("The ledger changed during publication.")
            }
            try verify()
            guard renameatx_np(fd, partial, fd, name, previous != nil ? 0 : UInt32(RENAME_EXCL)) == 0,
                  fsync(fd) == 0 else {
                throw CameraError.invalid("Cannot publish \(name). Check free space, permissions and existing files.")
            }
        }
    }

    func state(of job: Job, folder: Output, manifest: Manifest, checked: inout Set<URL>) -> FileState {
        do {
            guard let bytes = try folder.read(job.file, limit: Output.imageLimit) else { return .todo }
            guard let record = manifest.files[job.file] else { return .conflict("Untracked file \(job.file)") }
            guard record.fingerprint == (try fingerprint(job)), record.sourceSHA256 == job.source.sha256,
                  record.startValue == options.start.rawValue, record.rehearsal == options.rehearsal else {
                return .conflict("\(job.file) was made from another RAF or another version of recipe \"\(job.look.label)\"")
            }
            guard record.bytes == bytes.count, record.sha256 == Self.hex(SHA256.hash(data: bytes)) else {
                return .conflict("Wrong size or checksum for \(job.file)")
            }
            if !checked.contains(job.source.url) {
                guard Self.source(at: job.source.url).sha256 == job.source.sha256 else {
                    return .conflict("RAF changed after planning. Start a fresh plan.")
                }
                checked.insert(job.source.url)
            }
            try Self.validateJPEG(bytes)
            try folder.verify()
            return .done
        } catch { return .conflict(Self.describe(error)) }
    }

    private static func validateJPEG(_ data: Data) throws {
        try autoreleasepool {
            guard data.count <= Output.imageLimit, RenderedImageKind(sniffing: data) == .jpeg,
                  data.suffix(2) == Data([0xff, 0xd9]), let size = JPEGSize.of(data),
                  size.width * size.height <= 180_000_000,
                  let src = CGImageSourceCreateWithData(data as CFData, nil),
                  CGImageSourceGetStatus(src) == .statusComplete,
                  let image = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
                  image.width == size.width, image.height == size.height,
                  CGImageSourceGetStatusAtIndex(src, 0) == .statusComplete else {
                throw CameraError.invalid("Expected a complete, decodable camera JPEG. Stopping before cleanup.")
            }
        }
    }

    enum StoreStep: Sendable { case recorded, published }

    // Called synchronously from beforeCleanup. The ledger precedes the exclusive JPEG
    // rename. A crash between them leaves a missing file that the next run can retry.
    func store(_ data: Data, for job: Job, in folder: Output, manifest: inout Manifest,
               checkpoint: (StoreStep) throws -> Void = { _ in }) throws {
        try Self.validateJPEG(data)
        guard let sourceHash = job.source.sha256, try folder.manifest() == manifest,
              try folder.read(job.file, limit: Output.imageLimit) == nil else {
            throw CameraError.invalid("Output changed while rendering. Check \(job.file) and develop.json.")
        }
        var next = manifest
        next.files[job.file] = Manifest.Record(
            raf: job.source.url.lastPathComponent, sourceSHA256: sourceHash, recipe: job.look.label,
            fingerprint: try fingerprint(job), sha256: Self.hex(SHA256.hash(data: data)),
            bytes: data.count, startValue: options.start.rawValue, rehearsal: options.rehearsal)
        let ledger = try Self.canonicalJSON(next)
        guard ledger.count <= Output.ledgerLimit else { throw CameraError.invalid("Batch ledger too large.") }
        try folder.publish(ledger, as: Self.manifestName, replacing: manifest.files.isEmpty ? nil : manifest)
        try checkpoint(.recorded)
        try folder.publish(data, as: job.file)
        try checkpoint(.published)
        guard try folder.read(job.file, limit: Output.imageLimit) == data, try folder.manifest() == next else {
            throw CameraError.invalid("Could not verify the saved JPEG and ledger. Stopping before cleanup.")
        }
        try folder.verify()
        manifest = next
    }
}

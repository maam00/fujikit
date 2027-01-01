// The import engine, shared by every route: list → keep today's (or `since`) wanted files → drop what's already in
// the library → thumbnails first → full files newest first → verify → move into the day folder → manifest.json.
import Darwin
import Foundation

/// Something that can list photos and hand them over: the camera over USB (ImageCaptureCore), the camera's Wi-Fi
/// (PTP/IP), the Photos library, or a folder. Calls come one at a time from the importer.
public protocol PhotoSource: AnyObject, Sendable {
    var route: ImportRoute { get }
    /// Connect if needed and describe the files (no file bytes yet).
    func list(hint: ListHint) async throws -> [ImportItem]
    /// A small JPEG preview, or nil if this source has none.
    func thumbnail(for item: ImportItem) async throws -> Data?
    /// `length` bytes from `offset` (EXIF probing), or nil if unsupported.
    func read(_ item: ImportItem, offset: Int, length: Int) async throws -> Data?
    /// Write the whole file to `destination` (resuming a `destination.part` where the source can). Returns bytes.
    func download(_ item: ImportItem, to destination: URL, progress: @escaping @Sendable (Int, Int?) -> Void) async throws -> Int
    /// Let go of the camera (best effort).
    func close() async
}

// Only the built-in PTP sources support requesting a different size.
// Third-party sources keep the same PhotoSource contract and byte-count check.
private protocol SizeSelectableSource: PhotoSource {
    var photoSize: PhotoSize { get async }
    func setPhotoSize(_ size: PhotoSize) async
    var fastBrowse: Bool { get async }
    func resolveDeferredSize(_ item: ImportItem, requireOriginal: Bool) async throws -> Int?
}

extension FujiWifiCamera: SizeSelectableSource {
    fileprivate var fastBrowse: Bool { config.fastBrowse }
}
extension PTPCardSource: SizeSelectableSource {}

// Object handles can be reused after reconnecting, even on the same source object.
private protocol CameraCatalog: PhotoSource {
    var importGeneration: UInt64 { get async }
}
extension PTPCardSource: CameraCatalog {}
extension FujiWifiCamera: CameraCatalog {}
#if canImport(ImageCaptureCore)
extension ImageCaptureFileSource: CameraCatalog {}
#endif

struct ImportSession: Sendable {
    private weak var source: (any PhotoSource)?
    private let route: ImportRoute
    private let generation: UInt64?
    private let size: PhotoSize?

    init(_ source: any PhotoSource) async {
        self.source = source
        route = source.route
        generation = await (source as? any CameraCatalog)?.importGeneration
        size = await (source as? any SizeSelectableSource)?.photoSize
    }

    func matches(_ other: any PhotoSource) async -> Bool {
        guard source === other, route == other.route else { return false }
        let current = await ImportSession(other)
        return current.generation == generation && current.size == size
    }
}

/// A snapshot of the caller's JPEG previews for a single open gallery.
/// Build it from the exact items returned by the listing, before importing them.
public struct ImportThumbnailCache: Sendable {
    private let session: ImportSession
    private let thumbnails: [ImportItem: Data]

    public init(for source: any PhotoSource, thumbnails: [ImportItem: Data]) async {
        self.session = await ImportSession(source)
        self.thumbnails = thumbnails
    }

    fileprivate func jpeg(for item: ImportItem, from source: any PhotoSource) async -> Data? {
        guard let data = thumbnails[item], data.starts(with: [0xFF, 0xD8]),
              data.suffix(2).elementsEqual([0xFF, 0xD9]), await session.matches(source) else { return nil }
        return data
    }
}

public enum PhotoImporter {
    private static func validate(_ options: ImportOptions) throws {
        guard !(options.requireOriginal && options.thumbsOnly) else {
            throw ImportError.invalid("Choose either thumbnails only or required originals.")
        }
        guard (options.limit ?? 0) >= 0, (options.last ?? 0) >= 0 else {
            throw ImportError.invalid("Import limits cannot be negative.")
        }
    }

    // Unknown dates must sort consistently, even when file counters have wrapped.
    private static func newestFirst(_ a: ImportItem, _ b: ImportItem) -> Bool {
        switch (a.captured, b.captured) {
        case let (x?, y?) where x != y: x > y
        case (_?, nil): true
        case (nil, _?): false
        default: a.name > b.name
        }
    }

    /// Runs one import. Per-file failures are reported and skipped; a lost camera ends the run with `interrupted`
    /// (running the same command again resumes: finished files are in the manifest, partial ones in .incoming).
    public static func run(source: any PhotoSource, library: ImportLibrary, options: ImportOptions = ImportOptions(),
                           events: @escaping @Sendable (ImportEvent) -> Void = { _ in }) async throws -> ImportSummary {
        let started = ContinuousClock.now
        try Task.checkCancellation()
        try validate(options)
        events(.note(options.since.map { "looking for photos from \($0) on" } ?? "looking for photos from every date"))
        var items = try await source.list(hint: ListHint(since: options.since, last: options.last))
        if let last = options.last, items.count > last {
            // Sources that can't cap their own listing: keep the newest `last` (capture time, then name).
            items = Array(items.sorted(by: newestFirst).prefix(last))
        }
        events(.listed(total: items.count))

        // Kinds first (cheap), then dates.
        var otherKinds = 0
        items = items.filter { item in
            if options.wants(item.kind) { return true }
            otherKinds += 1
            return false
        }
        // A camera may reuse a stem across cards or folders. Only inherit a still
        // companion's timestamp for an undated RAF when the candidates agree.
        var companions = [String: Set<CaptureTime>]()
        for item in items where item.kind == .jpeg || item.kind == .heif {
            if let time = item.captured { companions[item.stem, default: []].insert(time) }
        }
        for k in items.indices where items[k].kind == .raw && items[k].captured == nil {
            if let times = companions[items[k].stem], times.count == 1 { items[k].captured = times.first }
        }
        // Still undated: probe the file's own EXIF (JPEG head, or RAF header → embedded JPEG). Only a date filter
        // needs it before downloading; otherwise each file is dated from its own EXIF once it's here (see commit below).
        for k in items.indices where items[k].captured == nil && options.since != nil {
            try Task.checkCancellation()
            do {
                items[k].captured = try await probeDate(items[k], source: source)
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as ImportError where error.isLinkFailure {
                throw error
            } catch {
                // Unsupported probes and unreadable EXIF leave this file undated.
            }
        }

        var tooOld = 0, undated = 0
        let inRange = items.filter { item in
            guard options.wants(day: item.captured?.dayKey) else {
                if item.captured == nil { undated += 1 } else { tooOld += 1 }
                return false
            }
            return true
        }.sorted(by: newestFirst)

        return try await importSelected(
            inRange, listedTotal: items.count + otherKinds, tooOld: tooOld, undated: undated, otherKinds: otherKinds,
            started: started, from: source, into: library, options: options, events: events
        )
    }

    /// Import a caller-chosen subset of items from an already-listed `source` without re-listing or filtering by date/kind.
    /// Still deduplicates against `library` unless `options.reimport` is true, and respects `options.thumbnails` / `dryRun` / `limit`.
    public static func importItems(
        _ items: [ImportItem], from source: any PhotoSource, into library: ImportLibrary,
        options: ImportOptions = ImportOptions(), events: @escaping @Sendable (ImportEvent) -> Void = { _ in }
    ) async throws -> ImportSummary {
        let started = ContinuousClock.now
        try Task.checkCancellation()
        try validate(options)
        return try await importSelected(
            items, listedTotal: items.count, tooOld: 0, undated: 0, otherKinds: 0,
            started: started, from: source, into: library, options: options, events: events
        )
    }

    /// Retry only failed full files on the same open source. Preserves the original
    /// size policy. No new listing, thumbnail requests, automatic loop or session close.
    public static func retryFailed(
        _ previous: ImportSummary, from source: any PhotoSource, into library: ImportLibrary,
        events: @escaping @Sendable (ImportEvent) -> Void = { _ in }
    ) async throws -> ImportSummary {
        try Task.checkCancellation()
        let items = previous.failedItems
        var options = ImportOptions(thumbnails: false)
        options.requireOriginal = previous.retryRequiresOriginal
        return try await importSelected(
            items, listedTotal: items.count, tooOld: 0, undated: 0, otherKinds: 0, started: .now,
            from: source, into: library, options: options, retrySession: previous.retrySession, events: events
        )
    }

    private static func importSelected(
        _ inRange: [ImportItem], listedTotal: Int, tooOld: Int, undated: Int, otherKinds: Int,
        started: ContinuousClock.Instant, from source: any PhotoSource, into library: ImportLibrary,
        options: ImportOptions, retrySession: ImportSession? = nil, events: @escaping @Sendable (ImportEvent) -> Void
    ) async throws -> ImportSummary {
        let route = source.route
        let session: ImportSession
        let retrying = retrySession != nil
        if let retrySession, !inRange.isEmpty {
            guard await retrySession.matches(source) else {
                throw ImportError.invalid("The source, camera session or transfer size changed. Refresh the listing and select files again.")
            }
            session = retrySession
        } else {
            session = await ImportSession(source)
        }
        let camera = source as? any SizeSelectableSource
        // A client can wrap a Wi-Fi gallery in its own PhotoSource. In that case
        // only the downloaded bytes can disambiguate a missing size.
        let deferredSizes = (await camera?.fastBrowse ?? (route == .wifi)) && !options.thumbsOnly
        var todo: [(item: ImportItem, day: String, fileName: String, listed: ImportItem)] = []
        var selectionFailures: [(ImportItem, String)] = []
        var already = 0
        for listed in inRange {
            var item = listed
            try ImportPath.check(item.name)
            let day = item.dayKey
            if deferredSizes, item.size == nil, let camera {
                // A smaller Photos copy can have exactly the same name and timestamp.
                // Resolve only selected files, never the rest of a fast gallery.
                if let limit = options.limit, todo.count >= limit { continue }
                do {
                    item.size = try await camera.resolveDeferredSize(item, requireOriginal: options.requireOriginal)
                } catch is CancellationError {
                    throw CancellationError()
                } catch let error as ImportError where error.isLinkFailure {
                    throw error
                } catch {
                    try Task.checkCancellation()
                    selectionFailures.append((item, "\(error)"))
                    continue
                }
                try Task.checkCancellation()
            }
            if retrying || options.reimport || (deferredSizes && item.size == nil) {
                todo.append((item, day, item.name, listed))
                continue
            }
            switch try await library.status(of: item, day: day, route: route, recordAdoption: !options.dryRun,
                                            requireOriginal: options.requireOriginal) {
            case .new(let fileName): todo.append((item, day, fileName, listed))
            case .already: already += 1
            case .adopted:
                already += 1
                events(.skipped(item, options.dryRun ? "already in the folder (dry run)" : "already in the folder (recorded in manifest.json)"))
            }
        }
        if let limit = options.limit, todo.count > limit { todo = Array(todo.prefix(limit)) }

        let plan = ImportPlanSummary(listed: listedTotal, inRange: inRange.count, already: already, toFetch: todo.count,
                                     tooOld: tooOld, undated: undated, otherKinds: otherKinds)
        events(.planned(plan))
        var summary = ImportSummary(route: route, plan: plan)
        summary.retrySession = session
        summary.retryRequiresOriginal = options.requireOriginal
        for (item, reason) in selectionFailures {
            if options.dryRun { summary.failures.append((item.name, reason)) }
            else { summary.recordFailure(item, reason: reason) }
            events(.failed(item, reason))
        }
        var folders = Set<URL>()
        if options.dryRun || todo.isEmpty {
            summary.seconds = seconds(since: started)
            return summary
        }

        // 1. Thumbnails: a quick look at everything new before the slow part.
        if options.thumbnails || options.thumbsOnly {
            for entry in todo {
                if Task.isCancelled {
                    summary.interrupted = true
                    summary.interruption = "cancelled"
                    break
                }
                do {
                    let data: Data
                    if let cached = await options.cachedThumbnails?.jpeg(for: entry.listed, from: source) {
                        data = cached
                    } else {
                        guard let fetched = try await source.thumbnail(for: entry.item), !fetched.isEmpty else { continue }
                        data = fetched
                    }
                    try Task.checkCancellation()
                    let url = try await library.saveThumbnail(data, for: entry.item, day: entry.day,
                                                              byContent: options.cachedThumbnails != nil)
                    summary.thumbnails += 1
                    folders.insert(library.folder(for: entry.day))
                    events(.thumbnail(entry.item, url))
                } catch is CancellationError {
                    summary.interrupted = true
                    summary.interruption = "cancelled"
                    break
                } catch let e as ImportError where e.isLinkFailure {
                    summary.interrupted = true
                    summary.interruption = e.description
                    break
                } catch {
                    events(.failed(entry.item, "thumbnail: \(error)"))
                }
            }
        }
        if options.thumbsOnly || summary.interrupted {
            summary.folders = folders.sorted { $0.path < $1.path }
            summary.seconds = seconds(since: started)
            return summary
        }

        // 2. Full files, newest first: a run cut short has already brought the photos just taken.
        var completed = Set<ImportItem>()
        for (index, entry) in todo.enumerated() {
            if Task.isCancelled {
                summary.interrupted = true
                summary.interruption = "cancelled"
                break
            }
            let item = entry.item
            events(.downloading(item, index: index + 1, of: todo.count))
            let t0 = ContinuousClock.now
            do {
                if retrying, !(await session.matches(source)) {
                    throw ImportError.link("Session changed before retry. Refresh the listing.")
                }
                if options.requireOriginal, (item.size ?? 0) <= 0 {
                    throw ImportError.incomplete("\(item.name): original size unknown. Use a source that reports the original byte count.")
                }
                if try await library.hasLegacyPartial(for: item) {
                    events(.note("\(item.name): retained an older partial in .incoming. Starting a separate transfer because its source cannot be verified."))
                }
                // This hint separates staging names for known sources. Only
                // the provider knows the actual representation and may resume it.
                let resized = await (source as? any SizeSelectableSource)?.photoSize == .resized
                let staged = try await library.stagingURL(for: item, route: route,
                                                          requireOriginal: options.requireOriginal, resized: resized)
                let bytes = try await download(item, from: source, to: staged, requireOriginal: options.requireOriginal) {
                    got, total in events(.progress(item, bytes: got, total: total))
                }
                try Task.checkCancellation()
                if retrying, !(await session.matches(source)) {
                    throw ImportError.link("Session changed during retry. The download remains in .incoming. Refresh the listing.")
                }
                let staging = try ImportDirectory.pin(staged.deletingLastPathComponent())
                let leaf = staged.lastPathComponent
                guard bytes > 0, let file = try staging.info(leaf),
                      file.st_mode & S_IFMT == S_IFREG, file.st_size == bytes else {
                    throw ImportError.incomplete("\(item.name): the downloaded file size could not be verified")
                }
                if item.kind == .jpeg && !JPEGCheck.isComplete(staged) {
                    unlinkat(staging.fd, leaf, 0)
                    throw ImportError.incomplete("\(item.name) arrived but doesn't end like a JPEG; not kept")
                }
                if options.requireOriginal, let want = item.size, bytes != want {
                    throw ImportError.incomplete("\(item.name): expected the original (\(want) bytes), received \(bytes). File retained in .incoming. Check the camera's resize setting and refresh the listing.")
                }
                if let want = item.size, bytes < want {
                    // A whole JPEG that is smaller than announced is a resized copy: an X100VI keeps announcing the
                    // original's length while it resizes (fuji-bridge docs/DEVELOPMENT.md). Keep it, say so.
                    guard item.kind == .jpeg else {
                        unlinkat(staging.fd, leaf, 0)
                        throw ImportError.incomplete("\(item.name): got \(bytes) of \(want) bytes")
                    }
                    events(.note("\(item.name): the camera sent a smaller copy (\(bytes / 1024) KB of \(want / 1024) KB). For originals, turn Bluetooth/SMARTPHONE SETTING › RESIZE IMAGE FOR SMARTPHONE OFF."))
                }
                // The file's own EXIF is the best date. If it disagrees with the listing about the day, trust EXIF.
                let exif = ExifReader.read(url: staged)
                let captured = exif?.captured ?? item.captured
                var day = entry.day
                var fileName = entry.fileName
                // Compare bytes for unknown sizes and retries. A different handle may
                // have succeeded with the same name, size and timestamp. Strict lookups
                // also recheck the capture second if the listing rounded it.
                let compareDownload = retrying || (deferredSizes && item.size == nil && !options.reimport)
                let actualDay = captured?.dayKey ?? day
                if compareDownload || actualDay != day || (options.requireOriginal && captured != item.captured) {
                    day = actualDay
                    var identified = item
                    identified.captured = captured
                    if compareDownload { identified.size = bytes }
                    if options.reimport {
                        fileName = item.name
                    } else if case .new(let n) = try await library.status(
                        of: identified, day: day, route: route, recordAdoption: true,
                        requireOriginal: options.requireOriginal, matchingDownload: staged
                    ) {
                        fileName = n
                    } else {
                        unlinkat(staging.fd, leaf, 0)
                        completed.insert(item)
                        events(.skipped(item, "already imported under \(day)"))
                        continue
                    }
                }
                var stamped = item
                stamped.camera = exif?.model ?? item.camera
                try Task.checkCancellation()
                let (url, record) = try await library.commit(staged: staged, item: stamped, fileName: fileName, day: day,
                                                             captured: captured, route: route, camera: stamped.camera)
                folders.insert(library.folder(for: day))
                completed.insert(item)
                summary.saved.append(record)
                summary.bytes += bytes
                events(.saved(item, url, bytes: bytes, seconds: seconds(since: t0)))
            } catch is CancellationError {
                summary.interrupted = true
                summary.interruption = "cancelled"
                break
            } catch let e as ImportError where e.isLinkFailure {
                events(.failed(item, e.description))
                summary.recordFailure(item, reason: e.description)
                summary.interrupted = true
                summary.interruption = e.description
                break
            } catch {
                events(.failed(item, "\(error)"))
                summary.recordFailure(item, reason: "\(error)")
            }
        }
        summary.failedItems.removeAll { completed.contains($0) }
        summary.folders = folders.sorted { $0.path < $1.path }
        summary.seconds = seconds(since: started)
        return summary
    }

    // A gallery may be configured for browsing. Restore the caller's transfer preference
    // after the full-size request, including when the transfer is interrupted.
    static func download(_ item: ImportItem, from source: any PhotoSource, to destination: URL,
                                 requireOriginal: Bool, progress: @escaping @Sendable (Int, Int?) -> Void) async throws -> Int {
        if requireOriginal, let camera = source as? any SizeSelectableSource, await camera.photoSize == .resized {
            await camera.setPhotoSize(.original)
            do {
                let bytes = try await camera.download(item, to: destination, progress: progress)
                await camera.setPhotoSize(.resized)
                return bytes
            } catch {
                await camera.setPhotoSize(.resized)
                throw error
            }
        }
        return try await source.download(item, to: destination, progress: progress)
    }

    /// EXIF date from the first 64 KB (JPEG) or via the RAF header's pointer to its embedded JPEG.
    static func probeDate(_ item: ImportItem, source: any PhotoSource) async throws -> CaptureTime? {
        switch item.kind {
        case .jpeg:
            guard let head = try await source.read(item, offset: 0, length: 65_536) else { return nil }
            return ExifReader.read(head)?.captured
        case .raw:
            guard let header = try await source.read(item, offset: 0, length: 512),
                  let range = ExifReader.rafEmbeddedJPEG(header),
                  let head = try await source.read(item, offset: range.lowerBound, length: min(65_536, range.count)) else { return nil }
            return ExifReader.read(head)?.captured
        default:
            return nil
        }
    }

    /// EXIF of a file on disk (delegates to `ExifReader.read(url:)`).
    static func headEXIF(_ url: URL) -> ExifInfo? { ExifReader.read(url: url) }

    static func seconds(since t: ContinuousClock.Instant) -> Double {
        let d = ContinuousClock.now - t
        return Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
    }
}

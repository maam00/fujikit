// The "FUJIFILM's phone app already auto-transferred them" route: find today's X100VI photos in the Photos library (iPhone, or a Mac
// with iCloud Photos) and copy the original resource out with its EXIF intact. iOS + macOS, PhotoKit.
//
// An explicit camera filter requires matching Fujifilm EXIF, even for RAF files. Without a filter, a RAF file
// can be identified by extension if its preview is beyond the first 64 KB. Cheap prefilter first: the resource's original
// file name looks like a Fujifilm one (DSCF/_DSF + digits, or .RAF). `deepScan` checks every image of the day instead.
//
// Notes for the app:
// - Info.plist: NSPhotoLibraryUsageDescription. Reading needs .readWrite or .limited access (add-only can't read).
// - FUJIFILM's phone app with "RESIZE IMAGE FOR SMARTPHONE" ON saves ~3 MP copies: same EXIF capture time and camera, fewer bytes.
//   A Photos copy of a photo already imported from the camera (same name and capture second) is skipped; an original
//   imported after its Photos copy is kept too, as DSCF1234_2.JPG (`ImportManifest.entry(matching:)`).
// - Assets that live only in iCloud are downloaded (isNetworkAccessAllowed).
#if canImport(Photos)
import Foundation
@preconcurrency import Photos

public final class PhotoLibrarySource: PhotoSource, @unchecked Sendable {
    public let route = ImportRoute.photos
    /// Check the EXIF of every image of the day, not only Fujifilm-named files.
    public var deepScan: Bool
    /// Optional model filter (e.g. `"X100VI"`). When nil, matches any Fujifilm camera (`ExifInfo.isFujifilm`).
    public var model: String?
    private let log: @Sendable (String) -> Void
    private let lock = NSLock()
    private var resources: [String: PHAssetResource] = [:]

    public init(model: String? = nil, deepScan: Bool = false, log: @escaping @Sendable (String) -> Void = { _ in }) {
        self.model = model
        self.deepScan = deepScan
        self.log = log
    }

    /// Asks for library access if needed. True when this app can read the library.
    public static func authorize() async -> Bool {
        var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status == .notDetermined { status = await PHPhotoLibrary.requestAuthorization(for: .readWrite) }
        return status == .authorized || status == .limited
    }

    /// "DSCF1234.JPG", "_DSF1234.RAF": the names Fujifilm bodies write (phone transfers keep them).
    public static func looksFujifilm(_ name: String) -> Bool {
        let u = name.uppercased()
        if u.hasSuffix(".RAF") { return true }
        for prefix in ["DSCF", "_DSF"] where u.hasPrefix(prefix) {
            let digits = u.utf8.dropFirst(prefix.utf8.count).prefix(4)
            return digits.count == 4 && digits.allSatisfy { (48...57).contains($0) }
        }
        return false
    }

    static func matches(_ filename: String, exif: ExifInfo?, model: String?) -> Bool {
        guard let model, !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return exif?.isFujifilm == true || filename.uppercased().hasSuffix(".RAF")
        }
        let wanted = CameraCompatibility.modelKey(model)
        return !wanted.isEmpty && exif?.isFujifilm == true && CameraCompatibility.modelKey(exif?.model) == wanted
    }

    public func list(hint: ListHint) async throws -> [ImportItem] {
        guard await Self.authorize() else {
            throw ImportError.notAuthorized("No access to the Photos library. Allow it in System Settings / Settings › Privacy › Photos.")
        }
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        if let since = hint.since, let start = Self.startOfDay(since) {
            options.predicate = NSPredicate(format: "creationDate >= %@", start as NSDate)
        }
        let assets = PHAsset.fetchAssets(with: .image, options: options)
        var candidates: [(PHAsset, PHAssetResource)] = []
        assets.enumerateObjects { asset, _, _ in
            for r in PHAssetResource.assetResources(for: asset) where [.photo, .alternatePhoto, .fullSizePhoto].contains(r.type) {
                candidates.append((asset, r))
            }
        }
        log("Photos: \(assets.count) images in range, \(candidates.count) resources")
        var out: [ImportItem] = []
        for (asset, r) in candidates {
            guard deepScan || Self.looksFujifilm(r.originalFilename) else { continue }
            let head = await Self.head(of: r, bytes: 65_536)
            let exif = head.flatMap(ExifReader.read)
            guard Self.matches(r.originalFilename, exif: exif, model: model) else { continue }
            let id = "photos:\(asset.localIdentifier):\(r.type.rawValue)"
            lock.withLock { resources[id] = r }
            let captured = exif?.captured ?? asset.creationDate.map { CaptureTime(date: $0) }
            out.append(ImportItem(id: id, name: r.originalFilename, size: nil, captured: captured, camera: exif?.model))
        }
        log("Photos: \(out.count) \(model ?? "Fujifilm") files")
        return out
    }

    public func thumbnail(for item: ImportItem) async throws -> Data? {
        guard let r = resource(item) else { return nil }
        let kind = ImportFileKind(filename: r.originalFilename)
        guard let head = await Self.head(of: r, bytes: kind == .raw ? 262_144 : 65_536) else { return nil }
        if kind == .raw, let thumbnail = ExifReader.rafThumbnail(head) { return thumbnail }
        if kind == .heif { return ExifReader.heifThumbnail(head) }
        return ExifReader.read(head)?.thumbnail
    }

    public func read(_ item: ImportItem, offset: Int, length: Int) async throws -> Data? {
        try SourceDownload.checkRange(offset: offset, length: length)
        guard offset == 0, let r = resource(item) else { return nil }
        return await Self.head(of: r, bytes: length)
    }

    public func download(_ item: ImportItem, to destination: URL, progress: @escaping @Sendable (Int, Int?) -> Void) async throws -> Int {
        guard let r = resource(item) else { throw ImportError.invalid("\(item.name) isn't in this listing") }
        let staged = try SourceDownload(destination: destination)
        let opts = PHAssetResourceRequestOptions()
        opts.isNetworkAccessAllowed = true
        try await PHAssetResourceManager.default().writeData(for: r, toFile: staged.file, options: opts)
        let size = try staged.publish()
        progress(size, size)
        return size
    }

    public func close() async {}

    private func resource(_ item: ImportItem) -> PHAssetResource? { lock.withLock { resources[item.id] } }

    /// First `bytes` of a resource, then the request is cancelled.
    static func head(of r: PHAssetResource, bytes: Int) async -> Data? {
        guard bytes > 0 else { return nil }
        let opts = PHAssetResourceRequestOptions()
        opts.isNetworkAccessAllowed = true
        let mgr = PHAssetResourceManager.default()
        let acc = HeadAccumulator(limit: bytes)
        return await withCheckedContinuation { (cont: CheckedContinuation<Data?, Never>) in
            let id = mgr.requestData(for: r, options: opts, dataReceivedHandler: { chunk in
                if let prefix = acc.add(chunk) {
                    if let id = prefix.cancel { mgr.cancelDataRequest(id) }
                    cont.resume(returning: prefix.data)
                }
            }, completionHandler: { _ in
                if let d = acc.finish() { cont.resume(returning: d.isEmpty ? nil : d) }
            })
            if acc.register(id) { mgr.cancelDataRequest(id) }
        }
    }

    static func startOfDay(_ day: String) -> Date? {
        let f = day.split(separator: "-").compactMap { Int($0) }
        guard f.count == 3 else { return nil }
        return Calendar.current.date(from: DateComponents(year: f[0], month: f[1], day: f[2]))
    }
}

/// Collects chunks until `limit`, then hands the bytes out exactly once.
final class HeadAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private var done = false
    private var requestID: PHAssetResourceDataRequestID?
    private var cancelWhenRegistered = false
    let limit: Int

    init(limit: Int) { self.limit = limit }

    /// The first callback can run before requestData returns its ID.
    /// In that case the caller cancels the request here, never with a dummy ID.
    func register(_ id: PHAssetResourceDataRequestID) -> Bool {
        lock.withLock {
            requestID = id
            return cancelWhenRegistered
        }
    }

    func add(_ chunk: Data) -> (data: Data, cancel: PHAssetResourceDataRequestID?)? {
        lock.withLock {
            guard !done else { return nil }
            data.append(contentsOf: chunk.prefix(limit - data.count))
            guard data.count == limit else { return nil }
            done = true
            cancelWhenRegistered = requestID == nil
            return (data, requestID)
        }
    }

    /// The bytes, the first time only.
    func finish() -> Data? {
        lock.withLock {
            cancelWhenRegistered = false
            if done { return nil }
            done = true
            return data
        }
    }
}
#endif

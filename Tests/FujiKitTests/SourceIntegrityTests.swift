import Foundation
import Testing
@testable import FujiKit

private extension PTPCardSource {
    func useTestWindow(_ bytes: Int) { window = bytes }
}

/// A finite script so a regression in offset handling cannot hang the test.
private actor ScriptedCard: PTPTransport {
    private let results: [PTPResult]
    private(set) var requests = 0
    private(set) var partials: [[UInt32]] = []

    init(_ results: [PTPResult] = []) { self.results = results }
    func open(timeout: Duration) async throws {}
    func close() async {}
    func transact(_ operation: UInt16, params: [UInt32], dataOut: Data?, timeout: Duration?) async throws -> PTPResult {
        requests += 1
        if operation == PTP.Op.getPartialObject { partials.append(params) }
        guard requests <= results.count else { throw ImportError.invalid("Unexpected request") }
        return results[requests - 1]
    }
}

@Suite("Direct photo source integrity")
struct SourceIntegrityTests {
    private let item = ImportItem(id: "ptp:1", name: "DSCF1234.JPG", size: 1024)
    private let sample = Data(repeating: 0x3C, count: 1024)

    @Test func existingPhotosFoldersAndAliasesAreNeverReplaced() async throws {
        let dir = try TempDir.make("source")
        let fm = FileManager.default
        defer { try? fm.removeItem(at: dir) }
        let original = dir.appendingPathComponent(item.name)
        try sample.write(to: original)
        let folder = FolderSource(root: dir)
        let listed = try await folder.list(hint: .init())
        let photo = try #require(listed.first)
        let other = dir.appendingPathComponent("other")
        let link = dir.appendingPathComponent("link")
        let dangling = dir.appendingPathComponent("dangling")
        let contents = Data([1, 2, 3])
        try contents.write(to: other)
        try fm.createSymbolicLink(at: link, withDestinationURL: other)
        try fm.createSymbolicLink(at: dangling, withDestinationURL: dir.appendingPathComponent("missing"))
        let fake = ScriptedCard()
        let card = PTPCardSource(transport: fake, layout: .standard, route: .usb)
        for target in [original, other, link, dangling, dir] {
            await #expect(throws: ImportError.self) {
                try await folder.download(photo, to: target) { _, _ in }
            }
            await #expect(throws: ImportError.self) {
                try await card.download(item, to: target) { _, _ in }
            }
        }
        #expect(await fake.requests == 0)
        #expect(try Data(contentsOf: original) == sample)
        #expect(try Data(contentsOf: other) == contents)
        #expect(try fm.destinationOfSymbolicLink(atPath: link.path) == other.path)
        #expect(try fm.destinationOfSymbolicLink(atPath: dangling.path).hasSuffix("/missing"))
        let target = dir.appendingPathComponent("copy/sub/photo.jpg")
        let bytes = try await folder.download(photo, to: target) { _, _ in }
        #expect(bytes == sample.count)
        #expect(try Data(contentsOf: target) == sample)
        #expect(try fm.contentsOfDirectory(atPath: target.deletingLastPathComponent().path) == ["photo.jpg"])
    }

    @Test func substitutedFolderEntryCannotRedirectReads() async throws {
        let dir = try TempDir.make("replacement")
        let fm = FileManager.default
        defer { try? fm.removeItem(at: dir) }
        let original = dir.appendingPathComponent(item.name)
        try sample.write(to: original)
        let source = FolderSource(root: dir)
        let listed = try await source.list(hint: .init())
        let photo = try #require(listed.first)
        let target = dir.appendingPathComponent("copy")
        let other = dir.appendingPathComponent("other")
        try fm.moveItem(at: original, to: other)
        try fm.createSymbolicLink(at: original, withDestinationURL: other)
        #expect(try await source.read(photo, offset: 0, length: 8) == nil)
        await #expect(throws: ImportError.self) {
            try await source.download(photo, to: target) { _, _ in }
        }
        #expect(!fm.fileExists(atPath: target.path))
        #expect(try Data(contentsOf: other) == sample)
    }

    @Test func aChangedSourceSizeDoesNotPublishAnUnrelatedFile() async throws {
        let dir = try TempDir.make("changed")
        let fm = FileManager.default
        defer { try? fm.removeItem(at: dir) }
        let original = dir.appendingPathComponent(item.name)
        try sample.write(to: original)
        let source = FolderSource(root: dir)
        let listed = try await source.list(hint: .init())
        let photo = try #require(listed.first)
        let target = dir.appendingPathComponent("copy")
        let changed = Data([0xff, 0xd8, 0xff, 0xd9])
        try changed.write(to: original)
        await #expect(throws: ImportError.self) {
            try await source.download(photo, to: target) { _, _ in }
        }
        #expect(try Data(contentsOf: original) == changed)
        #expect(try fm.contentsOfDirectory(atPath: dir.path) == [item.name])
    }

    @Test func providerCannotEscapeItsDirectoryOrClobberANewerFile() throws {
        let dir = try TempDir.make("provider")
        let fm = FileManager.default
        defer { try? fm.removeItem(at: dir) }
        let destination = dir.appendingPathComponent(item.name)
        let staged = try SourceDownload(destination: destination)
        let other = dir.appendingPathComponent("other")
        try sample.write(to: other)
        try fm.createSymbolicLink(at: staged.file, withDestinationURL: other)
        for name in ["../other", "..", ".", "", "bad\0tail", staged.file.lastPathComponent] {
            #expect(throws: ImportError.self) { try staged.publish(savedAs: name) }
        }
        #expect(try Data(contentsOf: other) == sample)
        #expect(!fm.fileExists(atPath: destination.path))
        try fm.removeItem(at: staged.file)
        try sample.write(to: staged.file)
        let competitor = Data([1, 2, 3])
        try competitor.write(to: destination)
        #expect(throws: ImportError.self) { try staged.publish() }
        #expect(try Data(contentsOf: destination) == competitor)
    }

    @Test func invalidReadRangesNeverReachTheDevice() async throws {
        let fake = ScriptedCard()
        let wifi = PTPCardSource(transport: fake, layout: .fujiWifi, route: .wifi)
        let folder = FolderSource(root: FileManager.default.temporaryDirectory)
        for (offset, length) in [(-1, 1), (0, -1), (0, 0), (Int.max, 1), (1, Int.max)] {
            await #expect(throws: ImportError.self) { try await folder.read(item, offset: offset, length: length) }
            await #expect(throws: ImportError.self) { try await wifi.read(item, offset: offset, length: length) }
            #if canImport(Photos)
            let photos = PhotoLibrarySource()
            await #expect(throws: ImportError.self) { try await photos.read(item, offset: offset, length: length) }
            #endif
        }
        #expect(await fake.requests == 0)
    }

    @Test func tinyTransferWindowsFailBeforePreparingOrOpeningAPartial() async throws {
        let dir = try TempDir.make("window")
        defer { try? FileManager.default.removeItem(at: dir) }
        let target = dir.appendingPathComponent(item.name)
        let fake = ScriptedCard()
        let card = PTPCardSource(transport: fake, layout: .fujiWifi, route: .wifi)
        for size in [0, 1, 511, 8 * 1024 * 1024 + 1] {
            await card.useTestWindow(size)
            await #expect(throws: ImportError.self) { try await card.download(item, to: target) { _, _ in } }
        }
        #expect(await fake.requests == 0)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
    }

    @Test func incompleteAndAlternatingShortRepliesNeverPublish() async throws {
        let dir = try TempDir.make("short")
        defer { try? FileManager.default.removeItem(at: dir) }
        let target = dir.appendingPathComponent(item.name)
        for lengths in [[1, 2], [3, 3], [512, 0]] {
            let fake = ScriptedCard(lengths.map { PTPResult(code: PTP.Response.ok, data: Data(count: $0)) })
            let card = PTPCardSource(transport: fake, layout: .standard, route: .usb)
            await #expect(throws: ImportError.self) { try await card.download(item, to: target) { _, _ in } }
            #expect(await fake.requests == 2)
            #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
        }
        let retry = ScriptedCard([1, 512, 512].map { PTPResult(code: PTP.Response.ok, data: Data(count: $0)) })
        let card = PTPCardSource(transport: retry, layout: .standard, route: .usb)
        await card.useTestWindow(512)
        let size = try await card.download(item, to: target) { _, _ in }
        #expect(size == 1024)
        #expect(await retry.requests == 3)
    }

    @Test func shortReadBeforeAWifiSizePlaceholderStillRequiresAnEndProbe() async throws {
        let dir = try TempDir.make("placeholder")
        defer { try? FileManager.default.removeItem(at: dir) }
        let target = dir.appendingPathComponent(item.name)
        let info = PTPResult(code: PTP.Response.ok, data: PTPObjectInfo.encode(
            layout: .fujiWifi, size: 1024, filename: item.name, captureDate: nil))
        // D226 succeeds. No object properties or D227, so the 1024-byte size
        // is only a placeholder. The first short packet recovers on retry.
        let opening = [PTPResult(code: PTP.Response.ok), PTPResult(code: PTP.Response.operationNotSupported),
                       PTPResult(code: PTP.Response.devicePropNotSupported), info, info]
        let reads = [512, 512, 512].map { PTPResult(code: PTP.Response.ok, data: Data(count: $0)) }
        let fake = ScriptedCard(opening + reads + [PTPResult(code: PTP.Response.ok)])
        let card = PTPCardSource(transport: fake, layout: .fujiWifi, route: .wifi)
        let size = try await card.download(item, to: target) { _, _ in }
        #expect(size == 1536)
        #expect(try Data(contentsOf: target).count == 1536)
        let busy = ScriptedCard(opening + reads.prefix(2) + [PTPResult(code: PTP.Response.deviceBusy)])
        let interrupted = PTPCardSource(transport: busy, layout: .fujiWifi, route: .wifi)
        let partial = dir.appendingPathComponent("second.jpg")
        await #expect(throws: ImportError.self) { try await interrupted.download(item, to: partial) { _, _ in } }
        #expect(!FileManager.default.fileExists(atPath: partial.path))
        #expect(try Data(contentsOf: partial.appendingPathExtension("part")).count == 1024)
    }

    @Test func malformedCameraRepliesCannotMasqueradeAsSuccess() async throws {
        let malformed = ScriptedCard([PTPResult(code: PTP.Response.ok, data: Data([1, 0, 0, 0]))])
        let source = PTPCardSource(transport: malformed, layout: .standard, route: .usb)
        await #expect(throws: ImportError.self) { try await source.list(hint: .init()) }
        let conflict = ScriptedCard([PTPResult(code: PTP.Response.sessionAlreadyOpen, data: Data([1]))])
        let card = PTPCardSource(transport: conflict, layout: .standard, route: .usb)
        await #expect(throws: ImportError.self) { try await card.read(item, offset: 0, length: 1) }
    }

    @Test func aSuccessfulD227RetryDoesNotValidateAnEarlierPlaceholder() async throws {
        let dir = try TempDir.make("retry")
        defer { try? FileManager.default.removeItem(at: dir) }
        let target = dir.appendingPathComponent(item.name)
        let info = PTPResult(code: PTP.Response.ok, data: PTPObjectInfo.encode(
            layout: .fujiWifi, size: 1024, filename: item.name, captureDate: nil))
        let ok = PTPResult(code: PTP.Response.ok)
        let unsupported = PTPResult(code: PTP.Response.operationNotSupported)
        let fake = ScriptedCard([
            ok, unsupported, unsupported, info, // listing with a placeholder
            ok, info,                           // D227 retry succeeds during download
            PTPResult(code: PTP.Response.ok, data: sample),
            PTPResult(code: PTP.Response.ok, data: sample.prefix(512)),
            ok,
        ])
        let card = PTPCardSource(transport: fake, layout: .fujiWifi, route: .wifi, handles: [1, 1])
        let listing = try await card.list(hint: .init())
        #expect(listing.count == 1)
        let photo = try #require(listing.first)
        let size = try await card.download(photo, to: target) { _, _ in }
        #expect(size == 1536)
        #expect(try Data(contentsOf: target).count == 1536)
    }

    #if canImport(Photos)
    @Test func photoKitPrefixCancelsTheCorrectRequestExactlyOnce() throws {
        let early = HeadAccumulator(limit: 4)
        let first = try #require(early.add(sample))
        #expect(first.data == sample.prefix(4))
        #expect(first.cancel == nil)
        #expect(early.register(12))
        #expect(early.finish() == nil)
        #expect(early.add(sample) == nil)
        let registered = HeadAccumulator(limit: 4)
        #expect(!registered.register(42))
        #expect(registered.add(Data([1, 2])) == nil)
        let second = try #require(registered.add(Data([3, 4, 5])))
        #expect(second.data == Data([1, 2, 3, 4]))
        #expect(second.cancel == 42)
        #expect(registered.finish() == nil)
        let short = HeadAccumulator(limit: 4)
        #expect(short.add(Data([1])) == nil)
        #expect(short.finish() == Data([1]))
        #expect(!short.register(42))
        #expect(short.finish() == nil)
    }

    @Test func photoFilenamePrefixRequiresFourDigits() {
        for invalid in ["DSCF", "_DSF", "DSCF1", "_DSF123", "DSCF１２３４.JPG"] {
            #expect(!PhotoLibrarySource.looksFujifilm(invalid))
        }
        #expect(PhotoLibrarySource.looksFujifilm("DSCF1234.JPG"))
    }

    @Test("An explicit Photos model filter also applies to RAF files")
    func photoModelFilter() throws {
        let jpeg = SyntheticJPEG.make(model: "X-T4", dateTimeOriginal: "2026:10:09 12:34:56")
        let exif = try #require(ExifReader.read(SyntheticJPEG.raf(embedding: jpeg, model: "X-T4")))
        let name = "DSCF1234.RAF"
        #expect(PhotoLibrarySource.matches(name, exif: exif, model: "FUJIFILM XT4"))
        #expect(!PhotoLibrarySource.matches(name, exif: exif, model: "X100VI"))
        #expect(!PhotoLibrarySource.matches(name, exif: nil, model: "X-T4"))
        #expect(PhotoLibrarySource.matches(name, exif: nil, model: nil))
        #expect(!PhotoLibrarySource.matches("DSCF1234.JPG", exif: nil, model: nil))
    }
    #endif
}

// Mirrors a selection wrapper that exposes only the public PhotoSource API.
private final class OpaqueCard: PhotoSource {
    let route = ImportRoute.wifi
    let card: PTPCardSource
    init(_ card: PTPCardSource) { self.card = card }
    func list(hint: ListHint) async throws -> [ImportItem] { try await card.list(hint: hint) }
    func read(_ item: ImportItem, offset: Int, length: Int) async throws -> Data? { nil }
    func thumbnail(for item: ImportItem) async throws -> Data? { nil }
    func download(_ item: ImportItem, to destination: URL, progress: @escaping @Sendable (Int, Int?) -> Void) async throws -> Int {
        try await card.download(item, to: destination, progress: progress)
    }
    func close() async { await card.close() }
}

extension SourceIntegrityTests {
    @Test(arguments: [false, true])
    func reconnectChecksPrefixBeforeAlignedResume(swapped: Bool) async throws {
        let root = try TempDir.make("reconnect")
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appendingPathComponent(item.name)
        let photo = ImportItem(id: item.id, name: item.name, size: 2048)
        let first = Data(repeating: 0x41, count: 1024)
        let current = (swapped ? Data(repeating: 0x42, count: 1024) : first) + sample
        func reply(_ data: Data = Data()) -> PTPResult { PTPResult(code: PTP.Response.ok, data: data) }
        let info = reply(PTPObjectInfo.encode(layout: .fujiWifi, size: 2048, filename: photo.name, captureDate: nil))
        // No object properties. Both sessions give the same ObjectInfo, including no date.
        let initial = [reply(), PTPResult(code: PTP.Response.operationNotSupported), reply(), info, info,
                       reply(first), PTPResult(code: PTP.Response.deviceBusy)]
        let reopened = [reply(), reply(), info, info, reply(current.prefix(512))]
        let windows = swapped ? [reply(current.prefix(1024)), reply(sample)] : [reply(sample)]
        let wire = ScriptedCard(initial + reopened + windows)
        let card = PTPCardSource(transport: wire, layout: .fujiWifi, route: .wifi)
        await card.useTestWindow(1024)
        await #expect(throws: ImportError.self) { try await card.download(photo, to: target) { _, _ in } }
        #expect(try Data(contentsOf: target.appendingPathExtension("part")) == first)
        await card.sessionReopened()
        let size = try await card.download(photo, to: target) { _, _ in }
        #expect(size == current.count)
        #expect(try Data(contentsOf: target) == current)
        let retry = await wire.partials.dropFirst(2)
        let expected: [[UInt32]] = swapped ? [[1, 0, 512], [1, 0, 1024], [1, 1024, 1024]]
                                           : [[1, 0, 512], [1, 1024, 1024]]
        #expect(Array(retry) == expected)
    }

    @Test(arguments: [1024, 1700])
    func foreignPartialNeverBecomesAnotherPhoto(length: Int) async throws {
        let root = try TempDir.make("foreign")
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appendingPathComponent(item.name)
        let partial = target.appendingPathExtension("part")
        let prior = Data(repeating: 0xa5, count: length)
        try prior.write(to: partial)
        let wire = ScriptedCard([PTPResult(code: PTP.Response.ok, data: sample)])
        let card = PTPCardSource(transport: wire, layout: .standard, route: .usb)
        _ = try await card.download(item, to: target) { _, _ in }
        #expect(await wire.requests == 1)
        #expect(try Data(contentsOf: partial) == prior)
        #expect(try Data(contentsOf: target) == sample)
    }

    @Test func opaqueResizedRetryFetchesOriginalFromZero() async throws {
        let root = try TempDir.make("variant")
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appendingPathComponent(item.name)
        let ok = PTPResult(code: PTP.Response.ok)
        let info = PTPResult(code: PTP.Response.ok, data: PTPObjectInfo.encode(
            layout: .fujiWifi, size: 1024, filename: item.name, captureDate: nil))
        let small = Data(repeating: 0x41, count: 512)
        let wire = ScriptedCard([
            ok, ok, PTPResult(code: PTP.Response.operationNotSupported), ok, info, info,
            PTPResult(code: PTP.Response.ok, data: small), PTPResult(code: PTP.Response.deviceBusy),
            ok, info, PTPResult(code: PTP.Response.ok, data: sample.prefix(512)),
            PTPResult(code: PTP.Response.ok, data: sample.suffix(512))
        ])
        let card = PTPCardSource(transport: wire, layout: .fujiWifi, route: .wifi)
        let source = OpaqueCard(card)
        await card.useTestWindow(512)
        await card.setPhotoSize(.resized)
        await #expect(throws: ImportError.self) {
            try await PhotoImporter.download(item, from: source, to: target, requireOriginal: false) { _, _ in }
        }
        let partial = target.appendingPathExtension("part")
        #expect(try Data(contentsOf: partial) == small)
        await card.setPhotoSize(.original)
        _ = try await PhotoImporter.download(item, from: source, to: target, requireOriginal: false) { _, _ in }
        #expect(try Data(contentsOf: target) == sample)
        #expect(try Data(contentsOf: partial) == small)
        #expect(await wire.requests == 12)
    }

    @Test func substitutedSourceAncestorCannotRedirectReads() async throws {
        let root = try TempDir.make("ancestor")
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let dcim = root.appendingPathComponent("DCIM")
        let album = dcim.appendingPathComponent("100_FUJI")
        let outside = root.appendingPathComponent("external")
        try fm.createDirectory(at: album, withIntermediateDirectories: true)
        try sample.write(to: album.appendingPathComponent(item.name))
        let source = FolderSource(root: dcim)
        let photo = try #require(try await source.list(hint: .init()).first)
        try fm.moveItem(at: album, to: outside)
        try fm.createSymbolicLink(at: album, withDestinationURL: outside)
        #expect(try await source.read(photo, offset: 0, length: 512) == nil)
        let destination = root.appendingPathComponent("copy")
        await #expect(throws: ImportError.self) { try await source.download(photo, to: destination) { _, _ in } }
        #expect(!fm.fileExists(atPath: destination.path))
    }
}

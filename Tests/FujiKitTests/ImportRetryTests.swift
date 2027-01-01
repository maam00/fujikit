import Foundation
import Testing
@testable import FujiKit

private actor RetrySource: PhotoSource {
    nonisolated let route = ImportRoute.usb
    private let files: [String: Data]
    private var failure: ImportError?
    private(set) var calls: [String] = []

    init(files: [String: Data], failure: ImportError? = nil) {
        self.files = files
        self.failure = failure
    }

    func list(hint: ListHint) async throws -> [ImportItem] { calls.append("list"); return [] }
    func close() async { calls.append("close") }
    func read(_ item: ImportItem, offset: Int, length: Int) async throws -> Data? { nil }
    func thumbnail(for item: ImportItem) async throws -> Data? {
        calls.append("preview \(item.id)")
        if item.id == "c" { throw ImportError.incomplete("Preview unavailable") }
        return files[item.id]
    }
    func download(_ item: ImportItem, to destination: URL, progress: @escaping @Sendable (Int, Int?) -> Void) async throws -> Int {
        calls.append("file \(item.id)")
        if item.id == "b", let failure {
            self.failure = nil
            throw failure
        }
        guard let data = files[item.id] else { throw ImportError.invalid(item.id) }
        try data.write(to: destination)
        return data.count
    }
}

@Suite("Selected imports and retries")
struct ImportRetryTests {
    private let day = "2026-10-09"

    private func jpeg(_ seed: UInt8) -> Data {
        SyntheticJPEG.make(dateTimeOriginal: exifDate(day), payloadBytes: 500, seed: seed)
    }

    private func item(_ id: String, name: String = "DSCF0001.JPG") -> ImportItem {
        ImportItem(id: id, name: name, size: jpeg(1).count, captured: CaptureTime.parsePTP(ptpDate(day)))
    }

    @Test func sameNameDifferentHandles() async throws {
        let root = try TempDir.make("retry-handles")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = ImportLibrary(root: root)
        let a = item("a"), b = item("b"), c = item("c", name: "DSCF0002.JPG")
        let files = ["a": jpeg(1), "b": jpeg(2), "c": jpeg(3)]
        #expect(files["a"] != files["b"] && files["a"]?.count == files["b"]?.count)
        let source = RetrySource(files: files, failure: .incomplete("Interrupted file"))
        var options = ImportOptions()
        options.requireOriginal = true
        options.cachedThumbnails = await ImportThumbnailCache(for: source, thumbnails: [a: jpeg(4), b: Data([0xFF])])
        let events = EventBox()
        let first = try await PhotoImporter.importItems([a, b, c], from: source, into: library, options: options,
                                                         events: events.add)
        #expect(first.failedItems == [b])
        #expect(first.failures.count == 1 && first.saved.count == 2 && first.thumbnails == 2)
        let previews = events.events.compactMap { event -> URL? in
            if case .thumbnail(_, let url) = event { return url }
            return nil
        }
        try #require(previews.count == 2)
        #expect(try Data(contentsOf: previews[0]) == jpeg(4))
        #expect(try Data(contentsOf: previews[1]) == jpeg(2))

        let retry = try await PhotoImporter.retryFailed(first, from: source, into: library)
        #expect(retry.failedItems.isEmpty && retry.failures.isEmpty)
        #expect(retry.saved.map(\.file) == ["DSCF0001_2.JPG"])
        let dir = library.folder(for: day)
        #expect(try Data(contentsOf: dir.appendingPathComponent(a.name)) == jpeg(1))
        #expect(try Data(contentsOf: dir.appendingPathComponent("DSCF0001_2.JPG")) == jpeg(2))
        _ = try await PhotoImporter.retryFailed(retry, from: source, into: library)
        #expect(await source.calls == ["preview b", "preview c", "file a", "file b", "file c", "file b"])
    }

    @Test func interruptedBatchAndOtherSource() async throws {
        let root = try TempDir.make("retry-session")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = ImportLibrary(root: root)
        let a = item("a"), b = item("b")
        let files = ["a": jpeg(1), "b": jpeg(2)]
        let source = RetrySource(files: files, failure: .link("Disconnected"))
        let other = RetrySource(files: files)
        var options = ImportOptions(thumbsOnly: true)
        options.cachedThumbnails = await ImportThumbnailCache(for: source, thumbnails: [a: jpeg(4)])
        _ = try await PhotoImporter.importItems([a], from: other, into: library, options: options)
        #expect(await other.calls == ["preview a"])
        var changed = a
        changed.size = 42
        _ = try await PhotoImporter.importItems([changed], from: source, into: library, options: options)
        let first = try await PhotoImporter.importItems([b, a], from: source, into: library, options: .init(thumbnails: false))
        #expect(first.interrupted && first.failedItems == [b])
        await #expect(throws: ImportError.self) {
            try await PhotoImporter.retryFailed(first, from: other, into: library)
        }
        #expect(await other.calls == ["preview a"])
        let retry = try await PhotoImporter.retryFailed(first, from: source, into: library)
        #expect(retry.saved.count == 1 && retry.failedItems.isEmpty)
        #expect(await source.calls == ["preview a", "file b", "file b"])
    }

    @Test func repeatedSelectionSucceededAndPreviewFailureOnly() async throws {
        let root = try TempDir.make("retry-no-work")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = ImportLibrary(root: root)
        let b = item("b"), c = item("c", name: "C.JPG")
        let source = RetrySource(files: ["b": jpeg(2), "c": jpeg(3)], failure: .incomplete("Try again"))
        let first = try await PhotoImporter.importItems([b, b, c], from: source, into: library, options: .init(thumbnails: false))
        #expect(first.saved.count == 2 && first.failures.count == 1 && first.failedItems.isEmpty)
        _ = try await PhotoImporter.retryFailed(first, from: source, into: library)
        let only = try await PhotoImporter.importItems([c], from: source, into: library, options: .init(thumbsOnly: true, reimport: true))
        _ = try await PhotoImporter.retryFailed(only, from: source, into: library)
        #expect(await source.calls == ["file b", "file b", "file c", "preview c"])
    }

    @Test func replacedCardDoesNotReusePreview() async throws {
        let root = try TempDir.make("retry-preview")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = ImportLibrary(root: root)
        let wire = FakeUSBCard(files: [.init(handle: 1, name: "A.JPG", data: jpeg(1), date: ptpDate(day))])
        let source = PTPCardSource(transport: wire, layout: .standard, route: .usb)
        let items = try await source.list(hint: .init())
        let selected = try #require(items.first)
        var options = ImportOptions(thumbsOnly: true)
        options.cachedThumbnails = await ImportThumbnailCache(for: source, thumbnails: [selected: jpeg(4)])
        await source.sessionReopened()
        let result = try await PhotoImporter.importItems(items, from: source, into: library, options: options)
        #expect(result.thumbnails == 1 && result.saved.isEmpty)
        #expect(wire.log.filter { $0.op == PTP.Op.getThumb }.count == 1)
    }

    @Test func strictRetryPreservesOriginalAndRejectsStaleGallery() async throws {
        let root = try TempDir.make("retry-strict")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = ImportLibrary(root: root)
        var behavior = FakeFujiWifiCamera.Behavior()
        behavior.answersObjectProps = false
        behavior.lieAboutSize = true
        behavior.ignoresOriginalRequest = true
        let full = SyntheticJPEG.make(dateTimeOriginal: exifDate(day), payloadBytes: 12_000)
        let frame = FakeFujiWifiCamera.Frame(handle: 1, name: "A.JPG", data: full, date: ptpDate(day), resized: jpeg(1))
        let fake = FakeFujiWifiCamera(frames: [frame], behavior: behavior)
        let port = try await fake.start()
        defer { fake.stop() }
        var config = FujiWifiCamera.Config(transport: .init(host: "127.0.0.1", port: port))
        config.fastBrowse = true
        config.photoSize = .resized
        let source = FujiWifiCamera(config: config)
        let items = try await source.list(hint: .init())
        let selected = try #require(items.first)
        #expect(selected.size == nil)
        var options = ImportOptions()
        options.requireOriginal = true
        options.cachedThumbnails = await ImportThumbnailCache(for: source, thumbnails: [selected: jpeg(4)])
        let first = try await PhotoImporter.importItems(items, from: source, into: library, options: options)
        #expect(first.thumbnails == 1 && first.failedItems.first?.size == full.count)
        #expect(!fake.record.commands.contains { $0.op == PTP.Op.getThumb })
        let retry = try await PhotoImporter.retryFailed(first, from: source, into: library)
        #expect(retry.saved.isEmpty && retry.failedItems == first.failedItems)
        #expect(await source.photoSize == .resized)
        #expect(fake.record.connections == 1 && fake.record.closeSessions == 0)
        await source.setPhotoSize(.original)
        await #expect(throws: ImportError.self) {
            try await PhotoImporter.retryFailed(retry, from: source, into: library)
        }
        await source.setPhotoSize(.resized)
        await source.close()
        await #expect(throws: ImportError.self) {
            try await PhotoImporter.retryFailed(retry, from: source, into: library)
        }
        #expect(fake.record.connections == 1)
    }
}

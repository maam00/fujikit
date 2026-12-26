import Foundation
import FujiKit
import Testing
@testable import Darkroom

private actor TestCard: PhotoSource {
    nonisolated let route = ImportRoute.usb
    let items: [ImportItem]
    let data: Data
    var downloads = [String]()

    init(_ items: [ImportItem], _ data: Data) {
        self.items = items
        self.data = data
    }

    func list(hint: ListHint) async throws -> [ImportItem] { items }
    func thumbnail(for item: ImportItem) async throws -> Data? { nil }
    func read(_ item: ImportItem, offset: Int, length: Int) async throws -> Data? { nil }
    func download(_ item: ImportItem, to destination: URL, progress: @escaping @Sendable (Int, Int?) -> Void) async throws -> Int {
        downloads.append(item.name)
        try data.write(to: destination)
        return data.count
    }
    func close() async {}
}

private let day = CaptureTime(year: 2026, month: 10, day: 15)
private let previous = CaptureTime(year: 2026, month: 10, day: 14)

@Test func newestDayAndFileLimitUseCaptureTimeAndFormat() throws {
    let catalog = (0...103).map {
        ImportItem(id: String($0), name: "A\($0).JpG", size: 100,
                   captured: CaptureTime(year: 2026, month: 10, day: 15, minute: $0 / 60, second: $0 % 60))
    } + [ImportItem(id: "old", name: "Z.RAF", captured: previous),
         ImportItem(id: "movie", name: "Z.MOV", captured: CaptureTime(year: 2026, month: 10, day: 16))]
    let selected = try Card.latest(catalog, raw: false)
    #expect(selected.map(\.id) == (4...103).reversed().map { String($0) })
    #expect(throws: Failure.self) { _ = try Card.latest(catalog, raw: true) }
    #expect(throws: Failure.self) { _ = try Card.latest([ImportItem(id: "x", name: "A.JPG")], raw: false) }
}

@Test func pairedRAFsInheritUnambiguousDatesOnly() async throws {
    let folder = try Session.newFolder(in: FileManager.default.temporaryDirectory, prefix: "CardTest")
    defer { try? FileManager.default.removeItem(at: folder) }
    let data = FakeRawConvCamera.tinyRAF()
    let source = TestCard([
        ImportItem(id: "a", name: "A.RAF", size: data.count),
        ImportItem(id: "b", name: "a.JPG", captured: day),
        ImportItem(id: "c", name: "B.RAF", size: data.count),
        ImportItem(id: "d", name: "B.JPG", captured: day),
        ImportItem(id: "e", name: "B.JPG", captured: previous),
        ImportItem(id: "f", name: "C.RAF", size: data.count, captured: previous)
    ], data)
    let urls = try await Card.copy(from: source, raw: true, into: folder) { _ in }
    #expect(urls.map(\.lastPathComponent) == ["A.RAF"])
    #expect(try Data(contentsOf: urls[0]) == data)
    await #expect(throws: Failure.self) {
        try await Card.copy(from: source, raw: true, into: folder) { _ in }
    }
    #expect(await source.downloads == ["A.RAF"])
    #expect(try Data(contentsOf: urls[0]) == data)
}

@Test func jpegFolderCopyLeavesOriginalIntact() async throws {
    let folder = try Session.newFolder(in: FileManager.default.temporaryDirectory, prefix: "CardTest")
    defer { try? FileManager.default.removeItem(at: folder) }
    let input = try Session.newFolder(in: folder, prefix: "Card")
    let output = try Session.newFolder(in: folder, prefix: "Out")
    let bytes = FakeRawConvCamera.Config().renderBytes
    let original = input.appendingPathComponent("A.jpg")
    try bytes.write(to: original)
    let result = try await Card.copy(from: FolderSource(root: input), raw: false, into: output) { _ in }
    #expect(result.map(\.lastPathComponent) == ["A.jpg"])
    #expect(try Data(contentsOf: result[0]) == bytes)
    #expect(try Data(contentsOf: original) == bytes)
}

@Test func truncatedWrongBodyBrokenImageAndUnsafeNamesFailWithoutPublishing() async throws {
    let folder = try Session.newFolder(in: FileManager.default.temporaryDirectory, prefix: "CardTest")
    defer { try? FileManager.default.removeItem(at: folder) }
    let raf = FakeRawConvCamera.tinyRAF()
    let broken = FakeRawConvCamera.tinyJPEG(width: 16, height: 16)
    for (name, size, data) in [
        ("One.RAF", raf.count + 1, raf), ("Two.RAF", raf.count, FakeRawConvCamera.tinyRAF(model: "X-T5")),
        ("Bad.jpg", broken.count, broken), ("../path.raf", raf.count, raf), ("TooBig.raf", Int.max, raf)
    ] {
        let source = TestCard([.init(id: "1", name: name, size: size, captured: day)], data)
        await #expect(throws: Failure.self) {
            try await Card.copy(from: source, raw: name != "Bad.jpg", into: folder) { _ in }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }
}

@Test func cancellationBeforeDownloadSkipsTransfer() async throws {
    let folder = try Session.newFolder(in: FileManager.default.temporaryDirectory, prefix: "CardTest")
    defer { try? FileManager.default.removeItem(at: folder) }
    let data = FakeRawConvCamera.tinyRAF()
    let source = TestCard([.init(id: "1", name: "test.raf", size: data.count, captured: day)], data)
    let work = Task {
        try await Card.copy(from: source, raw: true, into: folder) { _ in
            withUnsafeCurrentTask { $0?.cancel() }
        }
    }
    await #expect(throws: CancellationError.self) { try await work.value }
    #expect(await source.downloads.isEmpty)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
}

@Test @MainActor func switchRequiresRemovalAndHonorsTimeoutAndCancellation() async throws {
    try await Card.waitForRemoval(timeout: .zero) { true }
    await #expect(throws: Failure.self) { try await Card.waitForRemoval(timeout: .zero) { false } }
    let wait = Task { try await Card.waitForRemoval { false } }
    wait.cancel()
    await #expect(throws: CancellationError.self) { try await wait.value }
}

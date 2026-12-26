import Foundation
import FujiKit
import Testing
@testable import Darkroom

private struct BatchFiles {
    let root: URL
    let output: URL
    let rafs: [URL]
    let originals = [FakeRawConvCamera.tinyRAF(size: 8192), FakeRawConvCamera.tinyRAF(size: 4096)]

    init() throws {
        let root = try Session.newFolder(in: FileManager.default.temporaryDirectory, prefix: "BatchTest")
        self.root = root
        output = try Session.newFolder(in: root, prefix: "Developed")
        rafs = try originals.enumerated().map { i, data in
            let image = try Session.newFolder(in: root, prefix: "Card-\(i)").appendingPathComponent("DSCF0001.RAF")
            try data.write(to: image)
            return image
        }
    }

    func folders() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: output, includingPropertiesForKeys: nil)
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    func receipt(_ folder: URL) throws -> RenderManifest {
        try JSONDecoder().decode(RenderManifest.self, from: Data(contentsOf: folder.appendingPathComponent("renders.json")))
    }

    func cleanup() { try? FileManager.default.removeItem(at: root) }
}

private actor ProgressLog {
    var lines: [String] = []
    func add(_ line: String) { lines.append(line) }
}

@Test func batchUsesOneSessionFreshProfilesAndOrderedSeparateReceipts() async throws {
    let files = try BatchFiles()
    defer { files.cleanup() }
    var config = FakeRawConvCamera.Config()
    config.listUploadedRAF = true
    config.pollsUntilReady = 0
    let camera = FakeRawConvCamera(config: config)
    let variants = [RenderVariant.unchanged, Session.defaults[1]]
    let progress = ProgressLog()
    let groups = try await Session.batch(files.rafs, variants: variants, into: files.output, via: camera) { line in
        await progress.add(line)
        if line.contains("Photo 2 of 2") && line.contains("Sending") {
            // Give RAF #2 a distinct unpatched profile to detect accidental reuse of the first one.
            await camera.configure { $0.profile[60] = 42 }
        }
    }
    let commands = await camera.commands
    #expect(commands.filter { $0.op == 0x1001 }.count == 1)
    #expect(commands.filter { $0.op == FujiRawConverter.Op.sendObject2 }.compactMap(\.dataOut) == files.originals)
    #expect(await camera.renderedProfiles.map { $0[60] } == [0, 0, 42, 42])
    #expect(await camera.startValues == [1, 1, 1, 1])
    #expect(await camera.deletedHandles.count == 4)
    #expect(await !camera.deletedHandles.contains(1))
    #expect(await camera.closed)
    #expect(await progress.lines.filter { $0.contains("Rendering") }.count == 4)
    let folders = try files.folders()
    try #require(folders.count == 2 && groups.count == 2)
    for i in files.rafs.indices {
        let receipt = try files.receipt(folders[i])
        #expect(receipt.rehearsal && receipt.aborted == nil)
        #expect(receipt.source.rafBytes == files.originals[i].count)
        #expect(receipt.variants.map(\.name) == variants.map(\.name))
        #expect(receipt.variants.allSatisfy { $0.sha256?.count == 64 && $0.error == nil })
        #expect(groups[i].map(\.label) == variants.map { $0.label ?? $0.name })
        #expect(groups[i].allSatisfy { $0.url.deletingLastPathComponent().lastPathComponent == folders[i].lastPathComponent })
        #expect(try Data(contentsOf: files.rafs[i]) == files.originals[i])
    }
}

@Test func batchChecksEverySourceBeforeConnecting() async throws {
    let files = try BatchFiles()
    defer { files.cleanup() }
    try FakeRawConvCamera.tinyRAF(model: "X-T4").write(to: files.rafs[1])
    let camera = FakeRawConvCamera()
    for sources in [[], files.rafs] {
        await #expect(throws: Failure.self) {
            _ = try await Session.batch(sources, variants: [.unchanged], into: files.output, via: camera) { _ in }
        }
    }
    #expect(await !camera.opened)
    #expect(try files.folders().isEmpty)
}

@Test func batchStopsOnUnconfirmedTemporaryJPEGRemoval() async throws {
    let files = try BatchFiles()
    defer { files.cleanup() }
    var config = FakeRawConvCamera.Config()
    config.refuseOps = [FujiRawConverter.Op.deleteObject]
    config.pollsUntilReady = 0
    let camera = FakeRawConvCamera(config: config)
    await #expect(throws: Failure.self) {
        _ = try await Session.batch(files.rafs, variants: Session.defaults, into: files.output, via: camera) { _ in }
    }
    #expect(await camera.startValues == [1])
    #expect(await camera.uploadedRAF == files.originals[0])
    #expect(await camera.deletedHandles.isEmpty)
    #expect(await camera.closed)
    let folders = try files.folders()
    try #require(folders.count == 1)
    let receipt = try files.receipt(folders[0])
    #expect(receipt.aborted?.contains("cleanup") == true)
    let record = try #require(receipt.variants.first)
    #expect(record.error != nil && record.sha256 != nil)
    #expect(try Data(contentsOf: folders[0].appendingPathComponent(#require(record.file))) == config.renderBytes)
}

@Test func batchCancellationFinishesInFlightRenderThenStopsBeforeNextLook() async throws {
    let files = try BatchFiles()
    defer { files.cleanup() }
    var config = FakeRawConvCamera.Config()
    config.pollsUntilReady = 1
    let camera = FakeRawConvCamera(config: config)
    let work = Task {
        try await Session.batch(files.rafs, variants: Session.defaults, into: files.output, via: camera) { _ in }
    }
    let deadline = ContinuousClock.now + .seconds(3)
    while await camera.startValues.isEmpty && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(1))
    }
    work.cancel()
    await #expect(throws: CancellationError.self) { try await work.value }
    #expect(await camera.closed)
    #expect(await camera.startValues == [1])
    #expect(await camera.deletedHandles.count == 1)
    let folder = try #require(files.folders().first)
    let receipt = try files.receipt(folder)
    #expect(receipt.aborted?.contains("Cancelled") == true)
    #expect(receipt.variants.count == 1)
    #expect(try files.folders().count == 1)
}

@Test func batchPreservesFinishedReceiptWhenNextPhotoIsInvalid() async throws {
    let files = try BatchFiles()
    defer { files.cleanup() }
    var config = FakeRawConvCamera.Config()
    config.pollsUntilReady = 0
    let camera = FakeRawConvCamera(config: config)
    await #expect(throws: (any Error).self) {
        _ = try await Session.batch(files.rafs, variants: [.unchanged], into: files.output, via: camera) { line in
            if line.contains("Photo 2 of 2") && line.contains("Sending") {
                await camera.configure { $0.renderBytes = Data([0xff, 0xd8, 0xff, 0xd9]) }
            }
        }
    }
    let folders = try files.folders()
    try #require(folders.count == 2)
    let first = try files.receipt(folders[0])
    let second = try files.receipt(folders[1])
    #expect(first.aborted == nil && first.variants.count == 1)
    #expect(second.aborted != nil && second.variants.isEmpty)
    #expect(await camera.startValues == [1, 1])
    #expect(await camera.deletedHandles.count == 1)
    #expect(await camera.closed)
}

@Test func preexistingReceiptSurvivesSingleRenderAttempt() async throws {
    let files = try BatchFiles()
    defer { files.cleanup() }
    let existing = files.output.appendingPathComponent("renders.json")
    let previous = Data("prior receipt".utf8)
    try previous.write(to: existing)
    let camera = FakeRawConvCamera()
    await #expect(throws: (any Error).self) {
        _ = try await Session.render(files.rafs[0], variants: [.unchanged], into: files.output, via: camera) { _ in }
    }
    #expect(try Data(contentsOf: existing) == previous)
    #expect(await !camera.opened)
}

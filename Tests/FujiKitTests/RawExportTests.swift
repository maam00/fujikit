#if os(macOS)
import Foundation
import Testing
@testable import FujiKit
@testable import fuji

@Suite("Single-file RAW export", .timeLimit(.minutes(1)))
struct RawExportTests {
    private func shortProfile() -> Data {
        var cells = [Int32](repeating: 0, count: 23)
        cells[8] = 1
        cells[11] = 1
        return FakeRawConvCamera.profile(iop: "SYNTH", params: cells, length: 601)
    }

    @Test("Dry run saves every short-profile result and fails for missing fields", arguments: [false, true])
    @MainActor func shortProfileDryRun(includeUnsupported: Bool) async throws {
        let root = try TempDir.make("short-profile-dry")
        defer { try? FileManager.default.removeItem(at: root) }
        let raf = root.appendingPathComponent("One.RAF")
        let profile = root.appendingPathComponent("base.d185.bin")
        let list = root.appendingPathComponent("variants.json")
        try FakeRawConvCamera.tinyRAF().write(to: raf)
        try shortProfile().write(to: profile)
        var looks = [RenderVariant(name: "sun", settings: .init(whiteBalance: .mode(.daylight)))]
        if includeUnsupported {
            looks.insert(RenderVariant(name: "missing", settings: .init(clarity: 0)), at: 0)
        }
        try JSONEncoder().encode(looks).write(to: list)
        let args = ["rawconv", raf.path, "--dry-run", "--profile", profile.path, "--layout", "full",
                    "--variants", list.path, "--out", root.path]
        let status = await CLI.run(args)
        #expect(status == (includeUnsupported ? 1 : 0))
        let data = try Data(contentsOf: root.appendingPathComponent("renders.json"))
        let manifest = try JSONDecoder().decode(RenderManifest.self, from: data)
        #expect(manifest.dryRun && manifest.profile?.count == 23)
        #expect(manifest.variants.map(\.name) == looks.map(\.name))
        #expect(manifest.variants.allSatisfy { $0.file == nil })
        let valid = try #require(manifest.variants.last)
        #expect(valid.error == nil)
        #expect(valid.changes.map(\.index).sorted() == [11, 12])
        if includeUnsupported {
            #expect(manifest.variants.first?.error?.contains("D185 cell 27 is absent") == true)
        }
    }

    @Test("RAW export keeps a short profile at 601 bytes and preserves the default FilmKit layout")
    @MainActor func shortProfileExport() async throws {
        let root = try TempDir.make("short-profile-export")
        defer { try? FileManager.default.removeItem(at: root) }
        let raf = root.appendingPathComponent("One.RAF")
        let list = root.appendingPathComponent("variants.json")
        try FakeRawConvCamera.tinyRAF().write(to: raf)
        let look = RenderVariant(name: "sun", settings: .init(whiteBalance: .mode(.daylight)))
        try JSONEncoder().encode([look]).write(to: list)
        var config = FakeRawConvCamera.Config()
        config.profile = shortProfile()
        config.pollsUntilReady = 0
        let camera = FakeRawConvCamera(config: config)
        let args = ["rawconv", raf.path, "--rehearse", "--variants", list.path, "--out", root.path, "--poll-ms", "1"]
        try await RawConvCLI.run(args, rehearsalCamera: camera)
        var expected = try D185Profile(config.profile)
        expected[12] = 4
        #expect(await camera.renderedProfiles == [expected.bytes])
    }

    private enum Failure: CaseIterable, Sendable {
        case occupied, download, cleanup, none
    }

    @Test("Store and camera failures stay distinct, and no ambiguous result advances the queue", arguments: Failure.allCases)
    @MainActor private func export(_ failure: Failure) async throws {
        let root = try TempDir.make("raw-export")
        defer { try? FileManager.default.removeItem(at: root) }
        let raf = root.appendingPathComponent("One.RAF")
        try FakeRawConvCamera.tinyRAF().write(to: raf)
        let output = root.appendingPathComponent("One__unchanged.REHEARSAL.jpg")
        let args = ["rawconv", raf.path, "--out", root.path, "--rehearse", "--repeat", "2", "--poll-ms", "1"]
        var config = FakeRawConvCamera.Config()
        config.pollsUntilReady = 0
        switch failure {
        case .occupied: try Data("mine".utf8).write(to: output)
        case .download: config.timeoutOn = FujiRawConverter.Op.getObject
        case .cleanup: config.refuseOps.insert(FujiRawConverter.Op.deleteObject)
        case .none: break
        }
        let camera = FakeRawConvCamera(config: config)
        do {
            try await RawConvCLI.run(args, rehearsalCamera: camera)
            #expect(failure == .none)
        } catch {
            #expect(failure != .none)
        }
        let bytes = try Data(contentsOf: root.appendingPathComponent("renders.json"))
        let receipt = try JSONDecoder().decode(RenderManifest.self, from: bytes)
        #expect(await camera.closed)
        #expect(await camera.ops.filter { $0 == FujiRawConverter.Op.sendObject2 }.count == 1)
        #expect(await camera.renderedProfiles.count == (failure == .none ? 2 : 1))
        #expect(receipt.variants.count == (failure == .none ? 2 : 1))
        #expect((receipt.aborted == nil) == (failure == .none))
        #expect((receipt.variants.first?.error == nil) == (failure == .none))
        let deletes = await camera.ops.filter { $0 == FujiRawConverter.Op.deleteObject }.count
        switch failure {
        case .occupied:
            #expect(deletes == 0)
            #expect(try Data(contentsOf: output) == Data("mine".utf8))
            #expect(receipt.variants.first?.file == nil)
        case .download:
            #expect(deletes == 0)
            #expect(!FileManager.default.fileExists(atPath: output.path))
            #expect(receipt.variants.first?.file == nil)
        case .cleanup, .none:
            #expect(deletes == (failure == .none ? 2 : 1))
            #expect(try Data(contentsOf: output) == config.renderBytes)
            #expect(receipt.variants.allSatisfy { $0.file == output.lastPathComponent && $0.sha256 != nil })
            if failure == .cleanup { #expect(receipt.aborted?.contains("cleanup") == true) }
        }
    }

    @Test("Never discard a timing repeat whose bytes differ or whose original disappeared")
    func repeatStorage() throws {
        let root = try TempDir.make("raw-repeat")
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = try #require(try DevelopBatch.Output(root, creating: true))
        let config = FakeRawConvCamera.Config()
        try folder.saveNew(config.renderBytes, as: "first.jpg")
        #expect(try folder.saveRender(config.renderBytes, as: "identical.jpg", reusing: "first.jpg") == "first.jpg")
        #expect(try folder.saveRender(config.thumbBytes, as: "changed.jpg", reusing: "first.jpg") == "changed.jpg")
        #expect(try folder.saveRender(config.renderBytes, as: "fresh.jpg", reusing: "missing.jpg") == "fresh.jpg")
        #expect(try folder.read("changed.jpg", limit: config.thumbBytes.count) == config.thumbBytes)
        #expect(try folder.read("fresh.jpg", limit: config.renderBytes.count) == config.renderBytes)
        #expect(try folder.read("identical.jpg", limit: config.renderBytes.count) == nil)
    }
}
#endif

import Foundation
import FujiKit
import Testing
@testable import FujiWirelessStarter

@Suite("Wireless import over loopback", .serialized)
struct WirelessTests {
    @Test("Retry the lost window, verify the original, then skip it on a new session")
    func automaticRecovery() async throws {
        try await Demo.main()
    }

    @Test("Exhausted retries preserve the partial file for a new import")
    func laterRecovery() async throws {
        var behavior = FakeFujiWifiCamera.Behavior()
        behavior.dropAfterPartialBytes = 1 << 20
        try await Loopback.withCamera(behavior: behavior) { fixture in
            let camera = fixture.camera(retry: false)
            let first = try await WirelessImport.run(
                camera: camera, into: fixture.folder, options: Loopback.options
            )
            #expect(first.interrupted)
            #expect(first.failures.count == 1)
            #expect(first.saved.isEmpty)
            #expect(await camera.gallery == nil)
            let library = ImportLibrary(root: fixture.folder)
            let before = try await library.manifest(for: Loopback.day)
            #expect(before.files.isEmpty)
            let record = fixture.server.record
            #expect(record.connections == 1)
            #expect(record.drops == 1)

            let retry = fixture.camera()
            let second = try await WirelessImport.run(
                camera: retry, into: fixture.folder, options: Loopback.options
            )
            #expect(!second.interrupted)
            #expect(second.failures.isEmpty)
            #expect(await retry.gallery == nil)
            #expect(await retry.refusedOperations.isEmpty)
            let newReads = fixture.server.record.partials.dropFirst(record.partials.count)
            #expect(newReads.first?.offset == 1 << 20)
            let after = try await library.manifest(for: Loopback.day)
            #expect(after.files == second.saved)
            let entry = try #require(after.files.first)
            let file = library.folder(for: Loopback.day).appendingPathComponent(entry.file)
            #expect(try Data(contentsOf: file) == fixture.server.frames.first?.data)
            #expect(try FileManager.default.contentsOfDirectory(atPath: library.incoming.path).isEmpty)
        }
    }

    @Test("A wrong responder cannot open a gallery or start a transfer")
    func badHandshake() async throws {
        var behavior = FakeFujiWifiCamera.Behavior()
        behavior.wrongInitGUID = true
        try await Loopback.withCamera(behavior: behavior) { fixture in
            let camera = fixture.camera()
            await #expect(throws: ImportError.self) {
                _ = try await WirelessImport.run(camera: camera, into: fixture.folder, options: Loopback.options)
            }
            #expect(await camera.gallery == nil)
            #expect(fixture.server.record.initPackets.count == 1)
            #expect(fixture.server.record.commands.isEmpty)
            let contents = try FileManager.default.contentsOfDirectory(atPath: fixture.folder.path)
            #expect(contents.isEmpty)
        }
    }

    @Test("Cancel on the first progress event, close the gallery and allow a fresh session")
    func cancellation() async throws {
        try await Loopback.withCamera(behavior: .init()) { fixture in
            let camera = fixture.camera()
            // Cancel just this child at a known transfer boundary, without a timer.
            let task = Task {
                try await WirelessImport.run(camera: camera, into: fixture.folder, options: Loopback.options) { event in
                    if case .progress = event { withUnsafeCurrentTask { $0?.cancel() } }
                }
            }
            await #expect(throws: CancellationError.self) { try await task.value }
            #expect(await camera.gallery == nil)
            #expect(fixture.server.record.partials.count == 1)
            let library = ImportLibrary(root: fixture.folder)
            #expect(try await library.manifest(for: Loopback.day).files.isEmpty)
            let result = try await WirelessImport.run(
                camera: fixture.camera(), into: fixture.folder, options: Loopback.options
            )
            #expect(result.saved.count == 1)
            #expect(!result.interrupted)
            #expect(result.failures.isEmpty)
        }
    }
}

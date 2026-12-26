// Scenarios adapted from kostanye/fujikit d16c8a0, MIT. The public entry point takes only the fake.
import Foundation
import Testing
@testable import FujiKit
#if os(macOS)
@testable import fuji
#endif

@Suite("Tethered capture rehearsal")
struct TetherTests {
    private func folder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        return root
    }

    private func returnedControl(_ camera: FakeTetherCamera) async {
        #expect(await camera.closed)
        #expect(await camera.priority == .camera)
        #expect(await !camera.halfPressed)
        let changed = await camera.writes
        #expect(Set(changed).isSubset(of: [LiveProps.priorityMode.code, LiveProps.release.code]))
        #expect(await !camera.operations.contains(FujiRawConverter.Op.deleteObject))
    }

    @Test("A busy, delayed RAW + JPEG pair arrives intact. Old and live-view objects stay untouched.")
    func completePair() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let camera = FakeTetherCamera()
        let result = try await FujiTether.rehearse(into: root, using: camera)
        #expect(result.alreadyThere == 1)
        #expect(result.saved.count == 2)
        #expect(await camera.framesShot == 1)
        #expect(await camera.releases == [LiveRelease.halfPress, LiveRelease.fullPressReleaseHalf])
        #expect(await camera.downloads == [0x1000, 0x1001])
        #expect(await camera.handlesInCamera == [0x42, 0x1000, 0x1001])
        await returnedControl(camera)
        let raf = try #require(result.saved.first { $0.url.pathExtension == "RAF" })
        let jpeg = try #require(result.saved.first { $0.url.pathExtension == "JPG" })
        #expect(raf.url.deletingPathExtension() == jpeg.url.deletingPathExtension())
        #expect(try Data(contentsOf: raf.url) == FakeRawConvCamera.tinyRAF(model: "GFX100S"))
        let bytes = try Data(contentsOf: jpeg.url)
        #expect(bytes == FakeRawConvCamera.Config().renderBytes)
        #expect(jpeg.bytes == bytes.count)
        let second = try await FujiTether.rehearse(into: root)
        #expect(Set(result.saved.map(\.url)).isDisjoint(with: second.saved.map(\.url)))
        #expect(try Data(contentsOf: jpeg.url) == bytes)
        let names = try FileManager.default.contentsOfDirectory(atPath: root.path)
        #expect(names.count == 2)
        #expect(names.allSatisfy { $0.hasPrefix("REHEARSAL-") })
    }

    @Test("Missing mode, invalid baseline or failed focus prevents the full press",
          arguments: [FakeTetherCamera.Scenario.wrongMode, .missingMode, .unsupported, .invalidBaseline,
                      .focusFailed, .focusStalled])
    func stoppedBeforeRelease(_ scenario: FakeTetherCamera.Scenario) async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let camera = FakeTetherCamera(scenario: scenario)
        await #expect(throws: TetherError.self) { try await FujiTether.rehearse(into: root, using: camera) }
        #expect(await camera.framesShot == 0)
        #expect(await !camera.releases.contains(LiveRelease.fullPressReleaseHalf))
        if scenario == .focusFailed || scenario == .focusStalled {
            #expect(await camera.releases == [LiveRelease.halfPress, LiveRelease.releaseHalf])
        } else {
            #expect(await camera.writes.isEmpty)
        }
        await returnedControl(camera)
    }

    @Test("A busy or lost release reply can never produce a second press",
          arguments: [FakeTetherCamera.Scenario.releaseBusy, .releaseReplyLost])
    func noRetry(_ scenario: FakeTetherCamera.Scenario) async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let camera = FakeTetherCamera(scenario: scenario)
        await #expect(throws: TetherError.releaseUnconfirmed) { try await FujiTether.rehearse(into: root, using: camera) }
        await #expect(throws: TetherError.alreadyUsed) { try await FujiTether.rehearse(into: root, using: camera) }
        let releases = await camera.releases
        #expect(releases.filter { $0 == LiveRelease.fullPressReleaseHalf }.count == 1)
        #expect(await camera.framesShot == (scenario == .releaseReplyLost ? 1 : 0))
        #expect(await camera.downloads.isEmpty)
        await returnedControl(camera)
    }

    @Test("Ambiguous objects and broken transfers publish no files",
          arguments: [FakeTetherCamera.Scenario.incompletePair, .unexpectedObject, .baselineChanged,
                      .truncatedDownload, .corruptJPEG])
    func incomplete(_ scenario: FakeTetherCamera.Scenario) async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let camera = FakeTetherCamera(scenario: scenario)
        await #expect(throws: TetherError.self) { try await FujiTether.rehearse(into: root, using: camera) }
        #expect(await camera.framesShot == 1)
        let contents = try FileManager.default.contentsOfDirectory(atPath: root.path)
        #expect(contents.isEmpty)
        if scenario == .truncatedDownload || scenario == .corruptJPEG {
            #expect(await camera.downloads.count == 2)
        } else {
            #expect(await camera.downloads.isEmpty)
        }
        await returnedControl(camera)
    }

    @Test("Cancel at a known boundary without publishing a partial frame",
          arguments: [FujiTether.Stage.releasing, .waitingForFiles, .saving])
    func cancellation(_ boundary: FujiTether.Stage) async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let camera = FakeTetherCamera()
        let task = Task {
            try await FujiTether.rehearse(into: root, using: camera) { stage in
                if stage == boundary { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await camera.framesShot == (boundary == .releasing ? 0 : 1))
        let contents = try FileManager.default.contentsOfDirectory(atPath: root.path)
        #expect(contents.isEmpty)
        await returnedControl(camera)
    }

    @Test("An unusable destination stops before the first simulated command")
    func blockedDestination() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("existing")
        let original = Data("keep".utf8)
        try original.write(to: file)
        let camera = FakeTetherCamera()
        await #expect(throws: (any Error).self) { try await FujiTether.rehearse(into: file, using: camera) }
        #expect(try Data(contentsOf: file) == original)
        #expect(await camera.operations.isEmpty)
        await returnedControl(camera)
    }

    @Test("Two callers cannot open the same body or interrupt one another")
    func singleOwner() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let camera = FakeTetherCamera()
        let successes = try await withThrowingTaskGroup(of: Int.self) { group in
            for _ in 0..<2 {
                group.addTask {
                    do {
                        _ = try await FujiTether.rehearse(into: root, using: camera)
                        return 1
                    } catch TetherError.alreadyUsed { return 0 }
                }
            }
            var count = 0
            for try await value in group { count += value }
            return count
        }
        #expect(successes == 1)
        #expect(await camera.framesShot == 1)
        await returnedControl(camera)
    }

    #if os(macOS)
    @Test("Only explicit rehearsal is accepted. No destination for rejected or ambiguous arguments.")
    func cli() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = root.appendingPathComponent("results")
        let base = ["shoot", "--dest", destination.path]
        for flags in [[], ["--json"], ["--rehearse", "--iso", "400"], ["--rehearse", "--rehearse"],
                      ["--rehearse", "--dest", "elsewhere"], ["--rehearse", "--live"]] {
            await #expect(throws: CameraError.self) { try await ShootCLI.run(base + flags) }
        }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        try await ShootCLI.run(base + ["--rehearse", "--json"])
        let names = try FileManager.default.contentsOfDirectory(atPath: destination.path)
        #expect(names.count == 1)
    }
    #endif
}

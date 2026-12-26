#if os(macOS)
import Foundation
import Testing
@testable import FujiKit
@testable import fuji

@Suite("Guided USB qualification (offline)")
@MainActor
struct QualificationGuideTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let flag = USBQualification.flag

    private func options(_ args: [String]) -> CLI.Options {
        CLI.Options(["qualify-guide"] + args + (args.contains("--resume") ? [] : ["--backups", root.path]))
    }

    private func record(in session: URL, _ name: String) throws -> USBQualification.Record {
        try USBQualification.Record.decode(Data(contentsOf: session.appendingPathComponent(name)))
    }

    private func pause(_ camera: FakePTPCamera) async throws -> URL {
        var answers = ["TEST", ""].makeIterator()
        let status = try await QualificationGuide.run(options([flag]), transport: camera, answer: { answers.next() })
        #expect(status == 2)
        let session = try #require(FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).first)
        #expect(try record(in: session, "pending.json").result == .restartPending)
        #expect(await camera.closed)
        return session
    }

    @Test func readOnlyAndCancelledRunsNeverTouchSlotsOrFiles() async throws {
        for firmware in ["1.10", "1.33"] {
            let camera = FakePTPCamera(firmware: firmware)
            let check = try await QualificationGuide.run(options([]), transport: camera, answer: { "TEST" })
            #expect(check == 0)
            let cancel = try await QualificationGuide.run(options([flag]), transport: camera, answer: { nil })
            #expect(cancel == 2)
            #expect(await camera.writes.isEmpty)
        }
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    @Test func invalidFlagsFailBeforeConnection() async throws {
        let camera = FakePTPCamera()
        for args in [["--resume", "folder"], ["--resume", flag], ["--rehearse", flag],
                     ["--rehearse", "--resume", "session"], [flag, "--dry-run"], [flag, "--out", "x"]] {
            do {
                _ = try await QualificationGuide.run(options(args), transport: camera, answer: { "TEST" })
                Issue.record("Unexpectedly accepted \(args)")
            } catch is CameraError {}
        }
        #expect(await !camera.opened)
    }

    @Test func realCLIRehearsalCannotBecomeEvidence() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let status = await CLI.run(["qualify-guide", "--rehearse", "--backups", root.path])
        #expect(status == 0)
        let parent = root.appendingPathComponent("rehearsal")
        let session = try #require(FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil).first)
        let simulated = try record(in: session, "simulation.json")
        #expect(!simulated.supervised && simulated.checks.allPassed)
        #expect(try !record(in: session, "pending.json").supervised)
        #expect(!FileManager.default.fileExists(atPath: session.appendingPathComponent("record.json").path))
    }

    @Test func resumedTestRestoresTheCameraWithPrivateBackupAndRedactedRecord() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let camera = FakePTPCamera()
        await camera.configure { $0.seed(slot: 7, recipe: Recipe(name: "PrivateName", filmSim: .astia)) }
        let before = await camera.slots
        let session = try await pause(camera)
        let args = options(["--resume", session.path, flag])
        let backupURL = session.appendingPathComponent("backup.json")
        let file = try FileManager.default.attributesOfItem(atPath: backupURL.path)
        #expect((file[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let backup = try SlotBackup.decode(Data(contentsOf: backupURL))
        #expect(backup.slots.last?.name == "PrivateName")
        #expect(await camera.slots != before)
        let result = try await QualificationGuide.run(args, transport: camera, answer: { "RESTARTED" })
        #expect(result == 0)
        #expect(await camera.slots == before)
        let record = try record(in: session, "record.json")
        #expect(record.result == .qualified && record.checks.allPassed && record.coverage != nil)
        let publicText = String(decoding: try record.jsonData(), as: UTF8.self)
        let serial = try #require(backup.serial)
        #expect(!publicText.contains("PrivateName") && !publicText.contains(serial) && !publicText.contains(root.path))
        let count = await camera.writes.count
        await #expect(throws: CameraError.self) {
            try await QualificationGuide.run(args, transport: camera, answer: { "RESTARTED" })
        }
        #expect(await camera.writes.count == count)
        #expect(CameraCompatibility.usbWriteStatus(model: "X100VI", firmware: "1.33") == .readOnly)
    }

    @Test func wrongSerialFirmwareAndChangedBackupAreRefusedWithoutRestoring() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let camera = FakePTPCamera()
        let session = try await pause(camera)
        let args = options(["--resume", session.path, flag])
        let count = await camera.writes.count
        let other = RehearsalSlotCamera(firmware: "1.33") // Same model and firmware, different serial.
        let mismatch = await #expect(throws: CameraError.self) {
            try await QualificationGuide.run(args, transport: other, answer: { "RESTARTED" })
        }
        #expect(mismatch?.reason.contains("same camera and firmware") == true)
        #expect(await other.log.isEmpty)
        await camera.configure { $0.firmware = "1.32" }
        await #expect(throws: CameraError.self) {
            try await QualificationGuide.run(args, transport: camera, answer: { "RESTARTED" })
        }
        await camera.configure { $0.firmware = "1.33" }
        let path = session.appendingPathComponent("backup.json")
        try (Data(contentsOf: path) + Data(" ".utf8)).write(to: path)
        await #expect(throws: CameraError.self) {
            try await QualificationGuide.run(args, transport: camera, answer: { "RESTARTED" })
        }
        #expect(await camera.writes.count == count)
        #expect(!FileManager.default.fileExists(atPath: session.appendingPathComponent("finish.started").path))
    }

    @Test(arguments: [7, 3])
    func editsWhilePausedStopBeforeRestoringAnySlot(_ slot: Int) async throws {
        let test = QualificationGuideTests()
        defer { try? FileManager.default.removeItem(at: test.root) }
        let camera = FakePTPCamera()
        let session = try await test.pause(camera)
        await camera.configure { $0.seed(slot: slot, recipe: Recipe(name: "Edited", filmSim: .velvia)) }
        let edited = await camera.slots
        let count = await camera.writes.count
        let args = options(["--resume", session.path, flag])
        let result = try await QualificationGuide.run(args, transport: camera, answer: { "RESTARTED" })
        #expect(result == 3)
        #expect(await camera.slots == edited)
        #expect(await camera.writes.dropFirst(count).allSatisfy { $0.propID == FujiProp.slot })
        let failed = try record(in: session, "failed.json")
        #expect(failed.checks.restartPersistence.result == .failed)
        #expect(failed.checks.exactRestore.result == .notRun && failed.result == .notQualified)
        #expect(!FileManager.default.fileExists(atPath: session.appendingPathComponent("record.json").path))
    }

    @Test func disconnectDuringFinalRestoreCannotReuseInitialPass() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let camera = FakePTPCamera()
        let session = try await pause(camera)
        // Seven cursor selects read the slots. Then lose USB selecting the target for restore.
        await camera.configure { $0.disconnectOnWrite = $0.writes.count + 8 }
        let args = options(["--resume", session.path, flag])
        let result = try await QualificationGuide.run(args, transport: camera, answer: { "RESTARTED" })
        #expect(result == 3)
        let failed = try record(in: session, "failed.json")
        #expect(failed.checks.restartPersistence.result == .passed)
        #expect(failed.checks.exactRestore.result == .failed && failed.result == .notQualified)
        #expect(!FileManager.default.fileExists(atPath: session.appendingPathComponent("record.json").path))
    }
}
#endif

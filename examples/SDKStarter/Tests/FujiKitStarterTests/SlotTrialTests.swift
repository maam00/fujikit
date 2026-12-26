import Foundation
import FujiKit
import Testing
@testable import FujiKitStarter

private func withTrial(
    _ scenario: MockCameraLink.Scenario = .success,
    test: (MockCameraLink, SlotTrial) async throws -> Void
) async throws {
    let link = MockCameraLink(scenario: scenario, searchDelay: .zero, perSlot: .zero)
    let bank = try await link.readSlots()
    let trial = try SlotTrial(bank: bank, parent: FileManager.default.temporaryDirectory)
    defer { try? FileManager.default.removeItem(at: trial.directory) }
    try await test(link, trial)
}

@Test("Only C7 changes, both backups are private, and the original bank returns")
func roundTrip() async throws {
    try await withTrial { link, trial in
        let changed = try await trial.apply(to: link)
        #expect(link.slots == [7: trial.look])
        let undo = try SlotBackup.decode(Data(contentsOf: trial.undo))
        #expect(undo.slots == Array(trial.original.slots.suffix(1)))
        try await trial.restore(on: link, expected: changed)
        let redo = try SlotBackup.decode(Data(contentsOf: trial.redo))
        #expect(redo.slots == Array(changed.slots.suffix(1)))
        let restored = try await link.readSlots()
        #expect(restored.slots == trial.original.slots)

        for (url, mode) in [(trial.directory, 0o700), (trial.undo, 0o600), (trial.redo, 0o600)] {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            #expect(attributes[.posixPermissions] as? Int == mode)
        }
    }
}

@Test("No overwrite and no load when the destination exists")
func blockedBackup() async throws {
    try await withTrial { link, trial in
        let existing = Data("keep this backup".utf8)
        try existing.write(to: trial.undo)
        await #expect(throws: (any Error).self) { try await trial.apply(to: link) }
        #expect(link.slots.isEmpty)
        #expect(try Data(contentsOf: trial.undo) == existing)
    }
}

@Test("An unverified firmware can be read but cannot be written")
func readOnly() async throws {
    try await withTrial(.readOnlyFirmware("99.99")) { link, trial in
        await #expect(throws: CameraError.self) { try await trial.apply(to: link) }
        #expect(link.slots.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: trial.undo.path))
    }
}

@Test("A partial write or unplug stops the demo with an undo file")
func interrupted() async throws {
    for scenario in [MockCameraLink.Scenario.rejects(propID: FujiProp.clarity), .unplugged(atSlot: 7)] {
        try await withTrial(scenario) { link, trial in
            await #expect(throws: CameraError.self) { try await trial.apply(to: link) }
            let undo = try SlotBackup.decode(Data(contentsOf: trial.undo))
            #expect(undo.slots == Array(trial.original.slots.suffix(1)))
            #expect(!FileManager.default.fileExists(atPath: trial.redo.path))
        }
    }
}

@Test("A replaced backup cannot restore a different look")
func changedFile() async throws {
    try await withTrial { link, trial in
        let changed = try await trial.apply(to: link)
        var replacement = try SlotBackup.decode(Data(contentsOf: trial.undo))
        replacement.slots[0].name = "Different"
        try replacement.jsonData().write(to: trial.undo)
        await #expect(throws: CameraError.self) { try await trial.restore(on: link, expected: changed) }
        #expect(link.slots == [7: trial.look])
        #expect(!FileManager.default.fileExists(atPath: trial.redo.path))
    }
}

@Test("Undo requires its own successful backup of the reviewed C7")
func blockedRestore() async throws {
    try await withTrial { link, trial in
        let changed = try await trial.apply(to: link)
        await #expect(throws: CameraError.self) { try await trial.restore(on: link, expected: trial.original) }
        #expect(!FileManager.default.fileExists(atPath: trial.redo.path))
        try Data().write(to: trial.redo)
        await #expect(throws: (any Error).self) { try await trial.restore(on: link, expected: changed) }
        #expect(link.slots == [7: trial.look])
    }
}

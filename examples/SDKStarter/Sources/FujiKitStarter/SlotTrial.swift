import Foundation
import FujiKit

/// One reviewed change. Call apply and restore separately, each after user approval.
struct SlotTrial: Sendable {
    let original: SlotBackup
    let directory: URL
    let look = Recipe(name: "Street Chrome", filmSim: .classicChrome, grain: .weakSmall, shadow: 1)
    let protected = Set(1...6)
    var undo: URL { directory.appendingPathComponent("before-load.json") }
    var redo: URL { directory.appendingPathComponent("before-restore.json") }

    init(bank: SlotBackup, parent: URL) throws {
        guard bank.slots.map(\.slot) == Array(1...7) else {
            throw CameraError.invalid("Expected all seven slots in order.")
        }
        original = bank
        directory = parent.appendingPathComponent("FujiKit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
        )
    }

    func apply(to link: any CameraLinking) async throws -> SlotBackup {
        let report = try await link.load(
            placements: [.init(slot: 7, recipe: look)], protectedSlots: protected,
            onBackup: { try save($0, matching: original, to: undo) },
            onSlot: { _ in }
        )
        try verify(report)
        let bank = try await link.readSlots()
        try original.requireSameCamera(as: bank)
        guard bank.slots.count == 7, bank.slots.dropLast() == original.slots.dropLast(),
              let slot = bank.slots.last, slot.slot == 7 else {
            throw CameraError.invalid("Bank changed outside C7. Inspect all slots.")
        }
        let diff = SlotDiff.compare(
            before: [SlotFields(slot: 7, recipe: look)], after: [SlotFields(snapshot: slot)],
            sourceA: "Requested", sourceB: "Readback"
        )
        guard diff.identical else { throw CameraError.invalid(diff.formattedText()) }
        return bank
    }

    func restore(on link: any CameraLinking, expected: SlotBackup) async throws {
        let saved = try SlotBackup.decode(Data(contentsOf: undo))
        try checkTarget(saved, against: original)
        let report = try await link.restore(
            saved, protectedSlots: protected,
            onBackup: { try save($0, matching: expected, to: redo) }
        )
        try verify(report)
        let bank = try await link.readSlots()
        try original.requireSameCamera(as: bank)
        guard bank.slots == original.slots else {
            throw CameraError.invalid("Restored bank differs from the original. Inspect before retrying.")
        }
    }

    private func verify(_ report: LoadReport) throws {
        guard report.slots.map(\.slot) == [7], report.isClean else {
            let details = report.slots.map(\.line).joined(separator: "\n")
            throw CameraError.invalid("C7 was not fully confirmed. \(details)")
        }
    }

    private func checkTarget(_ snapshot: SlotBackup, against bank: SlotBackup) throws {
        try original.requireSameCamera(as: snapshot)
        try bank.requireSameCamera(as: snapshot)
        guard snapshot.slots.map(\.slot) == [7], snapshot.slots == bank.slots.filter({ $0.slot == 7 }) else {
            throw CameraError.invalid("C7 differs from the reviewed snapshot. Inspect again.")
        }
    }

    // Throwing from onBackup stops this operation before it changes slot contents.
    private func save(_ snapshot: SlotBackup, matching bank: SlotBackup, to url: URL) throws {
        try checkTarget(snapshot, against: bank)
        let files = FileManager.default
        let staging = directory.appendingPathComponent(UUID().uuidString)
        try snapshot.jsonData().write(to: staging, options: .withoutOverwriting)
        defer { try? files.removeItem(at: staging) }
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staging.path)
        let handle = try FileHandle(forWritingTo: staging)
        defer { try? handle.close() }
        try handle.synchronize()
        try files.moveItem(at: staging, to: url) // Refuses to replace an existing backup.
        guard try SlotBackup.decode(Data(contentsOf: url)) == snapshot else {
            throw CameraError.invalid("Backup verification failed.")
        }
    }
}

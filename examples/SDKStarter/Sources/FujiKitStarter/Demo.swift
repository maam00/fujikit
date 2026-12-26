import Foundation
import FujiKit

@main
enum Demo {
    static func main() async {
        let link = MockCameraLink(searchDelay: .zero, perSlot: .zero)
        do {
            try await run(link)
            await link.disconnect()
        } catch {
            await link.disconnect()
            let reason = (error as? CameraError)?.reason ?? String(describing: error)
            let message = "Stopped. \(reason)\nKeep any backups and inspect the bank before retrying.\n"
            FileHandle.standardError.write(Data(message.utf8))
            exit(1)
        }
    }

    // This automatic round trip only accepts a simulated camera.
    static func run(_ link: MockCameraLink) async throws {
        try await link.connect()
        let bank = try await link.readSlots()
        print("Mock \(bank.model) · simulated session")
        for slot in bank.slots { print(slot.line) }

        let trial = try SlotTrial(bank: bank, parent: FileManager.default.temporaryDirectory)
        print("Mock backups in \(trial.directory.path)")
        let changed = try await trial.apply(to: link)
        print(SlotDiff.compare(
            before: bank.slots.map(SlotFields.init(snapshot:)),
            after: changed.slots.map(SlotFields.init(snapshot:)),
            sourceA: "Original", sourceB: "Verified readback"
        ).formattedText())

        try await trial.restore(on: link, expected: changed)
        print("Restored C7 from disk. All seven slots match the original bank.")
    }
}

// `fuji show`: the image quality (D18F) and size (D18E) each slot stores. Read from the slot block, never written;
// only hardware-verified codes get a name.
import Foundation
import Testing
@testable import FujiKit

@Suite("Slot image quality (fuji show)")
struct SlotImageQualityTests {
    /// Seven slots as a camera would hold them, read through the real reader.
    private func slots(_ change: @escaping @Sendable (isolated FakePTPCamera) -> Void = { _ in }) async throws -> (FakePTPCamera, [SlotSnapshot]) {
        let fake = FakePTPCamera()
        await fake.configure(change)
        let cam = FujiCamera(transport: fake, timing: .immediate)
        try await cam.connect()
        return (fake, try await cam.backup().slots)
    }

    @Test("Every slot's line ends with the image quality it stores; no note when all seven agree")
    func allAgree() async throws {
        let (_, all) = try await slots()
        #expect(all.count == 7)
        #expect(all.allSatisfy { $0.imageQualityCode == 4 && $0.imageSizeCode == 7 })
        #expect(all.allSatisfy { $0.showLine == $0.line + " · RAW+FINE" })
        #expect(SlotImageQuality.notes(all).isEmpty)
    }

    @Test("One slot on RAW+NORMAL among six on RAW+FINE: its line says so and one plain line names it")
    func oneOddSlot() async throws {
        let (_, all) = try await slots { $0.slots[3]?[FujiProp.imageQuality] = PTPPack.u16(5) }
        #expect(all[2].showLine.hasSuffix(" · RAW+NORMAL"))
        #expect(all[0].showLine.hasSuffix(" · RAW+FINE"))
        #expect(SlotImageQuality.notes(all) == [
            "Image quality is not the same in every slot: C3 has RAW+NORMAL; the other 6 have RAW+FINE.",
        ])
    }

    @Test("A code without a hardware-verified name is shown as its number, never guessed")
    func unknownCodeStaysANumber() async throws {
        // 2 is FINE in the live-property notes, but for the slot property only 4 and 5 are verified.
        let (_, all) = try await slots {
            $0.slots[2]?[FujiProp.imageQuality] = PTPPack.u16(2)
            $0.slots[6]?[FujiProp.imageQuality] = PTPPack.u16(0xFFFF)
        }
        #expect(all[1].showLine.hasSuffix(" · image quality code 2"))
        #expect(all[5].showLine.hasSuffix(" · image quality code 65535"))
        let fields = SlotFields(snapshot: all[1])
        #expect(fields.imageQuality == "code:2")
        #expect(fields.imageQualityCode == 2)
        #expect(SlotImageQuality.notes(all) == [
            "Image quality is not the same in every slot: C2 has code 2; C6 has code 65535; the other 5 have RAW+FINE.",
        ])
    }

    @Test("No majority: every group is listed")
    func noMajority() {
        let note = SlotImageQuality.note("Image quality", [(1, "RAW+FINE"), (2, "RAW+NORMAL"), (3, "RAW+NORMAL"), (4, "RAW+FINE")])
        #expect(note == "Image quality is not the same in every slot: C1, C4 have RAW+FINE; C2, C3 have RAW+NORMAL.")
    }

    @Test("Image size is checked the same way; a slot the camera gave no value for is named, not hidden")
    func sizeAndUnread() async throws {
        let (_, all) = try await slots {
            $0.slots[5]?[FujiProp.imageSize] = PTPPack.u16(4)
            $0.slots[7]?[FujiProp.imageQuality] = nil
        }
        #expect(all[6].imageQualityCode == nil)
        #expect(all[6].showLine.hasSuffix(" · image quality not read"))
        #expect(SlotImageQuality.notes(all) == [
            "Image quality is not the same in every slot: C7 has no readable value; the other 6 have RAW+FINE.",
            "Image size is not the same in every slot: C5 has code 4; the other 6 have L 3:2.",
        ])
    }

    @Test("show --json: each slot carries image_quality and the raw image_quality_code; a recipe carries neither")
    func json() async throws {
        let (_, all) = try await slots { $0.slots[3]?[FujiProp.imageQuality] = PTPPack.u16(5) }
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        let fromCamera = try JSONSerialization.jsonObject(with: enc.encode(SlotFields(snapshot: all[2]))) as? [String: Any]
        #expect(fromCamera?["image_quality"] as? String == "RAW+NORMAL")
        #expect(fromCamera?["image_quality_code"] as? Int == 5)
        #expect(fromCamera?["image_size"] as? String == "L 3:2")
        #expect(fromCamera?["image_size_code"] as? Int == 7)
        let fromRecipe = try JSONSerialization.jsonObject(with: enc.encode(SlotFields(slot: 1, recipe: .testLook()))) as? [String: Any]
        #expect(fromRecipe?["image_quality"] == nil && fromRecipe?["image_quality_code"] == nil)
        #expect(fromRecipe?["image_size"] == nil && fromRecipe?["image_size_code"] == nil)
        // Older JSON without the new keys still decodes.
        let old = try JSONDecoder().decode(SlotFields.self, from: enc.encode(SlotFields(slot: 1, recipe: .testLook())))
        #expect(old.imageQuality == nil)
    }

    @Test("Image quality is not part of a diff: it is never written, and a recipe has none to compare")
    func notInDiff() async throws {
        let (_, all) = try await slots { $0.slots[3]?[FujiProp.imageQuality] = PTPPack.u16(5) }
        let fields = all.map(SlotFields.init(snapshot:))
        #expect(!fields[0].orderedPairs.contains { $0.key.hasPrefix("image_") })
        #expect(SlotDiff.acrossSlots(fields).varying.allSatisfy { !$0.field.hasPrefix("image_") })
    }

    @Test("Reading for show sends no write but the slot cursor; D18E and D18F stay never-written")
    func readOnly() async throws {
        let (fake, _) = try await slots { $0.slots[3]?[FujiProp.imageQuality] = PTPPack.u16(5) }
        let written = Set(await fake.writes.map(\.propID))
        #expect(written == [FujiProp.slot])
        #expect(FujiProp.neverWritten.isSuperset(of: [FujiProp.imageQuality, FujiProp.imageSize]))
        #expect(!SlotEncoder.writeOrder.contains(FujiProp.imageQuality) && !SlotEncoder.writeOrder.contains(FujiProp.imageSize))
    }
}

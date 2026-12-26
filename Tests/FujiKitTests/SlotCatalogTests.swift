// An evidence index for non-Swift editors. The SDK never reads this file to authorize a write.
import Foundation
import Testing
@testable import FujiKit

@Suite("Portable USB slot evidence")
struct SlotCatalogTests {
    struct Catalog: Codable, Equatable {
        let format: String
        let verified: [Entry]
        struct Entry: Codable, Equatable {
            let model, firmware, tested, record: String
            let slot_count: Int
            let unavailable_film_simulations, unavailable_white_balances: [String]
            let tone_step: Double
            let skipped_slot_properties: [String]
        }
    }

    private func index() throws -> Catalog {
        var entries: [Catalog.Entry] = []
        for model in CameraCompatibility.usbVerifiedFirmware.keys.sorted() {
            let count = try #require(CameraCompatibility.knownSlotCount(model: model))
            for version in CameraCompatibility.verifiedFirmware(model: model).sorted() {
                let file = "verified/\(model)-\(version).json"
                let data = try Data(contentsOf: RecordsTests.root.appendingPathComponent(file))
                let r = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
                guard r["model"] as? String == model, r["firmware"] as? String == version,
                      r["result"] as? String == "qualified", r["transport"] as? String == "usb",
                      r["supervised"] as? Bool == true, r["backup_before_write"] as? Bool == true,
                      RecordsTests.checksPassed(r),
                      CameraCompatibility.usbWriteStatus(model: model, firmware: version) == .verified
                else { throw CameraError.invalid("Incomplete hardware evidence for \(model) \(version).") }
                entries.append(.init(
                    model: model, firmware: version, tested: try #require(r["date"] as? String),
                    record: file, slot_count: count,
                    unavailable_film_simulations: CameraCompatibility.missingFilmSimulations(model: model).map(\.rawValue).sorted(),
                    unavailable_white_balances: CameraCompatibility.missingWhiteBalances(model: model).map(\.rawValue).sorted(),
                    tone_step: CameraCompatibility.needsWholeToneSteps(model: model) ? 1 : 0.5,
                    skipped_slot_properties: CameraCompatibility.unwritableSlotProps(model: model).sorted().map {
                        String(format: "0x%04X", $0)
                    }
                ))
            }
        }
        return Catalog(format: "fujikit.usb-slot-evidence.v1", verified: entries)
    }

    @Test func catalogMatchesGateAndSupervisedRecords() throws {
        let url = RecordsTests.root.appendingPathComponent("usb-slots-v1.json")
        let expected = try index()
        if ProcessInfo.processInfo.environment["FUJIKIT_WRITE_SLOT_CATALOG"] == "1" {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try (encoder.encode(expected) + Data([10])).write(to: url, options: .atomic)
        }
        let data = try Data(contentsOf: url)
        let published = try JSONDecoder().decode(Catalog.self, from: data)
        #expect(published == expected)
        // Ignore formatting differences across OS versions, but fail on any unreviewed extra field.
        let current = try JSONSerialization.jsonObject(with: data) as? NSDictionary
        let approved = try JSONSerialization.jsonObject(with: JSONEncoder().encode(expected)) as? NSDictionary
        #expect(current == approved)
        for (_, r) in try RecordsTests.records("community") {
            let model = try #require(r["model"] as? String)
            let firmware = try #require(r["firmware"] as? String)
            #expect(!published.verified.contains { $0.model == model && $0.firmware == firmware })
        }
    }
}

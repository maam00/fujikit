// records/ is the evidence behind CameraCompatibility.usbVerifiedFirmware (records/README.md).
import Foundation
import Testing
@testable import FujiKit

@Suite("Hardware records: every verified firmware has its record, and no record leaks identity")
struct RecordsTests {
    static var root: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("records")
    }

    static func records(_ folder: String) throws -> [(name: String, json: [String: Any])] {
        let dir = root.appendingPathComponent(folder)
        return try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".json") }.sorted().map { name in
            let object = try JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent(name)))
            return (name, try #require(object as? [String: Any]))
        }
    }

    static func checksPassed(_ r: [String: Any]) -> Bool {
        guard let checks = r["checks"] as? [String: Any] else { return false }
        return ["write", "readback", "exact_restore", "restart_persistence"].allSatisfy {
            (checks[$0] as? [String: Any])?["result"] as? String == "passed"
        }
    }

    static func keys(_ v: Any) -> [String] {
        if let a = v as? [Any] { return a.flatMap(keys) }
        if let d = v as? [String: Any] { return d.keys + d.values.flatMap(keys) }
        return []
    }

    @Test func everyVerifiedFirmwareHasARecordAndEveryVerifiedRecordIsInTheCode() throws {
        let verified = try Self.records("verified")
        var fromRecords: [String: Set<String>] = [:]
        for (name, r) in verified {
            let model = try #require(r["model"] as? String), firmware = try #require(r["firmware"] as? String)
            #expect(name == "\(model)-\(firmware).json", "\(name)")
            #expect(r["schema_version"] as? String == USBQualification.schema && r["transport"] as? String == "usb", "\(name)")
            #expect(r["supervised"] as? Bool == true && r["backup_before_write"] as? Bool == true, "\(name)")
            #expect(Self.checksPassed(r), "\(name): all four checks must have passed")
            // Through the real gate, spelled as the record spells it: a table entry the gate can't reach is no verification.
            #expect(CameraCompatibility.usbWriteStatus(model: model, firmware: firmware) == .verified, "\(name)")
            fromRecords[CameraCompatibility.modelKey(model), default: []].insert(firmware)
        }
        var fromCode: [String: Set<String>] = [:]
        for (model, firmware) in CameraCompatibility.usbVerifiedFirmware { fromCode[CameraCompatibility.modelKey(model)] = firmware }
        #expect(fromRecords == fromCode)
    }

    @Test func aCommunityRecordNeverMakesAFirmwareVerified() throws {
        for (name, r) in try Self.records("community") {
            let model = try #require(r["model"] as? String), firmware = try #require(r["firmware"] as? String)
            #expect(name == "\(model)-\(firmware).json", "\(name)")
            #expect(CameraCompatibility.usbWriteStatus(model: model, firmware: firmware) != .verified, "\(name)")
        }
    }

    @Test func communitySuccessAndForkFlagsCannotGrantNativeAccess() throws {
        for (model, firmware, target) in [("GFX100S", "2.13", "C6"), ("X-T5", "4.32", "C7")] {
            let file = Self.root.appendingPathComponent("community/\(model)-\(firmware).json")
            let record = try USBQualification.Record.decode(Data(contentsOf: file))
            #expect(record.model == model && record.firmware == firmware && record.target == target)
            #expect(record.schemaVersion == USBQualification.schema && record.transport == "usb")
            #expect(record.supervised && record.backupBeforeWrite && record.checks.allPassed)
            #expect(record.result == .qualified && record.coverage == nil)
            #expect(throws: CameraError.self) {
                try CameraCompatibility.requireUSBWrite(model: model, firmware: firmware)
            }
            if model == "GFX100S" {
                #expect(record.verifiedBeforeRun && record.toolVersion == "0.2.6")
                #expect(CameraCompatibility.usbWriteStatus(model: model, firmware: firmware) == .unsupported)
                #expect(throws: CameraError.self) {
                    try CameraCompatibility.requireUSBWrite(model: model, firmware: firmware, qualifying: true)
                }
            } else {
                #expect(record.tool.contains("WebUSB") && record.host.contains("Linux"))
                #expect(CameraCompatibility.usbWriteStatus(model: model, firmware: firmware) == .readOnly)
            }
        }
    }

    @Test func noRecordCarriesASerialOrSlotBytes() throws {
        for folder in ["verified", "community"] {
            for (name, r) in try Self.records(folder) {
                let keys = Set(Self.keys(r).map { $0.lowercased() })
                #expect(keys.isDisjoint(with: ["serial", "serial_number", "serialnumber", "slots", "props", "hex", "ssid", "password"]), "\(folder)/\(name)")
            }
        }
    }
}

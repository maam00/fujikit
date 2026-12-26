import Foundation
import FujiKit
import Testing
@testable import Darkroom

private actor IdentificationCamera: PTPTransport {
    let result: PTPResult
    var operations: [UInt16] = []
    var hadOutboundPayload = false
    var closed = false

    init(model: String = "FUJIFILM X-T5", firmware: String = "Ver 4.32", missing: Bool = false) {
        var info = PTPDeviceInfo()
        info.manufacturer = "FUJIFILM"
        info.model = model
        info.deviceVersion = firmware
        info.serialNumber = "DO-NOT-PUBLISH-8723"
        info.vendorExtensionDescription = "Private label"
        info.operations = [0x1001, 0x1009, 0x1016]
        info.properties = [0xD18B, 0xD18C, 0xD18C, 0xD1A5, 0xD1A6]
        result = PTPResult(code: PTP.Response.ok, data: info.encoded(), responseMissing: missing)
    }

    func open(timeout: Duration) async throws {}
    func close() async { closed = true }
    func transact(_ operation: UInt16, params: [UInt32], dataOut: Data?, timeout: Duration?) async throws -> PTPResult {
        operations.append(operation)
        if !params.isEmpty || dataOut != nil { hadOutboundPayload = true }
        return result
    }
}

@Test @MainActor func guideOpensOffline() {
    _ = CameraGuide()
    #expect(CameraMatch.models.contains("X-T5"))
    #expect(CameraMatch.models.contains("X100VI"))
}

@Test func exactCameraAndFirmwareLookupTracksEveryNativeRecord() throws {
    let root = (0..<5).reduce(URL(fileURLWithPath: #filePath)) { url, _ in url.deletingLastPathComponent() }
    let verified = root.appendingPathComponent("records/verified")
    let files = try FileManager.default.contentsOfDirectory(atPath: verified.path).filter { $0.hasSuffix(".json") }
    var linked = Set<String>()
    for (model, versions) in CameraCompatibility.usbVerifiedFirmware {
        for version in versions {
            let match = try #require(CameraMatch.lookup(model: model, firmware: version))
            #expect(match.writeStatus == .verified && !match.isCommunityXT5)
            let url = try #require(match.record)
            #expect(url.path.contains("/records/verified/"))
            linked.insert(url.lastPathComponent)
            let data = try Data(contentsOf: verified.appendingPathComponent(url.lastPathComponent))
            let record = try USBQualification.Record.decode(data)
            #expect(record.model == match.model && record.firmware == match.firmware)
            #expect(record.supervised && record.checks.allPassed)
        }
    }
    #expect(linked == Set(files))
}

@Test func guideSeparatesCommunityEvidenceUnknownFirmwareAndUnsupportedModels() throws {
    let community = try #require(CameraMatch.lookup(model: "X-T5", firmware: "4.32"))
    #expect(community.writeStatus == .readOnly && community.isCommunityXT5)
    #expect(community.record?.path.hasSuffix("records/community/X-T5-4.32.json") == true)
    let current = try #require(CameraMatch.lookup(model: "X100VI", firmware: "1.33"))
    #expect(current.writeStatus == .readOnly && current.record == nil)
    let other = try #require(CameraMatch.lookup(model: "X100V", firmware: "1.32"))
    #expect(other.writeStatus == .readOnly && other.record == nil)
    let old = try #require(CameraMatch.lookup(model: "X-T1", firmware: "1.10"))
    #expect(old.writeStatus == .unsupported && old.record == nil)
    #expect(CameraMatch.lookup(model: "X100VI User's camera", firmware: "1.32") == nil)
    for bad in ["", "1", "1.3", "1.32 owner", "4.32\nserial", "4.3212345678", "1.32.0"] {
        #expect(CameraMatch.lookup(model: "X100VI", firmware: bad) == nil)
    }
}

@Test func oneReadOnlyRequestProducesOnlyReviewedFields() async throws {
    let camera = IdentificationCamera()
    let match = try await CameraMatch.inspect(via: camera)
    #expect(await camera.operations == [PTP.Op.getDeviceInfo])
    #expect(await !camera.hadOutboundPayload)
    #expect(await camera.closed)
    #expect(match.model == "X-T5" && match.firmware == "4.32")
    let report = try #require(JSONSerialization.jsonObject(with: Data(match.report.utf8)) as? [String: Any])
    #expect(Set(report.keys) == ["model", "firmware", "source", "slot_properties_advertised", "slot_write_test", "tool"])
    #expect(report["slot_properties_advertised"] as? Int == 2)
    #expect(report["source"] as? String == "usb_device_info")
    #expect(report["slot_write_test"] as? String == "not_run")
    #expect(!match.report.contains("8723") && !match.report.contains("Private label"))
    let typed = try #require(CameraMatch.lookup(model: match.model, firmware: match.firmware))
    #expect(typed.report.contains("manual_lookup"))
    #expect(!typed.report.contains("slot_properties_advertised"))
}

@Test func unknownOrIncompleteDeviceDataNeverBecomesAReport() async throws {
    for camera in [IdentificationCamera(missing: true), IdentificationCamera(model: "Person's camera"),
                   IdentificationCamera(firmware: "1.32-987654321")] {
        await #expect(throws: Failure.self) { try await CameraMatch.inspect(via: camera) }
        #expect(await camera.operations == [PTP.Op.getDeviceInfo])
        #expect(await camera.closed)
    }
}

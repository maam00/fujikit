import Foundation
import FujiKit

/// A small, closed set of facts for the guide. Never store or encode the USB response itself.
struct CameraMatch: Equatable, Sendable {
    static let models = Set(CameraCompatibility.models.map(\.name) + CameraCompatibility.qualifiableModels
                            + Array(CameraCompatibility.usbVerifiedFirmware.keys)).sorted()
    static let repository = URL(string: "https://github.com/maam00/fujikit")!
    static let issue = URL(string: "https://github.com/maam00/fujikit/issues/new?template=add_camera.yml")!
    static let guide = repository.appendingPathComponent("blob/main/docs/QUALIFICATION-GUIDE.md")
    static let xt5Issue = repository.appendingPathComponent("issues/31")

    let model: String
    let firmware: String
    let advertisedSlotPropertyCount: Int?

    private init(model: String, firmware: String, advertisedSlotPropertyCount: Int?) {
        self.model = model
        self.firmware = firmware
        self.advertisedSlotPropertyCount = advertisedSlotPropertyCount
    }

    static func lookup(model: String, firmware: String) -> CameraMatch? {
        let key = CameraCompatibility.modelKey(model)
        guard let name = models.first(where: { CameraCompatibility.modelKey($0) == key }),
              firmware.utf8.count <= 20,
              let version = BLESlotWriter.normalizeFirmware(firmware),
              version.wholeMatch(of: /[0-9]{1,2}\.[0-9]{2}/) != nil else { return nil }
        return CameraMatch(model: name, firmware: version, advertisedSlotPropertyCount: nil)
    }

    var writeStatus: CameraCompatibility.USBWriteStatus {
        CameraCompatibility.usbWriteStatus(model: model, firmware: firmware)
    }

    var isCommunityXT5: Bool { model == "X-T5" && firmware == "4.32" && writeStatus == .readOnly }

    // Only slot qualification is in these records. Never extrapolate to RAW, import or wireless support.
    var record: URL? {
        guard writeStatus == .verified || isCommunityXT5 else { return nil }
        let category = isCommunityXT5 ? "community" : "verified"
        return Self.repository.appendingPathComponent("blob/main/records/\(category)/\(model)-\(firmware).json")
    }

    /// The only PTP request here is GetDeviceInfo.
    /// No slot reads, cursor selection, image downloads, setting changes or file writes.
    static func inspect(via transport: any PTPTransport) async throws -> CameraMatch {
        let reader = ReadOnlyPTP.guarding(transport)
        do {
            try Task.checkCancellation()
            try await reader.open(timeout: .seconds(8))
            try Task.checkCancellation()
            let result = try await reader.command(PTP.Op.getDeviceInfo, timeout: .seconds(5))
            try Task.checkCancellation()
            guard result.isOK, !result.responseMissing,
                  let info = try? PTPDeviceInfo(parsing: result.data),
                  info.manufacturer.uppercased().hasPrefix("FUJIFILM"),
                  let entry = lookup(model: info.model, firmware: info.deviceVersion) else {
                throw Failure("Could not match the camera to a known Fujifilm model and firmware.")
            }
            let count = Set(info.properties).filter { (0xD18C...0xD1A5).contains($0) }.count
            await reader.close()
            return CameraMatch(model: entry.model, firmware: entry.firmware, advertisedSlotPropertyCount: count)
        } catch {
            await reader.close()
            throw error
        }
    }

    /// Only these fields can reach the clipboard. A manual request cannot masquerade as a USB observation.
    var report: String {
        struct Report: Encodable {
            let tool = "FujiKit Darkroom"
            let model: String
            let firmware: String
            let source: String
            let slot_properties_advertised: Int?
            let slot_write_test = "not_run"
        }
        let report = Report(model: model, firmware: firmware,
                            source: advertisedSlotPropertyCount == nil ? "manual_lookup" : "usb_device_info",
                            slot_properties_advertised: advertisedSlotPropertyCount)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        guard let data = try? encoder.encode(report) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}

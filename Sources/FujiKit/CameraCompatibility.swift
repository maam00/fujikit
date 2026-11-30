// Official app compatibility is research evidence, not permission to write camera settings.
// Sources: FUJIFILM's published compatibility charts for its phone app (XApp) and for Tether App backup/restore,
// https://www.fujifilm-x.com/en-us/support/compatibility/software/ (checked 2026-10-13).
import Foundation

public enum CameraCompatibility {
    public struct Model: Codable, Sendable, Equatable {
        public var name: String
        public var listedForXApp: Bool
        public var listedForDesktopBackup: Bool
        public var desktopBackupOnly: Bool
    }

    /// Deliberately independent of firmware/profile detection and every write gate.
    public static let models: [Model] = {
        let phoneApp: Set<String> = ["GFX100 II", "GFX100", "GFX100S II", "GFX100S", "GFX50S II", "GFX 50R", "GFX100RF",
            "X-H2S", "X-H2", "X-Pro3", "X-T5", "X-T4", "X-S20", "X-S10", "X-T50", "X-T30 III", "X-T30 II",
            "X-E5", "X-E4", "X-M5", "X100VI", "X100V"]
        let backupOnly: Set<String> = ["X-T50", "X-T30 II", "X-T30", "X-T20", "X-E5", "X-E4", "X-E3", "X100VI", "X100V", "X100F"]
        let desktopBackup = phoneApp.subtracting(["X-T30 III"]).union(backupOnly).union(["GFX 50S", "X-H1", "X-Pro2", "X-T3", "X-T2"])
        return phoneApp.union(desktopBackup).union(["X-T1"]).sorted().map {
            Model(name: $0, listedForXApp: phoneApp.contains($0), listedForDesktopBackup: desktopBackup.contains($0),
                  desktopBackupOnly: backupOnly.contains($0))
        }
    }()

    /// Formatting aliases only. Never prefix-match (X100V and X100VI must remain distinct).
    public static func modelKey(_ raw: String?) -> String {
        var text = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if text.hasPrefix("FUJIFILM") { text.removeFirst("FUJIFILM".count) }
        return text.filter { !$0.isWhitespace && $0 != "-" }
    }

    public static func model(_ raw: String?) -> Model? {
        let key = modelKey(raw)
        return models.first { modelKey($0.name) == key }
    }

    /// A decoding profile, NOT an accepted-modified-restore record. Matching size alone is insufficient: the firmware
    /// must be one a mapped layout (`FujiSettingsFile.layouts`) was mapped from.
    public static func hasSettingsDecoder(model: String?, firmware: String?) -> Bool {
        guard let firmware = BLESlotWriter.normalizeFirmware(firmware) else { return false }
        return FujiSettingsFile.layouts.contains { modelKey($0.model) == modelKey(model) && $0.firmware.contains(firmware) }
    }

    /// The current app's planner/recipe encoder describes this model only. USB discovery can remain generic,
    /// but another body must not receive X100VI recipes merely because it advertises D18C.
    public static func requireRecipeModel(_ model: String) throws {
        guard modelKey(model) == "X100VI" else {
            let name = model.trimmingCharacters(in: .whitespacesAndNewlines)
            throw CameraError.invalid("Dial In hasn't validated look loading for \(name.isEmpty ? "this camera" : name) yet. Run Camera Check in Settings. Nothing was written.")
        }
    }

    // MARK: Desktop USB slot writes

    /// Firmware with verified USB slot writes, per model: the verified profiles in modules/camera/profiles.ts, each
    /// backed by its own supervised fixture in tests/fixtures/camera/. tests/modules/camera-swift-sync.test.ts keeps
    /// the two lists equal. Adding a firmware here is a reviewed change after `fuji qualify-usb`, never automatic.
    public static let usbVerifiedFirmware: [String: Set<String>] = ["X100VI": ["1.10"]]

    public enum USBWriteStatus: String, Sendable, Equatable {
        /// A verified writer for this exact model and firmware.
        case verified
        /// A known body on other firmware (1.31, 1.32, …): reads and backups only, until it is qualified.
        case readOnly = "read_only"
        /// No recipe model for this body.
        case unsupported
    }

    public static func usbWriteStatus(model: String?, firmware: String?) -> USBWriteStatus {
        guard let verified = usbVerifiedFirmware[modelKey(model)] else { return .unsupported }
        guard let firmware = BLESlotWriter.normalizeFirmware(firmware), verified.contains(firmware) else { return .readOnly }
        return .verified
    }

    /// "firmware 1.31 is not verified for writes; read-only": the same words as `camera usb info`.
    public static func readOnlyNotice(firmware: String?) -> String {
        let shown = BLESlotWriter.normalizeFirmware(firmware) ?? "\"\((firmware ?? "").trimmingCharacters(in: .whitespacesAndNewlines))\""
        return "firmware \(shown) is not verified for writes; read-only"
    }

    /// The gate for every fuji USB slot write. Verified firmware writes as before. Other firmware of a known
    /// body is refused unless the caller is the qualification bar (`USBQualification`), which the user starts
    /// explicitly with --qualify-unverified-firmware and which always backs up, writes only C7, reads back, restores
    /// C7 from the backup and compares all seven slots.
    @discardableResult
    public static func requireUSBWrite(model: String, firmware: String?, qualifying: Bool = false) throws -> USBWriteStatus {
        try requireRecipeModel(model)
        let status = usbWriteStatus(model: model, firmware: firmware)
        if status == .readOnly && !qualifying {
            let verified = usbVerifiedFirmware[modelKey(model)]?.sorted().joined(separator: ", ") ?? "none"
            throw CameraError.invalid("\(model.trimmingCharacters(in: .whitespacesAndNewlines)) \(readOnlyNotice(firmware: firmware)) (writes verified on \(verified)). "
                + "Nothing was written. To qualify this firmware: fuji qualify-usb \(USBQualification.flag) (docs/COMPATIBILITY.md).")
        }
        return status
    }
}

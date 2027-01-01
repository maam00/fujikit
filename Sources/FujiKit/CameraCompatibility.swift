// Official app compatibility is research evidence, not permission to write camera settings.
// Sources: FUJIFILM's published compatibility charts for its phone app (XApp) and for Tether App backup/restore,
// https://www.fujifilm-x.com/en-us/support/compatibility/software/ (checked 2026-10-13).
import Foundation

/// Body-level reference data. Use CameraCompatibility.usbWriteStatus for a particular firmware.
@available(macOS 15, iOS 18, *)
public struct CameraCapabilities: Sendable, Equatable, Codable {
    public let model: String
    public let processor: String
    /// Custom settings in the menu or on the dial, including bodies without a direct USB path.
    public let slotCount: Int
    public let monoToningAxes: Int
    /// Highlight and Shadow support half steps from −2 through +4.
    public let halfStepTone: Bool
    /// Expected access to the D18C bank block. Individual properties can still be refused.
    public let directSlotAccess: Bool
    /// Published profile size convention for this body (see protocol §2.12).
    /// Never use this value as an index limit. Check the actual D185Profile.
    public let d185CellCount: Int?
    /// Strongest slot evidence for this model, independent of the RAW profile measurements.
    public let evidence: String
}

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

    /// Bodies whose custom slots take the X100VI slot encoding (`SlotEncoder`), checked on hardware. USB discovery can
    /// remain generic, but another body must not receive recipes merely because it advertises or answers for D18C.
    public static let slotRecipeModels: Set<String> = ["X100VI", "X-E5", "X-T50", "X-T30 III", "X100V", "X-T4"]

    /// Slot loading (C1–C7): the bodies in `slotRecipeModels`.
    public static func requireRecipeModel(_ model: String) throws {
        let key = modelKey(model)
        guard slotRecipeModels.contains(where: { modelKey($0) == key }) else {
            let name = model.trimmingCharacters(in: .whitespacesAndNewlines)
            throw CameraError.invalid("FujiKit hasn't verified look loading for \(name.isEmpty ? "this camera" : name) yet. Nothing was written.")
        }
    }

    /// Live (C0) look writes use X100VI live codes, which are not mapped on other bodies.
    public static func requireLiveModel(_ model: String) throws {
        guard modelKey(model) == "X100VI" else {
            let name = model.trimmingCharacters(in: .whitespacesAndNewlines)
            throw CameraError.invalid("FujiKit hasn't verified live looks for \(name.isEmpty ? "this camera" : name) yet. Nothing was written.")
        }
    }

    /// Film simulations a body doesn't have, per model. A recipe using one is refused before anything is written.
    public static let missingFilmSimulations: [String: Set<FilmSimulation>] = [
        "X100V": [.nostalgicNeg, .realaAce, .eternaBleachBypass],
        "X-T4": [.realaAce, .nostalgicNeg],
    ]

    /// White balances a body doesn't have. X100V 3.01 refuses Auto Ambience (0x201C).
    public static let missingWhiteBalances: [String: Set<WhiteBalance>] = ["X100V": [.autoAmbience]]

    public static func missingWhiteBalances(model: String?) -> Set<WhiteBalance> {
        let key = modelKey(model)
        return missingWhiteBalances.first { modelKey($0.key) == key }?.value ?? []
    }

    public static func missingFilmSimulations(model: String?) -> Set<FilmSimulation> {
        let key = modelKey(model)
        return missingFilmSimulations.first { modelKey($0.key) == key }?.value ?? []
    }

    /// Slot properties a body won't take. The writer leaves them alone; backups and restore checks still read them.
    /// X100V 3.01 and X-T4 2.12: D198 (smooth skin) is refused (0x201C / 0x200A).
    public static let unwritableSlotProps: [String: Set<UInt16>] = [
        "X100V": [FujiProp.smoothSkin],
        "X-T4": [FujiProp.smoothSkin],
    ]

    public static func unwritableSlotProps(model: String?) -> Set<UInt16> {
        let key = modelKey(model)
        return unwritableSlotProps.first { modelKey($0.key) == key }?.value ?? []
    }

    /// Bodies that take Highlight and Shadow in whole steps only (X100V 3.01 refuses -0.5 and +1.5).
    public static let wholeToneStepModels: Set<String> = ["X100V"]

    public static func needsWholeToneSteps(model: String?) -> Bool {
        let key = modelKey(model)
        return wholeToneStepModels.contains { modelKey($0) == key }
    }

    /// Refuses a recipe the body can't hold, before anything is written.
    public static func requireRecipe(_ recipe: Recipe, model: String) throws {
        let name = model.trimmingCharacters(in: .whitespacesAndNewlines)
        func refuse(_ why: String) -> CameraError { CameraError.invalid("The \(name) \(why), so \"\(recipe.slotName)\" can't go on it. Nothing was written.") }
        if missingFilmSimulations(model: model).contains(recipe.filmSim) { throw refuse("doesn't have \(recipe.filmSim.rawValue)") }
        if missingWhiteBalances(model: model).contains(recipe.whiteBalance) { throw refuse("doesn't have the \(recipe.whiteBalance.rawValue) white balance") }
        if needsWholeToneSteps(model: model), recipe.highlight != recipe.highlight.rounded() || recipe.shadow != recipe.shadow.rounded() {
            throw refuse("takes Highlight and Shadow in whole steps only")
        }
    }
    // MARK: Desktop USB slot writes

    /// Firmware with verified USB slot writes, per model key (`modelKey`). Adding a firmware here is a reviewed change
    /// after a native `fuji qualify-usb` record (docs/COMPATIBILITY.md), never automatic.
    public static let usbVerifiedFirmware: [String: Set<String>] = [
        "X100VI": ["1.10", "1.31", "1.32"],
        "X-E5": ["1.12"],
        "X-T50": ["1.32"],
        "X-T30 III": ["1.10"],
        "X100V": ["3.01"],
        "X-T4": ["2.12"],
    ]

    /// The verified firmware for a model, matched through `modelKey` on both sides: "X-E5" is keyed as written but
    /// arrives as "FUJIFILM X-E5" or "XE5", so a direct lookup with `modelKey(model)` would never find it.
    public static func verifiedFirmware(model: String?) -> Set<String> {
        let key = modelKey(model)
        return usbVerifiedFirmware.first { modelKey($0.key) == key }?.value ?? []
    }

    /// Bodies `fuji qualify-usb` may run on: the X100VI and the other X-Processor 5 bodies, which share its look
    /// settings. This opens the qualification bar only (backup, test look in the last slot, readback, exact restore).
    /// A known body must answer for its entire bank before a test. Ordinary writes still require verified firmware.
    public static let qualifiableModels: [String] = [
        "X100VI", "X-T5", "X-H2", "X-H2S", "X-S20", "X-T50", "X-E5", "X-M5", "X-T30 III", "GFX100 II", "GFX100S II", "GFX100RF",
        "X100V", // X-Processor 4: its slot block takes the same encoding
        "X-T4", // X-Processor 4: unlisted slot block, same encoding (2.12, 2026-12-13)
    ]

    /// See docs/FUJIFILM-PROTOCOL.md §6 for sources and evidence limits. Kept in sync with
    /// conformance/camera-capabilities.v1.json by WaveCCapabilitiesAndProtocolTests.
    @available(macOS 15, iOS 18, *)
    public static let allCapabilities: [CameraCapabilities] = [
        .init(model: "X100VI", processor: "X-Processor 5", slotCount: 7, monoToningAxes: 2,
              halfStepTone: true, directSlotAccess: true, d185CellCount: 28, evidence: "verified-record"),
        .init(model: "X-T5", processor: "X-Processor 5", slotCount: 7, monoToningAxes: 2,
              halfStepTone: true, directSlotAccess: true, d185CellCount: 28, evidence: "community-report"),
        .init(model: "X-T50", processor: "X-Processor 5", slotCount: 7, monoToningAxes: 2,
              halfStepTone: true, directSlotAccess: true, d185CellCount: 28, evidence: "verified-record"),
        .init(model: "X-T30 III", processor: "X-Processor 5", slotCount: 7, monoToningAxes: 2,
              halfStepTone: true, directSlotAccess: true, d185CellCount: nil, evidence: "verified-record"),
        .init(model: "X-E5", processor: "X-Processor 5", slotCount: 7, monoToningAxes: 2,
              halfStepTone: true, directSlotAccess: true, d185CellCount: nil, evidence: "verified-record"),
        .init(model: "X-S20", processor: "X-Processor 5", slotCount: 4, monoToningAxes: 2,
              halfStepTone: true, directSlotAccess: true, d185CellCount: nil, evidence: "published-reference"),
        .init(model: "X-M5", processor: "X-Processor 5", slotCount: 4, monoToningAxes: 2,
              halfStepTone: true, directSlotAccess: true, d185CellCount: 30, evidence: "community-report"),
        .init(model: "X-H2", processor: "X-Processor 5", slotCount: 7, monoToningAxes: 2,
              halfStepTone: true, directSlotAccess: true, d185CellCount: nil, evidence: "published-reference"),
        .init(model: "X-H2S", processor: "X-Processor 5", slotCount: 7, monoToningAxes: 2,
              halfStepTone: true, directSlotAccess: true, d185CellCount: nil, evidence: "published-reference"),
        .init(model: "GFX100 II", processor: "X-Processor 5", slotCount: 6, monoToningAxes: 2,
              halfStepTone: true, directSlotAccess: true, d185CellCount: nil, evidence: "published-reference"),
        .init(model: "GFX100S II", processor: "X-Processor 5", slotCount: 6, monoToningAxes: 2,
              halfStepTone: true, directSlotAccess: true, d185CellCount: nil, evidence: "published-reference"),
        .init(model: "GFX100RF", processor: "X-Processor 5", slotCount: 7, monoToningAxes: 2,
              halfStepTone: true, directSlotAccess: true, d185CellCount: nil, evidence: "published-reference"),
        .init(model: "X-T3", processor: "X-Processor 4", slotCount: 7, monoToningAxes: 1,
              halfStepTone: false, directSlotAccess: false, d185CellCount: nil, evidence: "published-reference"),
        .init(model: "X-T30", processor: "X-Processor 4", slotCount: 7, monoToningAxes: 1,
              halfStepTone: false, directSlotAccess: false, d185CellCount: nil, evidence: "published-reference"),
        .init(model: "X-Pro3", processor: "X-Processor 4", slotCount: 7, monoToningAxes: 2,
              halfStepTone: false, directSlotAccess: false, d185CellCount: nil, evidence: "published-reference"),
        .init(model: "X100V", processor: "X-Processor 4", slotCount: 7, monoToningAxes: 2,
              halfStepTone: false, directSlotAccess: true, d185CellCount: nil, evidence: "verified-record"),
        .init(model: "X-T4", processor: "X-Processor 4", slotCount: 7, monoToningAxes: 2,
              halfStepTone: true, directSlotAccess: true, d185CellCount: nil, evidence: "verified-record"),
        .init(model: "X-S10", processor: "X-Processor 4", slotCount: 4, monoToningAxes: 2,
              halfStepTone: true, directSlotAccess: true, d185CellCount: nil, evidence: "published-reference"),
        .init(model: "X-E4", processor: "X-Processor 4", slotCount: 7, monoToningAxes: 2,
              halfStepTone: true, directSlotAccess: true, d185CellCount: nil, evidence: "published-reference"),
        .init(model: "X-T30 II", processor: "X-Processor 4", slotCount: 7, monoToningAxes: 2,
              halfStepTone: true, directSlotAccess: true, d185CellCount: nil, evidence: "community-report"),
        .init(model: "GFX100S", processor: "X-Processor 4", slotCount: 6, monoToningAxes: 2,
              halfStepTone: true, directSlotAccess: true, d185CellCount: nil, evidence: "community-report"),
        .init(model: "X100F", processor: "X-Processor Pro", slotCount: 7, monoToningAxes: 1,
              halfStepTone: false, directSlotAccess: false, d185CellCount: 23, evidence: "published-reference"),
    ]

    @available(macOS 15, iOS 18, *)
    public static func capabilities(for model: String) -> CameraCapabilities? {
        let key = modelKey(model)
        return allCapabilities.first { modelKey($0.model) == key }
    }

    /// A partial bank on a known body is a read fault. Other bodies are counted as they answer.
    public static let knownSlotCounts: [String: Int] = Dictionary(
        uniqueKeysWithValues: allCapabilities.map { ($0.model, $0.slotCount) }
    )

    public static func knownSlotCount(model: String?) -> Int? {
        model.flatMap { capabilities(for: $0)?.slotCount }
    }

    public static func canQualify(model: String?) -> Bool {
        let key = modelKey(model)
        return qualifiableModels.contains { modelKey($0) == key }
    }

    public enum USBWriteStatus: String, Sendable, Equatable {
        /// A verified writer for this exact model and firmware.
        case verified
        /// A body the qualification bar runs on, on firmware without verified writes (X100VI 1.33, X-T5 4.32, …):
        /// reads and backups only, until it is qualified.
        case readOnly = "read_only"
        /// A body the qualification bar doesn't run on yet: reads and backups only.
        case unsupported
    }

    public static func usbWriteStatus(model: String?, firmware: String?) -> USBWriteStatus {
        if let firmware = BLESlotWriter.normalizeFirmware(firmware), verifiedFirmware(model: model).contains(firmware) {
            return .verified
        }
        return canQualify(model: model) ? .readOnly : .unsupported
    }

    /// "firmware 1.31 is not verified for writes; read-only": the same words as `camera usb info`.
    public static func readOnlyNotice(firmware: String?) -> String {
        let shown = BLESlotWriter.normalizeFirmware(firmware) ?? "\"\((firmware ?? "").trimmingCharacters(in: .whitespacesAndNewlines))\""
        return "firmware \(shown) is not verified for writes; read-only"
    }

    /// The gate for every fuji USB slot write. Verified firmware writes as before. Other firmware, and the other
    /// bodies in `qualifiableModels`, are refused unless the caller is the qualification bar (`USBQualification`),
    /// which the user starts explicitly with --qualify-unverified-firmware and which backs up, tests the last slot,
    /// reads back, restores that slot from the backup and compares the entire bank. Any other body is refused outright.
    @discardableResult
    public static func requireUSBWrite(model: String, firmware: String?, qualifying: Bool = false) throws -> USBWriteStatus {
        let status = usbWriteStatus(model: model, firmware: firmware)
        let name = model.trimmingCharacters(in: .whitespacesAndNewlines)
        switch status {
        case .verified:
            return status
        case .unsupported:
            throw CameraError.invalid("FujiKit has no verified slot writes for \(name.isEmpty ? "this camera" : name), and qualify-usb doesn't run on it yet. "
                + "Nothing was written. Reads and backups work: send a read-only report with fuji info --json (docs/COMPATIBILITY.md).")
        case .readOnly:
            guard qualifying else {
                let list = verifiedFirmware(model: model).sorted()
                let verified = list.isEmpty ? "none" : list.joined(separator: ", ")
                throw CameraError.invalid("\(name) \(readOnlyNotice(firmware: firmware)) (writes verified on \(verified)). "
                    + "Nothing was written. To qualify this firmware: fuji qualify-usb \(USBQualification.flag) (docs/COMPATIBILITY.md).")
            }
            return status
        }
    }
}

import Foundation
import Testing
@testable import FujiKit

/// X-T4 (X-Processor 4, fw 2.12): unlisted D18C–D1A5 slot block answers reads, D198 (Smooth Skin) and
/// D18E/D18F/D1A3/D1A4 are absent/refused, and the body has no Reala Ace or Nostalgic Neg.
@Suite("X-T4 slot writes and unlisted slot cursor")
struct XT4Tests {
    /// Simulated X-T4 on fw 2.12: GetDeviceInfo omits D18C–D1A5, D18C still answers reads, Smooth Skin is refused.
    func xt4() async throws -> (FakePTPCamera, FujiCamera) {
        let fake = FakePTPCamera()
        await fake.configure {
            $0.model = "X-T4"
            $0.firmware = "2.12"
            $0.advertised = [FujiProp.usbMode]
            $0.global[FujiProp.slot] = PTPPack.u16(1)
            $0.rejectProps = [FujiProp.smoothSkin]
            $0.rejectReadProps = [FujiProp.imageSize, FujiProp.imageQuality, FujiProp.smoothSkin,
                                  FujiProp.lensModulationOptimiser, FujiProp.colorSpace]
        }
        let cam = FujiCamera(transport: fake, timing: .immediate)
        try await cam.connect()
        return (fake, cam)
    }

    @Test func unlistedSlotCursorSetsCanEditSlotsAndResetsOnDisconnect() async throws {
        let (fake, cam) = try await xt4()
        #expect(await cam.canEditSlots)
        await cam.disconnect()
        #expect(!(await cam.canEditSlots))

        // Read-only connect (`fuji info` / MCP `fuji_info`) still probes D18C so `canEditSlots` stays accurate.
        try await cam.connect(requireSlotEditing: false)
        #expect(await cam.canEditSlots)

        // When D18C is refused on reconnect, stale `slotCursorAnswered` is cleared.
        await fake.configure { $0.rejectReadProps.insert(FujiProp.slot) }
        try await cam.connect(requireSlotEditing: false)
        #expect(!(await cam.canEditSlots))
        await #expect(throws: CameraError.self) { try await cam.connect(requireSlotEditing: true) }
    }

    @Test func disconnectDuringSlotCursorProbePropagatesInsteadOfNeedsUSBMode() async throws {
        final class DisconnectingProbeTransport: PTPTransport, @unchecked Sendable {
            func open(timeout: Duration) async throws {}
            func close() async {}
            func transact(_ operation: UInt16, params: [UInt32], dataOut: Data?, timeout: Duration?) async throws -> PTPResult {
                if operation == PTP.Op.getDeviceInfo {
                    var info = PTPDeviceInfo()
                    info.manufacturer = "FUJIFILM"
                    info.model = "X-T4"
                    info.deviceVersion = "2.12"
                    info.properties = [FujiProp.usbMode]
                    return PTPResult(code: PTP.Response.ok, data: info.encoded())
                }
                throw CameraError.disconnected("camera unplugged during probe")
            }
        }
        let cam = FujiCamera(transport: DisconnectingProbeTransport(), timing: .immediate)
        await #expect(throws: CameraError.disconnected("camera unplugged during probe")) {
            try await cam.connect()
        }
    }

    @Test func cameraLinkLoadSkipsSmoothSkinAndRefusesMissingSims() async throws {
        let fake = FakePTPCamera()
        await fake.configure {
            $0.model = "FUJIFILM X-T4"
            $0.firmware = "2.12"
            $0.advertised = [FujiProp.usbMode]
            $0.global[FujiProp.slot] = PTPPack.u16(1)
            $0.rejectProps = [FujiProp.smoothSkin]
            $0.rejectReadProps = [FujiProp.imageSize, FujiProp.imageQuality, FujiProp.smoothSkin,
                                  FujiProp.lensModulationOptimiser, FujiProp.colorSpace]
        }
        let link = CameraLink(transport: fake, timing: .immediate)

        for missing in [FilmSimulation.realaAce, .nostalgicNeg] {
            await #expect(throws: CameraError.self) {
                try await link.load(placements: [.init(slot: 7, recipe: Recipe(name: "Bad", filmSim: missing))],
                                    protectedSlots: [], onBackup: { _ in }, onSlot: { _ in })
            }
        }
        #expect(await fake.writes.isEmpty)

        let report = try await link.load(placements: [.init(slot: 7, recipe: Recipe(name: "Classic", filmSim: .classicNeg))],
                                         protectedSlots: [], onBackup: { _ in }, onSlot: { _ in })
        #expect(report.slotReports.count == 1 && report.slotReports[0].isConfirmed)
        #expect(await fake.writes.allSatisfy { $0.propID != FujiProp.smoothSkin })
        await link.disconnect()
    }

    @Test func slotEditRunSkipsSmoothSkinAndRefusesMissingSims() async throws {
        let (fake, cam) = try await xt4()
        let badChanges = try SlotEdit.parse(["film_sim=Nostalgic Neg"])
        await #expect(throws: CameraError.self) {
            try await SlotEdit.run(cam, slot: 7, changes: badChanges, keepBackup: { _ in "/tmp/backup.json" })
        }
        #expect(await fake.writes.filter { $0.propID != FujiProp.slot }.isEmpty)

        let okChanges = try SlotEdit.parse(["film_sim=Classic Neg", "highlight=-1"])
        let outcome = try await SlotEdit.run(cam, slot: 7, changes: okChanges, keepBackup: { _ in "/tmp/backup.json" })
        #expect(outcome.ok && outcome.report?.isClean == true)
        #expect(await fake.writes.allSatisfy { $0.propID != FujiProp.smoothSkin })
    }

    @Test func fullQualificationSkipsMissingSimsAndSmoothSkin() async throws {
        let (fake, cam) = try await xt4()
        let outcome = try await USBQualification.run(cam, full: true, qualifyUnverifiedFirmware: true, host: "test",
                                                     keepBackup: { _, _ in "/private/backup.json" })
        let coverage = try #require(outcome.record.coverage)
        #expect(outcome.record.result == .passedCurrentSession)
        #expect(coverage.filmSimulations.passed.count == FilmSimulation.allCases.count - 2)
        #expect(coverage.failed.isEmpty)
        #expect(coverage.skipped.contains { $0.contains("Reala Ace") && $0.contains("Nostalgic Neg") })
        #expect(await fake.writes.allSatisfy { $0.propID != FujiProp.smoothSkin })
        let sentSims = await fake.writes.filter { $0.propID == FujiProp.filmSimulation }.map { Int(LE.u16([UInt8]($0.bytes), 0)) }
        #expect(!sentSims.contains(FujiFilmSim.realaAce) && !sentSims.contains(FujiFilmSim.nostalgicNeg))
    }
}

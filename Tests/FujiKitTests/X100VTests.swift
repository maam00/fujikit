import Foundation
import Testing
@testable import FujiKit

/// X100V (X-Trans IV): the same slot encoding, without Nostalgic Neg and Reala Ace, and without D18E/D18F/D1A3/D1A4.
@Suite("X100V slot writes")
struct X100VTests {
    func x100v() async throws -> (FakePTPCamera, FujiCamera) {
        let fake = FakePTPCamera()
        await fake.configure {
            $0.model = "X100V"
            $0.firmware = "3.01"
            $0.rejectProps = [FujiProp.smoothSkin]
            $0.rejectValues = [FujiProp.highlight: [PTPPack.i16(-5)], FujiProp.shadow: [PTPPack.i16(15)]]
            $0.rejectReadProps = [FujiProp.imageSize, FujiProp.imageQuality, FujiProp.lensModulationOptimiser, FujiProp.colorSpace]
        }
        let cam = FujiCamera(transport: fake, timing: .immediate)
        try await cam.connect()
        return (fake, cam)
    }

    @Test func modelGatesAreExact() throws {
        #expect(CameraCompatibility.missingFilmSimulations(model: "FUJIFILM X100V") == [.nostalgicNeg, .realaAce, .eternaBleachBypass])
        #expect(CameraCompatibility.missingFilmSimulations(model: "X100VI").isEmpty)
        try CameraCompatibility.requireRecipeModel("X100V")
        #expect(throws: CameraError.self) { try CameraCompatibility.requireLiveModel("X100V") }
    }

    @Test func missingFilmSimulationsAreRefused() throws {
        for sim in [FilmSimulation.nostalgicNeg, .realaAce, .eternaBleachBypass] {
            let recipe = Recipe(name: "Nope", filmSim: sim)
            #expect(throws: CameraError.self) { try CameraCompatibility.requireRecipe(recipe, model: "X100V") }
            try CameraCompatibility.requireRecipe(recipe, model: "X100VI")
        }
    }

    @Test func missingWhiteBalanceIsRefused() throws {
        let recipe = Recipe(name: "A", filmSim: .provia, whiteBalance: .autoAmbience)
        #expect(throws: CameraError.self) { try CameraCompatibility.requireRecipe(recipe, model: "X100V") }
        try CameraCompatibility.requireRecipe(recipe, model: "X100VI")
    }

    @Test func halfToneStepsAreRefused() throws {
        for recipe in [Recipe(name: "H", filmSim: .provia, highlight: -0.5), Recipe(name: "S", filmSim: .provia, shadow: 1.5)] {
            #expect(throws: CameraError.self) { try CameraCompatibility.requireRecipe(recipe, model: "X100V") }
            try CameraCompatibility.requireRecipe(recipe, model: "X100VI")
        }
    }

    @Test func loadSkipsSmoothSkinAndReadsBackClean() async throws {
        let fake = FakePTPCamera()
        await fake.configure {
            $0.model = "X100V"
            $0.firmware = "3.01"
            $0.rejectProps = [FujiProp.smoothSkin]
        }
        let cam = FujiCamera(transport: fake, timing: .immediate)
        try await cam.connect()
        let base = try await cam.readSlot(7)
        let report = try await cam.writeSlot(7, recipe: Recipe(name: "Look", filmSim: .classicNeg), base: base.rawProps)
        #expect(report.isClean)
        #expect(await fake.writes.allSatisfy { $0.propID != FujiProp.smoothSkin })
    }

    @Test func slotEditRefusesAMissingFilmSimulation() async throws {
        let (_, cam) = try await x100v()
        let before = try await cam.readSlot(7)
        let changes = try SlotEdit.parse(["film_sim=Reala Ace"])
        #expect(throws: CameraError.self) { try SlotEdit.plan(changes, on: before, model: "X100V") }
    }

    @Test func fullQualificationSkipsWhatTheBodyLacks() async throws {
        let (fake, cam) = try await x100v()
        let outcome = try await USBQualification.run(cam, full: true, qualifyUnverifiedFirmware: true, host: "test",
                                                     keepBackup: { _, _ in "/private/backup.json" })
        let coverage = try #require(outcome.record.coverage)
        #expect(outcome.record.result == .passedCurrentSession)
        #expect(coverage.filmSimulations.passed.count == FilmSimulation.allCases.count - 3)
        #expect(!coverage.whiteBalances.passed.contains(WhiteBalance.autoAmbience.rawValue))
        #expect(coverage.failed.isEmpty)
        #expect(coverage.skipped.contains { $0.contains("Nostalgic Neg") && $0.contains("Reala Ace") })
        let sent = await fake.writes.filter { $0.propID == FujiProp.filmSimulation }.map { Int(LE.u16([UInt8]($0.bytes), 0)) }
        #expect(!sent.contains(FujiFilmSim.nostalgicNeg) && !sent.contains(FujiFilmSim.realaAce))
    }
}

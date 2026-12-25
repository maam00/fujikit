// Regression tests for v0.2.8 safety fixes, validation, and polish.
import Foundation
import Testing
@testable import FujiKit

@Suite("v0.2.8 safety fixes and validation")
struct Release028Tests {
    @Test("CameraLink.load and restore refuse unverified firmware before writing anything")
    func cameraLinkEnforcesVerifiedFirmware() async throws {
        let fake = FakePTPCamera(firmware: "1.33") // unverified X100VI firmware
        let link = CameraLink(transport: fake, timing: .immediate)
        let look = Recipe(name: "Test", filmSim: .classicChrome)

        await #expect(throws: CameraError.self) {
            try await link.load(looks: [look])
        }
        #expect(await fake.writes.isEmpty)
        #expect(await link.lastBackup == nil)

        // Restore must also refuse unverified firmware (no new writes beyond reading the backup).
        let backup = try await link.fujiCamera.backup()
        let writesBeforeRestore = await fake.writes.count
        await #expect(throws: CameraError.self) {
            try await link.restore(backup, onBackup: { _ in Issue.record("onBackup must not fire on unverified firmware") })
        }
        #expect(await fake.writes.count == writesBeforeRestore)
    }

    @Test("FujiCamera.backup() carries serial and firmware so it round-trips into CameraLink.restore()")
    func backupRoundTripsIntoRestore() async throws {
        let fake = FakePTPCamera(firmware: "1.32")
        await fake.seed(slot: 3, recipe: Recipe(name: "Original C3", filmSim: .astia))
        let link = CameraLink(transport: fake, timing: .immediate)
        try await link.connect()

        let backup = try await link.fujiCamera.backup()
        #expect(backup.serial == "12345678")
        #expect(backup.firmware == "1.32")

        let replaced = try await link.load(
            placements: [.init(slot: 3, recipe: Recipe(name: "Temp", filmSim: .velvia))],
            protectedSlots: [],
            onBackup: { _ in }
        )
        #expect(replaced.isClean)

        let singleSlot = SlotBackup(model: backup.model, serial: backup.serial, firmware: backup.firmware, slots: [backup.slots[2]])
        let restored = try await link.restore(singleSlot, onBackup: { _ in })
        #expect(restored.isClean)
        #expect(try await link.fujiCamera.readSlot(3).name == "Original C3")
    }

    @Test("Recipe.validate rejects out-of-range fields and enforces model restrictions")
    func recipeValidateChecksBoundsAndModel() throws {
        let good = Recipe(name: "Valid", filmSim: .classicChrome, whiteBalance: .kelvin, kelvin: 5600,
                          wbShiftR: -9, wbShiftB: 9, highlight: -2.0, shadow: 4.0,
                          color: -4, sharpness: 4, noiseReduction: -4, clarity: 5)
        try good.validate()
        try good.validate(for: "X100VI")

        let badCases: [Recipe] = [
            Recipe(name: "BadR", filmSim: .provia, wbShiftR: 10),
            Recipe(name: "BadB", filmSim: .provia, wbShiftB: -10),
            Recipe(name: "BadHi", filmSim: .provia, highlight: 4.5),
            Recipe(name: "BadHiStep", filmSim: .provia, highlight: 0.25),
            Recipe(name: "BadSh", filmSim: .provia, shadow: -2.5),
            Recipe(name: "BadColor", filmSim: .provia, color: 5),
            Recipe(name: "BadSharp", filmSim: .provia, sharpness: -5),
            Recipe(name: "BadNR", filmSim: .provia, noiseReduction: 5),
            Recipe(name: "BadClarity", filmSim: .provia, clarity: 6),
            Recipe(name: "BadKelvinZero", filmSim: .provia, whiteBalance: .kelvin, kelvin: 0),
            Recipe(name: "BadKelvinStep", filmSim: .provia, whiteBalance: .kelvin, kelvin: 5555),
            Recipe(name: "BadInactiveKelvin", filmSim: .provia, whiteBalance: .auto, kelvin: 123),
        ]
        for bad in badCases {
            #expect(throws: CameraError.self) { try bad.validate() }
        }

        // Inactive Kelvin = 0 or a valid 10K value is allowed.
        try Recipe(name: "Auto0", filmSim: .provia, whiteBalance: .auto, kelvin: 0).validate()
        try Recipe(name: "Auto5600", filmSim: .provia, whiteBalance: .auto, kelvin: 5600).validate()

        // Model restrictions delegate to CameraCompatibility.
        let halfStep = Recipe(name: "Half", filmSim: .classicChrome, highlight: -0.5)
        try halfStep.validate(for: "X100VI")
        #expect(throws: CameraError.self) { try halfStep.validate(for: "X100V") }
        #expect(throws: CameraError.self) { try Recipe(name: "RA", filmSim: .realaAce).validate(for: "X-T4") }
    }

    @Test("CameraLink.load refuses invalid Recipe bounds before even connecting")
    func cameraLinkRejectsOutOfRangeRecipeBeforeConnect() async {
        let fake = FakePTPCamera(firmware: "1.32")
        let link = CameraLink(transport: fake, timing: .immediate)
        await #expect(throws: CameraError.self) {
            try await link.load(looks: [Recipe(name: "Wild", filmSim: .provia, highlight: 99)])
        }
        #expect(await fake.commands.isEmpty)
    }

    @Test("Recipe JSON decodes cleanly when inactive kelvin is omitted")
    func recipeDecodesWithoutKelvin() throws {
        let json = """
        {
          "name": "Terse",
          "film_sim": "Classic Chrome",
          "grain": "Off",
          "color_chrome": "Off",
          "color_chrome_fx_blue": "Off",
          "white_balance": "Auto",
          "wb_shift_r": 1,
          "wb_shift_b": -2,
          "dynamic_range": "DR100",
          "highlight": 0,
          "shadow": 0,
          "color": 0,
          "sharpness": 0,
          "noise_reduction": 0,
          "clarity": 0
        }
        """
        let decoded = try JSONDecoder().decode(Recipe.self, from: Data(json.utf8))
        #expect(decoded.kelvin == 0)
        #expect(decoded.why == "")
        try decoded.validate()
    }

    @Test("FujiMakerNote shadow/highlight avoid negative zero")
    func makerNoteZeroIsPositiveZero() {
        let note = FujiMakerNote(ints: [0x1040: [0], 0x1041: [0]])
        #expect(note.shadow == 0)
        #expect(note.shadow?.sign == .plus)
        #expect(note.highlight == 0)
        #expect(note.highlight?.sign == .plus)
    }

    @Test("PhotoLibrarySource defaults to matching any Fujifilm body (model == nil)")
    func photoLibrarySourceDefaultsToAnyFujifilm() {
        #if canImport(Photos)
        let src = PhotoLibrarySource()
        #expect(src.model == nil)
        let scoped = PhotoLibrarySource(model: "X-T4")
        #expect(scoped.model == "X-T4")
        #endif
    }
}

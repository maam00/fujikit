import Foundation
import Testing
@testable import FujiKit
#if os(macOS)
@testable import fuji
#endif

@Suite("X-E5 film dial, offline only")
struct XE5FilmDialTests {
    // Synthetic header and unrelated bytes. Only the individual menu observations
    // come from the community report in #46. No private camera data.
    private func backup() -> Data {
        var bytes = syntheticSettings()
        bytes.replaceSubrange(0x14..<0x1A, with: "X-E5\0\0".utf8)
        bytes[0x108] = 0x11
        bytes[0x109] = 0x11
        bytes[0x120] = 0xEF
        bytes[0x121] = 0xBE
        bytes[0x7C7] = 15
        bytes[0x7CA] = 17
        bytes[0x7CD] = 22
        for (offset, row): (Int, [UInt8]) in [
            (0x86C4, [1, 1, 1]), (0x879C, [3, 3, 0]), (0x87A2, [0, 1, 4]),
            (0x87A8, [4, 5, 6]), (0x87B7, [3, 2, 0]), (0x87BD, [4, 4, 4]),
            (0x87C0, [4, 6, 5]), (0x87C6, [6, 5, 2]), (0x87CC, [1, 2, 0]),
            (0x87D2, [5, 6, 6]), (0x87D8, [1, 2, 2]), (0x87DB, [0, 1, 2]),
            (0x87DE, [0, 1, 0]), (0x87E1, [0, 1, 0]), (0x87E4, [0, 1, 0]),
            (0x883C, [5, 6, 9]), (0x8842, [14, 13, 9]),
        ] {
            bytes.replaceSubrange(offset..<(offset + row.count), with: row)
        }
        bytes[0x87EA] = 4
        bytes[0x87F0] = 15
        bytes[0x87AD] = 13
        bytes[0x87B3] = 21
        return Data(bytes)
    }

    @Test func separateChecksumAndNoCSlotAssumptions() throws {
        let file = backup()
        let p = FujiSettingsFile.probe(file, includeNames: true)
        #expect(p.checksumOffset == 0x120 && p.checksumStored == 0xBEEF)
        #expect(p.checksumHighHalf == nil && p.checksumConstant == nil && p.payloadSum16 == nil)
        #expect(p.records.isEmpty && p.layout == nil)
        #expect(FujiSettingsFile.probeChecksumAgreement([p, p]) == nil)
        #expect(throws: SettingsFileError.self) { try FujiSettingsFile(file) }
        #expect(!CameraCompatibility.hasSettingsDecoder(model: "X-E5", firmware: "1.12"))
        let encoded = try JSONEncoder().encode(p)
        #expect(!String(decoding: encoded, as: UTF8.self).contains("SYNTHETICSERIAL"))
        #expect(try JSONDecoder().decode(FujiSettingsFile.Probe.self, from: encoded) == p)
        let x100 = FujiSettingsFile.probe(Data(syntheticSettings()))
        #expect(x100.checksumOffset == 0x108 && x100.checksumConstant == 0x1234)
    }

    @Test func stillDialMenuValues() throws {
        let file = try XE5FilmDial(backup(), experimentalFirmware: "1.12")
        let a = file.settings(for: .fs1), b = file.settings(for: .fs2), c = file.settings(for: .fs3)
        #expect(a["film_sim"] == .string("Classic Chrome") && a["highlight"] == .double(-1.5))
        #expect(a["shadow"] == .double(0.5) && a["color"] == .int(3) && a["sharpness"] == .int(-2))
        #expect(a["wb_shift_r"] == .int(4) && a["wb_shift_b"] == .int(-5) && a["mono_warm_cool"] == nil)
        #expect(b["film_sim"] == .string("Nostalgic Neg") && b["enabled"] == .bool(true))
        #expect(b["grain_strength"] == .string("Weak") && b["grain_size"] == .string("Large"))
        #expect(b["color_chrome_fx_blue"] == .string("Weak") && b["smooth_skin"] == .string("Weak"))
        #expect(c["film_sim"] == .string("Acros") && c["color"] == nil)
        #expect(c["grain_strength"] == .string("Strong") && c["dynamic_range"] == .string("Auto"))
        #expect(c["mono_warm_cool"] == .int(5) && c["mono_magenta_green"] == .int(-3))
        #expect(c["wb_shift_r"] == .int(5) && c["wb_shift_b"] == .int(-6))
    }

    @Test func shiftTableAndUnknownValues() throws {
        var file = backup()
        file[0x879C] = 10
        file[0x8790] = 0xA8
        file[0x8791] = 0x16
        file[0x8830] = 2
        file[0x8836] = 15
        file[0x879D] = 255
        file[0x87DF] = 2
        file[0x7CA] = 255
        let dial = try XE5FilmDial(file, experimentalFirmware: "1.12")
        let a = dial.settings(for: .fs1), b = dial.settings(for: .fs2)
        #expect(a["kelvin"] == .int(5800) && a["wb_shift_r"] == .int(7) && a["wb_shift_b"] == .int(-6))
        #expect(b["white_balance"] == .string("Unknown (255)") && b["wb_shift_r"] == nil && b["kelvin"] == nil)
        #expect(b["film_sim"] == .string("Unknown (255)") && b["color"] == nil)
        #expect(b["grain_strength"] == .string("Off") && b["grain_size"] == nil)
    }

    @Test func rejectOtherLayoutsAndTruncation() throws {
        let valid = backup()
        #expect(throws: SettingsFileError.self) { try XE5FilmDial(valid, experimentalFirmware: "1.13") }
        #expect(throws: SettingsFileError.self) { try XE5FilmDial(Data(syntheticSettings()), experimentalFirmware: "1.12") }
        for offset in [0, 0x10, 0x98, 0xA0, valid.count] {
            var bad = valid
            if offset == valid.count { bad.removeLast() } else { bad[offset] ^= 1 }
            #expect(throws: SettingsFileError.self) { try XE5FilmDial(bad, experimentalFirmware: "1.12") }
            #expect(FujiSettingsFile.probe(bad).checksumStored == nil)
        }
    }

    @Test func noPatchFromAnAnonymousBackup() throws {
        var file = backup()
        file.resetBytes(in: 0x34..<0x48)
        let dial = try XE5FilmDial(file, experimentalFirmware: "1.12")
        #expect(dial.settings(for: .fs1)["sharpness"] == .int(-2))
        #expect(throws: CameraError.self) { try dial.patched(plan: Data(#"{"FS1":{"sharpness":1}}"#.utf8)) }
    }

    @Test func editsOnlyRequestedFieldsAndIncrementalChecksum() throws {
        let original = backup()
        let dial = try XE5FilmDial(original, experimentalFirmware: "1.12")
        let plan = Data(#"""
            {
              "FS1":{"film_sim":"Classic Neg","white_balance":"Kelvin","kelvin":5800,
                     "wb_shift_r":7,"wb_shift_b":-6,"color":-4,"highlight":3.5,"sharpness":-1},
              "FS2":{"grain_strength":"Strong","grain_size":"Small","color_chrome_fx_blue":"Strong","smooth_skin":"Off"},
              "FS3":{"mono_warm_cool":-5,"mono_magenta_green":3,"shadow":-0.5}
            }
            """#.utf8)
        let result = try dial.patched(plan: plan)
        var expected = original
        let edits: [Int: UInt8] = [
            0x7C7: 16, 0x879C: 10, 0x8790: 0xA8, 0x8791: 0x16, 0x8830: 2, 0x8836: 15,
            0x87C0: 10, 0x87CC: 11, 0x87C6: 5, 0x87DF: 0, 0x87E2: 0, 0x87DC: 2, 0x87E5: 0,
            0x87AD: 23, 0x87B3: 15, 0x87D4: 3,
        ]
        var checksum = 0xBEEF
        for (address, code) in edits {
            expected[address] = code
            checksum += Int(code) - Int(original[address])
        }
        expected[0x120] = UInt8(truncatingIfNeeded: checksum)
        expected[0x121] = UInt8(truncatingIfNeeded: checksum >> 8)
        #expect(result == expected)
        #expect(try XE5FilmDial(result, experimentalFirmware: "1.12").patched(plan: plan) == result)
        #expect(original == backup())
    }

    @Test func grainCorrectionAndNegativeChecksumWrap() throws {
        var file = backup()
        file[0x120] = 1
        file[0x121] = 0
        file[0x87E0] = 2
        let dial = try XE5FilmDial(file, experimentalFirmware: "1.12")
        let result = try dial.patched(plan: Data(#"{"FS3":{"grain_strength":"Strong"}}"#.utf8))
        file[0x87E0] = 0
        file[0x120] = 255
        file[0x121] = 255
        #expect(result == file)
    }

    @Test func invalidEditsAreRefusedAsOnePlan() throws {
        let dial = try XE5FilmDial(backup(), experimentalFirmware: "1.12")
        for json in [
            "{}", #"{"FS1":{}}"#, #"{"C1":{"color":2}}"#, #"{"FS4":{"color":2}}"#,
            #"{"FS2":{"grain_size":"Small"},"FS3":{"color":1}}"#,
            #"{"FS3":{"film_sim":"Acros+R"}}"#, #"{"FS1":{"white_balance":"Shade"}}"#,
            #"{"FS1":{"white_balance":"Kelvin"}}"#, #"{"FS2":{"kelvin":5800}}"#,
            #"{"FS3":{"white_balance":"Kelvin","kelvin":10010}}"#,
            #"{"FS2":{"highlight":0.2}}"#, #"{"FS2":{"highlight":4.5}}"#,
            #"{"FS1":{"grain_strength":"Off","grain_size":"Large"}}"#,
            #"{"FS3":{"mono_warm_cool":19}}"#, #"{"FS3":{"enabled":1}}"#,
            #"{"FS1":{"color":1,"color":2}}"#, #"{"FS1":{"color":1},"FS1":{"color":2}}"#,
            #"{"FS1":{"offset":3}}"#, #"{"FS3":{"dr_priority":"Auto"}}"#,
        ] {
            #expect(throws: (any Error).self) { try dial.patched(plan: Data(json.utf8)) }
        }
    }

    @Test func priorityOwnsTones() throws {
        var file = backup()
        file[0x87BD] = 3
        let dial = try XE5FilmDial(file, experimentalFirmware: "1.12")
        #expect(throws: SettingsFileError.self) { try dial.patched(plan: Data(#"{"FS1":{"shadow":1}}"#.utf8)) }
        let out = try dial.patched(plan: Data(#"{"FS1":{"shadow":1,"dr_priority":"Off"}}"#.utf8))
        #expect(out[0x87BD] == 4 && out[0x87D2] == 6)
    }

    #if os(macOS)
    @Test @MainActor func privateOutputAndNoOverwrite() async throws {
        let root = try TempDir.make("film-dial-patch")
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("before.dat")
        let plan = root.appendingPathComponent("edits.json")
        let out = root.appendingPathComponent("after.dat")
        let bytes = backup()
        try bytes.write(to: file)
        try Data(#"{"FS1":{"sharpness":-1}}"#.utf8).write(to: plan)
        let args = ["settings-patch", file.path, "--plan", plan.path, "--out", out.path]
        let command = args + ["--experimental-xe5", "--firmware", "1.12"]
        #expect(await CLI.run(args) == 1)
        #expect(await CLI.run(args + ["--firmware", "1.12"]) == 1)
        #expect(await CLI.run(args + ["--experimental-xe5"]) == 1)
        #expect(await CLI.run(args + ["--experimental-xe5", "--firmware", "1.11"]) == 1)
        #expect(await CLI.run(["--firmware", "1.11"] + args) == 1)
        #expect(await CLI.run(command + ["--allow-hypothesis"]) == 1)
        #expect(await CLI.run(command + ["--set", "1:af_mode=Zone"]) == 1)
        #expect(!FileManager.default.fileExists(atPath: out.path))
        #expect(await CLI.run(command) == 0)
        let result = try Data(contentsOf: out)
        #expect(result[0x87C6] == 5 && result[0x120] == 0xEE)
        let attributes = try FileManager.default.attributesOfItem(atPath: out.path)
        #expect(attributes[.posixPermissions] as? Int == 0o600)
        #expect(await CLI.run(command) == 1)
        #expect(try Data(contentsOf: out) == result)
        #expect(try Data(contentsOf: file) == bytes)
    }

    @Test @MainActor func explicitFilmDialCLI() async throws {
        let folder = try TempDir.make("film-dial")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("synthetic.dat")
        let file = backup()
        try file.write(to: url)
        #expect(await CLI.run(["settings-map", url.path, "--firmware", "1.12"]) == 1)
        let args = ["settings-map", url.path, "--experimental-xe5"]
        #expect(await CLI.run(args) == 1)
        #expect(await CLI.run(args + ["--slot", "FS3", "--firmware", "1.12", "--json"]) == 0)
        #expect(await CLI.run(args + ["--slot", "FS1"]) == 1)
        #expect(await CLI.run(args + ["--firmware", "1.12", "--slot", "C1"]) == 1)
        #expect(await CLI.run(args + ["--firmware", "1.13"]) == 1)
        #expect(try Data(contentsOf: url) == file)
    }
    #endif
}

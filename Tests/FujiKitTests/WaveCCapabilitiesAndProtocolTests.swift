import Foundation
import Testing
import FujiKit

@Suite("Body capabilities and portable protocol fixtures")
struct WaveCCapabilitiesAndProtocolTests {
    private func fixture(_ path: String) throws -> Data {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try Data(contentsOf: root.appendingPathComponent("conformance/\(path)"))
    }

    @Test func registryMatchesEveryPublishedField() throws {
        struct Registry: Decodable {
            let format: String
            let models: [CameraCapabilities]
        }
        let data = try fixture("camera-capabilities.v1.json")
        let registry = try JSONDecoder().decode(Registry.self, from: data)
        #expect(registry.format == "fujikit.camera-capabilities.v1")
        #expect(registry.models == CameraCompatibility.allCapabilities)
        let keys = registry.models.map { CameraCompatibility.modelKey($0.model) }
        #expect(Set(keys).count == keys.count)
        #expect(keys.count == 22)

        // JSONDecoder accepts extra keys and missing optionals. Require explicit nulls in the portable table.
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(object.keys) == ["format", "models"])
        let rows = try #require(object["models"] as? [[String: Any]])
        for row in rows {
            #expect(Set(row.keys) == ["model", "processor", "slotCount", "monoToningAxes", "halfStepTone",
                                      "directSlotAccess", "d185CellCount", "evidence"])
        }
        for body in registry.models {
            #expect(CameraCompatibility.capabilities(for: " FUJIFILM \(body.model.lowercased()) ") == body)
            #expect(CameraCompatibility.knownSlotCounts[body.model] == body.slotCount)
            #expect(["verified-record", "community-report", "published-reference"].contains(body.evidence))
            #expect((body.evidence == "verified-record") == !CameraCompatibility.verifiedFirmware(model: body.model).isEmpty)
        }
        let encoded = try JSONEncoder().encode(registry.models)
        #expect(try JSONDecoder().decode([CameraCapabilities].self, from: encoded) == registry.models)
    }

    @Test func slotCountsAndWriteGates() throws {
        for (count, models) in [
            (4, ["X-S10", "X-S20", "X-M5"]),
            (6, ["GFX100S", "GFX100 II", "GFX100S II"]),
            (7, ["X100VI", "X-T5", "X-T50", "X-T30 III", "X-E5", "X-E4", "X-T4", "X100V", "X-Pro3",
                 "X-T3", "X-T30", "X-T30 II", "GFX100RF", "X-H2", "X-H2S", "X100F"]),
        ] {
            for name in models {
                let body = try #require(CameraCompatibility.capabilities(for: name))
                #expect(body.slotCount == count)
                #expect(CameraCompatibility.knownSlotCount(model: CameraCompatibility.modelKey(name)) == count)
            }
        }
        #expect(CameraCompatibility.knownSlotCount(model: nil) == nil)
        #expect(CameraCompatibility.capabilities(for: "X100VI prototype") == nil)
        #expect(CameraCompatibility.capabilities(for: "XT30IIII") == nil)
        #expect(CameraCompatibility.usbWriteStatus(model: "GFX100S", firmware: "2.13") == .unsupported)
        #expect(CameraCompatibility.usbWriteStatus(model: "X-T5", firmware: "4.32") == .readOnly)
        #expect(CameraCompatibility.usbWriteStatus(model: "X-M5", firmware: "1.30") == .readOnly)
    }

    @Test func generationExceptions() {
        let sizes = ["X100F": 23, "X100VI": 28, "X-T5": 28, "X-T50": 28, "X-M5": 30]
        for body in CameraCompatibility.allCapabilities {
            let singleAxis = ["X-T3", "X-T30", "X100F"].contains(body.model)
            #expect(body.monoToningAxes == (singleAxis ? 1 : 2))
            let noDirectAccess = singleAxis || body.model == "X-Pro3"
            #expect(body.directSlotAccess == !noDirectAccess)
            #expect(body.halfStepTone == !(noDirectAccess || body.model == "X100V"))
            #expect(body.d185CellCount == sizes[body.model])
        }
        #expect(CameraCompatibility.capabilities(for: "X100F")?.processor == "X-Processor Pro")
        #expect(CameraCompatibility.capabilities(for: "XT30 II")?.processor == "X-Processor 4")
        #expect(CameraCompatibility.capabilities(for: "XT30 III")?.processor == "X-Processor 5")
    }

    // Synthetic cells at fixed, deliberately unaligned offsets. Cell zero is reserved.
    private func profile(_ cells: Int, header: Int? = nil) throws -> D185Profile {
        var values = [Int32](repeating: 0, count: cells)
        values[0] = 0x12345678
        values[4] = 2
        values[6] = 400
        values[8] = 1
        values[11] = 1
        values[cells - 1] = 1
        var bytes = FakeRawConvCamera.profile(iop: "SYNTH", params: values, length: 0x1FD + cells * 4)
        if let header { bytes[0] = UInt8(header) }
        return try D185Profile(bytes)
    }

    @Test(arguments: 23...30)
    func patchOnlyPresentCells(cells: Int) throws {
        let base = try profile(cells)
        #expect(base.count == cells && base.paramsOffset == 0x1FD && base.iopCode == "SYNTH")
        #expect(base.bytes.count == 509 + cells * 4)
        let result = try base.applying(.init(whiteBalance: .mode(.daylight), exposure: -1,
                                            raw: [String(cells - 1): -7]))
        let output = result.profile
        #expect(output.bytes.count == base.bytes.count)
        #expect(output.bytes.prefix(0x201) == base.bytes.prefix(0x201))
        #expect(output.changedIndices(from: base) == [5, 11, 12, cells - 1])
        #expect(output[4] == 2 && output[5] == -1000 && output[11] == 2 && output[12] == 4)
        #expect(output.bytes.suffix(4) == Data([0xf9, 0xff, 0xff, 0xff]))
        #expect(try D185Profile(output.bytes) == output)
        #expect(try base.applying(.unchanged).profile == base)
        let decoded = D185AsShot(base, layout: .recommended, exposureIndex: 5)
        #expect((decoded.clarity == nil) == (cells <= 27))
        var zeroBased = D185Layout.full
        zeroBased.colorChromeFxBlueBase = 0
        let fx = D185AsShot(base, layout: zeroBased, exposureIndex: 5)
        #expect((fx.colorChromeFxBlue == nil) == (cells <= 25))
        #expect((decoded.monoMagentaGreen == nil) == (cells <= 26))
        #expect((decoded.digitalTeleConv == nil) == (cells <= 28))

        var copy = base
        for index in [Int.min, -1, cells, Int.max] {
            #expect(!copy.contains(index: index) && copy[index] == 0)
            copy[index] = 99
            #expect(copy.bytes == base.bytes)
            #expect(throws: RawConvError.self) { try base.applying(.init(raw: [String(index): 0])) }
        }
        #expect(throws: RawConvError.self) { try base.applying(.init(raw: ["0": 1])) }
    }

    @Test func profileCountConventionsAndDefaults() throws {
        #expect(D185Layout.recommended == .full)
        for (cells, header, length) in [(23, 23, 601), (23, 29, 601), (29, 29, 625), (29, 28, 625),
                                        (30, 29, 629), (30, 30, 629)] {
            let base = try profile(cells, header: header)
            let settings = RenderSettings(whiteBalance: .mode(.shade), exposure: 1)
            let full = try base.applying(settings).profile
            #expect(full.bytes.count == length && full.bytes[0] == UInt8(header))
            #expect(full.bytes[0x211..<0x215] == Data([0xe8, 0x03, 0, 0]))
            #expect(full[11] == 2 && full[12] == 0x8006)
            #expect(try base.applying(settings, layout: .filmKit).profile[11] == 1)
        }
        let x100vi = try profile(29)
        let daylight = RenderSettings(whiteBalance: .mode(.daylight))
        #expect(try D185Patch.apply(daylight, to: x100vi).profile[11] == 1)
        #expect(try D185Patch.apply(daylight, to: x100vi, layout: .recommended).profile[11] == 2)
        #expect(throws: RawConvError.self) { try D185Profile(x100vi.bytes.dropLast()) }
        #expect(throws: RawConvError.self) { try profile(23, header: 30) }
    }

    @Test func absentFieldsFailEvenForZero() throws {
        let short = try profile(23)
        for settings in [RenderSettings(clarity: 0), .init(colorChromeFxBlue: .off), .init(smoothSkin: .off),
                         .init(teleconverter: false), .init(filmSim: .acros, monoWarmCool: 0),
                         .init(filmSim: .acros, monoMagentaGreen: 0)] {
            #expect(throws: RawConvError.self) { try short.applying(settings) }
        }
        #expect(try short.applying(.init(colorSpace: "Adobe RGB")).profile[22] == 2)
        var invalid = D185Layout.full
        invalid.filmSimulation = Int.max
        #expect(throws: RawConvError.self) { try short.applying(.init(filmSim: .acros), layout: invalid) }
        let partial = try profile(28)
        #expect(try partial.applying(.init(clarity: -1)).profile[27] == -10)
        #expect(throws: RawConvError.self) { try partial.applying(.init(teleconverter: true)) }
    }

    @Test func shortRenderPreservesTheCameraProfile() async throws {
        var config = FakeRawConvCamera.Config()
        config.model = "X100F"
        config.profile = try profile(23).bytes
        config.pollsUntilReady = 0
        let camera = FakeRawConvCamera(config: config)
        let converter = FujiRawConverter(transport: camera)
        try await converter.connect()
        let load = try await converter.loadRaf(data: FakeRawConvCamera.tinyRAF(model: config.model))
        await #expect(throws: RawConvError.self) {
            try await converter.render(.init(clarity: 0), layout: .recommended)
        }
        #expect(await !camera.ops.contains(PTP.Op.setDevicePropValue))
        let settings = RenderSettings(whiteBalance: .mode(.daylight))
        let (_, legacy) = try await converter.render(settings)
        let (_, full) = try await converter.render(settings, layout: .recommended)
        #expect(legacy.profile[11] == 1 && full.profile[11] == 2)
        #expect(full.profile.changedIndices(from: load.profile) == [11, 12])
        #expect(await camera.renderedProfiles == [legacy.profile.bytes, full.profile.bytes])
        #expect(full.profile.bytes.count == 601 && legacy.profile.bytes.count == 601)
        await converter.disconnect()
    }

    private struct Vector: Decodable {
        let `case`, kind: String
        let events, attempts: [String]?
        let response: String?
        let want: Outcome
        struct Outcome: Decodable {
            let state: String
            let properties, elapsedMs, clientState, forwarded: Int?
        }
    }

    private func vectors(_ suite: String) throws -> [Vector] {
        let cases = try JSONDecoder().decode([Vector].self, from: fixture("\(suite)/vectors.json"))
        #expect(Set(cases.map(\.case)).count == cases.count)
        return cases
    }

    @Test func remotePromotionVectors() throws {
        let cases = try vectors("wifi-remote-promotion-v1")
        let ready = try #require(cases.first { $0.want.state == "ready" })
        let events = try #require(ready.events)
        #expect(ready.want.properties == 27 && ready.want.elapsedMs == 12000)
        #expect(events.contains("set DF01 1600"))
        for property in ["DF28", "DF2A"] {
            let i = try #require(events.firstIndex { $0.hasPrefix("get \(property) ") })
            try #require(events.indices.contains(i + 1))
            #expect(events[i + 1] == "set" + events[i].dropFirst(3))
        }
        #expect(cases.contains { $0.want.state == "limited" && $0.want.properties == 6 })
        #expect(cases.contains { $0.want.state == "reverted" && ($0.want.elapsedMs ?? 0) >= 300 })
    }

    @Test func autoSaveVectors() throws {
        let cases = try vectors("pc-auto-save-v1")
        let imports = cases.filter { $0.want.state == "complete" }
        #expect(Set(imports.compactMap(\.want.clientState)) == [3, 5])
        for item in imports {
            let events = try #require(item.events)
            #expect(events.first == "D212 DF00 3")
            let i = try #require(events.firstIndex { $0.hasPrefix("1015 DF23 ") })
            try #require(events.indices.contains(i + 1))
            #expect(events[i + 1] == "1016" + events[i].dropFirst(4))
        }
        let firewall = try #require(cases.first { $0.kind == "firewall" })
        let attempts = try #require(firewall.attempts)
        #expect(firewall.want.forwarded == 0 && firewall.want.state == "refused")
        #expect(Set(attempts.map { String($0.prefix(4)) }).isSuperset(of: ["100B", "100F", "100C", "100D", "1016"]))
        let denied = cases.filter { $0.response == "200F" }.map(\.want.state)
        #expect(Set(denied) == ["gallery-raf-refused", "interrupted", "access-denied"])
    }
}

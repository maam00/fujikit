import Foundation
import Testing
@testable import FujiKit

@Suite("Loss-aware look projection")
struct LookProjectionTests {
    let look = Recipe(name: "Chrome", filmSim: .classicChrome, dynamicRange: .dr400, highlight: -0.5, shadow: 1.5)

    @Test func rawCeilingVersusSlot() throws {
        let source = LookProjection.Source.recipe(look)
        let slot = LookProjection.compile(source: source, target: .slot(model: "X100VI", firmware: "1.32"))
        #expect(slot.isLossless && slot.isStrictSafe && slot.writeAuthorization == .verified)
        #expect(slot.has("dynamic_range", .preserved))
        for dr in [DynamicRange.dr100, .dr200] {
            let raw = LookProjection.compile(source: source, target: .rawConvBase(dynamicRange: dr))
            #expect(raw.has("dynamic_range", .skipped))
            #expect(raw.unresolved.first?.targetValue == dr.rawValue)
            #expect(raw.isRepresentable && !raw.isLossless && !raw.isStrictSafe)
            #expect(raw.writeAuthorization == .offlineOnly)
            #expect(try JSONDecoder().decode(LookProjection.Result.self, from: JSONEncoder().encode(raw)) == raw)
        }
        #expect(LookProjection.compile(source: source, target: .rawConvBase(dynamicRange: .dr400)).isLossless)
    }

    @Test func rawNotesMatchPatch() throws {
        var base = try D185Profile(PTPPack.u16(29) + Data(count: 623))
        base[6] = 200
        base[7] = 1
        base[8] = Int32(FilmSimulation.provia.code)
        base[18] = 20
        let recipe = Recipe(name: "Mono", filmSim: .acros, colorChrome: .weak, dynamicRange: .dr400, color: 1)
        let result = LookProjection.compile(source: .recipe(recipe), target: .rawConv(base: base))
        let patch = try D185Patch.apply(RenderSettings(recipe: recipe), to: base)
        #expect(patch.fieldNotes.allSatisfy { note in result.decisions.contains { $0.field == note.field && $0.reason == note.reason } })
        #expect(result.has("d_range_priority", .retained))
        #expect(result.has("highlight", .forced) && result.has("shadow", .forced))
        #expect(result.has("color", .forced) && result.has("color", .skipped))
        #expect(!result.isStrictSafe)
        let wb = try D185Patch.apply(.init(whiteBalance: .mode(.auto), kelvin: 4600), to: base)
        #expect(wb.fieldNotes.first?.field == "kelvin")
        #expect(wb.profile[15] == base[15])
        let target = LookProjection.Target.rawConv(base: base)
        #expect(try JSONDecoder().decode(LookProjection.Target.self, from: JSONEncoder().encode(target)) == target)
    }

    @Test func firmwareIsIndependent() {
        let a = LookProjection.compile(source: .recipe(look), target: .slot(model: "X100VI", firmware: "1.33"))
        #expect(a.isStrictSafe && a.isLossless && a.writeAuthorization == .readOnly)
        let b = LookProjection.compile(source: .recipe(look), target: .slot(model: "X-E4", firmware: "1.32"))
        #expect(!b.isRepresentable && !b.isStrictSafe && b.writeAuthorization == .unsupported)
    }

    @Test func bodyLimits() {
        for sim in [FilmSimulation.realaAce, .nostalgicNeg] {
            var r = look
            r.filmSim = sim
            let t4 = LookProjection.compile(source: .recipe(r), target: .slot(model: "FUJIFILM X-T4", firmware: "2.12"))
            #expect(t4.has("film_sim", .unsupported) && t4.has("smooth_skin", .skipped))
            #expect(!t4.isRepresentable && t4.writeAuthorization == .verified)
        }
        var r = look
        r.whiteBalance = .autoAmbience
        let v = LookProjection.compile(source: .recipe(r), target: .slot(model: "X100V"))
        #expect(v.has("smooth_skin", .skipped))
        for key in ["highlight", "shadow", "white_balance"] { #expect(v.has(key, .unsupported)) }
    }

    @Test func retainedAndForcedSlotFields() async throws {
        let t = FaultInjectingPTPTransport()
        await t.setStored(1, 0xd191, PTPPack.u16(1))
        await t.setStored(1, 0xd193, PTPPack.u16(20))
        await t.setStored(1, 0xd194, PTPPack.i16(-10))
        let c = FujiCamera(transport: t, timing: .immediate)
        try await c.connect()
        let slot = try await c.readSlot(1)
        let r = Recipe(name: "Mono", filmSim: .acros, colorChrome: .strong, wbShiftB: 2)
        let p = LookProjection.compile(source: .recipe(r), target: .slot(model: "X100VI", existing: slot))
        #expect(p.has("d_range_priority", .forced))
        #expect(!p.isStrictSafe)
        for key in ["image_size", "image_quality", "lmo", "color_space", "mono_wc", "mono_mg", "color"] {
            #expect(p.has(key, .retained))
        }
        for key in ["color", "color_chrome", "color_chrome_fx_blue", "wb_shift_r", "wb_shift_b"] {
            #expect(p.has(key, .skipped))
        }
        #expect(!p.unresolved.contains { $0.field == "color" })
        #expect(p.unresolved.contains { $0.field == "wb_shift_b" })
        #expect(LookProjection.compile(source: .slot(slot), target: .recipe).has("d_range_priority", .dropped))
    }

    @Test func slotDecoderFallbacksAndEquivalentGrain() async throws {
        let transport = FaultInjectingPTPTransport()
        let camera = FujiCamera(transport: transport, timing: .immediate)
        try await camera.connect()
        await transport.setStored(2, FujiProp.grain, PTPPack.u16(7))
        let slot = try await camera.readSlot(2)
        #expect(LookProjection.compile(source: .slot(slot), target: .recipe).isLossless)
        await transport.setStored(2, FujiProp.highISONR, PTPPack.u16(0x1234))
        await transport.setStored(2, FujiProp.grain, nil)
        let partial = try await camera.readSlot(2)
        let result = LookProjection.compile(source: .slot(partial), target: .recipe)
        #expect(result.has("noise_reduction", .dropped))
        #expect(result.has("grain", .defaulted))
        #expect(!result.isStrictSafe)
    }

    @Test func extractedPriority() {
        let source = LookProjection.Source.extracted(.init(recipe: look, dRangePriority: "Strong"))
        #expect(LookProjection.compile(source: source, target: .slot(model: "X100VI")).has("d_range_priority", .forced))
        #expect(LookProjection.compile(source: source, target: .recipe).has("d_range_priority", .dropped))
        let raw = LookProjection.compile(source: source, target: .rawConvBase(dynamicRange: .dr400, dRangePriority: 2))
        #expect(raw.has("d_range_priority", .retained) && raw.has("highlight", .forced))
    }

    @Test func exifFallbacksAreStructured() throws {
        for code in [0x1, 0x600, 0xf00, 0xff0, 0xbeef] {
            let shot = SyntheticJPEG.Shot(note: [0x1002: .shorts([code]), 0x1001: .shorts([0x9999])])
            let jpeg = SyntheticJPEG.make(dateTimeOriginal: "2026:12:24 12:00:00", filmMode: 0x600, shot: shot)
            let info = try #require(ExifReader.read(jpeg))
            var extracted = try info.extractRecipe()
            extracted.warnings = ["Replacement text"]
            let result = LookProjection.compile(source: .extracted(extracted), target: .recipe)
            #expect(!result.isStrictSafe && result.has("grain", .defaulted))
            #expect(result.has("sharpness", .dropped))
            if code == 0xff0 { #expect(result.has("kelvin", .defaulted)) }
            else { #expect(result.has("white_balance", .dropped)) }
        }
    }

    @Test func legacyExtractionAndRounding() throws {
        let old = Data(#"{"warnings":[],"unmapped_tags":[]}"#.utf8)
        let decoded = try JSONDecoder().decode(ExtractedRecipe.self, from: old)
        #expect(decoded.fieldNotes.isEmpty)
        #expect(!LookProjection.compile(source: .extracted(decoded), target: .recipe).isRepresentable)
        let shot = SyntheticJPEG.Shot(note: [0x1002: .shorts([0xff0]), 0x1005: .shorts([5517])])
        let jpeg = SyntheticJPEG.make(dateTimeOriginal: "2026:12:24 12:00:00", filmMode: 0x600, shot: shot)
        let extracted = try #require(try ExifReader.read(jpeg)?.extractRecipe())
        #expect(LookProjection.compile(source: .extracted(extracted), target: .recipe).has("kelvin", .rounded))
    }

    @Test func livePlan() {
        let source = LookProjection.Source.recipe(look)
        let codes = Set(LiveLook.plan(for: look).map(\.propID))
        let caps = LiveCapabilities(properties: codes, operations: [])
        #expect(LookProjection.compile(source: source, target: .live(capabilities: caps)).isStrictSafe)
        #expect(!LookProjection.compile(source: source, target: .live(model: "X-T4")).isRepresentable)
        let missing = LiveCapabilities(properties: codes.subtracting([LiveProps.grain.code]), operations: [])
        #expect(LookProjection.compile(source: source, target: .live(capabilities: missing)).has("grain", .unsupported))
    }
}

private extension LookProjection.Result {
    func has(_ field: String, _ outcome: LookProjection.FieldOutcome) -> Bool {
        decisions.contains { $0.field == field && $0.outcome == outcome }
    }
}

extension LookProjectionTests {
    @Test func absentMakerNoteTagsNeverClaimPreservation() throws {
        let shot = SyntheticJPEG.Shot(note: [0x1002: .shorts([0]), 0x1047: .shorts([0]), 0x1048: .shorts([0]),
                                              0x104E: .shorts([0]), 0x1403: .shorts([100])])
        let jpeg = SyntheticJPEG.make(dateTimeOriginal: "2026:12:24 12:00:00", filmMode: 0x600, shot: shot)
        let extracted = try #require(try ExifReader.read(jpeg)?.extractRecipe())
        let result = LookProjection.compile(source: .extracted(extracted), target: .recipe)
        #expect(!result.isStrictSafe && !result.isLossless)
        for key in ["highlight", "shadow", "wb_shift_r", "wb_shift_b", "color", "sharpness", "noise_reduction", "clarity"] {
            #expect(result.has(key, .defaulted) && !result.has(key, .preserved))
            #expect(result.unresolved.contains { $0.field == key })
        }
    }

    @Test func inheritedTintIsAnActiveLossOnlyInMonochrome() {
        let old = SlotSnapshot(slot: 1, name: "Old", rawProps: [
            .init(id: FujiProp.monoWarmCool, bytes: PTPPack.i16(-10)),
            .init(id: FujiProp.monoMagentaGreen, bytes: PTPPack.i16(20)),
        ])
        let destination = LookProjection.Target.slot(model: "X100VI", existing: old)
        let mono = LookProjection.compile(source: .recipe(.init(name: "Mono", filmSim: .acros)), target: destination)
        #expect(!mono.isLossless && !mono.isStrictSafe)
        for key in ["mono_wc", "mono_mg"] {
            #expect(mono.unresolved.contains { $0.field == key && $0.outcome == .retained })
        }
        #expect(LookProjection.compile(source: .recipe(look), target: destination).isStrictSafe)
    }

    @Test func inactiveKelvinAndActiveAsShotOverride() throws {
        let r = Recipe(name: "Day", filmSim: .provia, whiteBalance: .daylight, kelvin: 4600)
        let source = LookProjection.Source.recipe(r)
        var base = try D185Profile(PTPPack.u16(29) + Data(count: 623))
        base[6] = 100
        base[11] = 1
        let caveat = LookProjection.compile(source: source, target: .rawConv(base: base))
        #expect(caveat.has("white_balance", .forced) && !caveat.isStrictSafe && !caveat.isLossless)
        #expect(caveat.unresolved.contains { $0.reason.contains("index 11") })
        let targets: [LookProjection.Target] = [.recipe, .live(), .slot(model: "X100VI"), .rawConv(base: base, layout: .full),
                                                .rawConvBase(dynamicRange: .dr100)]
        for target in targets {
            let result = LookProjection.compile(source: source, target: target)
            #expect(result.has("kelvin", .skipped))
            #expect(result.isStrictSafe && result.unresolved.isEmpty)
        }
    }

    @Test func sourceAndDestinationLossesAndCapabilityGates() {
        let source = LookProjection.Source.extracted(.init(recipe: look, dRangePriority: "Strong"))
        let old = SlotSnapshot(slot: 1, name: "Old", rawProps: [
            .init(id: FujiProp.dRangePriority, bytes: PTPPack.u16(1)),
            .init(id: FujiProp.smoothSkin, bytes: PTPPack.u16(2)),
        ])
        for model in ["X-T4", "X100V"] {
            let result = LookProjection.compile(source: source, target: .slot(model: model, existing: old))
            #expect(result.has("d_range_priority", .dropped) && result.has("d_range_priority", .forced))
            #expect(result.decisions.contains { $0.field == "smooth_skin" && $0.outcome == .retained && $0.targetValue == "Weak" })
        }
        let body = LookProjection.compile(source: .recipe(look), target: .slot(model: "X-T5", firmware: "4.32"))
        #expect(body.writeAuthorization == .readOnly && body.has("model", .unsupported))
        let empty = LiveCapabilities(properties: [], operations: [])
        #expect(LookProjection.compile(source: .recipe(look), target: .live(capabilities: empty)).isStrictSafe)
    }
}

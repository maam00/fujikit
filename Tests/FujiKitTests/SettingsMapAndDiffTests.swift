// The candidate map (SettingsMap), `fuji settings-diff` / `settings-map` (SettingsDiff) and whole-slot plans (SlotPlan).
// Synthetic files only: syntheticSettings() with known values written over its seeded payload. No real settings file,
// serial or slot name appears here.
import Foundation
import Testing
@testable import FujiKit

/// A synthetic file with every mapped byte the tests look at set to a known value, and its checksum made consistent.
private func knownSettings(k: UInt16 = 0x1234) -> [UInt8] {
    var b = syntheticSettings(k: k)
    for a in stride(from: 0xF800, through: 0x11000, by: 0x400) {
        b[a - 0x74] = 0xFE; b[a - 0x73] = 0x10          // Kelvin 4350
        b[a - 0x4B] = 2                                  // RAW+JPEG companion
        b[a - 0x0F] = 0                                  // WB Auto
        b[a + 0x32] = 2                                  // Fine+RAW
        b[a + 0x64] = 15                                 // Classic Chrome
        b[a + 0x84] = 3; b[a + 0x88] = 0                 // Zone
        b[a + 0x9E] = 0                                  // self-timer off
        b[a + 0xA2] = 1                                  // pre-AF off
        for i in 0..<3 { b[a + 0xAA + i] = 20; b[a + 0xAD + i] = 0; b[a + 0xB0 + i] = 26 }
        b[a + 0x144] = 0                                 // shutter type Mechanical
        b[a + 0x120] = 0                                 // eye detection window
        b[a + 0x250] = 7; b[a + 0x251] = 7
    }
    b[0x8D9] = 1
    b[0x702] = 0
    resum(&b, k: k)
    return b
}

/// stored = (Σ payload outside the checksum field + k) mod 2¹⁶, as syntheticSettings() does it.
private func resum(_ b: inout [UInt8], k: UInt16 = 0x1234) {
    var sum = 0
    for i in 0xA8..<b.count where !(0x108..<0x10C).contains(i) { sum += Int(b[i]) }
    let s = UInt16(truncatingIfNeeded: sum + Int(k))
    b[0x108] = UInt8(s & 0xFF)
    b[0x109] = UInt8(s >> 8)
}

/// Move the checksum by the change of the bytes it covers, the way the camera's additive sum would.
private func camera(_ before: [UInt8], _ edit: (inout [UInt8]) -> Void) -> [UInt8] {
    var after = before
    edit(&after)
    var delta = 0
    for i in 0xA8..<after.count where after[i] != before[i] && !(0x108..<0x10C).contains(i)
        && !SettingsMap.volatileSpans.contains(where: { $0.contains(i) }) {
        delta += Int(after[i]) - Int(before[i])
    }
    let s = UInt16(truncatingIfNeeded: Int(LE.u16(before, 0x108)) + delta)
    after[0x108] = UInt8(s & 0xFF)
    after[0x109] = UInt8(s >> 8)
    return after
}

@Suite("Settings-file candidate map")
struct SettingsMapTests {
    @Test("Pinned fields: unique keys, inside the record, no two on one byte")
    func integrity() {
        let fields = SettingsMap.slotFields
        #expect(Set(fields.map(\.key)).count == fields.count)
        var owner: [Int: String] = [:]
        for f in fields {
            #expect(f.rel >= -SettingsMap.recordLead && f.rel + f.length <= SettingsMap.recordTail, "\(f.key)")
            for rel in f.range {
                #expect(owner[rel] == nil, "\(f.key) and \(owner[rel] ?? "") both claim \(rel)")
                owner[rel] = f.key
            }
            #expect(!f.evidence.isEmpty && !f.confirm.isEmpty, "\(f.key)")
        }
        #expect(SettingsMap.slotField("self_timer")?.rel == 0x9E && SettingsMap.slotField("self_timer")?.status == .verifiedHW)
        #expect(SettingsMap.slotField(atRel: -0x73)?.key == "kelvin" && SettingsMap.slotField(atRel: 0x1E5 + 25)?.key == "name")
        #expect(SettingsMap.slotField(atRel: 0x145) == nil)
    }

    @Test("The look offsets are the ones the look patcher writes")
    func agreesWithLookPatcher() {
        let pairs = [("film_simulation", "film_sim"), ("dynamic_range", "dynamic_range"), ("d_range_priority", "dr_priority"), ("color", "color"),
                     ("sharpness", "sharpness"), ("highlight", "highlight"), ("shadow", "shadow"), ("color_chrome", "color_chrome"),
                     ("color_chrome_fx_blue", "cc_fx_blue"), ("grain_strength", "grain_strength"), ("grain_size", "grain_size"),
                     ("smooth_skin", "smooth_skin"), ("high_iso_nr", "nr"), ("clarity", "clarity"), ("white_balance", "white_balance"),
                     ("kelvin", "kelvin"), ("wb_shift_red_0", "wb_shift_r"), ("wb_shift_blue_0", "wb_shift_b")]
        for (ours, theirs) in pairs {
            #expect(SettingsMap.slotField(ours)?.rel == LookSlotMap.field(theirs)?.rel, "\(ours)")
        }
        // Entry 7 (Daylight) of the shift table, through the patcher's own offset math.
        #expect(LookSlotMap.field("wb_shift_r")?.offset(anchor: 0, wb: 0x0004) == SettingsMap.slotField("wb_shift_red_7")?.rel)
        #expect(SettingsMap.slotField("film_simulation")?.decode([18]) == "Reala Ace")
        #expect(SettingsMap.slotField("highlight")?.decode([5]) == "+0.5" && SettingsMap.slotField("sharpness")?.decode([6]) == "-2")
        #expect(SettingsMap.slotField("kelvin")?.decode([0xFE, 0x10]) == "4350K")
    }

    @Test("The gate's extra behaviour fields come from the map, as hypotheses")
    func gatedFields() {
        for key in SettingsMap.gatedBehaviourKeys {
            let gate = FujiSettingsFile.slotField(key), map = SettingsMap.slotField(key)
            #expect(gate != nil && gate?.rel == map?.rel && gate?.status == .hypothesis, "\(key)")
        }
        #expect(FujiSettingsFile.slotField("auto_iso1_max")?.rel == 0xAD && FujiSettingsFile.slotField("auto_iso3_min_shutter")?.rel == 0xB2)
        #expect(SettingsMap.isoDefaultCodes[20] == "125" && SettingsMap.isoDefaultCodes[0] == "12800" && SettingsMap.isoMaxCodes[1] == "6400")
        #expect(SettingsMap.minShutterCodes[26] == "AUTO" && SettingsMap.minShutterCodes[5] == nil)
        // Nothing from a floating window can be patched.
        for c in SettingsMap.floating { #expect(FujiSettingsFile.slotField(c.key) == nil, "\(c.key)") }
    }

    @Test("Record geometry: 0x84 before the anchor to 0x37C after it; the file ends with C7")
    func geometry() throws {
        let f = try FujiSettingsFile(bytes: knownSettings())
        #expect(SettingsMap.slotPosition(of: 0xF800 - 0x84, anchors: f.anchors)?.slot == 1)
        #expect(SettingsMap.slotPosition(of: 0xF800 - 0x85, anchors: f.anchors) == nil)
        let last = SettingsMap.slotPosition(of: f.bytes.count - 1, anchors: f.anchors)
        #expect(last?.slot == 7 && last?.rel == 0x37B)
        let seam = SettingsMap.slotPosition(of: 0xFC00 - 0x84, anchors: f.anchors)
        #expect(seam?.slot == 2 && seam?.rel == -0x84)
        #expect(SettingsMap.regions.last?.range.upperBound == f.bytes.count)
        for (a, b) in zip(SettingsMap.regions, SettingsMap.regions.dropFirst()) { #expect(a.range.upperBound == b.range.lowerBound) }
    }

    @Test("Floating fields: a window per field, and no candidate on a pinned byte")
    func floating() {
        let eye = SettingsMap.floatingCandidates(atRel: 0x120).map(\.key)
        #expect(eye.contains("eye_detection") && eye.contains("subject_detection_type"))
        #expect(SettingsMap.floatingCandidates(atRel: -0x4B).isEmpty)          // the RAW companion owns it
        #expect(SettingsMap.floatingCandidates(atRel: 0x9E).isEmpty && SettingsMap.floatingCandidates(atRel: 0x144).isEmpty && SettingsMap.floatingCandidates(atRel: 0x250).isEmpty)
        #expect(SettingsMap.floatingCandidates(atRel: -0x4C).contains { $0.key == "pre_af_flag" })
    }

    @Test("settings-map report: every field for seven slots, names hidden unless asked, coverage per region")
    func report() throws {
        let f = try FujiSettingsFile(bytes: knownSettings())
        let r = SettingsMap.report(for: f)
        #expect(r.rows.count == SettingsMap.slotFields.count && r.rows.allSatisfy { $0.values.count == 7 && $0.raw.count == 7 })
        #expect(r.rows.first { $0.key == "self_timer" }?.values == Array(repeating: "Off", count: 7))
        #expect(r.rows.first { $0.key == "shutter_type" }?.values == Array(repeating: "Mechanical", count: 7))
        #expect(r.rows.first { $0.key == "auto_iso2_min_shutter" }?.values.first == "AUTO")
        #expect(r.rows.first { $0.key == "name" }?.values.first == "(hidden)")
        #expect(SettingsMap.report(for: f, includeNames: true).rows.first { $0.key == "name" }?.values.last == "\"Gritty B&W\"")
        #expect(r.floating.contains { $0.key == "eye_detection" && $0.rel == 0x120 && $0.legal })
        #expect(r.floating.contains { $0.key == "pre_af_flag" && $0.rel == -0x4B && $0.taken == "image_quality_raw_mode" })
        #expect(r.floating.allSatisfy { ($0.status == "HYPOTHESIS") == ($0.legal && $0.taken == nil) })
        #expect(r.floating.contains { $0.status == "IMPLAUSIBLE" })
        #expect(r.coverage.count == SettingsMap.regions.count - 1 + 7)
        let text = r.formattedText()
        #expect(text.contains("self_timer") && text.contains("shutter_type") && text.contains("VERIFIED-HW") && !text.contains("Gritty") && !text.contains("SYNTHETICSERIAL"))
        #expect(try JSONDecoder().decode(SettingsMap.Report.self, from: JSONEncoder().encode(r)) == r)
    }
}

@Suite("settings-diff (offline)")
struct SettingsDiffTests {
    private func diff(_ before: [UInt8], _ after: [UInt8], names: Bool = false) throws -> SettingsDiff {
        try SettingsDiff.compare(before: FujiSettingsFile(bytes: before), after: FujiSettingsFile(bytes: after), includeNames: names)
    }

    @Test("One menu edit: the two self-timer bytes are singled out from bookkeeping, volatile bytes and the checksum")
    func oneSetting() throws {
        let before = knownSettings()
        let after = camera(before) { b in
            b[0xF800 + 0x9E] = 1
            b[0xFC00 + 0x9E] = 2
            b[0x8D9] = 0                      // a labelled global
            b[0xEC] ^= 0x3E                   // bookkeeping
            b[0xF724] ^= 0x55; b[0xF6BC] ^= 1 // volatile
        }
        let d = try diff(before, after)
        #expect(d.slots.count == 2 && d.global.count == 1 && d.bookkeeping.count == 1 && d.volatile.count == 2 && d.realChanges == 3)
        #expect(d.slots.map(\.slot) == [1, 2] && d.slots.allSatisfy { $0.rel == 0x9E && $0.key == "self_timer" && $0.status == "VERIFIED-HW" })
        #expect(d.slots[0].oldMeaning == "Off" && d.slots[0].newMeaning == "2s" && d.slots[1].newMeaning == "10s")
        #expect(d.slots[0].offset == 0xF89E && d.slots[0].old == "00" && d.slots[0].new == "01")
        #expect(d.global[0].key == "custom_slot_index" && d.global[0].oldMeaning == "C2" && d.global[0].newMeaning == "C1")
        #expect(d.bookkeeping[0].offset == 0xEC && d.bookkeeping[0].length == 4)
        #expect(Set(d.volatile.compactMap(\.key)) == ["clock", "state_f720"])
        // Six edited bytes plus one or two bytes of the checksum's low half.
        #expect(d.checksum.changed && d.checksum.additive && (7...8).contains(d.bytesChanged) && d.headerBytesChanged == 0)
        let text = d.formattedText()
        #expect(text.contains("C1 +0x09E") && text.contains("self_timer: Off → 2s") && text.contains("C2 +0x09E"))
        #expect(text.contains("the additive model explains every change"))
        #expect(try JSONDecoder().decode(SettingsDiff.self, from: JSONEncoder().encode(d)) == d)
    }

    @Test("Identical files, and files that differ only in volatile bytes: no setting changed")
    func nothing() throws {
        let before = knownSettings()
        #expect(try diff(before, before).bytesChanged == 0)
        var after = before
        after[0xF71E] &+= 1
        after[0xF6BD] ^= 0x10
        let d = try diff(before, after)
        #expect(d.realChanges == 0 && d.volatile.count == 2 && !d.checksum.changed && d.checksum.coveredDelta == 0)
        #expect(d.volatile.first { $0.key == "frame_counter" }?.newMeaning != nil)
        #expect(d.formattedText().contains("No setting changed"))
    }

    @Test("An unmapped byte in a floating window lists the X-T5 fields that could sit there; elsewhere it is just unmapped")
    func unmapped() throws {
        let before = knownSettings()
        let after = camera(before) { b in
            b[0x10000 + 0x120] = 1
            b[0x10000 + 0x250] = 9; b[0x10000 + 0x251] = 9
        }
        let d = try diff(before, after)
        #expect(d.slots.count == 2)
        let window = try #require(d.slots.first { $0.rel == 0x120 })
        #expect(window.slot == 3 && window.key == nil && window.label == nil)
        #expect(window.hints.contains { $0.contains("Eye detection submode") && $0.contains("shift +0x1A") && $0.contains("Right") })
        // Two adjacent unmapped bytes are one run.
        let run = try #require(d.slots.first { $0.rel == 0x250 })
        #expect(run.length == 2 && run.old == "07 07" && run.new == "09 09" && run.hints.isEmpty)
        #expect(d.formattedText().contains("unmapped"))
    }

    @Test("A two-byte field is one change, decoded; a value outside its table says so")
    func fields() throws {
        let before = knownSettings()
        let after = camera(before) { b in
            b[0x10800 - 0x74] = 0x50; b[0x10800 - 0x73] = 0x14     // 5200 K
            b[0x10800 + 0x64] = 99
            b[0x10800 + 0xAD] = 1
        }
        let d = try diff(before, after)
        #expect(d.slots.map(\.key) == ["kelvin", "film_simulation", "auto_iso1_max"])
        #expect(d.slots[0].length == 2 && d.slots[0].rel == -0x74 && d.slots[0].oldMeaning == "4350K" && d.slots[0].newMeaning == "5200K")
        #expect(d.slots[1].newMeaning == nil && d.slots[1].hints.contains { $0.contains("no name") })
        #expect(d.slots[2].oldMeaning == "12800" && d.slots[2].newMeaning == "6400" && d.slots[2].status == "VERIFIED-HW")
    }

    @Test("Slot names stay out of the output unless asked; the header's identity string always does")
    func privacy() throws {
        let f = try FujiSettingsFile(bytes: knownSettings())
        let renamed = try f.patched([.name(slot: 7, "LAB NAME")]).file.bytes
        let hidden = try diff(f.bytes, renamed)
        #expect(hidden.slots.count == 1 && hidden.slots[0].key == "name" && hidden.slots[0].old == "(hidden)" && hidden.slots[0].newMeaning == nil)
        #expect(!hidden.formattedText().contains("LAB NAME") && !hidden.formattedText().contains("Gritty"))
        let shown = try diff(f.bytes, renamed, names: true)
        #expect(shown.slots[0].newMeaning == "\"LAB NAME\"" && shown.slots[0].oldMeaning == "\"Gritty B&W\"")

        var other = f.bytes
        other.replaceSubrange(0x34..<0x48, with: Array("OTHERBODYSERIAL00000".utf8))
        let d = try diff(f.bytes, other)
        #expect(d.identityDiffers && d.headerBytesChanged > 0 && d.realChanges == 0)
        let json = String(decoding: try JSONEncoder().encode(d), as: UTF8.self)
        #expect(!json.contains("SERIAL") && !d.formattedText().contains("SERIAL"))
    }

    @Test("A changed byte the checksum did not follow is reported as outside the additive model")
    func notAdditive() throws {
        let before = knownSettings()
        var after = camera(before) { $0[0xF800 + 0x9E] = 1 }
        after[0x108] &+= 1
        let d = try diff(before, after)
        #expect(!d.checksum.additive && d.formattedText().contains("NOT what the additive model predicts"))
        #expect(!d.checksum.highHalfChanged)
        after[0x10A] = 1
        #expect(try diff(before, after).checksum.highHalfChanged && diff(before, after).formattedText().contains("high half"))
        var silent = before
        silent[0xF800 + 0x9E] = 2
        let s = try diff(before, silent)
        #expect(!s.checksum.changed && !s.checksum.additive && s.formattedText().contains("not a camera-made pair"))
    }

    @Test("A current-settings byte is tied to the slot field it lines up with, as a hypothesis")
    func liveMirror() throws {
        #expect(SettingsMap.mirroredRel(ofLive: 0x702) == 0x9E && SettingsMap.liveOffset(ofRel: 0xAA) == 0x71B)
        #expect(SettingsMap.mirroredRel(ofLive: 0x6E8) == nil && SettingsMap.liveOffset(ofRel: 0x145) == nil)
        let before = knownSettings()
        let d = try diff(before, camera(before) { $0[0x702] = 1 })
        #expect(d.slots.isEmpty && d.global.count == 1)
        #expect(d.global[0].label == "current-settings block")
        #expect(d.global[0].hints.first?.contains("+0x09E") == true && d.global[0].hints.first?.contains("Off → 2s") == true)
        #expect(d.global[0].hints.first?.contains("HYPOTHESIS") == true)
    }
}

@Suite("Whole-slot plan (offline)")
struct SlotPlanTests {
    private static let look = Recipe(
        name: "Plan look", filmSim: .classicChrome, grain: .weakSmall, colorChrome: .weak, whiteBalance: .daylight,
        wbShiftR: 2, wbShiftB: -3, dynamicRange: .dr200, highlight: -1, shadow: 1, color: 1, sharpness: -1, noiseReduction: -4)

    @Test("A look and behaviour fields land in one file: only planned bytes and the checksum move, K survives")
    func apply() throws {
        let f = try FujiSettingsFile(bytes: knownSettings())
        let plan = SlotPlan(slots: [
            .init(slot: 1, look: Self.look, behaviour: ["self_timer": "2s", "af_mode": "single point", "auto_iso1_max": "6400",
                                                         "auto_iso1_min_shutter": "1/125", "image_quality": "Normal+RAW"]),
            .init(slot: 4, behaviour: ["pre_af": "On"]),
        ])
        let r = try f.applyingSlotPlan(plan, allowHypothesis: true)
        #expect(r.file.name(slot: 1) == "Plan look" && r.file.look(slot: 1).dynamicRange == 200)
        #expect(r.file.value("self_timer", slot: 1)?.raw == 1 && r.file.value("af_mode", slot: 1)?.raw == 2)
        #expect(r.file.value("auto_iso1_max", slot: 1)?.raw == 1 && r.file.value("auto_iso1_min_shutter", slot: 1)?.raw == 10)
        #expect(r.file.value("image_quality", slot: 1)?.name == "Normal+RAW" && r.file.value("pre_af", slot: 4)?.raw == 0)
        #expect(r.file.checksumConstant == f.checksumConstant)
        let changed = f.bytes.indices.filter { f.bytes[$0] != r.file.bytes[$0] }
        #expect(changed.allSatisfy { r.allowed.contains($0) || $0 == 0x108 || $0 == 0x109 })
        #expect(FujiSettingsFile.roundTripProblems(original: f, written: r.file.data, result: r).isEmpty)
        #expect(r.lines.filter { $0.hasPrefix("checksum") }.count == 1)
        // The diff tool reads the plan back by name, and the additive model explains it.
        let d = try SettingsDiff.compare(before: f, after: r.file)
        #expect(d.global.isEmpty && d.checksum.additive)
        #expect(Set(d.slots.filter { $0.slot == 4 }.compactMap(\.key)) == ["pre_af"])
        #expect(d.slots.contains { $0.slot == 1 && $0.key == "self_timer" && $0.newMeaning == "2s" })
    }

    @Test("The gates hold: verified fields need no flag, hypothesis fields need the flag, unlocated and unknown keys are refused")
    func gates() throws {
        let f = try FujiSettingsFile(bytes: knownSettings())
        func refusal(_ plan: SlotPlan, allowHypothesis: Bool = true) -> String {
            do {
                _ = try f.applyingSlotPlan(plan, allowHypothesis: allowHypothesis)
                return ""
            } catch { return "\(error)" }
        }
        // Hardware-verified fields apply cleanly without allowHypothesis.
        let verifiedPlan = SlotPlan(slots: [
            .init(slot: 1, behaviour: [
                "self_timer": "Off", "shutter_type": "Electronic", "color_space": "sRGB",
                "touch_screen_mode": "AF", "is_mode": "Shooting only", "af_mf": "Off",
                "face_eye_detection": "Off", "subject_detection": "On", "long_exposure_nr": "Off",
                "heif": "HEIF", "dof_scale": "Film format", "wrap_focus_point": "Disable",
                "mf_assist": "Split", "interlock_mf_assist": "On", "conversion_lens": "Wide",
                "nd_filter": "On", "operation_sound": "Off", "flicker_reduction": "All frames",
                "release_priority_afs": "Release", "afc_custom": "Set 4",
            ]),
        ])
        let applied = try f.applyingSlotPlan(verifiedPlan, allowHypothesis: false)
        #expect(applied.file.value("shutter_type", slot: 1)?.raw == 1)
        #expect(applied.file.value("color_space", slot: 1)?.raw == 0)
        #expect(applied.file.value("touch_screen_mode", slot: 1)?.raw == 3)
        #expect(applied.file.value("subject_detection", slot: 1)?.raw == 0)
        #expect(applied.file.value("heif", slot: 1)?.raw == 1)
        #expect(applied.file.value("dof_scale", slot: 1)?.raw == 1)
        #expect(applied.file.value("conversion_lens", slot: 1)?.raw == 1)
        // Remaining hypothesis field still requires allowHypothesis.
        #expect(refusal(SlotPlan(slots: [.init(slot: 1, behaviour: ["release_priority_afc": "Focus"])]), allowHypothesis: false).contains("hypothesis"))
        #expect(refusal(SlotPlan(slots: [.init(slot: 1, behaviour: ["eye_detection": "Auto"])])).contains("not located"))
        #expect(refusal(SlotPlan(slots: [.init(slot: 1, behaviour: ["film_simulation": "Velvia"])])).contains("belongs in \"look\""))
        #expect(refusal(SlotPlan(slots: [.init(slot: 1, behaviour: ["iso": "400"])])).contains("unknown behaviour key"))
        #expect(refusal(SlotPlan(slots: [.init(slot: 2, behaviour: ["self_timer": "5s"])])).contains("isn't one of"))
        #expect(refusal(SlotPlan(slots: [.init(slot: 2), .init(slot: 2)])).contains("twice"))
        #expect(refusal(SlotPlan(slots: [.init(slot: 8, behaviour: ["self_timer": "2s"])])).contains("not 1…7"))
        #expect(refusal(SlotPlan(slots: [.init(slot: 3)])).contains("sets nothing"))
        // A look value never seen on a real file still needs allowInferred.
        var inferred = Self.look
        inferred.noiseReduction = 2
        #expect(throws: SettingsFileError.self) { try f.applyingSlotPlan(SlotPlan(slots: [.init(slot: 1, look: inferred)]), allowHypothesis: true) }
        #expect(throws: Never.self) {
            try f.applyingSlotPlan(SlotPlan(slots: [.init(slot: 1, look: inferred)]), allowInferred: true)
        }
    }

    @Test("Image quality may move inside the RAW+JPEG pair, never across RAW families (the companion byte is unconfirmed)")
    func imageQualityFamily() throws {
        let f = try FujiSettingsFile(bytes: knownSettings())
        #expect(try f.patched([.field(slot: 1, key: "image_quality", value: "Normal+RAW")]).file.value("image_quality", slot: 1)?.raw == 3)
        for value in ["Fine", "Normal", "RAW", "raw=9"] {
            #expect(throws: SettingsFileError.self, "\(value)") {
                try f.patched([.field(slot: 1, key: "image_quality", value: value)], allowHypothesis: true)
            }
        }
        // Writing the value the slot already holds is not a change of family.
        #expect(try f.patched([.field(slot: 1, key: "image_quality", value: "Fine+RAW")]).file.bytes == f.bytes)
    }

    @Test("Plan JSON: schema checked, both spellings of behaviour read, a plan round-trips")
    func json() throws {
        let text = """
            {"schema": "fujikit.slot-plan.v1",
             "slots": [{"slot": 2, "behavior": {"self_timer": "10s"}},
                       {"slot": 3, "behaviour": {"auto_iso2_default": "400"}}]}
            """
        let plan = try JSONDecoder().decode(SlotPlan.self, from: Data(text.utf8))
        #expect(plan.slots[0].behaviour == ["self_timer": "10s"] && plan.slots[1].behaviour["auto_iso2_default"] == "400")
        let f = try FujiSettingsFile(bytes: knownSettings())
        let r = try f.applyingSlotPlan(plan, allowHypothesis: true)
        #expect(r.file.value("self_timer", slot: 2)?.raw == 2 && r.file.value("auto_iso2_default", slot: 3)?.raw == 15)
        var withLook = SlotPlan(slots: [.init(slot: 1, look: Self.look, behaviour: ["self_timer": "2s"])])
        #expect(try JSONDecoder().decode(SlotPlan.self, from: JSONEncoder().encode(withLook)) == withLook)
        withLook.schema = "something-else"
        #expect(throws: SettingsFileError.self) { try f.applyingSlotPlan(withLook, allowHypothesis: true) }
    }
}

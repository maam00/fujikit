// The confirmation session for the settings-file map (docs/SETTINGS-FILE-MAP.md §9), as data. In each round the owner
// changes a DIFFERENT menu item on each of the seven custom slots through EDIT/SAVE CUSTOM SETTING, so every change
// lands in its own slot record, and one download labels seven fields. A round may carry one camera-wide change as well:
// it lands outside the slot records, where it cannot be mistaken for a slot's item.
//
// Offline only. `fuji settings-session` prints the script; `fuji settings-session --round N before.dat after.dat`
// reads the round's two downloads and says, step by step, whether the expected byte moved and what moved instead.
// Menu names and options are those of the X100VI owner's manual (`CITED`, menu list and shooting-menu pages).
import Foundation

public enum SettingsSession {
    /// A byte expected to move: `to` nil when only "it changes" can be predicted.
    public struct Expect: Codable, Sendable, Equatable {
        public var rel: Int
        public var to: Int?
    }

    public struct Step: Codable, Sendable, Equatable {
        /// 1…7, or 0 for the round's camera-wide change (made in the normal menu or on the body).
        public var slot: Int
        public var menu: String
        public var item: String
        public var set: String
        public var expect: [Expect]
        /// What it means when a different byte moves.
        public var otherwise: String
        /// A prerequisite or a side effect to expect.
        public var note: String?

        public var expectText: String {
            guard slot > 0 else { return "a byte outside the slot records" }
            guard !expect.isEmpty else { return "no candidate: the slot byte that moves is this item" }
            return expect.map { SettingsDiff.relText($0.rel) + ($0.to.map { " → \($0)" } ?? " changes") }.joined(separator: ", ")
        }
    }

    public struct Round: Codable, Sendable, Equatable {
        public var number: Int
        public var title: String
        public var steps: [Step]
    }

    private static func s(_ slot: Int, _ menu: String, _ item: String, _ set: String, _ expect: [(Int, Int?)] = [], _ otherwise: String,
                          note: String? = nil) -> Step {
        Step(slot: slot, menu: menu, item: item, set: set, expect: expect.map { Expect(rel: $0.0, to: $0.1) }, otherwise: otherwise, note: note)
    }

    private static let af = "AF/MF SETTING", shoot = "SHOOTING SETTING", iq = "IMAGE QUALITY SETTING", flash = "FLASH SETTING"
    private static let home = "its home is the one slot byte that moves"
    private static let wide = "a slot byte moves: it is stored per slot on this body, unlike on the X-T5"

    public static let rounds: [Round] = [
        Round(number: 1, title: "Focus area and detection", steps: [
            s(1, af, "AF MODE", "SINGLE POINT", [(0x84, 2)],
              "focus area mode is not at +0x84: the X-T5 shift +0x18 fails here and the byte that moved is the mode"),
            s(2, af, "AF MODE", "WIDE/TRACKING", [(0x84, 0), (-0x4A, 0)],
              "only +0x84 moves: -0x4A is not the mode's companion, read it as the AF point display flag"),
            s(3, af, "AF MODE", "ALL", [(0x84, 0), (0x88, 1)], "+0x88 stays 0: the ALL flag is the second byte that moved"),
            s(4, af, "FACE/EYE DETECTION SETTING", "OFF", [(0x11D, 0)],
              "+0x124 or a preamble flag (-0x4D) moves instead: that byte is the face/eye switch and +0x11D is something else"),
            s(5, af, "SUBJECT DETECTION SETTING", "SUBJECT DETECTION ON, BIRD", [(0x11D, 0), (0x124, 0)],
              "the selectors do not both go to 0: the X-T5 truth table does not hold on this body",
              note: "a third byte should move to 1 (BIRD is the second type): that byte is the subject type"),
            s(6, af, "FACE/EYE DETECTION SETTING", "FACE DETECTION ON, RIGHT EYE PRIORITY", [(0x121, nil)],
              "another byte of +0x11E…+0x123 moves: that one is the eye setting, and +0x121 is the subject type"),
            s(7, af, "AF-C CUSTOM SETTINGS", "SET 4", [(0x127, 3)], "this would overturn the AF-C table reading: stop and look at the diff"),
            s(0, "on the body", "focus mode selector", "from S to C", [],
              "0x6E8 moves: it is the selector's position. Nothing moves: a control position is not kept in the file"),
        ]),
        Round(number: 2, title: "Focus behaviour", steps: [
            s(1, af, "NUMBER OF FOCUS POINTS", "425 POINTS", [(0x126, 1)], "another byte of +0x11E…+0x127 moves: that is the item",
              note: "C1 is SINGLE POINT since round 1, which this item needs"),
            s(2, af, "RELEASE/FOCUS PRIORITY, AF-S PRIORITY SELECTION", "the value it does not show now", [(0x141, nil)],
              "+0xA3 moves: the photographs misled and the X-T5 place stands. -0x3A or -0x52 moves: that byte is AF-S priority"),
            s(3, af, "RELEASE/FOCUS PRIORITY, AF-C PRIORITY SELECTION", "FOCUS", [(0xA4, 1)],
              "another byte moves: AF-C priority sits away from the X-T5 place, like AF-S priority"),
            s(4, af, "AF+MF", "ON", [(-0x40, 1)],
              "another preamble byte goes to 1 (-0x41, -0x3F): its distance from -0x41 is the shift of the whole X-T5 flag run"),
            s(5, af, "INSTANT AF SETTING", "AF-C", [(0x141, 1)], "+0x143 moves: instant AF is there and +0x141 is AF-S priority (see C2)"),
            s(6, af, "AF POINT DISPLAY", "ON", [(0x125, 1), (-0x4A, 0)],
              "only one of the two moves: that one is AF point display. -0x4A still: it belongs to the focus area mode alone"),
            s(7, af, "PRE-AF", "ON", [(0xA2, 0)], "another body byte moves: the +0x18 shift fails at +0xA2 as it did at +0xA3",
              note: "a preamble flag may go to 1 as well (-0x4C first)"),
            s(0, "DRIVE button", "drive mode", "CH HIGH SPEED BURST", [], "one byte of the current-settings block moves: the drive mode (0x700 on the X-T5)"),
        ]),
        Round(number: 3, title: "Shutter, metering, ND filter, AUTO ISO", steps: [
            s(1, shoot, "SHUTTER TYPE", "MECHANICAL SHUTTER", [(0x145, 0)],
              "+0x144 goes to 0 instead: shutter type is +0x144 with codes of this body, and 3 was MECHANICAL + ELECTRONIC"),
            s(2, shoot, "SHUTTER TYPE", "ELECTRONIC SHUTTER", [(0x145, 1)], "+0x144 moves: its new value is the ELECTRONIC code"),
            s(3, shoot, "PHOTOMETRY", "SPOT", [], home + " (the same byte as C4, another value)"),
            s(4, shoot, "PHOTOMETRY", "CENTER WEIGHTED", [], home + "; with C3 this gives three of the four codes"),
            s(5, shoot, "ND FILTER", "ON", [], "no slot byte moves and one outside does: the ND filter is camera-wide"),
            s(6, shoot, "ISO AUTO SETTING", "AUTO2 as the setting in use", [(0xA9, 1)],
              "+0xA8 moves: that byte selects the preset, note its numbering. Neither: the choice is camera-wide"),
            s(7, shoot, "ISO AUTO SETTING, AUTO3", "DEFAULT SENSITIVITY 400, MAX. SENSITIVITY 1600, MIN. SHUTTER SPEED 1/250",
              [(0xAC, 15), (0xAF, 3), (0xB2, 7)],
              "another of the nine bytes: the order is not default ×3, maximum ×3, minimum ×3. Another value: this body's ladder differs"),
            s(0, iq, "COLOR SPACE", "Adobe RGB", [], wide),
        ]),
        Round(number: 4, title: "Flicker, bracketing, flash", steps: [
            s(1, shoot, "FLICKER REDUCTION", "ALL FRAMES", [(0x104, nil)], "another byte moves: flicker reduction is not at the X-T5 place",
              note: "with C2: the slot where nothing moves already held that option, whose code is the value both started with"),
            s(2, shoot, "FLICKER REDUCTION", "FIRST FRAME", [(0x104, nil)], "as C1"),
            s(3, shoot, "AE BKT SETTING, FRAMES/STEP SETTING", "FRAMES and STEP each to its last option", [], "two bytes move: frames and step"),
            s(4, shoot, "FILM SIMULATION BKT", "the first film to Velvia/VIVID", [(0x35, 4)],
              "another byte takes 4: the bracket films are there and +0x35…+0x37 are something else"),
            s(5, flash, "FLASH FUNCTION SETTING", "flash control mode M", [], home),
            s(6, flash, "RED EYE REMOVAL", "the value it does not show now", [], home),
            s(7, shoot, "SELF-TIMER LAMP", "OFF", [(0xA1, 0)], "another byte moves: the lamp is not at the X-T5 place although the self-timer beside it is"),
            s(0, af, "AF ILLUMINATOR", "OFF", [], wide),
        ]),
        Round(number: 5, title: "RAW, HEIF, image size", steps: [
            s(1, iq, "IMAGE QUALITY", "FINE", [(0x32, 0), (-0x4B, 0)],
              "-0x4B stays 2: the RAW companion is the second byte that moved; the patcher keeps refusing family changes until it is known"),
            s(2, iq, "IMAGE QUALITY", "RAW", [(0x32, 4), (-0x4B, 1)], "as C1",
              note: "the look sliders of this slot may be zeroed (helios saw it on the X-T5); the closing restore brings them back"),
            s(3, iq, "RAW RECORDING", "UNCOMPRESSED", [(0x101, 0)], "+0xFF moves instead: this block sits at the name's shift +0x16"),
            s(4, iq, "SELECT JPEG/HEIF", "HEIF", [(0x103, 1)], "+0x101 goes to 1 instead: the block sits at shift +0x16 and +0x101 is JPEG/HEIF",
              note: "HEIF disables CLARITY: +0x2E may move too"),
            s(5, iq, "IMAGE SIZE", "M 16:9", [(0x2F, 1), (0x31, 2)], "another pair of bytes: size and aspect are not at the X-T5 place"),
            s(6, iq, "IMAGE SIZE", "L 4:3", [(0x31, nil)], "the new value of +0x31 is the 4:3 code"),
            s(7, iq, "IMAGE SIZE", "S 5:4", [(0x2F, 2), (0x31, nil)], "the new value of +0x31 is the 5:4 code"),
            s(0, shoot, "IS MODE", "SHOOTING ONLY", [], wide),
        ]),
        Round(number: 6, title: "Exposure helpers and lens", steps: [
            s(1, iq, "LONG EXPOSURE NR", "the value it does not show now", [(-0x47, nil)],
              "-0x48 moves: long exposure NR is at the X-T5 offset and the flag run did not shift by one"),
            s(2, iq, "D RANGE PRIORITY", "STRONG", [(0x76, 2), (-0x46, 1)], "another preamble byte goes to 1: that byte is the flag"),
            s(3, shoot, "CONVERSION LENS", "WIDE", [], home + "; none: camera-wide"),
            s(4, shoot, "DIGITAL TELE-CONV.", "50mm", [], home + "; none: camera-wide"),
            s(5, af, "DEPTH-OF-FIELD SCALE", "the value it does not show now", [(0x143, nil)],
              "+0x146, +0x147 or a preamble byte moves: that one is the scale (the X-T5 pairs a body byte with a flag)"),
            s(6, af, "INTERLOCK SPOT AE & FOCUS AREA", "OFF", [(0xB7, 0)], "another byte moves: it is not at the X-T5 place"),
            s(7, shoot, "SAVE SELF-TIMER SETTING", "ON", [(0xA0, nil)], "another byte moves: it is not at the X-T5 place"),
            s(0, af, "MF ASSIST", "another option", [], wide),
        ]),
        Round(number: 7, title: "The rest of the shooting menus", steps: [
            s(1, shoot, "SPORTS FINDER MODE", "ON", [(0x9C, nil)], "another byte moves: it is not at the X-T5 place",
              note: "IMAGE SIZE is fixed at M in this mode: +0x2F may move too"),
            s(2, shoot, "INTERVAL PRIORITY MODE", "the value it does not show now", [(0x100, nil)], "another byte moves: it is not at the X-T5 place"),
            s(3, shoot, "FLICKERLESS S.S. SETTING", "ON", [], home),
            s(4, af, "AF RANGE LIMITER", "PRESET1", [], home),
            s(5, af, "CORRECTED AF FRAME", "ON", [], home),
            s(6, af, "STORE AF MODE BY ORIENTATION", "ON", [], home),
            s(7, af, "INTERLOCK MF ASSIST & FOCUS RING", "the value it does not show now", [], home),
            s(0, af, "TOUCH SCREEN MODE", "OFF", [], wide),
        ]),
        Round(number: 8, title: "Optional: items the goal can live without", steps: [
            s(1, shoot, "INTERVAL TIMER SHOOTING EXPOSURE SMOOTHING", "the value it does not show now", [], home),
            s(2, iq, "MONOCHROMATIC COLOR", "WARM +2", [(0x72, 20)], "+0x70 or +0x71 moves: the warm-cool byte is that one",
              note: "needs a slot whose film simulation is ACROS or MONOCHROME; use whichever slot has one"),
            s(3, shoot, "FOCUS BKT SETTING", "MANUAL with another FRAMES value", [], home),
            s(4, shoot, "PRE-SHOT", "ON", [(0x9D, nil)], "another byte moves: it is not at the X-T5 place",
              note: "offered only with ELECTRONIC SHUTTER and CH burst; skip it when greyed out"),
            s(5, af, "ZONE CUSTOM SETTING", "another size for ZONE CUSTOM 1", [], "the bytes that move hold the zone's width and height"),
            s(6, af, "AF MODE ALL SETTING", "one mode fewer for AF-S", [], home),
            s(7, flash, "TTL-LOCK MODE", "the value it does not show now", [], home),
            s(0, "SET UP, USER SETTING", "TIME DIFFERENCE", "LOCAL", [], "the byte that moves is home/local; the local zone is next to it"),
        ]),
    ]

    /// Minutes for one round: eight changes of about 50 seconds, then the cable, a download and the diff.
    public static let minutesPerRound = 9
    /// Rounds 1-7; round 8 is optional.
    public static let coreRounds = 7
    /// The first download, and the restore of it that undoes the whole session.
    public static let overheadMinutes = 7

    public static let preamble = [
        "Before round 1: IMAGE QUALITY SETTING, SELECT CUSTOM SETTING = NOTHING SELECTED, so a change made in the normal menu cannot",
        "land in a slot. Note whether AUTO UPDATE CUSTOM SETTING is ENABLE or DISABLE. Then download: fuji settings-get base.dat",
        "Each slot step: IMAGE QUALITY SETTING, EDIT/SAVE CUSTOM SETTING, the slot, EDIT/CHECK, the item, the value, MENU/OK. With AUTO",
        "UPDATE on DISABLE a red dot marks the edit: save it with Q, or SAVE THE CHANGES when leaving the slot.",
        "The step for slot 0 is made in the normal menu or on the body, not in EDIT/CHECK.",
        "After each round: fuji settings-get rN.dat, then fuji settings-session --round N <previous.dat> rN.dat",
        "After the last round: restore base.dat (fuji settings-put) to undo every change of the session in one step.",
    ]

    public static func formattedText(round: Int? = nil) -> String {
        var lines: [String] = []
        if round == nil {
            lines.append("The confirmation session: \(coreRounds) rounds of about \(minutesPerRound) minutes, plus \(overheadMinutes) for the first download "
                + "and the closing restore: about \(coreRounds * minutesPerRound + overheadMinutes) minutes. Rounds 1-3 alone: about \(3 * minutesPerRound + overheadMinutes). Round 8 is optional.")
            lines += preamble.map { "  " + $0 }
        }
        for r in rounds where round == nil || r.number == round {
            lines += ["", "Round \(r.number): \(r.title)"]
            for step in r.steps {
                lines.append("  \(step.slot == 0 ? "camera-wide" : "C\(step.slot)")  \(step.menu) > \(step.item) = \(step.set)")
                lines.append("      expect: \(step.expectText)")
                lines.append("      otherwise: \(step.otherwise)")
                if let note = step.note { lines.append("      note: \(note)") }
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: Checking a round's download

    public struct CheckResult: Sendable, Equatable {
        public var lines: [String]
        /// No step saw a different byte move than the one it expected.
        public var asExpected: Bool
    }

    /// Reads the diff of the two downloads around round `number` against the round's expectations.
    public static func check(round number: Int, diff: SettingsDiff) -> CheckResult {
        guard let round = rounds.first(where: { $0.number == number }) else { return CheckResult(lines: ["no round \(number)"], asExpected: false) }
        var lines = ["Round \(round.number): \(round.title)"]
        var ok = true
        /// The new value of the byte at `rel` in a slot, when it changed.
        func moved(_ slot: Int, _ rel: Int) -> Int? {
            for e in diff.slots where e.slot == slot {
                guard let start = e.rel, (start..<start + e.length).contains(rel) else { continue }
                let old = e.old.split(separator: " "), new = e.new.split(separator: " ")
                guard old.count == e.length, new.count == e.length, old[rel - start] != new[rel - start] else { continue }
                return Int(new[rel - start], radix: 16)
            }
            return nil
        }
        func describe(_ e: SettingsDiff.Entry) -> String {
            var text = (e.rel.map(SettingsDiff.relText) ?? String(format: "0x%05X", e.offset)) + " \(e.old) → \(e.new)"
            if let key = e.key { text += " (\(key))" } else if let label = e.label { text += " (\(label))" }
            return text
        }
        for step in round.steps {
            let head = "  \(step.slot == 0 ? "camera-wide" : "C\(step.slot)")  \(step.item) = \(step.set): "
            guard step.slot > 0 else {
                lines.append(head + (diff.global.isEmpty ? "nothing moved outside the slot records" : "moved outside the slot records: "
                    + diff.global.map(describe).joined(separator: "; ")))
                lines.append("      " + step.otherwise)
                continue
            }
            let entries = diff.slots.filter { $0.slot == step.slot }
            let expected = Set(step.expect.map(\.rel))
            let others = entries.filter { e in !expected.contains { rel in e.rel.map { ($0..<$0 + e.length).contains(rel) } == true } }
            let met = step.expect.filter { x in moved(step.slot, x.rel).map { x.to == nil || $0 == x.to } == true }
            let wrongValue = step.expect.filter { x in moved(step.slot, x.rel).map { x.to != nil && $0 != x.to } == true }
            if entries.isEmpty {
                lines.append(head + "nothing moved in the slot record: the change was not saved, the slot already held this value, or the item is camera-wide")
                if !step.expect.isEmpty { ok = false }
            } else if step.expect.isEmpty {
                lines.append(head + "moved: " + entries.map(describe).joined(separator: "; ") + ". " + step.otherwise)
            } else if met.count == step.expect.count {
                lines.append(head + "as expected (\(step.expectText))" + (others.isEmpty ? "" : "; also moved: " + others.map(describe).joined(separator: "; ")))
            } else {
                ok = false
                var text = head + "NOT as expected (\(step.expectText)). Moved: " + entries.map(describe).joined(separator: "; ")
                if !wrongValue.isEmpty { text += ". Right byte, another value at " + wrongValue.map { SettingsDiff.relText($0.rel) }.joined(separator: ", ") }
                lines.append(text)
                lines.append("      " + step.otherwise)
            }
        }
        let stepSlots = Set(round.steps.map(\.slot))
        let stray = diff.slots.filter { !stepSlots.contains($0.slot ?? 0) }
        if !stray.isEmpty { lines.append("  Not part of this round: " + stray.map { "C\($0.slot ?? 0) " + describe($0) }.joined(separator: "; ")) }
        return CheckResult(lines: lines, asExpected: ok)
    }
}

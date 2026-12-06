// The X100VI settings-file CANDIDATE map (docs/SETTINGS-FILE-MAP.md): one table of everything a byte of the file is
// known or suspected to mean, with how sure we are. `fuji settings-diff` and `fuji settings-map` label bytes from it.
// Offline data only: nothing here talks to a camera, and nothing here authorizes a write (the patch gate is
// FujiSettingsFile.slotFields + allowHypothesis).
//
// Where the entries come from:
//   - The look fields and the name: our own correlation against USB read-back (docs/FUJIFILM-PROTOCOL.md §4.3).
//   - Everything else per slot: the X-T5 map of the helios project (MIT, KyleOndy/dotfiles, nix/pkgs/helios,
//     FUJI_BLOB_FORMAT.md; THIRD_PARTY_NOTICES.md). Facts ported, no code. An X-T5 offset reaches the X100VI by a measured
//     shift: +9 for the early block (X-T5 +0x22…+0x29), +0x18 for the middle block (X-T5 +0x4C…+0xEC), +0x16 at the
//     name (X-T5 +0x1CF). Between those anchors the shift is not pinned: those X-T5 fields are `floating` below.
//   - A few entries are ours alone (the clock, the counters, the current-settings mirror); each says so.
import Foundation

public enum SettingsMap {
    /// How sure an entry is. The raw values are the words the docs and the CLI print.
    public enum Status: String, Codable, Sendable, CaseIterable {
        /// A controlled change on a real X100VI moved exactly this byte, or USB read-back matched it value for value.
        case verifiedHW = "VERIFIED-HW"
        /// Decodes to legal values and agrees with independent evidence, but was never isolated by a one-setting change.
        case consistent = "CONSISTENT"
        /// An X-T5 offset plus a shift (or a pattern in our captures). Legal values, nothing else.
        case hypothesis = "HYPOTHESIS"
        /// The X-T5 offset plus the nearest pinned shift decodes to values this body cannot hold, or photographs whose
        /// settings are known contradict it: the shift is wrong here.
        case implausible = "IMPLAUSIBLE"
    }

    public enum Encoding: Sendable {
        /// raw → name.
        case codes([Int: String])
        /// value = c0 + c1 · raw, printed signed.
        case affine(c0: Double, c1: Double)
        /// Little-endian u16 with a unit suffix ("K").
        case u16le(unit: String)
        /// NUL-padded ASCII.
        case ascii
        /// No decoding known: print the bytes.
        case raw
    }

    /// One mapped span of a slot record. `rel` is relative to the slot's anchor (C1 = 0xF800), negative in the preamble.
    public struct Field: Sendable {
        public var key: String
        public var label: String
        public var rel: Int
        public var length: Int
        public var encoding: Encoding
        public var status: Status
        /// The field's offset in the helios X-T5 map, as written there ("+0x86", "-0x18"), when it has one.
        public var xt5: String?
        public var evidence: String
        /// The single change that would confirm it, and the bytes expected to move.
        public var confirm: String

        public var range: Range<Int> { rel..<rel + length }

        /// No value table: the X-T5 map itself only knows the byte, not which way round it goes.
        public var isRaw: Bool { if case .raw = encoding { true } else { false } }

        /// The value in the camera menu's words, or nil when the map has no name for these bytes.
        public func decode(_ bytes: some Collection<UInt8>) -> String? {
            let b = Array(bytes)
            guard b.count == length, let first = b.first else { return nil }
            switch encoding {
            case .codes(let table): return table[Int(first)]
            case .affine(let c0, let c1):
                let v = c0 + c1 * Double(first)
                let text = v == v.rounded() ? "\(Int(abs(v)))" : "\(abs(v))"
                return v > 0 ? "+" + text : v < 0 ? "-" + text : "0"
            case .u16le(let unit):
                guard b.count == 2 else { return nil }
                return "\(Int(b[0]) | Int(b[1]) << 8)\(unit)"
            case .ascii:
                let text = b.prefix { $0 != 0 }
                guard text.allSatisfy({ (0x20..<0x7F).contains($0) }) else { return nil }
                return "\"" + String(decoding: text, as: UTF8.self) + "\""
            case .raw: return nil
            }
        }

        /// True when a named-code field holds a raw value its table has no name for.
        public func isIllegal(_ bytes: some Collection<UInt8>) -> Bool {
            if case .codes(let table) = encoding, let first = bytes.first { return table[Int(first)] == nil }
            return false
        }
    }

    /// An X-T5 per-slot field whose X100VI offset is not pinned: it lies between two anchors with different shifts.
    /// `xt5Rel` is relative to the anchor of the record the byte sits in (the helios "trailer" offsets +0x3AE…+0x3D3
    /// are given here as −0x52…−0x2D: see docs/SETTINGS-FILE-MAP.md on why they belong to the following anchor).
    public struct Floating: Sendable {
        public var key: String
        public var label: String
        public var xt5Rel: Int
        public var xt5: String
        /// The shifts the two neighbouring anchors allow.
        public var shifts: ClosedRange<Int>
        public var codes: [Int: String]
        public var note: String

        public var window: ClosedRange<Int> { (xt5Rel + shifts.lowerBound)...(xt5Rel + shifts.upperBound) }
    }

    // MARK: Record geometry

    /// A record really starts 0x84 bytes before its anchor (four u32 of the same value, then Kelvin at −0x74) and is
    /// 0x400 long, which is why the file ends at C7 + 0x37C. HYPOTHESIS from the shape of every capture we have.
    public static let recordLead = 0x84
    public static let recordTail = 0x37C

    /// (slot 1…7, offset relative to that slot's anchor) for an absolute offset inside a record, else nil.
    public static func slotPosition(of offset: Int, anchors: [Int]) -> (slot: Int, rel: Int)? {
        for (i, a) in anchors.enumerated() where (a - recordLead..<a + recordTail).contains(offset) { return (i + 1, offset - a) }
        return nil
    }

    // MARK: Code tables

    static let wbModes: [Int: String] = [
        0: "Auto", 1: "Auto White Priority", 2: "Auto Ambience Priority", 3: "Daylight", 4: "Shade", 5: "Fluorescent 1",
        6: "Fluorescent 2", 7: "Fluorescent 3", 8: "Incandescent", 9: "Underwater", 0x0A: "Kelvin", 0x0B: "Custom",
    ]
    /// The 14 entries of the per-mode WB-shift table, in file order (§4.4).
    static let wbShiftEntries = [
        "Auto", "Auto White Priority", "Auto Ambience Priority", "Custom 1", "Custom 2", "Custom 3", "Kelvin", "Daylight",
        "Shade", "Fluorescent 1", "Fluorescent 2", "Fluorescent 3", "Incandescent", "Underwater",
    ]
    /// File byte → film simulation (FujiSettingsFile.filmSimToBlob inverted, names from the recipe enum).
    static let filmSims: [Int: String] = Dictionary(uniqueKeysWithValues: FujiSettingsFile.filmSimToBlob.compactMap { ptp, byte in
        LookSlotMap.filmSimNames[ptp].map { (byte, $0) }
    })
    static let colors: [Int: String] = [0: "0", 7: "0", 8: "-1", 9: "-2", 10: "-3", 11: "-4", 6: "+1", 5: "+2", 4: "+3", 3: "+4"]
    static let strength: [Int: String] = [0: "Off", 1: "Weak", 2: "Strong"]
    static let onOff10: [Int: String] = [1: "On", 0: "Off"]
    /// ZONE AREA SWITCHING as the file stores it (read off the shipped sets 1-5, whose values the owner's manual lists).
    static let afcZoneCodes: [Int: String] = [0: "Center", 1: "Auto", 2: "Front"]

    /// helios X-T5 AUTO ISO tables. Default sensitivity: a 1/3-stop index counting down from 12800.
    static let isoThirds = [125, 160, 200, 250, 320, 400, 500, 640, 800, 1000, 1250, 1600, 2000, 2500, 3200, 4000, 5000, 6400, 8000, 10000, 12800]
    public static let isoDefaultCodes: [Int: String] = Dictionary(uniqueKeysWithValues: isoThirds.enumerated().map { (20 - $0.offset, "\($0.element)") })
    /// Maximum sensitivity: a full-stop index counting down from 12800.
    public static let isoMaxCodes: [Int: String] = Dictionary(uniqueKeysWithValues: (0...5).map { ($0, "\(12800 >> $0)") })
    /// Minimum shutter: only the positions helios measured on the X-T5; the gaps are left out on purpose.
    public static let minShutterCodes: [Int: String] = [
        4: "1/500", 7: "1/250", 8: "1/200", 10: "1/125", 13: "1/60", 15: "1/30", 16: "1/15", 17: "1/8", 18: "1/4", 20: "1s", 26: "AUTO",
    ]

    // MARK: The slot record

    private static let ours = "our correlation against USB read-back, docs/FUJIFILM-PROTOCOL.md §4.3"
    private static let mid = "helios X-T5 map, middle block shift +0x18"

    private static func f(_ key: String, _ label: String, _ rel: Int, _ encoding: Encoding, _ status: Status, xt5: String? = nil,
                          length: Int = 1, _ evidence: String, confirm: String) -> Field {
        Field(key: key, label: label, rel: rel, length: length, encoding: encoding, status: status, xt5: xt5, evidence: evidence, confirm: confirm)
    }

    private static let viaUSB = "write the value into one slot over USB (fuji set), download, diff"

    public static let slotFields: [Field] = {
        var out: [Field] = [
            // Preamble
            f("kelvin", "Kelvin", -0x74, .u16le(unit: "K"), .verifiedHW, xt5: "-0x74", length: 2, ours, confirm: viaUSB),
            f("is_mode", "IS mode", -0x52, .codes([0: "Continuous", 1: "Shooting only"]), .verifiedHW, xt5: "-0x52",
              "combinatorial coded-slot menu video on X100VI fw 1.31 (2026-12-03): 1 → 0 switched Shooting only to Continuous; uploaded and read back (2026-12-04)",
              confirm: "confirmed"),
            f("wrap_focus_point", "Wrap focus point", -0x4E, .codes([0: "Enable", 1: "Disable"]), .verifiedHW,
              "combinatorial coded-slot menu video on X100VI fw 1.31 (2026-12-04): 0 → 1 switched Enable to Disable",
              confirm: "confirmed"),
            f("af_illuminator", "AF illuminator", -0x4D, .codes([0: "On", 1: "Off"]), .verifiedHW,
              "single-slot menu edit on X100VI fw 1.31 (2026-12-03): 1 → 0 turned AF illuminator On",
              confirm: "confirmed"),
            f("image_quality_raw_mode", "Image quality, RAW-mode companion", -0x4B, .codes([0: "JPEG only", 1: "RAW only", 2: "RAW+JPEG"]),
              .consistent, xt5: "-0x4C",
              "helios pairs image quality with a preamble byte (0 JPEG, 2 RAW+JPEG, 1 RAW). Within the shift window "
                + "0…+9 this is the only byte that holds 2 on seven RAW+JPEG slots (fw 1.31, 2026-12-03)",
              confirm: "set one slot to FINE (no RAW) in the menu: this byte should go 2 → 0 together with +0x32"),
            f("focus_check", "Focus check", -0x4A, .codes([0: "On", 1: "Off"]), .verifiedHW,
              "combinatorial coded-slot menu video on X100VI fw 1.31 (2026-12-03): 1 → 0 turned Focus check On",
              confirm: "confirmed"),
            f("color_space", "Color space", -0x48, .codes([0: "sRGB", 1: "Adobe RGB"]), .verifiedHW,
              "combinatorial coded-slot menu video on X100VI fw 1.31 (2026-12-03): 1 → 0 switched Adobe RGB to sRGB; uploaded and read back (2026-12-04)",
              confirm: "confirmed"),
            f("long_exposure_nr", "Long exposure NR", -0x47, .codes([0: "On", 1: "Off"]), .verifiedHW, xt5: "-0x48",
              "combinatorial coded-slot menu video on X100VI fw 1.31 (2026-12-04): 0 → 1 switched On to Off",
              confirm: "confirmed"),
            f("corrected_af_frame", "Corrected AF frame", -0x45, .codes([0: "On", 1: "Off"]), .verifiedHW,
              "combinatorial coded-slot menu video on X100VI fw 1.31 (2026-12-03): 1 → 0 turned Corrected AF frame On",
              confirm: "confirmed"),
            f("mf_assist", "MF assist", -0x44, .codes([0: "Off", 1: "Split"]), .verifiedHW,
              "combinatorial coded-slot menu video on X100VI fw 1.31 (2026-12-04): 0 → 1 switched Off to Digital Split Image (other modes untested)",
              confirm: "confirmed for Off and Split"),
            f("interlock_mf_assist", "Interlock MF assist & focus ring", -0x3E, .codes([0: "Off", 1: "On"]), .verifiedHW,
              "combinatorial coded-slot menu video on X100VI fw 1.31 (2026-12-04): 0 → 1 turned On",
              confirm: "confirmed"),
            f("af_mf", "AF+MF", -0x3A, .codes([0: "Off", 1: "On"]), .verifiedHW, xt5: "-0x41",
              "single-slot menu edit on X100VI fw 1.31 (2026-12-03): 0 → 1 turned AF+MF On; uploaded and read back (2026-12-04)",
              confirm: "confirmed"),
            f("nd_filter", "ND filter", -0x27, .codes([0: "On", 1: "Off"]), .verifiedHW,
              "combinatorial coded-slot menu video on X100VI fw 1.31 (2026-12-03): 1 → 0 turned ND filter On (ND badge shown on shooting screen)",
              confirm: "confirmed"),
            f("conversion_lens", "Conversion lens", -0x25, .codes([0: "Off", 1: "Wide"]), .verifiedHW,
              "combinatorial coded-slot menu video on X100VI fw 1.31 (2026-12-04): 0 → 1 switched Off to Wide (Tele code untested)",
              confirm: "confirmed for Off and Wide"),
            f("touch_screen_mode", "Touch screen mode", -0x24, .codes([1: "Touch Shooting", 3: "AF"]), .verifiedHW,
              "combinatorial coded-slot menu video on X100VI fw 1.31 (2026-12-03): 1 → 3 switched Touch Shooting to AF; uploaded and read back (2026-12-04; Area/Off codes untested)",
              confirm: "confirmed for Touch Shooting and AF"),
            f("operation_sound", "Operation sound (dial click)", -0x22, .codes([1: "On", 2: "Off"]), .verifiedHW,
              "combinatorial coded-slot menu video audio analysis on X100VI fw 1.31 (2026-12-03): 2 → 1 enabled electronic dial/menu tick on exactly the changed slots",
              confirm: "confirmed"),
            f("white_balance", "White balance", -0x0F, .codes(wbModes), .verifiedHW, xt5: "-0x18",
              ours + "; Auto, Daylight, Kelvin verified, Auto Ambience Priority and Fluorescent 3 agree with USB read-back (2026-12-03)",
              confirm: viaUSB),
            // Early block (+9)
            f("high_iso_nr", "High ISO NR", 0x2B, .affine(c0: -4, c1: 1), .verifiedHW, xt5: "+0x22", ours + "; only -4 seen", confirm: viaUSB),
            f("clarity", "Clarity", 0x2E, .affine(c0: -6, c1: 1), .verifiedHW, xt5: "+0x25", ours, confirm: viaUSB),
            f("image_size", "Image size", 0x2F, .codes([0: "L", 1: "M", 2: "S"]), .consistent, xt5: "+0x26",
              "X-T5 +0x26 +9; L on every slot while USB D18E reads L 3:2", confirm: "set M on one slot in the menu: 0 → 1; USB D18E changes too"),
            f("aspect_ratio", "Aspect ratio", 0x31, .codes([1: "3:2", 2: "16:9", 3: "1:1"]), .consistent, xt5: "+0x28",
              "X-T5 +0x28 +9; 3:2 on every slot while USB D18E reads L 3:2. The X100VI's 4:3 and 5:4 codes are unknown",
              confirm: "set 16:9 on one slot in the menu: 1 → 2; USB D18E changes too"),
            f("image_quality", "Image quality", 0x32, .codes([0: "Fine", 1: "Normal", 2: "Fine+RAW", 3: "Normal+RAW", 4: "RAW"]),
              .verifiedHW, xt5: "+0x29",
              "Fine+RAW and Normal+RAW agree with USB D18F (2026-10-13); an uploaded 3 → 2 changed D18F on fw 1.31 (2026-12-03). "
                + "Fine, Normal and RAW follow the X-T5 and need the companion byte at -0x4B",
              confirm: "already confirmed for the two RAW+JPEG values; JPEG-only and RAW-only need one menu change each"),
            // Middle block (+0x18): the look
            f("film_simulation", "Film simulation", 0x64, .codes(filmSims), .verifiedHW, xt5: "+0x4C",
              ours + "; Classic Neg and Eterna agree with USB read-back (2026-12-03)", confirm: viaUSB),
            f("acros_variant", "Remembered Acros variant", 0x67, .codes(filmSims), .consistent,
              "ours: follows the last Acros-family film simulation the slot held (changed when a slot was written as Acros)",
              confirm: "write Acros+G into a slot over USB, then a colour simulation: the byte keeps Acros+G"),
            f("mono_variant", "Remembered Monochrome variant", 0x6A, .codes(filmSims), .consistent,
              "ours, §4.3: changed 9 → 12 after a slot passed through Monochrome+G", confirm: "as acros_variant, with Monochrome+R"),
            f("mono_magenta_green", "Monochrome magenta-green", 0x70, .affine(c0: -18, c1: 1), .hypothesis, xt5: "+0x58", mid + "; neutral everywhere",
              confirm: "write D194 on a monochrome slot over USB, download, diff"),
            f("mono_warm_cool", "Monochrome warm-cool", 0x72, .affine(c0: -18, c1: 1), .hypothesis, xt5: "+0x5A", mid + "; neutral everywhere",
              confirm: "write D193 on a monochrome slot over USB, download, diff"),
            f("dynamic_range", "Dynamic range", 0x74, .codes([0: "Auto", 1: "DR100", 2: "DR200", 3: "DR400"]), .verifiedHW, xt5: "+0x5C", ours, confirm: viaUSB),
            f("d_range_priority", "D-Range Priority", 0x76, .codes([4: "Off", 3: "Weak", 2: "Strong", 0: "Auto"]), .verifiedHW, xt5: "+0x5E",
              ours + "; only Off seen. helios pairs Strong and Auto with a flag byte (see the floating fields)",
              confirm: "set WEAK on one slot in the menu: 4 → 3; then STRONG: 3 → 2 and one preamble flag 0 → 1"),
            f("color", "Color", 0x77, .codes(colors), .verifiedHW, xt5: "+0x5F", ours + "; +4 agrees with USB read-back (2026-12-03)", confirm: viaUSB),
            f("sharpness", "Sharpness", 0x79, .affine(c0: 4, c1: -1), .verifiedHW, xt5: "+0x61", ours, confirm: viaUSB),
            f("highlight", "Highlight", 0x7B, .affine(c0: -2, c1: 0.5), .verifiedHW, xt5: "+0x63", ours, confirm: viaUSB),
            f("shadow", "Shadow", 0x7D, .affine(c0: -2, c1: 0.5), .verifiedHW, xt5: "+0x65", ours, confirm: viaUSB),
            f("color_chrome", "Color Chrome", 0x7F, .codes(strength), .verifiedHW, xt5: "+0x67", ours, confirm: viaUSB),
            f("color_chrome_fx_blue", "Color Chrome FX Blue", 0x80, .codes(strength), .verifiedHW, xt5: "+0x68", ours, confirm: viaUSB),
            f("grain_strength", "Grain strength", 0x81, .codes([2: "Off", 1: "Weak", 0: "Strong"]), .verifiedHW, xt5: "+0x69", ours, confirm: viaUSB),
            f("grain_size", "Grain size", 0x82, .codes([0: "Small", 1: "Large"]), .verifiedHW, xt5: "+0x6A", ours, confirm: viaUSB),
            f("smooth_skin", "Smooth Skin", 0x83, .codes(strength), .verifiedHW, xt5: "+0x6B",
              mid + "; combinatorial coded-slot menu video on X100VI fw 1.31 (2026-12-04): 0 → 1 switched Off to Weak",
              confirm: "confirmed for Off and Weak"),
            // Middle block (+0x18): behaviour
            f("af_mode", "Focus area mode", 0x84, .codes([2: "Single point", 3: "Zone", 0: "Wide/Tracking"]), .verifiedHW, xt5: "+0x6C",
              mid + "; single-slot menu edit on X100VI fw 1.31 (2026-12-03): Zone → Single point moved exactly +0x84 (3 → 2)",
              confirm: "confirmed"),
            f("af_all", "Focus area mode ALL flag", 0x88, .codes(onOff10), .verifiedHW, xt5: "+0x70",
              mid + "; combinatorial coded-slot menu video on X100VI fw 1.31 (2026-12-03): 0 → 1 displayed AF MODE ALL",
              confirm: "confirmed"),
            f("sports_finder", "Sports finder mode", 0x9C, .codes([0: "On", 1: "Off"]), .verifiedHW, xt5: "+0x84",
              mid + "; combinatorial coded-slot menu video on X100VI fw 1.31 (2026-12-03): 1 → 0 turned Sports finder On (forced M crop)",
              confirm: "confirmed"),
            f("preshot_es", "Pre-shot ES", 0x9D, .raw, .hypothesis, xt5: "+0x85", mid + "; direction unconfirmed (0 → 1 showed no change under mechanical shutter)",
              confirm: "toggle PRE-SHOT ES on one slot under electronic shutter + CH burst"),
            f("self_timer", "Self-timer", 0x9E, .codes([0: "Off", 1: "2s", 2: "10s"]), .verifiedHW, xt5: "+0x86",
              "set to 2 s on one slot and 10 s on another in the camera menu on fw 1.31: a download changed exactly those two "
                + "bytes to 1 and 2; an uploaded 0 read back as 0 (2026-12-03)", confirm: "confirmed"),
            f("save_self_timer", "Save self-timer setting", 0xA0, .codes(onOff10), .verifiedHW, xt5: "+0x88",
              mid + "; combinatorial coded-slot menu video on X100VI fw 1.31 (2026-12-03): 0 → 1 turned Save self-timer On",
              confirm: "confirmed"),
            f("self_timer_lamp", "Self-timer lamp", 0xA1, .codes(onOff10), .verifiedHW, xt5: "+0x89",
              mid + "; combinatorial coded-slot menu video on X100VI fw 1.31 (2026-12-03): 1 → 0 turned Self-timer lamp Off",
              confirm: "confirmed"),
            f("pre_af", "Pre-AF", 0xA2, .codes([0: "On", 1: "Off"]), .verifiedHW, xt5: "+0x8A",
              mid + "; single-slot menu edit on X100VI fw 1.31 (2026-12-03): 1 → 0 turned Pre-AF On",
              confirm: "confirmed"),
            f("release_priority_afs", "Release/focus priority AF-S", 0xA3, .codes([0: "Release", 1: "Focus"]), .verifiedHW, xt5: "+0x8B",
              mid + "; single-slot menu edit on X100VI fw 1.31 (2026-12-03): Focus → Release moved exactly +0xA3 (1 → 0), superseding the earlier photo-based implausible reading",
              confirm: "confirmed"),
            f("release_priority_afc", "Release/focus priority AF-C", 0xA4, .codes([0: "Release", 1: "Focus"]), .hypothesis, xt5: "+0x8C",
              mid + "; Release on every slot, agrees with 14 frames from three slots and sits beside verified AF-S priority at +0xA3",
              confirm: "change AF-C PRIORITY SELECTION on one slot in the menu"),
            f("interlock_spot_ae", "Interlock spot AE & focus area", 0xB7, .codes(onOff10), .verifiedHW, xt5: "+0x9F",
              mid + "; controlled upload and menu video on X100VI fw 1.31 (2026-12-03): 1 → 0 turned Off",
              confirm: "confirmed"),
            f("interval_priority", "Interval priority mode", 0x100, .codes(onOff10), .verifiedHW, xt5: "+0xE8",
              mid + "; combinatorial coded-slot menu video on X100VI fw 1.31 (2026-12-03): 0 → 1 turned On",
              confirm: "confirmed"),
            f("raw_recording", "RAW recording", 0x101, .codes([0: "Uncompressed", 1: "Lossless compressed", 2: "Compressed"]), .verifiedHW, xt5: "+0xE9",
              mid + "; combinatorial coded-slot menu video on X100VI fw 1.31 (2026-12-03): 1 → 0 switched Lossless to Uncompressed",
              confirm: "confirmed for Uncompressed and Lossless"),
            f("heif", "JPEG/HEIF", 0x103, .codes([0: "JPEG", 1: "HEIF"]), .verifiedHW, xt5: "+0xEB",
              mid + "; combinatorial coded-slot menu video on X100VI fw 1.31 (2026-12-04): 0 → 1 switched JPEG to HEIF",
              confirm: "confirmed"),
            f("flicker_reduction", "Flicker reduction", 0x104, .codes([0: "Off", 1: "All frames"]), .verifiedHW, xt5: "+0xEC",
              mid + "; combinatorial coded-slot menu video on X100VI fw 1.31 (2026-12-03): 0 → 1 switched Off to All frames (First frame code untested)",
              confirm: "confirmed for Off and All frames"),
            // Late block (+0x16 / X100VI detection layout)
            f("face_eye_detection", "Face/eye detection", 0x11D, .codes(onOff10), .verifiedHW, xt5: "+0x103",
              "single-slot menu edit on X100VI fw 1.31 (2026-12-03): 1 → 0 turned Face/eye detection Off; setting 0 across slots also un-greys Photometry and Subject detection (2026-12-04)",
              confirm: "confirmed"),
            f("subject_detection", "Subject detection", 0x123, .codes([0: "On", 1: "Off"]), .verifiedHW, xt5: "+0x10C",
              "combinatorial coded-slot menu video on X100VI fw 1.31 with face_eye_detection = Off (2026-12-04): 1 → 0 turned Subject detection On (Animal)",
              confirm: "confirmed"),
            f("af_point_display", "AF point display", 0x125, .codes(onOff10), .verifiedHW, xt5: "+0x10F",
              "controlled upload and menu video on X100VI fw 1.31 (2026-12-03): 0 → 1 turned AF point display On",
              confirm: "confirmed"),
            f("num_focus_points", "Number of focus points", 0x126, .codes([0: "117", 1: "425"]), .verifiedHW, xt5: "+0x110",
              "controlled upload and menu video on X100VI fw 1.31 (2026-12-03): 0 → 1 switched 117 to 425 points",
              confirm: "confirmed"),
            f("instant_af", "Instant AF setting", 0x141, .codes([0: "AF-S", 1: "AF-C"]), .verifiedHW, xt5: "+0x12B",
              "controlled upload and menu video on X100VI fw 1.31 (2026-12-03): 0 → 1 switched AF-S to AF-C",
              confirm: "confirmed"),
            f("dof_scale", "Depth-of-field scale", 0x143, .codes([0: "Pixel", 1: "Film format"]), .verifiedHW, xt5: "+0x12D",
              "combinatorial coded-slot menu video on X100VI fw 1.31 (2026-12-04): 0 → 1 switched Pixel to Film format",
              confirm: "confirmed"),
            f("shutter_type", "Shutter type", 0x144, .codes([0: "Mechanical", 1: "Electronic", 3: "Mechanical (legacy)"]), .verifiedHW, xt5: "+0x12E",
              "combinatorial coded-slot menu video on X100VI fw 1.31 (2026-12-04): 3 → 1 switched Mechanical (MS) to Electronic (ES) in menu and shooting screen; 0 and 3 both display MS on this leaf-shutter body (MS+ES code untested)",
              confirm: "confirmed for Mechanical (0, 3) and Electronic (1)"),
            // Name (+0x16)
            f("name", "Name", FujiSettingsFile.nameRel, .ascii, .verifiedHW, xt5: "+0x1CF", length: FujiSettingsFile.nameFieldLength, ours,
              confirm: "confirmed"),
            f("name_tag", "Post-name preset tag", 0x1FF, .ascii, .hypothesis, xt5: "+0x1E9", length: 4,
              "helios X-T5 map at the name's shift +0x16; empty on every slot. On the X-T5 a stale tag must be cleared when renaming",
              confirm: "none needed while it stays empty"),
        ]
        // The per-mode WB-shift table: 14 entries of [red, 9, blue, 9].
        for (i, mode) in wbShiftEntries.enumerated() {
            let status: Status = [0, 2, 6, 7, 11].contains(i) ? .verifiedHW : [8, 9, 10, 12].contains(i) ? .consistent : .hypothesis
            let evidence = switch status {
            case .verifiedHW: ours + "; entries 0, 6, 7 verified, 2 and 11 agree with USB read-back (2026-12-03)"
            case .consistent: "entry order after the X-T5 mode codes; after a USB run that wrote one test shift into one slot under every "
                + "white balance in turn, that slot holds the shift in entries 7-12 and neutral in 1, 3, 4, 5, 13 (which of 8, 9, 10, 12 "
                + "is which is not isolated)"
            default: "entry order after the X-T5 mode codes; never written"
            }
            for (name, at) in [("red", -0x0D + 4 * i), ("blue", -0x0B + 4 * i)] {
                out.append(f("wb_shift_\(name)_\(i)", "WB shift \(name), \(mode) entry", at, .affine(c0: 9, c1: -1), status,
                             xt5: i == 7 ? (name == "red" ? "+0x06" : "+0x08") : nil, evidence, confirm: viaUSB))
            }
        }
        // AF-C CUSTOM SETTINGS: the selected set, then three tables of six (sets 1-5 as shipped, set 6 the user's own).
        let afc = "ours: +0x128…+0x12C, +0x12F…+0x133 and +0x135…+0x139 hold, on every slot of every capture, exactly the three columns "
            + "of the owner's manual's Set Values table for sets 1-5 (tracking 2 3 2 0 3, speed 0 0 2 1 2, zone auto centre auto front "
            + "auto); the byte before them takes 0…5 across slots (X-T5 +0x111 at the name's shift +0x16)"
        out.append(f("afc_custom", "AF-C custom settings, selected set", 0x127,
                     .codes([0: "Set 1", 1: "Set 2", 2: "Set 3", 3: "Set 4", 4: "Set 5", 5: "Set 6 (custom)"]), .verifiedHW, xt5: "+0x111",
                     afc + ". Confirmed by single-slot menu edit on X100VI fw 1.31 (2026-12-03): Set 1 → Set 4 moved exactly +0x127 (0 → 3)",
                     confirm: "confirmed"))
        let levels: [Int: String] = Dictionary(uniqueKeysWithValues: (0...4).map { ($0, "\($0)") })
        for (name, label, at, codes) in [("tracking", "tracking sensitivity", 0x128, levels), ("speed", "speed tracking sensitivity", 0x12F, levels),
                                         ("zone", "zone area switching", 0x135, afcZoneCodes)] {
            for set in 1...5 {
                out.append(f("afc_\(name)_set\(set)", "AF-C set \(set) \(label) (as shipped)", at + set - 1, .codes(codes), .consistent, afc,
                             confirm: "none needed: a constant of the camera"))
            }
            // The speed entry differed on one slot and a frame from that slot records its value; the other two never varied.
            out.append(f("afc_\(name)_custom", "AF-C set 6 (custom) \(label)", at + 5, .codes(codes), name == "speed" ? .consistent : .hypothesis,
                         afc + (name == "speed" ? ". One slot held 1 here and a frame from it records speed tracking sensitivity 1 (2026-12-03)"
                                    : ". The sixth entry of its table; the same on every slot"),
                         confirm: "edit SET 6 CUSTOM on one slot in the menu and change this parameter"))
        }
        // AUTO ISO: [default ×3][maximum ×3][minimum shutter ×3].
        let iso = mid + "; confirmed on X100VI fw 1.31 shooting screens and photo EXIF (2026-12-03): base 125 (20), limits 6400 (1) and 12800 (0), minimum shutters 1/125 (10) and 1/60 (13)"
        for bank in 1...3 {
            out.append(f("auto_iso\(bank)_default", "AUTO\(bank) default sensitivity", 0xAA + bank - 1, .codes(isoDefaultCodes), .verifiedHW,
                         xt5: String(format: "+0x%02X", 0x92 + bank - 1), iso,
                         confirm: "confirmed for 125 (20); other stops follow X-T5 ladder"))
            out.append(f("auto_iso\(bank)_max", "AUTO\(bank) maximum sensitivity", 0xAD + bank - 1, .codes(isoMaxCodes), .verifiedHW,
                         xt5: String(format: "+0x%02X", 0x95 + bank - 1), iso,
                         confirm: "confirmed for 6400 (1) and 12800 (0)"))
            out.append(f("auto_iso\(bank)_min_shutter", "AUTO\(bank) minimum shutter", 0xB0 + bank - 1, .codes(minShutterCodes), .verifiedHW,
                         xt5: String(format: "+0x%02X", 0x98 + bank - 1), iso,
                         confirm: "confirmed for 1/125 (10) and 1/60 (13)"))
        }
        return out.sorted { $0.rel < $1.rel }
    }()

    /// Spans of a record whose structure is known as a whole, beyond the single fields (for the coverage count).
    public static let slotStructure: [(label: String, range: Range<Int>)] = [
        ("WB-shift table: 14 entries of [red, 9, blue, 9]", -0x0D..<0x2B),
    ]

    /// Behaviour fields derived from SettingsMap for FujiSettingsFile.slotFields / SlotPlan, beyond the eight base fields.
    /// Verified fields are writable without --allow-hypothesis; remaining hypotheses (release_priority_afc) still require it.
    public static let behaviourKeys: [String] = [
        // Preamble (verified)
        "is_mode", "wrap_focus_point", "af_illuminator", "focus_check", "color_space", "long_exposure_nr",
        "corrected_af_frame", "mf_assist", "interlock_mf_assist", "af_mf", "nd_filter", "conversion_lens",
        "touch_screen_mode", "operation_sound",
        // Middle + late (verified, plus release_priority_afc behind hypothesis gate)
        "smooth_skin", "sports_finder", "save_self_timer", "self_timer_lamp", "pre_af",
        "release_priority_afs", "release_priority_afc", "interlock_spot_ae", "interval_priority", "flicker_reduction",
        "face_eye_detection", "subject_detection", "af_point_display", "num_focus_points", "afc_custom",
        "instant_af", "dof_scale", "shutter_type",
    ] + (1...3).flatMap { ["auto_iso\($0)_default", "auto_iso\($0)_max", "auto_iso\($0)_min_shutter"] }

    /// Backwards-compatible alias for the behaviour keys that still require --allow-hypothesis.
    public static let gatedBehaviourKeys: [String] = ["release_priority_afc"]

    public static func slotField(_ key: String) -> Field? { slotFields.first { $0.key == key } }
    public static func slotField(atRel rel: Int) -> Field? { slotFields.first { $0.range.contains(rel) } }

    // MARK: Floating X-T5 fields

    private static let late = 0x16...0x1A
    private static let lateNote = "between flicker reduction (+0x18) and the name (+0x16); the plain +0x18 and +0x16 offsets both land on "
        + "bytes that cannot be this field"
    private static let pre = 0...9
    private static let preNote = "between Kelvin (shift 0) and white balance (shift +9)"

    public static let floating: [Floating] = [
        Floating(key: "eye_detection", label: "Eye detection submode", xt5Rel: 0x106, xt5: "+0x106", shifts: late,
                 codes: [0: "Auto", 1: "Right", 2: "Left", 3: "Off"], note: lateNote),
        Floating(key: "subject_detection_type", label: "Subject detection type", xt5Rel: 0x109, xt5: "+0x109", shifts: late,
                 codes: [0: "Animal", 1: "Bird", 2: "Automobile", 3: "Motorcycle", 4: "Airplane", 5: "Train"], note: lateNote),
        Floating(key: "pre_af_flag", label: "Pre-AF flag", xt5Rel: -0x4D, xt5: "+0x3B3 (next record -0x4D)", shifts: pre, codes: [:], note: preNote),
        Floating(key: "lmo_flag", label: "Lens modulation optimizer", xt5Rel: -0x49, xt5: "+0x3B7 (next record -0x49)", shifts: pre,
                 codes: [0: "On", 1: "Off"], note: preNote + "; USB D1A3 reports the same setting per slot"),
        Floating(key: "d_range_priority_flag", label: "D-Range Priority flag", xt5Rel: -0x47, xt5: "+0x3B9 (next record -0x47)", shifts: pre,
                 codes: [0: "Off or Weak", 1: "Strong or Auto"], note: preNote),
        Floating(key: "flag_3bd", label: "Unidentified per-slot flag", xt5Rel: -0x43, xt5: "+0x3BD (next record -0x43)", shifts: pre, codes: [:], note: preNote),
        Floating(key: "dof_scale_flag", label: "Depth-of-field scale flag", xt5Rel: -0x2D, xt5: "+0x3D3 (next record -0x2D)", shifts: pre, codes: [:], note: preNote),
    ]

    /// The floating X-T5 fields that could sit at `rel` (nothing when a pinned field already owns the byte).
    public static func floatingCandidates(atRel rel: Int) -> [Floating] {
        guard slotField(atRel: rel) == nil else { return [] }
        return floating.filter { $0.window.contains(rel) }
    }

    // MARK: Ranked candidates for bytes no field owns (docs/SETTINGS-FILE-MAP.md §8)

    /// How far the offline evidence carries a candidate label. None of these is a confirmation.
    public enum Confidence: String, Codable, Sendable, CaseIterable {
        /// Structure that could hardly arise by chance, or a photograph that singles the byte out. About 70 % or better.
        case high
        /// One independent line of evidence beyond "the value is legal". About 35-60 %.
        case medium
        /// A legal value at a plausible place. Under about 30 %.
        case low
    }

    /// A candidate label for one byte of a slot record that no pinned field owns. `rank` 1 is the best label for
    /// that byte. A candidate never authorizes a write.
    public struct Candidate: Sendable {
        public var rel: Int
        public var rank: Int
        public var label: String
        public var confidence: Confidence
        public var codes: [Int: String]
        public var reasoning: String
    }

    private static func c(_ rel: Int, _ rank: Int, _ label: String, _ confidence: Confidence, _ codes: [Int: String] = [:], _ reasoning: String) -> Candidate {
        Candidate(rel: rel, rank: rank, label: label, confidence: confidence, codes: codes, reasoning: reasoning)
    }

    private static let run16 = "X-T5 neighbour of AF-C custom settings, which sits at shift +0x16 here (+0x127)"
    private static let flags1 = "X-T5 preamble flag at shift +1, the shift of the nearest placed byte (the RAW companion at -0x4B)"

    public static let candidates: [Candidate] = [
        // Remaining unconfirmed preamble flags.
        c(-0x4C, 1, "pre-AF flag (1 On)", .low, onOff10, flags1 + "; 0 on every slot, and 14 frames from three slots record pre-AF off"),
        c(-0x46, 1, "D-Range Priority flag (1 for Strong and Auto)", .low, [0: "Off or Weak", 1: "Strong or Auto"],
          flags1 + "; 0 on every slot while +0x76 reads Off on every slot"),
        // Early body.
        c(0x33, 1, "the X-T5's undecoded byte that moves with edits (+0x2A)", .low, [:], "X-T5 +0x2A at shift +9, right after image quality"),
        c(0x35, 1, "film simulation bracket, film 1", .low, filmSims, "three bytes in a row that are all legal film codes, the same on every slot"),
        c(0x36, 1, "film simulation bracket, film 2", .low, filmSims, "as +0x35"),
        c(0x37, 1, "film simulation bracket, film 3", .low, filmSims, "as +0x35"),
        // Detection sub-options and AF-C table gap.
        c(0x121, 1, "eye detection submode (0 Auto, 1 Right, 2 Left, 3 Off)", .medium, [0: "Auto", 1: "Right", 2: "Left", 3: "Off"],
          "differed (2) on the one slot whose selector read 0; legal for the X-T5 eye submode (+0x106) and sits between face_eye_detection (+0x11D) and subject_detection (+0x123)"),
        c(0x121, 2, "subject detection type (0 Animal … 5 Train)", .low, [0: "Animal", 1: "Bird", 2: "Automobile", 3: "Motorcycle", 4: "Airplane", 5: "Train"],
          "the same value is legal for the X-T5 subject type (+0x109)"),
        c(0x12E, 1, "unexplained byte between the AF-C tracking and speed tables", .low, [:], "2 on every slot; the three tables are six bytes each and this one is left over"),
    ]

    /// The candidates for the byte at `rel`, best first; nothing when a pinned field owns it.
    public static func candidates(atRel rel: Int) -> [Candidate] {
        guard slotField(atRel: rel) == nil else { return [] }
        return candidates.filter { $0.rel == rel }.sorted { $0.rank < $1.rank }
    }

    // MARK: Outside the slot records

    public enum GlobalKind: String, Codable, Sendable {
        /// The checksum field: follows every edit.
        case checksum
        /// Changes between two downloads with no setting changed.
        case volatile
        /// Camera bookkeeping that moved with every menu edit we captured. Inside the checksum, not a setting.
        case bookkeeping
        /// Anything else we have a label or a guess for.
        case setting
    }

    /// A labelled absolute span of the X100VI 70,524-byte layout.
    public struct GlobalField: Sendable {
        public var key: String
        public var label: String
        public var range: Range<Int>
        public var kind: GlobalKind
        public var status: Status
        public var xt5: String?
        public var evidence: String
    }

    public static let checksumField = FujiSettingsFile.checksumOffset..<FujiSettingsFile.checksumOffset + 4
    /// §4.5: the two spans the checksum does not cover.
    public static let volatileSpans: [Range<Int>] = [0xF6BC..<0xF6C6, FujiSettingsFile.frameCounterBlock]

    public static let globalFields: [GlobalField] = [
        GlobalField(key: "table_a8", label: "table value that changed with the firmware update", range: 0xA8..<0xAC, kind: .setting, status: .hypothesis,
                    xt5: nil, evidence: "ours: differs between the fw 1.10 and fw 1.31 captures of one body"),
        GlobalField(key: "edit_state_a", label: "bookkeeping word A", range: 0xEC..<0xF0, kind: .bookkeeping, status: .consistent, xt5: "0xCC",
                    evidence: "helios calls 0xCC/0xD0 volatile counters; the table sits 0x20 later here (checksum 0xE8 → 0x108). Flips between two "
                        + "values when a slot is edited in the camera menu (2026-10-13, 2026-12-03)"),
        GlobalField(key: "edit_state_b", label: "bookkeeping word B", range: 0xF0..<0xF4, kind: .bookkeeping, status: .consistent, xt5: "0xD0",
                    evidence: "as bookkeeping word A"),
        GlobalField(key: "table_104", label: "table value (the X-T5's constant 0x0243)", range: 0x104..<0x108, kind: .setting, status: .consistent,
                    xt5: "0xE4", evidence: "0x0243 on fw 1.10 as on the X-T5, one less on fw 1.31: tied to the firmware, not a constant"),
        GlobalField(key: "checksum", label: "checksum (low u16) and its high half", range: checksumField, kind: .checksum, status: .verifiedHW, xt5: "0xE8",
                    evidence: "§4.6; incremental edits accepted over USB on fw 1.31 (2026-12-03)"),
        GlobalField(key: "focus_cluster_live", label: "live-only byte inside the focus cluster of the current-settings block", range: 0x6E8..<0x6E9,
                    kind: .setting, status: .hypothesis, xt5: nil,
                    evidence: "ours: went 2 → 0 across a power cycle with no setting changed and an identical file uploaded; a physical "
                        + "control position (focus mode selector?) is one explanation"),
        GlobalField(key: "quick_menu_layouts", label: "quick-menu layouts: stills with 16, 12, 8 and 4 items, then movie the same", range: 0x5B0..<0x600,
                    kind: .setting, status: .hypothesis, xt5: nil,
                    evidence: "ours: 80 function codes that split into lists of 16, 12, 8 and 4 twice over; each shorter list repeats items of "
                        + "the longer one, and both halves open with the same code. The codes themselves are not named"),
        GlobalField(key: "shooting_state_81e", label: "state that moved while shooting (focus-area state is one explanation)", range: 0x81E..<0x81F,
                    kind: .setting, status: .hypothesis, xt5: nil,
                    evidence: "ours: changed across an outing of 14 frames with no menu edit (2026-12-03); sits in a run that repeats slot +0x118…+0x11C"),
        GlobalField(key: "shooting_state_82d", label: "state that moved while shooting (focus-area state is one explanation)", range: 0x82D..<0x833,
                    kind: .setting, status: .hypothesis, xt5: nil,
                    evidence: "ours: three bytes of this span changed across an outing of 14 frames with no menu edit (2026-12-03)"),
        GlobalField(key: "shooting_state_85a", label: "state that moved while shooting (zone size is one explanation)", range: 0x85A..<0x85B,
                    kind: .setting, status: .hypothesis, xt5: nil,
                    evidence: "ours: changed across an outing of 14 frames during which the zone size was changed (the frames record three sizes)"),
        GlobalField(key: "custom_slot_index", label: "selected custom setting, 0-based", range: 0x8D9..<0x8DA, kind: .setting,
                    status: .consistent, xt5: nil,
                    evidence: "ours: only ever held 0…6. A download taken minutes after an outing read 1, and the last eight frames of that "
                        + "outing carry C2's look (2026-12-03); it also moved when slots were edited in the menu (2026-10-13)"),
        GlobalField(key: "file_name_prefixes", label: "file-name prefixes (EDIT FILE NAME)", range: 0xC3D..<0xC45, kind: .setting, status: .hypothesis,
                    xt5: nil, evidence: "ours: ASCII, the default sRGB and Adobe RGB prefixes back to back"),
        GlobalField(key: "folder_suffix", label: "folder-name suffix", range: 0x15BE..<0x15C3, kind: .setting, status: .hypothesis, xt5: nil,
                    evidence: "ours: empty until the first USB restore, then the default five-character folder suffix (2026-12-03)"),
        GlobalField(key: "state_string", label: "base64 state string", range: 0xF694..<0xF6A8, kind: .setting, status: .consistent, xt5: "~0x7A98",
                    evidence: "helios reports a base64 state string at the same distance before C1; appeared with fw 1.31"),
        GlobalField(key: "clock", label: "camera clock at power-on, seconds since 2000-01-01", range: 0xF6BC..<0xF6C0, kind: .volatile, status: .consistent,
                    xt5: "lens/state block 0x7AAC…", evidence: "ours: on nine downloads it tracks the download time to within minutes, stays put "
                        + "inside one power-on session and moves after every power cycle"),
        GlobalField(key: "state_f6c0", label: "camera-managed state", range: 0xF6C0..<0xF6C6, kind: .volatile, status: .hypothesis,
                    xt5: "lens/state block 0x7AAC…", evidence: "§4.5"),
        GlobalField(key: "frame_counter", label: "frame counter", range: 0xF71E..<0xF720, kind: .volatile, status: .consistent,
                    xt5: "0x7B1E (checksum skip)", evidence: "ours: rose by exactly the number of photographs taken between two captures"),
        GlobalField(key: "state_f720", label: "camera-managed state (folder number, counters)", range: 0xF720..<0xF72A, kind: .volatile, status: .hypothesis,
                    xt5: "0x7B1E (checksum skip)", evidence: "§4.5; the X-T5 checksum skips the same span before C1"),
    ]

    public static func globalField(at offset: Int) -> GlobalField? { globalFields.first { $0.range.contains(offset) } }

    /// Named regions of the 70,524-byte layout, in file order, for "what is still unexplained".
    public static let regions: [(name: String, range: Range<Int>, note: String)] = [
        ("header", 0x00..<0xA8, "magic, version, model, identity string (private), payload start and length"),
        ("table", 0xA8..<0x13C, "u32 table; four entries labelled (bookkeeping A/B, firmware-tied value, checksum)"),
        ("sparse", 0x13C..<0x428, "three small u32 values, otherwise zero"),
        ("current settings", 0x428..<0x9A8, "byte-packed live shooting state and setup; mirrors the slot record in order with extra bytes between"),
        ("setup tables", 0x9A8..<0xEF8, "flag arrays and short ASCII fields; unexplained apart from the file-name prefixes"),
        ("zero fill", 0xEF8..<0xF690, "zero except the folder suffix (0x15BE) and two bytes at 0x8544 set since fw 1.31"),
        ("state tail", 0xF690..<0xF77C, "state string, clock, lens/state block, frame counters; holds both volatile spans"),
        ("slot records", 0xF77C..<0x1137C, "C1…C7, 0x400 each"),
    ]

    // MARK: The current-settings mirror

    /// Spans of the current-settings block that repeat a slot record's bytes in the same order (HYPOTHESIS: byte-pattern
    /// alignment on fw 1.10 and fw 1.31 captures, never confirmed by a controlled change). A menu change made outside
    /// EDIT/SAVE CUSTOM SETTING lands here, not in a slot.
    public static let liveMirror: [(rel: Int, length: Int, live: Int)] = [
        (-0x74, 4, 0x428), (-0x3E, 22, 0x4F0), (-0x26, 14, 0x50D), (-0x11, 60, 0x62E), (0x2B, 18, 0x66A), (0x3D, 39, 0x67D),
        (0x65, 11, 0x6B4), (0x84, 8, 0x6DB), (0x8E, 9, 0x6E9), (0x9C, 6, 0x700), (0xA6, 13, 0x717), (0xB8, 72, 0x7A3), (0x125, 23, 0x880),
    ]

    /// The slot-record offset a current-settings byte mirrors, when the alignment covers it.
    public static func mirroredRel(ofLive offset: Int) -> Int? {
        for s in liveMirror where (s.live..<s.live + s.length).contains(offset) { return s.rel + offset - s.live }
        return nil
    }

    /// Where the current-settings block keeps its copy of a slot-record offset, when the alignment covers it.
    public static func liveOffset(ofRel rel: Int) -> Int? {
        for s in liveMirror where (s.rel..<s.rel + s.length).contains(rel) { return s.live + rel - s.rel }
        return nil
    }
}

// The X100VI (fw 1.10) whole-camera settings file, "FUJIFILMX-BACKUP": header, checksum, C1–C7 decode, safe patcher.
// Offline only: this file never talks to a camera (FujiCamera.getSettingsFile / putSettingsFile move the bytes).
//
// Transport and checksum (docs/FUJIFILM-PROTOCOL.md §2.10, §4.6):
//   - Desktop backup/restore moves the file verbatim: backup = GetObjectInfo(0) + GetObject(0); restore =
//     SendObjectInfo([0,0], 1076-byte ObjectInfo, format 0x5000) + SendObject. The file's checksum appears to be
//     computed and validated by the camera, not the computer (hypothesis); the "0100" version at 0x10 is checked first.
//   - The X100VI file checksum's incremental update (stored' = stored + Δcovered) was hardware-verified on an X100VI
//     fw 1.31 over USB for edits inside slot records (2026-12-03/04, docs §4.8); excluding the two volatile spans gives a
//     constant K across all fw 1.31 downloads of one body. Edits outside slot records remain a hypothesis.
//     BLESlotWriter refuses modified settings writes on real hardware until independent evidence validates it.
// Slot geometry and look encodings: ble/maps/x100vi-fw110.json (verified against PTP read-back). The non-look per-slot
// fields here are helios' X-T5 offsets moved by the X100VI's measured shift; all but three are hypotheses until a
// one-setting diff on the X100VI confirms them, so patching them needs `allowHypothesis`.
import Foundation

public enum SettingsFileError: Error, LocalizedError, CustomStringConvertible, Equatable, Sendable {
    case invalid(String)

    public var description: String {
        switch self {
        case .invalid(let why): "Settings file: \(why)"
        }
    }

    public var errorDescription: String? { description }
}

public struct FujiSettingsFile: Sendable, Equatable {
    public static let magic = Array("FUJIFILMX-BACKUP".utf8)
    public static let model = "X100VI"

    /// A mapped settings-file layout: the header fields and size that select it, and the firmware it was mapped on.
    /// Mirrors ble/fuji_ble/x100vi_settings.py `LAYOUTS`. Only a listed layout is decoded or patched; any other file is
    /// "not mapped yet" (`probe` still describes it, read-only). Matching here is not an accepted-restore record.
    public struct Layout: Sendable, Equatable, Codable {
        public var model: String
        /// Header bytes 0x10..<0x14.
        public var version: String
        public var size: Int
        /// Header u32 at 0x98.
        public var payloadStart: Int
        /// Firmware whose real files this layout was mapped from (BLE decoder eligibility follows it).
        public var firmware: [String]
        public var evidence: String

        public var key: String { "\(model)-\(version)-\(size)@0x\(String(payloadStart, radix: 16, uppercase: true))" }
    }

    /// Every mapped layout. A new one is added only from a real camera-made file of that firmware, its probe and a
    /// correlation of its slots against PTP read-back; never from size alone.
    public static let layouts: [Layout] = [
        Layout(model: "X100VI", version: "0100", size: 70524, payloadStart: 0xA8, firmware: ["1.10"],
               evidence: "ble/maps/x100vi-fw110.json: real fw 1.10 backups, slot fields checked against PTP read-back"),
    ]

    public static func layout(model: String, version: String, size: Int, payloadStart: Int) -> Layout? {
        layouts.first { $0.model == model && $0.version == version && $0.size == size && $0.payloadStart == payloadStart }
    }

    /// The fw 1.10 file's size (progress bars, fixtures). Same value as before the table existed.
    public static let fw110Size = layouts[0].size
    public static let checksumOffset = 0x108
    public static let slotStride = 0x400
    public static let nameRel = 0x1E5
    public static let nameFieldLength = 26
    public static let nameMaxLength = 25
    /// The X-T5 refuses a restore when the seven names total more than about this (helios); assume the same here.
    public static let nameBudget = 95

    public let bytes: [UInt8]
    public let version: String
    public let payloadStart: Int
    public let payloadLength: Int
    /// Absolute start of C1…C7 (the last seven 0x400-aligned blocks; C1 = 0xF800 on fw 1.10).
    public let anchors: [Int]
    /// The mapped layout this file matched.
    public let layout: Layout

    public init(_ data: Data) throws { try self.init(bytes: [UInt8](data)) }

    public init(bytes b: [UInt8]) throws {
        guard b.count > 0xA8, Array(b[0..<16]) == Self.magic else { throw SettingsFileError.invalid("not a FUJIFILMX-BACKUP file") }
        let version = String(decoding: b[0x10..<0x14], as: UTF8.self)
        let model = Self.cString(b, 0x14, 32)
        let start = Int(LE.u32(b, 0x98)), length = Int(LE.u32(b, 0xA0))
        guard start + length == b.count else { throw SettingsFileError.invalid("header payload length doesn't match the file size (truncated?)") }
        guard let layout = Self.layout(model: model, version: version, size: b.count, payloadStart: start) else {
            throw SettingsFileError.invalid(Self.notMapped(model: model, version: version, size: b.count, payloadStart: start))
        }
        let last = (b.count - 1) / Self.slotStride * Self.slotStride
        bytes = b
        self.version = version
        payloadStart = start
        payloadLength = length
        anchors = (0..<7).map { last - (6 - $0) * Self.slotStride }
        self.layout = layout
    }

    /// The refusal for a file outside `layouts`: what it is, what is mapped, and the read-only way to look at it.
    static func notMapped(model: String, version: String, size: Int, payloadStart: Int) -> String {
        let known = layouts.map { "\($0.model) v\($0.version) \($0.size) bytes @0x\(String($0.payloadStart, radix: 16, uppercase: true)) (fw \($0.firmware.joined(separator: "/")))" }
        return "not mapped yet: \(model.isEmpty ? "unnamed" : model) v\(version), \(size) bytes, payload @0x\(String(payloadStart, radix: 16, uppercase: true)). "
            + "Mapped layouts: \(known.joined(separator: "; ")). Nothing is decoded or patched; `fuji settings-probe <file>` describes it read-only"
    }

    static func cString(_ b: [UInt8], _ o: Int, _ limit: Int) -> String {
        let end = b[o..<min(b.count, o + limit)].firstIndex(of: 0) ?? min(b.count, o + limit)
        return String(decoding: b[o..<end], as: UTF8.self)
    }

    public var data: Data { Data(bytes) }

    // MARK: Checksum

    public var storedChecksum: UInt16 { LE.u16(bytes, Self.checksumOffset) }

    /// Σ of every payload byte except the 4-byte field at 0x108.
    public var coveredSum: Int {
        var s = 0
        for i in payloadStart..<bytes.count where !(Self.checksumOffset..<Self.checksumOffset + 4).contains(i) { s += Int(bytes[i]) }
        return s
    }

    /// K in stored = (coveredSum + K) mod 2¹⁶. Compare across captures; equality alone does not prove which bytes are covered.
    public var checksumConstant: UInt16 { UInt16(truncatingIfNeeded: Int(storedChecksum) - coveredSum) }

    /// Candidate checksum under the incremental-sum hypothesis. Not evidence that the camera will accept it.
    public static func expectedChecksum(original: FujiSettingsFile, patchedBytes: [UInt8]) throws -> UInt16 {
        let p = try FujiSettingsFile(bytes: patchedBytes)
        return UInt16(truncatingIfNeeded: Int(original.storedChecksum) + p.coveredSum - original.coveredSum)
    }

    // MARK: Slots

    public func name(slot: Int) -> String {
        let at = anchors[slot - 1] + Self.nameRel
        return Self.cString(bytes, at, Self.nameFieldLength)
    }

    public var names: [String] { (1...7).map { name(slot: $0) } }

    /// The parts of the look this decoder reads (the full map is ble/maps/x100vi-fw110.json).
    public struct Look: Sendable, Equatable {
        public var filmSimCode: Int?
        public var dynamicRange: Int?
        public var highlight: Double
        public var shadow: Double
        public var sharpness: Int
        public var clarity: Int
        public var noiseReduction: Int
        public var colorChrome: Int
        public var colorChromeFxBlue: Int
        public var kelvin: Int
        /// The WB mode byte as stored (X-T5 code table: 0 Auto, 3 Daylight, 0x0A Kelvin …).
        public var whiteBalanceRaw: Int
    }

    /// PTP film-sim code → X100VI blob code (ble/fuji_ble/correlate.py `X100VI_FILM_SIM`; 7 observed, rest inferred).
    public static let filmSimToBlob: [Int: Int] = [
        1: 1, 2: 4, 3: 2, 4: 14, 5: 13, 6: 9, 7: 11, 8: 10, 9: 12, 10: 6, 11: 15, 12: 22, 13: 24, 14: 23, 15: 25,
        16: 19, 17: 16, 18: 20, 19: 17, 20: 18,
    ]

    public func look(slot: Int) -> Look {
        let a = anchors[slot - 1]
        let film = Int(bytes[a + 0x64])
        let dr = [0: 0, 1: 100, 2: 200, 3: 400][Int(bytes[a + 0x74])]
        return Look(
            filmSimCode: Self.filmSimToBlob.first(where: { $0.value == film })?.key, dynamicRange: dr,
            highlight: Double(bytes[a + 0x7B]) * 0.5 - 2, shadow: Double(bytes[a + 0x7D]) * 0.5 - 2,
            sharpness: 4 - Int(bytes[a + 0x79]), clarity: Int(bytes[a + 0x2E]) - 6, noiseReduction: Int(bytes[a + 0x2B]) - 4,
            colorChrome: Int(bytes[a + 0x7F]), colorChromeFxBlue: Int(bytes[a + 0x80]),
            kelvin: Int(LE.u16(bytes, a - 0x74)), whiteBalanceRaw: Int(bytes[a - 0x0F]))
    }

    /// A per-slot setting outside the look.
    public struct SlotField: Sendable {
        public enum Status: String, Sendable { case verified, consistent, hypothesis }
        public var key: String
        public var rel: Int
        public var codes: [Int: String]
        public var status: Status
        public var evidence: String
    }

    static let xt5 = "helios X-T5 map"
    /// Writable single-byte per-slot behaviour fields (X100VI fw 1.31 verified + remaining hypotheses).
    public static let slotFields: [SlotField] = [
        SlotField(key: "image_size", rel: 0x2F, codes: [0: "L", 1: "M", 2: "S"], status: .consistent,
                  evidence: "\(xt5) +0x26 moved +9 like NR/clarity; 0 = L on 7/7 with D18E = L 3:2"),
        SlotField(key: "aspect_ratio", rel: 0x31, codes: [1: "3:2", 2: "16:9", 3: "1:1"], status: .consistent,
                  evidence: "\(xt5) +0x28 +9; 1 = 3:2 on 7/7 with D18E = L 3:2"),
        SlotField(key: "image_quality", rel: 0x32, codes: [0: "Fine", 1: "Normal", 2: "Fine+RAW", 3: "Normal+RAW", 4: "RAW"],
                  status: .verified, evidence: "\(xt5) +0x29 +9; Fine+RAW/Normal+RAW verified on X100VI fw 1.31 via USB restore + D18F read-back (2026-12-03)"),
        SlotField(key: "af_mode", rel: 0x84, codes: [2: "Single point", 3: "Zone", 0: "Wide/Tracking"], status: .verified,
                  evidence: "verified on X100VI fw 1.31 (2026-12-03): Zone → Single point moved +0x84 (3 → 2)"),
        SlotField(key: "af_all", rel: 0x88, codes: [0: "Off", 1: "On"], status: .verified,
                  evidence: "verified on X100VI fw 1.31 coded video (2026-12-03): 0 → 1 displayed AF MODE ALL"),
        SlotField(key: "self_timer", rel: 0x9E, codes: [0: "Off", 1: "2s", 2: "10s"], status: .verified,
                  evidence: "verified on X100VI fw 1.31 (2026-12-03): set 2s/10s in menu (1, 2); uploaded 0 read back as 0"),
        SlotField(key: "raw_recording", rel: 0x101, codes: [0: "Uncompressed", 1: "Lossless compressed", 2: "Compressed"],
                  status: .verified, evidence: "verified on X100VI fw 1.31 coded video (2026-12-03): 1 → 0 switched Lossless to Uncompressed"),
        SlotField(key: "heif", rel: 0x103, codes: [0: "JPEG", 1: "HEIF"], status: .verified,
                  evidence: "verified on X100VI fw 1.31 coded video (2026-12-04): 0 → 1 switched JPEG to HEIF"),
    ] + SettingsMap.behaviourKeys.compactMap { key in
        SettingsMap.slotField(key).flatMap { f -> SlotField? in
            guard case .codes(let codes) = f.encoding, f.length == 1 else { return nil }
            let status: SlotField.Status = switch f.status {
            case .verifiedHW: .verified
            case .consistent: .consistent
            case .hypothesis, .implausible: .hypothesis
            }
            return SlotField(key: f.key, rel: f.rel, codes: codes, status: status, evidence: f.evidence)
        }
    }

    /// Image quality's RAW family, as the X-T5 stores it beside the menu index (helios): JPEG only, RAW+JPEG, RAW only.
    /// A change of family also needs the companion byte, whose X100VI offset is only a candidate (SettingsMap, −0x4B).
    static func rawFamily(imageQuality raw: Int) -> Int? { [0: 0, 1: 0, 2: 2, 3: 2, 4: 1][raw] }

    public static func slotField(_ key: String) -> SlotField? { slotFields.first { $0.key == key } }

    /// Raw byte and decoded name of a per-slot field.
    public func value(_ key: String, slot: Int) -> (raw: Int, name: String)? {
        guard let f = Self.slotField(key) else { return nil }
        let raw = Int(bytes[anchors[slot - 1] + f.rel])
        return (raw, f.codes[raw] ?? "?raw=\(raw)")
    }

    // MARK: Patch

    public enum Edit: Sendable, Equatable {
        case name(slot: Int, String)
        /// A per-slot field by name ("Single point") or raw ("raw=2").
        case field(slot: Int, key: String, value: String)
    }

    public struct PatchResult: Sendable {
        public var file: FujiSettingsFile
        public var lines: [String]
        public var allowed: Set<Int>
    }

    /// Apply edits to a camera-made file, fix the checksum incrementally, and check the round trip. Throws instead
    /// of returning anything the camera might misread.
    public func patched(_ edits: [Edit], allowHypothesis: Bool = false) throws -> PatchResult {
        var out = bytes
        var lines: [String] = []
        var allowed = Set<Int>()
        func slotAnchor(_ s: Int) throws -> Int {
            guard (1...7).contains(s) else { throw SettingsFileError.invalid("slot \(s) is not 1…7") }
            return anchors[s - 1]
        }
        for e in edits {
            switch e {
            case .name(let s, let name):
                let a = try slotAnchor(s)
                guard !name.isEmpty, name.count <= Self.nameMaxLength, name.unicodeScalars.allSatisfy({ (0x20..<0x7F).contains($0.value) }) else {
                    throw SettingsFileError.invalid("name \"\(name)\": 1…\(Self.nameMaxLength) printable ASCII characters")
                }
                let at = a + Self.nameRel
                let old = Self.cString(out, at, Self.nameFieldLength)
                var field = Array(name.utf8)
                field += [UInt8](repeating: 0, count: Self.nameFieldLength - field.count)
                out.replaceSubrange(at..<at + Self.nameFieldLength, with: field)
                allowed.formUnion(at..<at + Self.nameFieldLength)
                lines.append("C\(s) name \"\(old)\" → \"\(name)\"")
            case .field(let s, let key, let value):
                let a = try slotAnchor(s)
                guard let f = Self.slotField(key) else { throw SettingsFileError.invalid("unknown per-slot field \(key)") }
                if f.status == .hypothesis && !allowHypothesis {
                    throw SettingsFileError.invalid("\(key) is a hypothesis (X-T5 offset moved to the X100VI, unconfirmed); pass allowHypothesis")
                }
                let raw: Int
                if value.lowercased().hasPrefix("raw="), let r = Int(value.dropFirst(4)) {
                    raw = r
                } else if let r = f.codes.first(where: { $0.value.lowercased() == value.lowercased() })?.key {
                    raw = r
                } else {
                    throw SettingsFileError.invalid("\(key): \"\(value)\" isn't one of \(f.codes.values.sorted()) (or raw=N)")
                }
                guard (0...255).contains(raw) else { throw SettingsFileError.invalid("\(key): raw \(raw) doesn't fit a byte") }
                let at = a + f.rel
                if key == "image_quality", raw != Int(out[at]),
                   Self.rawFamily(imageQuality: raw) == nil || Self.rawFamily(imageQuality: raw) != Self.rawFamily(imageQuality: Int(out[at])) {
                    throw SettingsFileError.invalid("image_quality \(f.codes[Int(out[at])] ?? "raw \(out[at])") → \(f.codes[raw] ?? "raw \(raw)") "
                        + "switches between RAW+JPEG, JPEG-only and RAW-only. On the X-T5 that also moves a companion byte; its X100VI "
                        + "offset is only a candidate (-0x4B), so this edit is refused until that byte is confirmed")
                }
                lines.append("C\(s) \(key) \(f.codes[Int(out[at])] ?? "raw \(out[at])") → \(f.codes[raw] ?? "raw \(raw)")"
                    + (f.status == .hypothesis ? "  [HYPOTHESIS]" : ""))
                out[at] = UInt8(raw)
                allowed.insert(at)
            }
        }
        let interim = try FujiSettingsFile(bytes: out)
        let total = interim.names.reduce(0) { $0 + $1.count }
        guard total <= Self.nameBudget else {
            throw SettingsFileError.invalid("the seven names would total \(total) characters; restores refuse above ~\(Self.nameBudget)")
        }
        let sum = try Self.expectedChecksum(original: self, patchedBytes: out)
        out[Self.checksumOffset] = UInt8(sum & 0xFF)
        out[Self.checksumOffset + 1] = UInt8(sum >> 8)
        let fixed = try FujiSettingsFile(bytes: out)
        lines.append(String(format: "checksum 0x%04X → 0x%04X (incremental 16-bit byte sum @ 0x108)", storedChecksum, sum))
        let problems = Self.validate(original: self, patched: fixed, allowed: allowed)
        guard problems.isEmpty else { throw SettingsFileError.invalid("round-trip check failed: " + problems.joined(separator: "; ")) }
        return PatchResult(file: fixed, lines: lines, allowed: allowed)
    }

    /// Problems with `patched` as an edit of camera-made `original`; empty = consistent.
    public static func validate(original: FujiSettingsFile, patched: FujiSettingsFile, allowed: Set<Int>? = nil) -> [String] {
        var problems: [String] = []
        if original.bytes.count != patched.bytes.count || original.bytes[0..<original.payloadStart] != patched.bytes[0..<patched.payloadStart] {
            problems.append("size or header changed")
        }
        if original.bytes[checksumOffset + 2..<checksumOffset + 4] != patched.bytes[checksumOffset + 2..<checksumOffset + 4] {
            problems.append("the checksum field's high half changed")
        }
        if let want = try? expectedChecksum(original: original, patchedBytes: patched.bytes), want != patched.storedChecksum {
            problems.append(String(format: "checksum 0x%04X, expected 0x%04X", patched.storedChecksum, want))
        }
        if let allowed {
            let stray = (0..<min(original.bytes.count, patched.bytes.count)).filter {
                original.bytes[$0] != patched.bytes[$0] && !allowed.contains($0) && !(checksumOffset..<checksumOffset + 2).contains($0)
            }
            if !stray.isEmpty { problems.append("bytes changed outside the edits at " + stray.prefix(8).map { String(format: "0x%X", $0) }.joined(separator: ", ")) }
        }
        for a in patched.anchors {
            let field = Array(patched.bytes[a + nameRel..<a + nameRel + nameFieldLength])
            if !Self.isZeroPaddedASCII(field) {
                problems.append(String(format: "name field at 0x%X isn't a zero-padded ASCII name", a + nameRel))
            }
        }
        return problems
    }
}

// MARK: - Probe (read-only, any FUJIFILMX-BACKUP file)

extension FujiSettingsFile {
    /// Printable ASCII, then zeros to the end of the field (an empty name passes).
    static func isZeroPaddedASCII(_ field: [UInt8]) -> Bool {
        let text = field.prefix { $0 != 0 }
        return text.count < field.count && field[text.count...].allSatisfy { $0 == 0 }
            && text.allSatisfy { (0x20..<0x7F).contains($0) }
    }

    /// A settings file's structure, mapped or not: header, payload, the checksum under the current additive model, and
    /// whether seven records counted back from the end carry names where the X100VI fw 1.10 map puts them (+0x1E5).
    /// It reports; it never authorizes a patch or a write. Never holds the serial; names only when asked.
    public struct Probe: Sendable, Equatable, Codable {
        public struct Record: Sendable, Equatable, Codable {
            public var slot: Int
            public var anchor: Int
            public var nameOffset: Int
            public var nameLength: Int
            /// Printable ASCII (at most 25) then zeros across the whole 26-byte field.
            public var zeroPaddedASCII: Bool
            /// Only with `includeNames`: slot names can be personal.
            public var name: String?
        }

        public var magicOK: Bool
        public var size: Int
        public var version: String
        public var model: String
        public var payloadStart: Int
        public var payloadLength: Int
        public var lengthConsistent: Bool
        /// The mapped layout it matches (`Layout.key`), or nil: not mapped yet.
        public var layout: String?
        /// The observed checksum position. Older serialized probes may omit it.
        public var checksumOffset: Int?
        /// Only the X100VI hypothesis includes the high half, payload sum and K = stored − sum (mod 2¹⁶).
        public var checksumStored: Int?
        public var checksumHighHalf: Int?
        public var payloadSum16: Int?
        public var checksumConstant: Int?
        /// Seven 0x400 records counted back from the end of the file (C1…C7 under the fw 1.10 geometry).
        public var records: [Record]
        /// All seven name fields are zero-padded ASCII.
        public var namesPlausible: Bool
        public var notes: [String]
    }

    public static func probe(_ data: Data, includeNames: Bool = false) -> Probe {
        let b = [UInt8](data)
        let h = SettingsFileHeader(data)
        var p = Probe(magicOK: h.magicOK, size: b.count, version: h.version, model: h.model, payloadStart: h.payloadStart,
                      payloadLength: h.payloadLength, lengthConsistent: h.lengthConsistent, layout: nil, checksumStored: nil,
                      checksumHighHalf: nil, payloadSum16: nil, checksumConstant: nil, records: [], namesPlausible: false, notes: [])
        guard h.magicOK, b.count > 0xA8 else {
            p.notes.append("not a FUJIFILMX-BACKUP file (or shorter than its 0xA8-byte header)")
            return p
        }
        p.layout = layout(model: h.model, version: h.version, size: b.count, payloadStart: h.payloadStart)?.key
        if !h.lengthConsistent { p.notes.append("header payload length doesn't match the file size (truncated?)") }
        // X-E5 and X100VI backups can have identical geometry but different checksum and name fields.
        // No whole-payload constant was established on the X-E5. Never interpret 0x108 or the
        // X100VI name bytes on this model, including on unsupported file revisions.
        if h.model == "X-E5" {
            guard XE5FilmDial.matches(h) else {
                p.notes.append("Unknown X-E5 backup layout. Checksum and slot fields skipped.")
                return p
            }
            p.checksumOffset = XE5FilmDial.checksumOffset
            p.checksumStored = Int(LE.u16(b, XE5FilmDial.checksumOffset))
            p.notes.append("X-E5 checksum position reported on firmware 1.12. Firmware and checksum validity cannot be inferred from the header.")
            p.notes.append("C-bank decoding unavailable. If the camera runs 1.12, inspect FS1–FS3 with fuji settings-map <file.dat> --experimental-xe5 --firmware 1.12.")
            return p
        }
        if p.layout == nil { p.notes.append("not mapped yet: no layout in FujiSettingsFile.layouts has this model, version, size and payload start") }
        if h.payloadStart >= 0xA8, h.payloadStart <= checksumOffset, checksumOffset + 4 <= b.count {
            var sum = 0
            for i in h.payloadStart..<b.count where !(checksumOffset..<checksumOffset + 4).contains(i) { sum += Int(b[i]) }
            let stored = Int(LE.u16(b, checksumOffset))
            p.checksumOffset = checksumOffset
            p.checksumStored = stored
            p.checksumHighHalf = Int(LE.u16(b, checksumOffset + 2))
            p.payloadSum16 = sum & 0xFFFF
            p.checksumConstant = (stored - sum) & 0xFFFF
        } else {
            p.notes.append(String(format: "the checksum field at 0x%X is outside this payload; no checksum model applies", checksumOffset))
        }
        let last = (b.count - 1) / slotStride * slotStride
        let first = last - 6 * slotStride
        guard first >= max(0xA8, h.payloadStart), last + nameRel + nameFieldLength <= b.count else {
            p.notes.append("too small for seven 0x400 records with a name field at +0x1E5 counted back from the end")
            return p
        }
        p.records = (0..<7).map { k in
            let anchor = first + k * slotStride, at = anchor + nameRel
            let field = Array(b[at..<at + nameFieldLength])
            let text = field.prefix { $0 != 0 }
            // A name is at most 25 characters: a real field always ends in at least one zero.
            return Probe.Record(slot: k + 1, anchor: anchor, nameOffset: at, nameLength: text.count,
                                zeroPaddedASCII: text.count < nameFieldLength && isZeroPaddedASCII(field),
                                name: includeNames ? String(decoding: text, as: UTF8.self) : nil)
        }
        p.namesPlausible = p.records.allSatisfy(\.zeroPaddedASCII)
        if !p.namesPlausible {
            p.notes.append("some records counted back from the end have no zero-padded ASCII name at +0x1E5: the fw 1.10 geometry doesn't fit as is")
        }
        return p
    }

    /// Several camera-made files of one body: the same K on all of them = the additive model explains every file.
    public static func probeChecksumAgreement(_ probes: [Probe]) -> String? {
        let ks = probes.compactMap(\.checksumConstant)
        guard probes.count >= 2, ks.count == probes.count else { return nil }
        return Set(ks).count == 1
            ? String(format: "same K = 0x%04X on all %d files: the additive 16-bit sum explains each of them", ks[0], ks.count)
            : "K differs between files (" + ks.map { String(format: "0x%04X", $0) }.joined(separator: ", ")
                + "): some changing bytes fall outside the sum, as on the X100VI 1.10 captures; no patch model is implied"
    }
}

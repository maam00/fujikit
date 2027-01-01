// Still-photo dial only. The three X-E5 film slots are independent of the C1–C7 banks.
// Community hardware observations from bethings, X-E5 1.12, FujiKit #46:
// https://github.com/zgrimz/fujifilm-ptp-reference/issues/2
// https://github.com/zgrimz/fujifilm-ptp-reference/blob/main/docs/12-settings-file.md
import Foundation

/// Experimental offline edits to a copy of a camera-made file. This is deliberately separate from
/// FujiSettingsFile.layouts, the C-bank patcher and the camera write gates.
public struct XE5FilmDial: Sendable {
    public enum Slot: String, CaseIterable, Sendable {
        case fs1 = "FS1", fs2 = "FS2", fs3 = "FS3"

        fileprivate var index: Int { switch self { case .fs1: 0; case .fs2: 1; case .fs3: 2 } }
    }
    static let checksumOffset = 0x120
    private let bytes: [UInt8]

    static func matches(_ header: SettingsFileHeader) -> Bool {
        header.magicOK && header.model == "X-E5" && header.version == "0100"
            && header.size == 70_524 && header.payloadStart == 0xA8 && header.lengthConsistent
    }

    /// Opt in with the firmware read from the camera. The backup cannot confirm firmware.
    /// Based on a single owner report. This Swift implementation has only been tested offline.
    public init(_ data: Data, experimentalFirmware firmware: String) throws {
        guard firmware == "1.12", Self.matches(SettingsFileHeader(data)) else {
            throw SettingsFileError.invalid("Expected a complete X-E5 backup from firmware 1.12.")
        }
        bytes = Array(data)
    }

    // Use one table for both directions. Only the owner-reported film, WB and priority
    // modes are represented. Unmapped values can be inspected but never guessed on edit.
    private struct Field {
        let address: Int
        let codes: [Int: JSONValue]
        init(_ address: Int, _ codes: [Int: JSONValue]) {
            self.address = address
            self.codes = codes
        }

        static func labels(_ address: Int, _ values: [Int: String]) -> Self {
            Self(address, values.mapValues(JSONValue.string))
        }

        static func steps(_ address: Int, _ range: ClosedRange<Int>, _ encode: (Int) -> Int) -> Self {
            Self(address, Dictionary(uniqueKeysWithValues: range.map { (encode($0), .int($0)) }))
        }

        func read(_ bytes: [UInt8]) -> JSONValue {
            let raw = Int(bytes[address])
            return codes[raw] ?? .string("Unknown (\(raw))")
        }

        func code(_ value: JSONValue) -> UInt8? {
            guard let code = codes.first(where: { $0.value == value })?.key else { return nil }
            return UInt8(exactly: code)
        }
    }

    private static let toneCodes = Dictionary(uniqueKeysWithValues: (0...12).map { raw in
        (raw, raw.isMultiple(of: 2) ? JSONValue.int(raw / 2 - 2) : .double(Double(raw - 4) / 2))
    })
    private static let colorCodes = [10, 9, 7, 8, 0, 6, 5, 4, 3]
    private static let shiftEntry = [0: 0, 10: 6, 3: 7]

    private static func selectors(_ i: Int) -> [String: Field] {
        [
            "film_sim": .labels(0x7C7 + 3 * i, [15: "Classic Chrome", 16: "Classic Neg", 17: "Nostalgic Neg", 22: "Acros"]),
            "white_balance": .labels(0x879C + i, [0: "Auto", 3: "Daylight", 10: "Kelvin"]),
            "grain_strength": .labels(0x87DE + i, [0: "Strong", 1: "Weak", 2: "Off"]),
        ]
    }

    // Mode-specific addresses are selected after applying the requested modes.
    private static func fields(_ i: Int, _ b: [UInt8]) -> [String: Field] {
        let effects = [0: "Off", 1: "Weak", 2: "Strong"]
        var fields: [String: Field] = [
            "enabled": Field(0x86C4 + i, [0: .bool(false), 1: .bool(true)]),
            "noise_reduction": .steps(0x87A2 + i, -4...4) { $0 + 4 },
            "clarity": .steps(0x87A8 + i, -5...5) { $0 + 6 },
            "dynamic_range": .labels(0x87B7 + i, [0: "Auto", 1: "DR100", 2: "DR200", 3: "DR400"]),
            "dr_priority": .labels(0x87BD + i, [4: "Off"]),
            "sharpness": .steps(0x87C6 + i, -4...4) { 4 - $0 },
            "highlight": Field(0x87CC + i, toneCodes),
            "shadow": Field(0x87D2 + i, toneCodes),
            "color_chrome": .labels(0x87D8 + i, effects),
            "color_chrome_fx_blue": .labels(0x87DB + i, effects),
            "smooth_skin": .labels(0x87E4 + i, effects),
        ]
        if b[0x87DE + i] < 2 {
            fields["grain_size"] = .labels(0x87E1 + i, [0: "Small", 1: "Large"])
        }
        switch b[0x7C7 + 3 * i] {
        case 22:
            fields["mono_warm_cool"] = .steps(0x87AB + i, -18...18) { 18 - $0 }
            fields["mono_magenta_green"] = .steps(0x87B1 + i, -18...18) { 18 - $0 }
        case 15...17:
            fields["color"] = .steps(0x87C0 + i, -4...4) { colorCodes[$0 + 4] }
        default: break
        }
        if let n = shiftEntry[Int(b[0x879C + i])] {
            fields["wb_shift_r"] = .steps(0x87E8 + 12 * n + i, -9...9) { 9 - $0 }
            fields["wb_shift_b"] = .steps(0x87EE + 12 * n + i, -9...9) { 9 - $0 }
        }
        return fields
    }

    /// Stored settings for one still-photo dial position. Inactive color, tint and shifts are omitted.
    public func settings(for slot: Slot) -> [String: JSONValue] {
        let i = slot.index
        var values = Self.selectors(i).mapValues { $0.read(bytes) }
        for (key, field) in Self.fields(i, bytes) { values[key] = field.read(bytes) }
        if bytes[0x879C + i] == 10 { values["kelvin"] = .int(Int(LE.u16(bytes, 0x8790 + 2 * i))) }
        return values
    }

    /// A JSON object keyed by FS1, FS2 and/or FS3. Each value is a partial set
    /// of menu settings. The caller keeps the original backup for rollback.
    public func patched(plan: Data) throws -> Data {
        // Redacted files can be inspected, but cannot be used as restore candidates.
        _ = try FujiCamera.restoreHeader(Data(bytes))
        let members = try RecipeExchange.checkSyntax(plan, maximumDepth: 2)
        let edits = try JSONDecoder().decode([String: [String: JSONValue]].self, from: plan)
        guard !edits.isEmpty, members == edits.count + edits.values.reduce(0, { $0 + $1.count }) else {
            throw SettingsFileError.invalid("Empty film dial plan or duplicate key.")
        }
        var out = bytes
        var allowed = Set<Int>()
        func put(_ address: Int, _ value: UInt8) {
            allowed.insert(address)
            out[address] = value
        }
        for (name, requests) in edits {
            guard let slot = Slot(rawValue: name), !requests.isEmpty else {
                throw SettingsFileError.invalid("Provide settings for FS1, FS2 or FS3.")
            }
            let i = slot.index
            var pending = requests
            func apply(_ fields: [String: Field]) throws {
                for (key, field) in fields {
                    guard let value = pending.removeValue(forKey: key) else { continue }
                    guard let code = field.code(value) else {
                        throw SettingsFileError.invalid("Unsupported \(name) value for \(key).")
                    }
                    put(field.address, code)
                }
            }
            try apply(Self.selectors(i))
            try apply(Self.fields(i, out))
            if out[0x87BD + i] != 4, !Set(requests.keys).isDisjoint(with: ["dynamic_range", "highlight", "shadow"]) {
                throw SettingsFileError.invalid("Set dr_priority to Off before editing dynamic range or tones on \(name).")
            }
            if let value = pending.removeValue(forKey: "kelvin") {
                guard out[0x879C + i] == 10, let k = value.intValue,
                      (2500...10000).contains(k), k.isMultiple(of: 10) else {
                    throw SettingsFileError.invalid("Use a Kelvin white balance with 2500–10000 K in steps of 10.")
                }
                put(0x8790 + 2 * i, UInt8(truncatingIfNeeded: k))
                put(0x8791 + 2 * i, UInt8(k >> 8))
            } else if requests["white_balance"] == .string("Kelvin"), bytes[0x879C + i] != 10 {
                throw SettingsFileError.invalid("Supply kelvin when switching to Kelvin white balance.")
            }
            guard pending.isEmpty else {
                throw SettingsFileError.invalid("Unsupported or inactive \(name) field(s): \(pending.keys.sorted().joined(separator: ", ")).")
            }
        }

        // Only the incremental rule is supported. Do not use the X100VI payload sum.
        let offset = Self.checksumOffset
        let delta = allowed.reduce(0) { $0 + Int(out[$1]) - Int(bytes[$1]) }
        let checksum = UInt16(truncatingIfNeeded: Int(LE.u16(bytes, offset)) + delta)
        out[offset] = UInt8(truncatingIfNeeded: checksum)
        out[offset + 1] = UInt8(checksum >> 8)
        for address in bytes.indices where bytes[address] != out[address] {
            guard allowed.contains(address) || address == offset || address == offset + 1 else {
                throw SettingsFileError.invalid("Unexpected change outside the film dial edits.")
            }
        }
        let data = Data(out)
        let verified = try Self(data, experimentalFirmware: "1.12")
        for slot in Slot.allCases {
            guard let requested = edits[slot.rawValue] else { continue }
            let result = verified.settings(for: slot)
            guard requested.allSatisfy({ result[$0.key] == $0.value }) else {
                throw SettingsFileError.invalid("The requested \(slot.rawValue) values did not round-trip.")
            }
        }
        return data
    }
}

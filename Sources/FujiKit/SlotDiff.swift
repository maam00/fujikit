// SlotDiff: human- and agent-friendly diffing across C1-C7 banks, backups, and recipe plans.
import Foundation

/// Decoded slot settings in stable key order for display, JSON output, and field-by-field diffing.
public struct SlotFields: Codable, Equatable, Sendable {
    public let slot: Int
    public let name: String
    public let filmSim: String
    public let isMonochrome: Bool
    public let dynamicRange: String
    public let grain: String
    public let colorChrome: String
    public let colorChromeFxBlue: String
    public let smoothSkin: String
    public let whiteBalance: String
    public let kelvin: Int?
    public let wbShiftR: Int
    public let wbShiftB: Int
    public let highlight: Double
    public let shadow: Double
    public let color: Double
    public let sharpness: Double
    public let noiseReduction: Int
    public let clarity: Double
    /// What the slot stores for image quality (D18F): "RAW+FINE", "RAW+NORMAL", or "code:N" for a code without a
    /// hardware-verified name. Read-only: never written, never part of a recipe (nil there), not part of a diff.
    public let imageQuality: String?
    /// D18F as the camera reports it.
    public let imageQualityCode: Int?
    /// What the slot stores for image size (D18E): "L 3:2" or "code:N". Read-only, as above.
    public let imageSize: String?
    /// D18E as the camera reports it.
    public let imageSizeCode: Int?

    enum CodingKeys: String, CodingKey {
        case slot, name, grain, kelvin, highlight, shadow, color, sharpness, clarity
        case imageQuality = "image_quality"
        case imageQualityCode = "image_quality_code"
        case imageSize = "image_size"
        case imageSizeCode = "image_size_code"
        case filmSim = "film_sim"
        case isMonochrome = "is_monochrome"
        case dynamicRange = "dynamic_range"
        case colorChrome = "color_chrome"
        case colorChromeFxBlue = "color_chrome_fx_blue"
        case smoothSkin = "smooth_skin"
        case whiteBalance = "white_balance"
        case wbShiftR = "wb_shift_r"
        case wbShiftB = "wb_shift_b"
        case noiseReduction = "noise_reduction"
    }

    public init(snapshot: SlotSnapshot) {
        let v = snapshot.values
        let simNames = Dictionary(uniqueKeysWithValues: FilmSimulation.allCases.map { ($0.code, $0.rawValue) })
        let wbNames = Dictionary(uniqueKeysWithValues: WhiteBalance.allCases.map { ($0.code, $0.rawValue) })
        let grainNames = Dictionary(uniqueKeysWithValues: Grain.allCases.map { ($0.effect, $0.rawValue) })
        let effectNames = Dictionary(uniqueKeysWithValues: Effect.allCases.map { ($0.level, $0.rawValue) })
        let drNames = Dictionary(uniqueKeysWithValues: DynamicRange.allCases.map { ($0.level, $0.rawValue) })

        self.slot = snapshot.slot
        self.name = snapshot.name
        self.filmSim = simNames[v.filmSimulation] ?? "code:\(v.filmSimulation)"
        self.isMonochrome = v.isMonochrome
        self.dynamicRange = drNames[v.dynamicRange] ?? "Auto/Unknown"
        self.grain = grainNames[v.grainEffect] ?? "code:\(v.grainEffect)"
        self.colorChrome = effectNames[v.colorChrome] ?? "code:\(v.colorChrome)"
        self.colorChromeFxBlue = effectNames[v.colorChromeFxBlue] ?? "code:\(v.colorChromeFxBlue)"
        self.smoothSkin = effectNames[v.smoothSkin] ?? "code:\(v.smoothSkin)"
        self.whiteBalance = wbNames[v.whiteBalance] ?? String(format: "0x%04X", v.whiteBalance)
        self.kelvin = v.whiteBalance == FujiWB.colorTemp ? v.wbColorTemp : nil
        self.wbShiftR = v.wbShiftR
        self.wbShiftB = v.wbShiftB
        self.highlight = v.highlightTone
        self.shadow = v.shadowTone
        self.color = v.color
        self.sharpness = v.sharpness
        self.noiseReduction = v.noiseReduction
        self.clarity = v.clarity
        self.imageQualityCode = snapshot.imageQualityCode
        self.imageQuality = snapshot.imageQualityCode.map(FujiImageQuality.label)
        self.imageSizeCode = snapshot.imageSizeCode
        self.imageSize = snapshot.imageSizeCode.map(FujiImageSize.label)
    }

    public init(slot: Int, recipe: Recipe) {
        self.slot = slot
        self.name = recipe.slotName
        self.filmSim = recipe.filmSim.rawValue
        self.isMonochrome = recipe.filmSim.isMonochrome
        self.dynamicRange = recipe.dynamicRange.rawValue
        self.grain = recipe.grain.rawValue
        self.colorChrome = recipe.colorChrome.rawValue
        self.colorChromeFxBlue = recipe.colorChromeFxBlue.rawValue
        self.smoothSkin = Effect.off.rawValue
        self.whiteBalance = recipe.whiteBalance.rawValue
        self.kelvin = recipe.whiteBalance == .kelvin ? (recipe.kelvin != 0 ? recipe.kelvin : 5500) : nil
        self.wbShiftR = recipe.wbShiftR
        self.wbShiftB = recipe.wbShiftB
        self.highlight = recipe.highlight
        self.shadow = recipe.shadow
        self.color = recipe.filmSim.isMonochrome ? 0 : Double(recipe.color)
        self.sharpness = Double(recipe.sharpness)
        self.noiseReduction = recipe.noiseReduction
        self.clarity = Double(recipe.clarity)
        self.imageQuality = nil
        self.imageQualityCode = nil
        self.imageSize = nil
        self.imageSizeCode = nil
    }

    /// Ordered key/value pairs for comparison and display.
    public var orderedPairs: [(key: String, value: String)] {
        let wbDisplay = kelvin.map { "\(whiteBalance) (\($0)K)" } ?? whiteBalance
        let colorOnly = isMonochrome
        return [
            ("name", name),
            ("film_sim", filmSim),
            ("dynamic_range", dynamicRange),
            ("grain", grain),
            ("color_chrome", colorOnly ? "n/a (mono)" : colorChrome),
            ("color_chrome_fx_blue", colorOnly ? "n/a (mono)" : colorChromeFxBlue),
            ("smooth_skin", smoothSkin),
            ("white_balance", wbDisplay),
            ("wb_shift", colorOnly ? "n/a (mono)" : "R\(signedInt(wbShiftR)) B\(signedInt(wbShiftB))"),
            ("highlight", signedNum(highlight)),
            ("shadow", signedNum(shadow)),
            ("color", colorOnly ? "n/a (mono)" : signedNum(color)),
            ("sharpness", signedNum(sharpness)),
            ("noise_reduction", signedInt(noiseReduction)),
            ("clarity", signedNum(clarity)),
        ]
    }
}

private func signedInt(_ x: Int) -> String { x > 0 ? "+\(x)" : "\(x)" }
private func signedNum(_ x: Double) -> String { x > 0 ? "+\(jsNumber(x))" : jsNumber(x) }

/// Result of comparing C1-C7 against each other to spot setting drift across banks.
public struct CrossSlotDiff: Codable, Equatable, Sendable {
    public struct VaryingField: Codable, Equatable, Sendable {
        public let field: String
        public let values: [String: String]

        public init(field: String, values: [String: String]) {
            self.field = field
            self.values = values
        }
    }

    public let slotCount: Int
    public let slots: [SlotFields]
    public let shared: [String: String]
    public let varying: [VaryingField]

    enum CodingKeys: String, CodingKey {
        case slots, shared, varying
        case slotCount = "slot_count"
    }

    public func formattedText() -> String {
        var lines: [String] = []
        lines.append("Slots (\(slotCount)):")
        for s in slots {
            let wb = s.kelvin.map { "\(s.whiteBalance) \($0)K" } ?? s.whiteBalance
            lines.append("  C\(s.slot) \"\(s.name)\": \(s.filmSim), \(s.dynamicRange), \(wb)")
        }
        if !shared.isEmpty {
            lines.append("")
            lines.append("Shared across all \(slotCount) slots:")
            for k in shared.keys.sorted() {
                if let v = shared[k] {
                    lines.append("  \(k): \(v)")
                }
            }
        }
        if varying.isEmpty {
            lines.append("")
            lines.append("All \(slotCount) slots have identical settings.")
        } else {
            lines.append("")
            lines.append("Differs across slots:")
            for item in varying {
                let row = slots.map { "C\($0.slot)=\(item.values["C\($0.slot)"] ?? "?")" }.joined(separator: "  ")
                lines.append("  \(item.field): \(row)")
            }
        }
        return lines.joined(separator: "\n")
    }
}

/// Result of comparing two slot sets (for example, live camera vs. backup or recipe plan).
public struct PairwiseSlotDiff: Codable, Equatable, Sendable {
    public struct FieldChange: Codable, Equatable, Sendable {
        public let field: String
        public let before: String
        public let after: String

        public init(field: String, before: String, after: String) {
            self.field = field
            self.before = before
            self.after = after
        }
    }

    public struct SlotComparison: Codable, Equatable, Sendable {
        public let slot: Int
        public let beforeName: String
        public let afterName: String
        public let identical: Bool
        public let changes: [FieldChange]

        enum CodingKeys: String, CodingKey {
            case slot, identical, changes
            case beforeName = "before_name"
            case afterName = "after_name"
        }
    }

    public let sourceA: String
    public let sourceB: String
    public let identical: Bool
    public let slots: [SlotComparison]

    enum CodingKeys: String, CodingKey {
        case identical, slots
        case sourceA = "source_a"
        case sourceB = "source_b"
    }

    public func formattedText() -> String {
        var lines: [String] = []
        lines.append("Diff: \(sourceA) -> \(sourceB)")
        for s in slots {
            if s.identical {
                lines.append("  C\(s.slot) \"\(s.beforeName)\": identical")
            } else {
                lines.append("  C\(s.slot) \"\(s.beforeName)\" -> \"\(s.afterName)\" (\(s.changes.count) change(s)):")
                for c in s.changes {
                    lines.append("    \(c.field): \(c.before) -> \(c.after)")
                }
            }
        }
        return lines.joined(separator: "\n")
    }
}

public enum SlotDiff {
    /// Compare slots C1-C7 against each other to identify shared settings vs. drift.
    public static func acrossSlots(_ fields: [SlotFields]) -> CrossSlotDiff {
        let sorted = indexed(fields).values.sorted { $0.slot < $1.slot }
        guard let first = sorted.first else {
            return CrossSlotDiff(slotCount: 0, slots: [], shared: [:], varying: [])
        }
        let keys = first.orderedPairs.map(\.key)
        var shared: [String: String] = [:]
        var varying: [CrossSlotDiff.VaryingField] = []

        for key in keys where key != "name" {
            var map: [String: String] = [:]
            var unique = Set<String>()
            for s in sorted {
                let val = s.orderedPairs.first { $0.key == key }?.value ?? "?"
                map["C\(s.slot)"] = val
                unique.insert(val)
            }
            if unique.count == 1, let only = unique.first {
                shared[key] = only
            } else {
                varying.append(.init(field: key, values: map))
            }
        }
        return CrossSlotDiff(slotCount: sorted.count, slots: sorted, shared: shared, varying: varying)
    }

    public static func acrossSlots(_ snapshots: [SlotSnapshot]) -> CrossSlotDiff {
        acrossSlots(snapshots.map(SlotFields.init(snapshot:)))
    }

    // Direct, nonthrowing callers get the first occurrence. File input rejects ambiguity.
    private static func indexed(_ fields: [SlotFields]) -> [Int: SlotFields] {
        Dictionary(fields.map { ($0.slot, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Compare two slot sets field-by-field for every slot present in `after`.
    public static func compare(before: [SlotFields], after: [SlotFields], sourceA: String, sourceB: String) -> PairwiseSlotDiff {
        let beforeMap = indexed(before)
        let sortedAfter = indexed(after).values.sorted { $0.slot < $1.slot }
        var comparisons: [PairwiseSlotDiff.SlotComparison] = []

        for target in sortedAfter {
            guard let cur = beforeMap[target.slot] else {
                let changes = target.orderedPairs.map { PairwiseSlotDiff.FieldChange(field: $0.key, before: "(missing)", after: $0.value) }
                comparisons.append(.init(slot: target.slot, beforeName: "(missing)", afterName: target.name, identical: false, changes: changes))
                continue
            }
            let curPairs = Dictionary(uniqueKeysWithValues: cur.orderedPairs.map { ($0.key, $0.value) })
            var changes: [PairwiseSlotDiff.FieldChange] = []
            for (k, afterVal) in target.orderedPairs {
                let beforeVal = curPairs[k] ?? "?"
                if beforeVal != afterVal {
                    changes.append(.init(field: k, before: beforeVal, after: afterVal))
                }
            }
            comparisons.append(.init(
                slot: target.slot,
                beforeName: cur.name,
                afterName: target.name,
                identical: changes.isEmpty,
                changes: changes
            ))
        }
        return PairwiseSlotDiff(
            sourceA: sourceA,
            sourceB: sourceB,
            identical: comparisons.allSatisfy(\.identical),
            slots: comparisons
        )
    }

    /// Parse any supported FujiKit slot file (SlotBackup JSON, [Recipe], {"looks": [...]}, or {"plan": {"looks": [...]}}).
    public static func loadSlotFields(from data: Data, pathLabel: String) throws -> [SlotFields] {
        if let backup = try? SlotBackup.decode(data), !backup.slots.isEmpty {
            try SlotBackup.validateTargets(backup.slots.map(\.slot), protected: [])
            return backup.slots.map(SlotFields.init(snapshot:))
        }
        let recipes = try parseRecipes(from: data, pathLabel: pathLabel)
        return recipes.enumerated().map { SlotFields(slot: $0.offset + 1, recipe: $0.element) }
    }

    /// Parse recipes from a bare array, single Recipe object, {"looks": [...]}, or {"plan": {"looks": [...]}}.
    public static func parseRecipes(from data: Data, pathLabel: String) throws -> [Recipe] {
        try parseRecipes(from: data, pathLabel: pathLabel, rejectOverflow: false)
    }

    /// A reviewed proposal must never silently truncate its input to the first seven looks.
    public static func parseRecipes(from data: Data, pathLabel: String, rejectOverflow: Bool) throws -> [Recipe] {
        let decoder = JSONDecoder()
        if let single = try? decoder.decode(Recipe.self, from: data) {
            return [single]
        }
        let json = try JSONSerialization.jsonObject(with: data)
        let lookObjects: [Any]
        if let arr = json as? [Any] {
            lookObjects = arr
        } else if let obj = json as? [String: Any], let plan = obj["plan"] as? [String: Any], let arr = plan["looks"] as? [Any] {
            lookObjects = arr
        } else if let obj = json as? [String: Any], let arr = obj["looks"] as? [Any] {
            lookObjects = arr
        } else {
            throw CameraError.invalid("no slots or recipes found in \(pathLabel)")
        }
        if rejectOverflow && lookObjects.count > 7 {
            throw CameraError.invalid("At most seven recipes fit in a proposal.")
        }
        let looks = try lookObjects.prefix(7).map {
            try decoder.decode(Recipe.self, from: JSONSerialization.data(withJSONObject: $0, options: .fragmentsAllowed))
        }
        guard !looks.isEmpty else {
            throw CameraError.invalid("file \(pathLabel) has no recipes")
        }
        return looks
    }
}

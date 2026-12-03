// A plan file that describes whole slots, not only looks: for each slot the look that exists today (a Recipe) and
// "behaviour" fields that only the settings file carries (self-timer, image quality, focus area mode, the AUTO ISO
// presets …). Design note: docs/SETTINGS-FILE-MAP.md §5. Offline only: this turns a downloaded file plus a plan into
// a patched file with the checksum fixed incrementally; nothing here sends anything.
//
//   {"schema": "fujikit.slot-plan.v1",
//    "slots": [{"slot": 1,
//               "look": { …a recipe, as in examples/recipes… },
//               "behaviour": {"self_timer": "Off", "af_mode": "Zone", "auto_iso1_max": "6400"}}]}
//
// Both halves are optional per slot. The look goes through `applyingLooks` (same refusals: an inferred code needs
// allowInferred) and the behaviour through `patched` (same gate: a hypothesis field needs allowHypothesis), so a plan
// can never write a byte those two would refuse.
import Foundation

public struct SlotPlan: Codable, Sendable, Equatable {
    public static let schema = "fujikit.slot-plan.v1"

    public struct Slot: Codable, Sendable, Equatable {
        public var slot: Int
        public var look: Recipe?
        /// Field key → value in the menu's words ("2s", "Fine+RAW", "6400") or `raw=N`. Keys: FujiSettingsFile.slotFields.
        public var behaviour: [String: String]

        public init(slot: Int, look: Recipe? = nil, behaviour: [String: String] = [:]) {
            self.slot = slot
            self.look = look
            self.behaviour = behaviour
        }

        enum CodingKeys: String, CodingKey { case slot, look, behaviour, behavior }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            slot = try c.decode(Int.self, forKey: .slot)
            look = try c.decodeIfPresent(Recipe.self, forKey: .look)
            behaviour = try c.decodeIfPresent([String: String].self, forKey: .behaviour)
                ?? c.decodeIfPresent([String: String].self, forKey: .behavior) ?? [:]
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(slot, forKey: .slot)
            try c.encodeIfPresent(look, forKey: .look)
            if !behaviour.isEmpty { try c.encode(behaviour, forKey: .behaviour) }
        }
    }

    public var schema: String?
    public var slots: [Slot]

    public init(slots: [Slot]) {
        schema = Self.schema
        self.slots = slots
    }
}

extension FujiSettingsFile {
    /// Apply a whole-slot plan to a camera-made file: looks first, then behaviour fields, one incremental checksum,
    /// one round-trip check against the camera's original. Throws before producing anything when the plan names a slot
    /// twice, a key the patcher does not know, a field whose offset is not pinned yet, or anything the two gates refuse.
    public func applyingSlotPlan(_ plan: SlotPlan, allowInferred: Bool = false, allowHypothesis: Bool = false) throws -> PatchResult {
        if let schema = plan.schema, schema != SlotPlan.schema {
            throw SettingsFileError.invalid("slot plan schema \"\(schema)\" isn't \(SlotPlan.schema)")
        }
        var seen = Set<Int>()
        var refused: [String] = []
        for s in plan.slots {
            guard (1...7).contains(s.slot) else { throw SettingsFileError.invalid("slot \(s.slot) is not 1…7") }
            guard seen.insert(s.slot).inserted else { throw SettingsFileError.invalid("the plan names C\(s.slot) twice") }
            for key in s.behaviour.keys.sorted() where Self.slotField(key) == nil {
                if SettingsMap.floating.contains(where: { $0.key == key }) {
                    refused.append("C\(s.slot) \(key): not located on the X100VI yet (its offset is still a window; docs/SETTINGS-FILE-MAP.md)")
                } else if SettingsMap.slotField(key) != nil {
                    refused.append("C\(s.slot) \(key): the map can read it, but a plan cannot set it (a look field belongs in \"look\")")
                } else {
                    refused.append("C\(s.slot) \(key): unknown behaviour key; known: \(Self.slotFields.map(\.key).sorted().joined(separator: ", "))")
                }
            }
        }
        guard refused.isEmpty else {
            throw SettingsFileError.invalid("refusing the plan (nothing written):\n  " + refused.joined(separator: "\n  "))
        }

        var file = self
        var lines: [String] = []
        var allowed = Set<Int>()
        let placements = plan.slots.compactMap { s in s.look.map { LookPlacement(slot: s.slot, recipe: $0) } }
        if !placements.isEmpty {
            let p = try applyingLooks(placements, allowInferred: allowInferred)
            file = p.file
            lines += p.lines.dropLast()      // its own checksum line; one for the whole plan is added below
            allowed.formUnion(p.allowed)
        }
        let edits = plan.slots.flatMap { s in s.behaviour.keys.sorted().map { Edit.field(slot: s.slot, key: $0, value: s.behaviour[$0] ?? "") } }
        if !edits.isEmpty {
            let r = try file.patched(edits, allowHypothesis: allowHypothesis)
            file = r.file
            lines += r.lines.dropLast()
            allowed.formUnion(r.allowed)
        }
        guard !placements.isEmpty || !edits.isEmpty else { throw SettingsFileError.invalid("the plan sets nothing") }
        let total = file.names.reduce(0) { $0 + $1.count }
        guard total <= Self.nameBudget else {
            throw SettingsFileError.invalid("the seven names would total \(total) characters; restores refuse above ~\(Self.nameBudget)")
        }
        // The whole plan against the camera's own file: only planned bytes and the checksum's low half may differ.
        let problems = Self.validate(original: self, patched: file, allowed: allowed)
        guard problems.isEmpty else { throw SettingsFileError.invalid("round-trip check failed: " + problems.joined(separator: "; ")) }
        lines.append(String(format: "checksum 0x%04X → 0x%04X (incremental 16-bit byte sum @ 0x108)", storedChecksum, file.storedChecksum))
        return PatchResult(file: file, lines: lines, allowed: allowed)
    }
}

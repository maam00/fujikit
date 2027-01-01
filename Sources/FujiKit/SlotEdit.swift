// `fuji set`: change one or a few settings of one custom slot, leaving the rest of the slot as it is.
//
// No new write path. The slot is read, the requested fields are changed on the Recipe that describes it, and the
// result goes through `FujiCamera.writeSlot`, the writer `fuji load` uses: same property order, same forcing
// (D-Range Priority Off, Smooth Skin Off), same Kelvin and monochrome rules, same read-back. Before anything is sent,
// the planned writes are compared with what the slot holds now: if any property other than the requested ones would
// change (a slot with D-Range Priority on, a value a recipe can't express), the edit is refused. The slot keeps its
// name unless `name=` is given.
//
// Keys and value spellings are the recipe JSON's (Recipe.CodingKeys). Checks that need no camera run in `parse`;
// checks that need the slot's contents run in `plan`, still before any write.
import Foundation

public enum SlotEdit {
    /// The recipe keys a slot stores. `why` is a note in the recipe file and never reaches the camera.
    public enum Key: String, CaseIterable, Sendable {
        case name
        case filmSim = "film_sim"
        case grain
        case colorChrome = "color_chrome"
        case colorChromeFxBlue = "color_chrome_fx_blue"
        case whiteBalance = "white_balance"
        case kelvin
        case wbShiftR = "wb_shift_r"
        case wbShiftB = "wb_shift_b"
        case dynamicRange = "dynamic_range"
        case highlight, shadow, color, sharpness
        case noiseReduction = "noise_reduction"
        case clarity

        /// The slot property this key decides (nil for the name, which is D18D and handled apart).
        var prop: UInt16? {
            switch self {
            case .name: nil
            case .filmSim: FujiProp.filmSimulation
            case .grain: FujiProp.grain
            case .colorChrome: FujiProp.colorChrome
            case .colorChromeFxBlue: FujiProp.colorChromeFxBlue
            case .whiteBalance: FujiProp.whiteBalance
            case .kelvin: FujiProp.colorTemperature
            case .wbShiftR: FujiProp.wbShiftR
            case .wbShiftB: FujiProp.wbShiftB
            case .dynamicRange: FujiProp.dynamicRange
            case .highlight: FujiProp.highlight
            case .shadow: FujiProp.shadow
            case .color: FujiProp.color
            case .sharpness: FujiProp.sharpness
            case .noiseReduction: FujiProp.highISONR
            case .clarity: FujiProp.clarity
            }
        }

        /// Not written under a black-and-white film simulation (FujiProp.colorOnly).
        var isColorOnly: Bool { prop.map(FujiProp.colorOnly.contains) ?? false }

        /// What the key accepts, for error messages and the help text.
        public var accepts: String {
            switch self {
            case .name: "1–14 printable ASCII characters"
            case .filmSim: FilmSimulation.allCases.map(\.rawValue).joined(separator: ", ")
            case .grain: Grain.allCases.map(\.rawValue).joined(separator: ", ")
            case .colorChrome, .colorChromeFxBlue: Effect.allCases.map(\.rawValue).joined(separator: ", ")
            case .whiteBalance: WhiteBalance.allCases.map(\.rawValue).joined(separator: ", ")
            case .kelvin: "2500…10000 in steps of 10, with white balance Kelvin"
            case .wbShiftR, .wbShiftB: "-9…9"
            case .dynamicRange: DynamicRange.allCases.map(\.rawValue).joined(separator: ", ")
            case .highlight, .shadow: "-2…4 in 0.5 steps"
            case .color, .sharpness, .noiseReduction: "-4…4"
            case .clarity: "-5…5"
            }
        }
    }

    /// The requested changes: only the fields that were given are set.
    public struct Changes: Equatable, Sendable {
        public var name: String?
        public var filmSim: FilmSimulation?
        public var grain: Grain?
        public var colorChrome: Effect?
        public var colorChromeFxBlue: Effect?
        public var whiteBalance: WhiteBalance?
        public var kelvin: Int?
        public var wbShiftR: Int?
        public var wbShiftB: Int?
        public var dynamicRange: DynamicRange?
        public var highlight: Double?
        public var shadow: Double?
        public var color: Int?
        public var sharpness: Int?
        public var noiseReduction: Int?
        public var clarity: Int?
        /// The keys given, in the order given.
        public var keys: [Key] = []

        public init() {}

        public var isEmpty: Bool { keys.isEmpty }

        /// "white_balance=Auto", … in the order given, with the values as they will be written.
        public var assignments: [String] { keys.map { "\($0.rawValue)=\(text($0))" } }

        func text(_ key: Key) -> String {
            func n(_ v: Int?) -> String { v.map(String.init) ?? "" }
            func d(_ v: Double?) -> String { v.map(jsNumber) ?? "" }
            return switch key {
            case .name: name ?? ""
            case .filmSim: filmSim?.rawValue ?? ""
            case .grain: grain?.rawValue ?? ""
            case .colorChrome: colorChrome?.rawValue ?? ""
            case .colorChromeFxBlue: colorChromeFxBlue?.rawValue ?? ""
            case .whiteBalance: whiteBalance?.rawValue ?? ""
            case .kelvin: n(kelvin)
            case .wbShiftR: n(wbShiftR)
            case .wbShiftB: n(wbShiftB)
            case .dynamicRange: dynamicRange?.rawValue ?? ""
            case .highlight: d(highlight)
            case .shadow: d(shadow)
            case .color: n(color)
            case .sharpness: n(sharpness)
            case .noiseReduction: n(noiseReduction)
            case .clarity: n(clarity)
            }
        }
    }

    // MARK: Before the camera: keys, values, ranges

    /// `["white_balance=Auto", "wb_shift_r=2"]` → the changes. Everything that can be checked without the camera is
    /// checked here, and every problem is named in one error: unknown keys, values outside the recipe's ranges, a key
    /// given twice, Kelvin without a number, a number without Kelvin, colour settings with a black-and-white simulation.
    public static func parse(_ assignments: [String]) throws -> Changes {
        var c = Changes()
        var bad: [String] = []
        for a in assignments {
            guard let eq = a.firstIndex(of: "=") else {
                bad.append("\"\(a)\" is not key=value")
                continue
            }
            let keyText = a[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
            let value = a[a.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            guard let key = Key(rawValue: keyText) else {
                bad.append(keyText == "why"
                    ? "why is a note in a recipe file; the camera doesn't store it"
                    : "unknown key \"\(keyText)\" (keys: \(Key.allCases.map(\.rawValue).joined(separator: ", ")))")
                continue
            }
            guard !c.keys.contains(key) else {
                bad.append("\(key.rawValue) is given twice")
                continue
            }
            if set(key, value, on: &c) { c.keys.append(key) } else { bad.append("\(key.rawValue)=\(value) (\(key.accepts))") }
        }
        if c.whiteBalance == .kelvin, c.kelvin == nil, c.keys.contains(.whiteBalance) {
            bad.append("white_balance=Kelvin needs kelvin=<2500…10000> in the same command")
        }
        if let wb = c.whiteBalance, wb != .kelvin, c.kelvin != nil {
            bad.append("kelvin is given with white_balance=\(wb.rawValue); a Kelvin number only exists with white_balance=Kelvin")
        }
        if let sim = c.filmSim, sim.isMonochrome {
            for k in c.keys where k.isColorOnly {
                bad.append("\(k.rawValue) is not written under a black-and-white film simulation (\(sim.rawValue))")
            }
        }
        guard bad.isEmpty else { throw CameraError.invalid(bad.joined(separator: "; ") + ". Nothing was written.") }
        guard !c.isEmpty else { throw CameraError.invalid("Nothing to change: give at least one key=value. Nothing was written.") }
        return c
    }

    /// Store one value; false when it isn't one the key accepts.
    private static func set(_ key: Key, _ value: String, on c: inout Changes) -> Bool {
        func pick<T: CaseIterable & RawRepresentable>(_ type: T.Type) -> T? where T.RawValue == String {
            T.allCases.first { $0.rawValue.lowercased() == value.lowercased() }
        }
        func int(_ range: ClosedRange<Int>, step: Int = 1) -> Int? {
            guard let v = Int(value), range.contains(v), v % step == 0 else { return nil }
            return v
        }
        func half(_ range: ClosedRange<Double>) -> Double? {
            guard let v = Double(value), v.isFinite, range.contains(v), (v * 2).rounded() == v * 2 else { return nil }
            return v
        }
        switch key {
        case .name:
            // The recipe writer's rule (Recipe.slotName): what is given must be exactly what the camera will show.
            guard !value.isEmpty, Recipe.slotName(value) == value else { return false }
            c.name = value
        case .filmSim: c.filmSim = pick(FilmSimulation.self)
        case .grain: c.grain = pick(Grain.self)
        case .colorChrome: c.colorChrome = pick(Effect.self)
        case .colorChromeFxBlue: c.colorChromeFxBlue = pick(Effect.self)
        case .whiteBalance: c.whiteBalance = pick(WhiteBalance.self)
        case .kelvin: c.kelvin = int(2500...10000, step: 10)
        case .wbShiftR: c.wbShiftR = int(-9...9)
        case .wbShiftB: c.wbShiftB = int(-9...9)
        case .dynamicRange: c.dynamicRange = pick(DynamicRange.self)
        case .highlight: c.highlight = half(-2...4)
        case .shadow: c.shadow = half(-2...4)
        case .color: c.color = int(-4...4)
        case .sharpness: c.sharpness = int(-4...4)
        case .noiseReduction: c.noiseReduction = int(-4...4)
        case .clarity: c.clarity = int(-5...5)
        }
        return !c.text(key).isEmpty
    }

    // MARK: With the slot read, before any write

    /// What will be sent for one slot, worked out from the slot as it is now.
    public struct Plan: Equatable, Sendable {
        public var slot: Int
        /// The name the slot will have: its own, unless `name=` was given.
        public var name: String
        /// The slot's look with the changes applied.
        public var recipe: Recipe
        public var values: PresetValues
        /// Every slot property the writer will send, in its order (most carry the value the slot already holds).
        public var writes: [PropWrite]
        /// Those whose bytes will differ from what the slot holds now.
        public var changing: [PropWrite]
        public var nameChanges: Bool

        /// Everything asked for is already there.
        public var isNoOp: Bool { changing.isEmpty && !nameChanges }
    }

    /// Apply `changes` to the slot as read. Throws, with nothing written, when the slot holds something a recipe can't
    /// express, when a change doesn't apply to this slot (a Kelvin number on a slot that isn't on Kelvin, a colour
    /// setting on a black-and-white slot), or when the recipe write would change anything that wasn't asked for.
    public static func plan(_ changes: Changes, on before: SlotSnapshot, model: String? = nil) throws -> Plan {
        let slot = before.slot
        func refuse(_ why: String) -> CameraError { CameraError.invalid("C\(slot): \(why). Nothing was written.") }

        // The slot as a recipe, with the requested enum values standing in for whatever the slot holds there.
        var v = before.values
        if let x = changes.filmSim { v.filmSimulation = x.code }
        if let x = changes.grain { v.grainEffect = x.effect }
        if let x = changes.colorChrome { v.colorChrome = x.level }
        if let x = changes.colorChromeFxBlue { v.colorChromeFxBlue = x.level }
        if let x = changes.whiteBalance { v.whiteBalance = x.code }
        if let x = changes.dynamicRange { v.dynamicRange = x.level }
        guard var recipe = Recipe(name: before.name, values: v) else {
            let f = SlotFields(snapshot: before)
            var what: [String] = []
            if changes.filmSim == nil, FilmSimulation(code: before.values.filmSimulation) == nil { what.append("film simulation \(f.filmSim)") }
            if changes.whiteBalance == nil, WhiteBalance(code: before.values.whiteBalance) == nil { what.append("white balance \(f.whiteBalance)") }
            if changes.dynamicRange == nil, DynamicRange(level: before.values.dynamicRange) == nil { what.append("dynamic range \(f.dynamicRange)") }
            if changes.grain == nil, Grain(effect: before.values.grainEffect) == nil { what.append("grain \(f.grain)") }
            throw refuse("the slot holds a setting a recipe can't express (\(what.isEmpty ? "unknown" : what.joined(separator: ", "))), "
                + "so it can't be changed one setting at a time")
        }

        if recipe.filmSim.isMonochrome {
            let colorOnly = changes.keys.filter(\.isColorOnly).map(\.rawValue)
            guard colorOnly.isEmpty else {
                throw refuse("\(colorOnly.joined(separator: ", ")) \(colorOnly.count == 1 ? "is" : "are") not written under a black-and-white film simulation (\(recipe.filmSim.rawValue))")
            }
        }
        if recipe.whiteBalance == .kelvin {
            if let k = changes.kelvin { recipe.kelvin = k }
        } else {
            guard changes.kelvin == nil else {
                throw refuse("the slot is on white balance \(recipe.whiteBalance.rawValue), not Kelvin; give white_balance=Kelvin with the number")
            }
            recipe.kelvin = 0
        }
        if let x = changes.wbShiftR { recipe.wbShiftR = x }
        if let x = changes.wbShiftB { recipe.wbShiftB = x }
        if let x = changes.highlight { recipe.highlight = x }
        if let x = changes.shadow { recipe.shadow = x }
        if let x = changes.color { recipe.color = x }
        if let x = changes.sharpness { recipe.sharpness = x }
        if let x = changes.noiseReduction { recipe.noiseReduction = x }
        if let x = changes.clarity { recipe.clarity = x }
        let name = changes.name ?? before.name
        recipe.name = name

        // What the recipe writer would send, against what the slot holds. Only the requested properties may differ.
        try CameraCompatibility.requireRecipe(recipe, model: model ?? "")
        var values = PresetValues(recipe: recipe)
        // A targeted edit must not reset an existing monochrome look's tint.
        values.monoWC = v.monoWC
        values.monoMG = v.monoMG
        var current: [UInt16: Data] = [:]
        for p in before.rawProps { current[p.id] = p.bytes }
        let writes = SlotEncoder.writes(for: values, base: before.rawProps, model: model)
        guard !writes.isEmpty else { throw refuse("the slot contains values the writer cannot encode") }
        let changing = writes.filter { w in
            guard let now = current[w.propID] else { return true }
            return now != w.bytes && !FujiCamera.equivalentReadBack(w, now)
        }
        let asked = Set(changes.keys.compactMap(\.prop))
        let stray = changing.filter { !asked.contains($0.propID) }
        guard stray.isEmpty else {
            let list = stray.map { w in
                "\(FujiProp.label(w.propID)) (\(current[w.propID]?.hexString ?? "not readable") → \(w.bytes.hexString))"
            }.joined(separator: ", ")
            throw refuse("writing this through the recipe writer would also change \(list), which was not asked for. "
                + "To replace the whole slot on purpose, use fuji load")
        }
        return Plan(slot: slot, name: name, recipe: recipe, values: values, writes: writes, changing: changing,
                    nameChanges: name != before.name)
    }

    // MARK: The run

    /// What happened, from fresh reads after the write.
    public struct Outcome: Sendable {
        public var slot: Int
        public var before: SlotSnapshot
        /// The slot as read back after the write (the same as `before` when nothing was written).
        public var after: SlotSnapshot
        /// Decoded before → after for every field of the slot that differs.
        public var changes: [PairwiseSlotDiff.FieldChange]
        /// The writer's own report (refusals, read-back notes). Nil when everything asked for was already there and
        /// nothing was written.
        public var report: FujiCamera.WriteReport?
        /// Where the caller kept the backup (nil when nothing was written).
        public var backupPath: String?
        /// Values the slot should hold now but doesn't, from the fresh read (a refused or stepped-down write).
        public var missed: [String]
        /// Properties of the slot that moved although they were not asked for.
        public var stray: [String]
        /// Other slots that no longer equal the backup.
        public var otherSlotsChanged: [Int]

        public var wrote: Bool { report != nil }
        /// The slot reads back exactly as planned, nothing else in it moved, and every other slot is as backed up.
        /// Judged from the read after the write, so a refusal that left the slot as intended (the writer re-sends
        /// values the slot already holds) is a note in `report`, not a failure.
        public var ok: Bool { missed.isEmpty && stray.isEmpty && otherSlotsChanged.isEmpty }
    }

    /// Verified firmware only → read every slot → plan (refusals happen here) → `keepBackup` (must store the backup
    /// durably and return where; nothing is written before it returns) → `FujiCamera.writeSlot` → read every slot again
    /// and compare. Nothing is written when the plan is refused or when the slot already holds what was asked.
    public static func run(
        _ cam: FujiCamera, slot: Int, changes: Changes, keepBackup: @Sendable (SlotBackup) throws -> String,
        log: @Sendable (String) -> Void = { _ in }
    ) async throws -> Outcome {
        guard (1...7).contains(slot) else { throw CameraError.invalid("Slot must be 1–7, got \(slot). Nothing was written.") }
        try CameraCompatibility.requireUSBWrite(model: await cam.model, firmware: await cam.firmware)
        let backup = try await cam.backup()
        guard let before = backup.slots.first(where: { $0.slot == slot }) else {
            throw CameraError.invalid("\(backup.model) has no C\(slot) (it has \(backup.slots.count) custom slots). Nothing was written.")
        }
        let plan = try plan(changes, on: before, model: await cam.model)
        if plan.isNoOp {
            return Outcome(slot: slot, before: before, after: before, changes: [], report: nil, backupPath: nil, missed: [], stray: [],
                           otherSlotsChanged: [])
        }
        try before.requireLosslessRestore(for: backup.model, covering: plan.writes)
        guard backup.hasCameraIdentity else {
            throw CameraError.invalid("C\(slot) lacks a restorable backup or camera identity. Nothing was written.")
        }
        let path = try keepBackup(backup)
        log("backed up C1–C\(backup.slots.count) → \(path)")
        let report = try await cam.writeChecked(before, name: plan.name, values: plan.values)

        let fresh = try await cam.readAll()
        guard let after = fresh.first(where: { $0.slot == slot }) else {
            throw CameraError.invalid("C\(slot) could not be read back after the write. Put it back: the backup is \(path)")
        }
        let asked = Set(changes.keys.compactMap(\.prop))
        var was: [UInt16: Data] = [:]
        for p in before.rawProps { was[p.id] = p.bytes }
        var stray: [String] = []
        for p in after.rawProps where !asked.contains(p.id) {
            // A property the slot didn't give before the write has nothing to be compared with.
            guard let old = was[p.id], old != p.bytes else { continue }
            if p.id == FujiProp.grain, Self.isGrainOff(old), Self.isGrainOff(p.bytes) { continue }
            stray.append("\(FujiProp.label(p.id)) \(old.hexString) → \(p.bytes.hexString)")
        }
        var now: [UInt16: Data] = [:]
        for p in after.rawProps { now[p.id] = p.bytes }
        var missed: [String] = []
        for w in plan.writes {
            let got = now[w.propID]
            if got == w.bytes { continue }
            if let got, FujiCamera.equivalentReadBack(w, got) { continue }
            missed.append("\(FujiProp.label(w.propID)) reads \(got?.hexString ?? "nothing"), not \(w.bytes.hexString)")
        }
        if after.name != plan.name { missed.append("name reads \"\(after.name)\", not \"\(plan.name)\"") }
        let others = backup.slots.filter { old in old.slot != slot && fresh.first(where: { $0.slot == old.slot }) != old }.map(\.slot)
        let diff = SlotDiff.compare(before: [SlotFields(snapshot: before)], after: [SlotFields(snapshot: after)], sourceA: "before", sourceB: "after")
        return Outcome(slot: slot, before: before, after: after, changes: diff.slots.first?.changes ?? [], report: report,
                       backupPath: path, missed: missed, stray: stray, otherSlotsChanged: others)
    }

    /// Grain Off reads back as 1, 6 or 7 (docs/FUJIFILM-PROTOCOL.md §2.7).
    private static func isGrainOff(_ d: Data) -> Bool { [PTPPack.u16(1), PTPPack.u16(6), PTPPack.u16(7)].contains(d) }
}

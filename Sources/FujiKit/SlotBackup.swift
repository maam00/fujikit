// C1–C7 snapshot in the exact JSON shape `npm run cam backup` writes (scripts/cam.ts):
// { "model": "X100VI", "at": "2026-10-09T15:04:05.123Z", "slots": [ { "slot": 1, "name": "…", "props": [ { "id": 53646, "hex": "0b00" } ] } ] }
// Files are interchangeable between the TypeScript tools and fuji / the app.
import Foundation

/// One slot as read from the camera.
public struct SlotSnapshot: Codable, Equatable, Hashable, Sendable {
    public var slot: Int
    public var name: String
    public var props: [Prop]

    public struct Prop: Codable, Equatable, Hashable, Sendable {
        /// Property code as a plain JSON number (e.g. 53650 = 0xD192), as camera.ts writes it.
        public var id: Int
        /// Raw little-endian bytes, lowercase hex.
        public var hex: String

        public init(id: Int, hex: String) {
            self.id = id
            self.hex = hex
        }
    }

    public init(slot: Int, name: String, props: [Prop]) {
        self.slot = slot
        self.name = name
        self.props = props
    }

    public init(slot: Int, name: String, rawProps: [RawProp]) {
        self.init(slot: slot, name: name, props: rawProps.map { Prop(id: Int($0.id), hex: $0.bytes.hexString) })
    }

    /// The props as raw bytes (unparseable hex entries are dropped).
    public var rawProps: [RawProp] {
        props.compactMap { p in
            guard let id = UInt16(exactly: p.id), let bytes = Data(hexString: p.hex) else { return nil }
            return RawProp(id: id, bytes: bytes)
        }
    }

    /// Compare effective settings, including the slot number and name. This is
    /// for readback display only. Backup, drift and restore checks stay exact.
    public func semanticallyEqual(to other: SlotSnapshot) -> Bool {
        guard slot == other.slot, name == other.name else { return false }
        func settings(_ snapshot: SlotSnapshot) -> [UInt16: Data]? {
            var map: [UInt16: Data] = [:]
            for prop in snapshot.rawProps {
                guard prop.bytes.count == 2, map[prop.id] == nil else { return nil }
                map[prop.id] = prop.bytes
            }
            guard map.count == snapshot.props.count else { return nil }
            if let priority = map[FujiProp.dRangePriority], priority != PTPPack.u16(0) {
                for id in FujiProp.priorityLocked { map[id] = nil }
            }
            return map
        }
        guard let lhs = settings(self), let rhs = settings(other), lhs.keys == rhs.keys else { return false }
        return lhs.allSatisfy { id, bytes in
            rhs[id].map { FujiCamera.samePropValue(id, bytes, $0) } == true
        }
    }

    /// Structural checks shared by offline proposals and the CLI restore preflight.
    /// Empty camera names are valid. A PTP string's one-byte length includes the terminator.
    package func isComplete(for model: String) -> Bool {
        guard !name.utf8.contains(0), name.utf16.count < 255,
              FujiCamera.slotName(RawProp(id: FujiProp.name, bytes: PTPPack.string(name))) == name else { return false }
        let raw = rawProps
        let ids = Set(raw.map(\.id))
        guard !raw.isEmpty, ids.count == props.count,
              raw.allSatisfy({ FujiProp.slotBlock.contains($0.id) && $0.bytes.count == 2 }) else { return false }
        let values = PresetValues(props: raw)
        guard values.isEncodable else { return false }
        let required = SlotEncoder.writes(for: values, base: raw, model: model)
        return !required.isEmpty && required.allSatisfy { ids.contains($0.propID) }
    }

    /// Only properties the restore encoder transforms can lose information.
    /// Hidden tint, Kelvin and monochrome color use the saved bytes directly,
    /// as does priority after its temporary Off. Other fields stay in place.
    package func requireLosslessRestore(for model: String) throws {
        try requireLosslessRestore(for: model, covering: nil)
    }

    /// A checked restore can also write saved values hidden by the destination look.
    /// Read-only properties such as image quality are verified but never sent.
    package func requireUndoForRestore(of target: SlotSnapshot, model: String) throws {
        guard target.slot == slot else { throw CameraError.invalid("Mismatched safety backup.") }
        let raw = target.rawProps
        var writes = SlotEncoder.writes(for: target.values, base: raw, model: model)
        var hidden = FujiProp.monoTint
        hidden.insert(FujiProp.colorTemperature)
        if target.values.isMonochrome { hidden.formUnion(FujiProp.colorOnly) }
        for p in raw where hidden.contains(p.id) && !writes.contains(where: { $0.propID == p.id }) {
            writes.append(PropWrite(propID: p.id, bytes: p.bytes))
        }
        try requireLosslessRestore(for: model, covering: writes)
    }

    package func requireLosslessRestore(for model: String, covering writes: [PropWrite]?) throws {
        guard isComplete(for: model) else {
            throw CameraError.invalid("C\(slot) could not be fully backed up. Nothing was written.")
        }
        let raw = rawProps
        let saved = Dictionary(uniqueKeysWithValues: raw.map { ($0.id, $0.bytes) })
        // A complete backup of the old recipe can omit hidden settings used by the new one.
        // For example, switching from Auto WB to Kelvin also writes the stored temperature.
        if let writes {
            guard !writes.isEmpty else { throw CameraError.invalid("No valid slot write plan.") }
            if let missing = writes.first(where: { saved[$0.propID] == nil })?.propID {
                throw CameraError.invalid("C\(slot) lacks a backup of \(FujiProp.label(missing)) (\(hex16(missing))). Nothing was written.")
            }
        }
        let drPriorityOn = saved[FujiProp.dRangePriority].map { $0 != PTPPack.u16(0) } ?? false
        for write in SlotEncoder.writes(for: PresetValues(props: raw), base: raw, model: model) {
            let id = write.propID
            if id == FujiProp.dRangePriority { continue }
            // When D-Range Priority is on (D191 != 0), real cameras report D190=0xFFFF as a placeholder;
            // restore re-enables D191 afterward, so D190=0xFFFF is not DR Auto loss.
            if id == FujiProp.dynamicRange, drPriorityOn, saved[id] == PTPPack.u16(0xffff) { continue }
            guard let bytes = saved[id], !FujiCamera.samePropValue(id, bytes, write.bytes) else { continue }
            let setting = id == FujiProp.dynamicRange && bytes == PTPPack.u16(0xffff)
                ? "dynamic range (DR Auto)" : "\(FujiProp.label(id)) (\(hex16(id))=\(bytes.hexString))"
            throw CameraError.invalid("C\(slot) contains \(setting) which cannot be losslessly restored. Nothing was written.")
        }
    }

    /// What the slot holds, decoded (FilmKit `translatePresetToUI`).
    public var values: PresetValues { PresetValues(props: rawProps) }

    /// The slot as a `Recipe`, when our schema can express it.
    public var recipe: Recipe? { Recipe(name: name, values: values) }

    /// cam.ts `print`: `C3 "Warm Gold"  Classic Chrome · DR400 · …`
    public var line: String { "C\(slot) \"\(name)\"  \(values.summary)" }
}

/// The backup file.
public struct SlotBackup: Codable, Equatable, Sendable {
    public var model: String
    /// ISO-8601 with milliseconds, UTC (JavaScript `toISOString()`).
    public var at: String
    public var serial: String?
    public var firmware: String?
    public var slots: [SlotSnapshot]

    public init(model: String, at: String = SlotBackup.timestamp(), serial: String? = nil, firmware: String? = nil, slots: [SlotSnapshot]) {
        self.model = model
        self.at = at
        self.serial = serial
        self.firmware = firmware
        self.slots = slots
    }

    public static func validateTargets(_ slots: [Int], protected: Set<Int>) throws {
        guard !slots.isEmpty, slots.count <= 7, Set(slots).count == slots.count,
              slots.allSatisfy({ (1...7).contains($0) }) else {
            throw CameraError.invalid("Choose distinct slots from C1 to C7. Nothing was written.")
        }
        guard Set(slots).isDisjoint(with: protected) else {
            throw CameraError.invalid("A chosen slot is protected. Nothing was written.")
        }
    }

    /// A backup without a usable identity cannot serve as an undo, even if two blank fields match.
    package var hasCameraIdentity: Bool {
        guard let serial, let firmware else { return false }
        return BackupIdentity(model: model, serial: serial).hasCameraIdentity &&
            !firmware.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public func requireSameCamera(as fresh: SlotBackup) throws {
        guard hasCameraIdentity, serial == fresh.serial, model == fresh.model, firmware == fresh.firmware else {
            throw CameraError.invalid("This backup needs the same camera and firmware, with a verified serial number. Nothing was written.")
        }
    }

    /// `new Date().toISOString()`.
    public static func timestamp(_ date: Date = Date()) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        f.timeZone = TimeZone(identifier: "UTC")
        return f.string(from: date)
    }

    /// cam.ts `backupPath` stamp: `2026-10-09-15-04-05` (UTC).
    public static func fileStamp(_ date: Date = Date()) -> String {
        String(timestamp(date).prefix(19)).replacingOccurrences(of: ":", with: "-").replacingOccurrences(of: "T", with: "-")
    }

    /// Pretty JSON, 2-space indent like `JSON.stringify(x, null, 2)`.
    public func jsonData() throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        return try enc.encode(self)
    }

    public static func decode(_ data: Data) throws -> SlotBackup {
        try JSONDecoder().decode(SlotBackup.self, from: data)
    }
}

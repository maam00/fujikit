// A proposal binds a review to a camera, a full slot snapshot and an exact encoder plan.
// SHA-256 detects drift, it does not authenticate the reviewer. Approval belongs to the host.
import CryptoKit
import Foundation

public enum LookProposalError: Error, LocalizedError, Equatable, CustomStringConvertible, Sendable {
    case tampered, expired, cameraMismatch(String), stateDrift(String), unverifiedFirmware(String)
    case notStrictSafe([String]), invalid(String)

    public var description: String {
        switch self {
        case .tampered: "Proposal digest does not match the reviewed contents."
        case .expired: "Proposal expired. Prepare a fresh proposal."
        case .cameraMismatch(let why): "Camera mismatch (\(why))."
        case .stateDrift(let why): "Slot state changed (\(why)). Prepare a fresh proposal."
        case .unverifiedFirmware(let why): "USB writes unavailable. \(why)"
        case .notStrictSafe(let fields): "Strict projection refused \(fields.joined(separator: ", "))."
        case .invalid(let why): why
        }
    }
    public var errorDescription: String? { description }
}

public enum LookProposal {
    public enum Kind: String, Codable, Sendable, Equatable { case load, set }

    public struct Policy: Codable, Sendable, Equatable {
        public var allowDRStepDown: Bool
        public var requireStrictProjection: Bool
        /// The executor always enforces the backup barrier, even for less restrictive proposals.
        public var requireBackup: Bool

        public init(allowDRStepDown: Bool = false, requireStrictProjection: Bool = true, requireBackup: Bool = true) {
            self.allowDRStepDown = allowDRStepDown
            self.requireStrictProjection = requireStrictProjection
            self.requireBackup = requireBackup
        }
    }

    public struct CameraBinding: Codable, Sendable, Equatable {
        public var model: String
        public var firmware: String
        public var serialSHA256: String
    }

    public struct PlacementProposal: Codable, Sendable, Equatable {
        public var slot: Int
        public var recipe: Recipe
        public var nameBefore: String?
        public var nameAfter: String
        public var projection: LookProjection.Result
        public var expectedWrites: [String]
    }

    public struct Proposal: Codable, Sendable, Equatable {
        public static let currentSchema = "fujikit.look-proposal.v1"
        public var schema = currentSchema
        public var proposalID: String
        public var kind: Kind
        public var setChanges: [String: String]?
        public var createdAt: String
        public var expiresAt: String
        public var camera: CameraBinding
        public var protectedSlots: [Int]
        public var beforeStateSHA256: String
        public var placements: [PlacementProposal]
        public var policy: Policy
        public var writeAuthorization: LookProjection.WriteAuthorization
        public var proposalDigest: String

        public func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(schema, forKey: .schema)
            try c.encode(proposalID, forKey: .proposalID)
            try c.encode(kind, forKey: .kind)
            try c.encodeIfPresent(setChanges, forKey: .setChanges)
            try c.encode(createdAt, forKey: .createdAt)
            try c.encode(expiresAt, forKey: .expiresAt)
            try c.encode(camera, forKey: .camera)
            try c.encode(protectedSlots, forKey: .protectedSlots)
            try c.encode(beforeStateSHA256, forKey: .beforeStateSHA256)
            try c.encode(placements, forKey: .placements)
            try c.encode(policy, forKey: .policy)
            try c.encode(writeAuthorization, forKey: .writeAuthorization)
            if !proposalDigest.isEmpty { try c.encode(proposalDigest, forKey: .proposalDigest) }
        }

        fileprivate func digest() throws -> String {
            var payload = self
            payload.proposalDigest = ""
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            return hash(try encoder.encode(payload))
        }
    }

    public struct ExecutionReport: Codable, Sendable, Equatable {
        public var proposalID: String
        public var proposalDigest: String
        public var model: String
        public var firmware: String
        public var backupPath: String?
        public var appliedSlots: [Int]
        public var clean: Bool
        public var partialStateWarning: String?
        public var notes: [String]
    }

    private static func hash(_ data: Data) -> String { Data(SHA256.hash(data: data)).hexString }

    public static func serialDigest(_ serial: String) -> String { hash(Data(serial.utf8)) }

    /// Sorted slot and property records. Hex-encoding UTF-8 names makes delimiters unambiguous.
    /// Backup timestamps and camera identity are intentionally outside the state hash.
    public static func stateDigest(for backup: SlotBackup) -> String {
        var text = ""
        for slot in backup.slots.sorted(by: { $0.slot < $1.slot }) {
            text += "\(slot.slot):\(Data(slot.name.utf8).hexString)"
            for p in slot.props.sorted(by: { $0.id < $1.id }) {
                text += ":\(p.id)=\(p.hex.lowercased())"
            }
            text += "\n"
        }
        return hash(Data(text.utf8))
    }

    public static func proposeLoad(
        placements: [FujiSettingsFile.LookPlacement], protectedSlots: Set<Int> = [], against backup: SlotBackup,
        policy: Policy = Policy(), ttl: TimeInterval = 600, now: Date = Date()
    ) throws -> Proposal {
        try propose(.load, placements, protectedSlots, backup, policy, ttl, now)
    }

    public static func proposeSet(
        slot: Int, changes: SlotEdit.Changes, against backup: SlotBackup, protectedSlots: Set<Int> = [],
        policy: Policy = Policy(), ttl: TimeInterval = 600, now: Date = Date()
    ) throws -> Proposal {
        try SlotBackup.validateTargets([slot], protected: protectedSlots)
        guard let before = backup.slots.first(where: { $0.slot == slot }), !changes.isEmpty else {
            throw LookProposalError.invalid("A set proposal needs a backed-up slot and at least one edit.")
        }
        let parsed = try SlotEdit.parse(changes.assignments)
        let plan = try SlotEdit.plan(parsed, on: before, model: backup.model)
        guard plan.name == plan.recipe.slotName else {
            throw LookProposalError.invalid("The recipe writer would rename C\(slot). Specify a camera-safe name explicitly.")
        }
        return try propose(.set, [.init(slot: slot, recipe: plan.recipe)], protectedSlots, backup, policy, ttl, now,
                           setChanges: canonical(parsed), edit: plan)
    }

    private static func canonical(_ changes: SlotEdit.Changes) -> [String: String] {
        var fields: [String: String] = [:]
        for key in changes.keys { fields[key.rawValue] = changes.text(key) }
        return fields
    }

    private static func propose(
        _ kind: Kind, _ placements: [FujiSettingsFile.LookPlacement], _ protected: Set<Int>,
        _ backup: SlotBackup, _ policy: Policy, _ ttl: TimeInterval, _ now: Date,
        setChanges: [String: String]? = nil, edit: SlotEdit.Plan? = nil
    ) throws -> Proposal {
        guard backup.hasCameraIdentity, let serial = backup.serial, let firmware = backup.firmware,
              ttl.isFinite, ttl > 0, now.addingTimeInterval(ttl) < Date.distantFuture else {
            throw LookProposalError.invalid("A camera serial, firmware and positive, finite lifetime are required.")
        }
        let plans = try plan(placements, protected, backup, firmware, policy, edit: edit)
        let camera = CameraBinding(model: backup.model, firmware: firmware, serialSHA256: serialDigest(serial))
        var proposal = Proposal(proposalID: UUID().uuidString, kind: kind, setChanges: setChanges, createdAt: SlotBackup.timestamp(now),
                                expiresAt: SlotBackup.timestamp(now.addingTimeInterval(ttl)), camera: camera,
                                protectedSlots: protected.sorted(), beforeStateSHA256: stateDigest(for: backup),
                                placements: plans, policy: policy, writeAuthorization: plans[0].projection.writeAuthorization,
                                proposalDigest: "")
        proposal.proposalDigest = try proposal.digest()
        return proposal
    }

    private static func plan(
        _ placements: [FujiSettingsFile.LookPlacement], _ protected: Set<Int>, _ backup: SlotBackup,
        _ firmware: String, _ policy: Policy, edit: SlotEdit.Plan?
    ) throws -> [PlacementProposal] {
        try SlotBackup.validateTargets(placements.map(\.slot), protected: protected)
        try CameraCompatibility.requireRecipeModel(backup.model)
        guard policy.requireBackup else { throw LookProposalError.invalid("A durable backup is required.") }
        let known = Set(backup.slots.map(\.slot))
        guard known.count == backup.slots.count, known.isSubset(of: Set(1...7)), protected.isSubset(of: known) else {
            throw LookProposalError.invalid("Invalid or duplicate slot numbers, or a protected slot is missing from the backup.")
        }
        if let count = CameraCompatibility.knownSlotCount(model: backup.model), known != Set(1...count) {
            throw LookProposalError.invalid("Expected a complete C1–C\(count) bank.")
        }
        for slot in backup.slots where !slot.isComplete(for: backup.model) {
            throw LookProposalError.invalid("C\(slot.slot) could not be fully backed up.")
        }
        var hasChanges = false
        var losses: [String] = []
        let result = try placements.sorted { $0.slot < $1.slot }.map { p in
            try p.recipe.validate(for: backup.model)
            guard let before = backup.slots.first(where: { $0.slot == p.slot }) else {
                throw LookProposalError.invalid("Missing C\(p.slot) in the backup.")
            }
            let props = before.rawProps
            let original = Dictionary(uniqueKeysWithValues: props.map { ($0.id, $0.bytes) })
            let drPriorityOn = original[FujiProp.dRangePriority].map { $0 != PTPPack.u16(0) } ?? false
            let recovery = SlotEncoder.writes(for: before.values, base: props, model: backup.model)
            for w in recovery {
                // restore(keepDrPriority: true) reapplies the saved D191 after the temporary Off.
                guard let saved = original[w.propID],
                      FujiCamera.samePropValue(w.propID, w.bytes, saved)
                        || (w.propID == FujiProp.dynamicRange && drPriorityOn && saved == PTPPack.u16(0xffff))
                        || (w.propID == FujiProp.dRangePriority && LiveDRangePriority(bytes: saved) != nil) else {
                    throw LookProposalError.invalid("C\(p.slot) \(hex16(w.propID)) cannot round-trip through restore.")
                }
            }
            // Recipe alone would clear monochrome tint even when only clarity was requested.
            let writes = edit?.writes ?? SlotEncoder.writes(for: p.recipe, base: props, model: backup.model)
            for w in writes {
                guard let saved = original[w.propID] else {
                    throw LookProposalError.invalid("C\(p.slot) lacks the original \(hex16(w.propID)) for recovery.")
                }
                if !FujiCamera.samePropValue(w.propID, w.bytes, saved) { hasChanges = true }
            }
            if before.name != p.recipe.slotName { hasChanges = true }
            let projection = LookProjection.compile(source: .recipe(p.recipe),
                target: .slot(model: backup.model, firmware: firmware, existing: before), slotWrites: writes)
            if policy.requireStrictProjection && !projection.isStrictSafe {
                losses += projection.unresolved.map { "C\(p.slot) \($0.field)" }
            }
            return PlacementProposal(slot: p.slot, recipe: p.recipe, nameBefore: before.name, nameAfter: p.recipe.slotName,
                                     projection: projection, expectedWrites: writes.map(\.description))
        }
        guard hasChanges else { throw LookProposalError.invalid("No slot changes to apply.") }
        if !losses.isEmpty { throw LookProposalError.notStrictSafe(losses) }
        return result
    }

    /// Integrity and expiry only. This offline check cannot authorize execution.
    public static func verifyOffline(_ proposal: Proposal, now: Date = Date()) throws {
        guard proposal.schema == Proposal.currentSchema else { throw LookProposalError.invalid("Unknown proposal schema.") }
        guard try proposal.digest() == proposal.proposalDigest else { throw LookProposalError.tampered }
        try checkExpiry(proposal, now: now)
    }

    private static func checkExpiry(_ proposal: Proposal, now: Date) throws {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let expiry = format.date(from: proposal.expiresAt) ?? ISO8601DateFormatter().date(from: proposal.expiresAt) else {
            throw LookProposalError.invalid("Invalid expiry.")
        }
        guard now <= expiry else { throw LookProposalError.expired }
    }

    public static func verify(_ proposal: Proposal, against currentBackup: SlotBackup, now: Date = Date()) throws {
        _ = try verifiedEdit(proposal, against: currentBackup, now: now)
    }

    /// Rebuild set values from the bound snapshot and typed edits. Loads use the whole recipe.
    private static func verifiedEdit(_ proposal: Proposal, against currentBackup: SlotBackup, now: Date) throws -> SlotEdit.Plan? {
        try verifyOffline(proposal, now: now)
        let camera = proposal.camera
        do { try CameraCompatibility.requireUSBWrite(model: currentBackup.model, firmware: currentBackup.firmware) }
        catch { throw LookProposalError.unverifiedFirmware(error.localizedDescription) }
        guard CameraCompatibility.modelKey(camera.model) == CameraCompatibility.modelKey(currentBackup.model) else {
            throw LookProposalError.cameraMismatch("model")
        }
        guard BLESlotWriter.normalizeFirmware(camera.firmware) == BLESlotWriter.normalizeFirmware(currentBackup.firmware) else {
            throw LookProposalError.cameraMismatch("firmware")
        }
        guard currentBackup.hasCameraIdentity, let serial = currentBackup.serial, serialDigest(serial) == camera.serialSHA256 else {
            throw LookProposalError.cameraMismatch("serial")
        }
        guard stateDigest(for: currentBackup) == proposal.beforeStateSHA256 else {
            throw LookProposalError.stateDrift("the current slots differ from the reviewed backup")
        }
        // Match the reviewed spelling of equivalent model/firmware identifiers in the projection.
        var normalized = currentBackup
        normalized.model = camera.model
        let targets = proposal.placements.map { FujiSettingsFile.LookPlacement(slot: $0.slot, recipe: $0.recipe) }
        let edit: SlotEdit.Plan?
        switch proposal.kind {
        case .set:
            guard targets.count == 1, let fields = proposal.setChanges,
                  let before = normalized.slots.first(where: { $0.slot == targets[0].slot }) else {
                throw LookProposalError.invalid("Expected one slot and typed edits.")
            }
            let changes = try SlotEdit.parse(fields.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" })
            let planned = try SlotEdit.plan(changes, on: before, model: normalized.model)
            guard canonical(changes) == fields, planned.recipe == targets[0].recipe, planned.name == targets[0].recipe.slotName else {
                throw LookProposalError.invalid("Set edits do not match the reviewed placement.")
            }
            edit = planned
        case .load:
            guard proposal.setChanges == nil else { throw LookProposalError.invalid("Unexpected set edits.") }
            edit = nil
        }
        let rebuilt = try plan(targets, Set(proposal.protectedSlots), normalized, camera.firmware, proposal.policy, edit: edit)
        guard proposal.writeAuthorization == .verified, rebuilt == proposal.placements else {
            throw LookProposalError.invalid("Reviewed plan no longer matches the encoder or write authorization.")
        }
        return edit
    }

    /// The caller must have exclusive use of the camera and persist the backup before returning from onBackup.
    public static func execute(
        _ proposal: Proposal, on camera: FujiCamera, allowDRStepDown: Bool = false,
        onBackup: @Sendable (SlotBackup) throws -> Void, now: Date = Date(), clock: @Sendable () -> Date = Date.init
    ) async throws -> ExecutionReport {
        let fresh = try await camera.backup()
        let edit = try verifiedEdit(proposal, against: fresh, now: now)
        try onBackup(fresh)
        var applied: [Int] = []
        var notes: [String] = []
        var phase = ""
        try checkExpiry(proposal, now: clock())
        do {
            // Verification already established canonical slot order.
            for p in proposal.placements {
                phase = "writing C\(p.slot)"
                try Task.checkCancellation()
                guard let before = fresh.slots.first(where: { $0.slot == p.slot }) else {
                    throw LookProposalError.invalid("Missing backup for C\(p.slot).")
                }
                let stepDown = allowDRStepDown && proposal.policy.allowDRStepDown
                let report: FujiCamera.WriteReport
                if let edit {
                    report = try await camera.writeChecked(before, name: edit.name, values: edit.values, allowDRStepDown: stepDown)
                } else {
                    report = try await camera.writeChecked(before, recipe: p.recipe, allowDRStepDown: stepDown)
                }
                if !report.isClean {
                    notes.append(report.line)
                    break
                }
                applied.append(p.slot)
            }
            phase = "checking the full slot bank"
            let afterAll = try await camera.backup()
            notes += drift(proposal, before: fresh, after: afterAll, applied: applied, edit: edit)
        } catch {
            throw LookProposalError.invalid("Stopped while \(phase). Confirmed slots \(applied). State may be partial. Inspect the backup before retrying. \(error)")
        }
        return ExecutionReport(proposalID: proposal.proposalID, proposalDigest: proposal.proposalDigest,
                               model: fresh.model, firmware: fresh.firmware ?? "", backupPath: nil, appliedSlots: applied,
                               clean: notes.isEmpty, partialStateWarning: notes.isEmpty ? nil : "State may be partial. Compare with the backup before retrying.",
                               notes: notes)
    }

    private static func drift(_ proposal: Proposal, before: SlotBackup, after: SlotBackup, applied: [Int], edit: SlotEdit.Plan?) -> [String] {
        var notes: [String] = []
        for old in before.slots {
            let label = (proposal.protectedSlots.contains(old.slot) ? "Protected " : "") + "C\(old.slot)"
            guard let current = after.slots.first(where: { $0.slot == old.slot }) else {
                notes.append("\(label) missing after execution.")
                continue
            }
            // Unattempted and unconfirmed slots have no confirmed changes. Show all deviations there.
            let placement = proposal.placements.first { $0.slot == old.slot && applied.contains(old.slot) }
            let name = placement?.nameAfter ?? old.name
            if !current.name.utf8.elementsEqual(name.utf8) {
                notes.append("\(label) name expected \(String(reflecting: name)), read \(String(reflecting: current.name)).")
            }
            var expected = Dictionary(uniqueKeysWithValues: old.rawProps.map { ($0.id, $0.bytes) })
            let actual = Dictionary(uniqueKeysWithValues: current.rawProps.map { ($0.id, $0.bytes) })
            var written = Set<UInt16>()
            if let placement {
                let writes = edit?.writes ?? SlotEncoder.writes(for: placement.recipe, base: old.rawProps, model: before.model)
                for w in writes {
                    expected[w.propID] = w.bytes
                    written.insert(w.propID)
                }
            }
            for id in Set(expected.keys).union(actual.keys).sorted() where actual[id] != expected[id] {
                if written.contains(id), let a = actual[id], let b = expected[id], FujiCamera.samePropValue(id, a, b) { continue }
                notes.append("\(label) \(hex16(id)) expected \(expected[id]?.hexString ?? "absent"), read \(actual[id]?.hexString ?? "absent").")
            }
        }
        for slot in after.slots where !before.slots.contains(where: { $0.slot == slot.slot }) {
            notes.append("Unexpected C\(slot.slot) after execution.")
        }
        return notes
    }
}

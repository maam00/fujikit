// The USB write bar for firmware and bodies without verified writes (docs/COMPATIBILITY.md "How to Qualify New
// Firmware or a New Body"; the bodies are CameraCompatibility.qualifiableModels). It is the only way a desktop slot
// write reaches them (CameraCompatibility.requireUSBWrite),
// it starts only with the explicit --qualify-unverified-firmware, and every run does the whole bar. "C7" below is
// the body's LAST custom slot: C7 on most bodies, a lower number on a body with fewer slots (FujiCamera.readExistingSlots).
//   1. a fresh backup of every slot, durably kept by the caller before anything is written;
//   2. the test look into C7 only, then every written property and the name read back from a fresh C7 snapshot
//      (Grain Off: 1 written, 1/6/7 read; nothing else may differ, and C7's unwritten properties must not move);
//      with `full`, the same write-and-read-back once per film simulation, white balance, grain and chrome value;
//   3. C7 put back exactly from that backup (FujiCamera.restore, the path fuji restore uses);
//   4. every slot read again and compared with the backup, allowing only equivalent Grain Off codes;
//   5. an evidence record holding outcomes only (no serial, no slot bytes), for an Add Camera issue.
// The restart check is `restartCheck`, run twice: the first run checks the camera still equals the backup and writes
// the test look into C7 again; the camera is switched off and on; the second run finds C7 exactly as written and
// C1–C6 as backed up, puts C7 back and compares all seven slots again.
// A record is evidence for review, never permission: only a reviewed entry in CameraCompatibility.usbVerifiedFirmware
// makes a firmware writable.
import CryptoKit
import Foundation

public enum USBQualification {
    public static let flag = "--qualify-unverified-firmware"
    /// The slot the bar writes on a seven-slot body. The bar itself writes the body's last slot (`Record.targetSlot`).
    public static let slot = 7
    public static let schema = "dialin.camera-hardware-evidence.v1"

    /// Distinctive but harmless, like `fuji write-test`: DR100 (no ISO floor), clarity 0 (no save pause).
    public static let testLook = Recipe(
        name: "DialIn Test", filmSim: .classicChrome, grain: .weakSmall, colorChrome: .weak, colorChromeFxBlue: .off,
        whiteBalance: .daylight, kelvin: 0, wbShiftR: 2, wbShiftB: -3, dynamicRange: .dr100, highlight: -0.5, shadow: 1,
        color: 1, sharpness: -1, noiseReduction: -2, clarity: 0, why: "fuji qualify-usb")

    /// `testLook` as this body can hold it: whole tone steps where half steps are refused. A look the caller
    /// chose themselves is never altered.
    static func adapted(_ look: Recipe, model: String) -> Recipe {
        guard look == testLook, CameraCompatibility.needsWholeToneSteps(model: model) else { return look }
        var out = look
        out.highlight = -1
        return out
    }

    public struct Check: Codable, Equatable, Sendable {
        public enum Result: String, Codable, Sendable { case passed, failed, notRun = "not_run" }
        public var result: Result
        public var detail: String
        public init(_ result: Result, _ detail: String) {
            self.result = result
            self.detail = detail
        }
    }

    /// The four checks of the hardware bar.
    public struct Checks: Codable, Equatable, Sendable {
        public var write: Check
        public var readback: Check
        public var exactRestore: Check
        public var restartPersistence: Check

        enum CodingKeys: String, CodingKey {
            case write, readback, exactRestore = "exact_restore", restartPersistence = "restart_persistence"
        }

        public var currentSessionPassed: Bool { [write, readback, exactRestore].allSatisfy { $0.result == .passed } }
        public var allPassed: Bool { currentSessionPassed && restartPersistence.result == .passed }
    }

    public enum Result: String, Codable, Sendable {
        /// Write, readback and exact restore passed in this session; the restart check has not run.
        case passedCurrentSession = "passed_current_session"
        /// The restart check left the test look in C7: switch the camera off and on, then run it again.
        case restartPending = "restart_pending"
        /// Every check passed, the restart included: a candidate fixture for review.
        case qualified
        case notQualified = "not_qualified"
    }

    /// The evidence record. Outcomes only: no serial, pairing data or raw slot bytes.
    public struct Record: Codable, Equatable, Sendable {
        public var schemaVersion = USBQualification.schema
        public var profile: String
        public var model: String
        public var firmware: String
        public var transport = "usb"
        public var tool = "fuji qualify-usb"
        /// The fuji version that made the record (records from before 0.2.4 don't have it).
        public var toolVersion: String? = MCPServer.serverVersion
        public var host: String
        public var date: String
        /// The command is explicit and needs the camera attached and the owner's flag; the record says so, nothing more.
        public var supervised = true
        public var operatorNote = "the camera's owner, running fuji qualify-usb with the camera attached"
        public var backupBeforeWrite = true
        /// sha256 of the private backup file, so the restart check binds to the same backup. Not the backup itself.
        public var backupSHA256: String
        public var target = "C\(USBQualification.slot)"
        public var testLook: String
        // Older records only identify the test look by its (possibly truncated) name.
        var testLookSHA256: String?
        /// The firmware already had verified writes (a re-check), or not (a qualification).
        public var verifiedBeforeRun: Bool
        public var result: Result
        public var checks: Checks
        /// While the restart check is pending: sha256 of C7 as written (name and every property), never the bytes.
        public var restartProbeSHA256: String?
        /// `--full` only: which values were written and read back one by one, and which were not accepted.
        public var coverage: Coverage?
        public var notCovered = ["other bodies", "values other than the test look", "photographs", "Bluetooth writes", "Linux and Windows hosts"]
        public var privateMaterial = "The raw backup holds the camera's serial and slot bytes; it stays with the owner and is not part of this record."
        public var next: String

        enum CodingKeys: String, CodingKey {
            case schemaVersion = "schema_version", profile, model, firmware, transport, tool, toolVersion = "tool_version", host, date, supervised
            case operatorNote = "operator", backupBeforeWrite = "backup_before_write", backupSHA256 = "backup_sha256", target
            case testLook = "test_look", testLookSHA256 = "test_look_sha256", verifiedBeforeRun = "verified_before_run", result, checks
            case restartProbeSHA256 = "restart_probe_sha256", coverage, notCovered = "not_covered", privateMaterial = "private_material", next
        }

        /// The slot this record's run wrote (from `target`, "C7").
        public var targetSlot: Int { Int(target.dropFirst()) ?? USBQualification.slot }

        public func jsonData() throws -> Data {
            let e = JSONEncoder()
            e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            return try e.encode(self)
        }

        public static func decode(_ data: Data) throws -> Record { try JSONDecoder().decode(Record.self, from: data) }
    }

    /// What `--full` covered: each value written into the target slot with the rest of the test look, then read back
    /// from a fresh snapshot, exactly as the test look itself is.
    public struct Coverage: Codable, Equatable, Sendable {
        public struct Group: Codable, Equatable, Sendable {
            public var passed: [String] = []
            /// "Acros+R: <what the camera did>".
            public var failed: [String] = []
        }

        public var result: Check.Result
        public var filmSimulations = Group()
        public var whiteBalances = Group()
        public var grain = Group()
        public var colorChrome = Group()
        public var colorChromeFxBlue = Group()
        /// Values left out on purpose, with the reason.
        public var skipped: [String] = []

        enum CodingKeys: String, CodingKey {
            case result, filmSimulations = "film_simulations", whiteBalances = "white_balances", grain
            case colorChrome = "color_chrome", colorChromeFxBlue = "color_chrome_fx_blue", skipped
        }

        public var groups: [(name: String, group: Group)] {
            [("film simulations", filmSimulations), ("white balances", whiteBalances), ("grain", grain),
             ("color chrome", colorChrome), ("color chrome FX blue", colorChromeFxBlue)]
        }

        public var passedCount: Int { groups.reduce(0) { $0 + $1.group.passed.count } }
        public var failed: [String] { groups.flatMap { g in g.group.failed.map { "\(g.name): \($0)" } } }
    }

    static let kelvinSkipped = "white balances: Kelvin (this body doesn't report the slot's Kelvin number while it uses another white balance, so it couldn't be put back exactly; run --full with the last slot set to a Kelvin white balance to cover it)"

    /// The `--full` variants: the test look with one value changed at a time. Kelvin only when the backup holds the
    /// slot's Kelvin number (the X100VI reports it under every white balance): without it, it couldn't be restored.
    static func coverageLooks(_ base: Recipe, kelvin: Bool, model: String? = nil) -> [(group: WritableKeyPath<Coverage, Coverage.Group>, label: String, look: Recipe)] {
        var out: [(WritableKeyPath<Coverage, Coverage.Group>, String, Recipe)] = []
        let missing = CameraCompatibility.missingFilmSimulations(model: model)
        for sim in FilmSimulation.allCases where !missing.contains(sim) {
            var look = base
            look.filmSim = sim
            out.append((\.filmSimulations, sim.rawValue, look))
        }
        let noWB = CameraCompatibility.missingWhiteBalances(model: model)
        for wb in WhiteBalance.allCases where (wb != .kelvin || kelvin) && !noWB.contains(wb) {
            var look = base
            look.whiteBalance = wb
            look.kelvin = wb == .kelvin ? 5600 : 0
            out.append((\.whiteBalances, wb == .kelvin ? "Kelvin 5600" : wb.rawValue, look))
        }
        for grain in Grain.allCases {
            var look = base
            look.grain = grain
            out.append((\.grain, grain.rawValue, look))
        }
        for level in Effect.allCases {
            var look = base
            look.colorChrome = level
            out.append((\.colorChrome, level.rawValue, look))
        }
        for level in Effect.allCases {
            var look = base
            look.colorChromeFxBlue = level
            out.append((\.colorChromeFxBlue, level.rawValue, look))
        }
        return out
    }

    public struct Outcome: Sendable {
        public var record: Record
        /// Where the caller kept the backup (local only; never in the record).
        public var backupPath: String?
        /// Exit 0: the bar passed so far (or the restart check is armed). Otherwise the record says what failed.
        public var ok: Bool { record.result != .notQualified }
    }

    struct Identity {
        var model: String
        var firmware: String
        var info: PTPDeviceInfo
        var verified: Bool
    }

    /// Nothing is read or written unless: a body the bar runs on (CameraCompatibility.qualifiableModels), an exact
    /// firmware, a serial, slot editing, and, without verified writes, the explicit flag (otherwise the same refusal
    /// as every other slot write).
    static func admit(_ cam: FujiCamera, qualifyUnverifiedFirmware: Bool) async throws -> Identity {
        let info = await cam.deviceInfo
        let status = try CameraCompatibility.requireUSBWrite(model: info.model, firmware: info.deviceVersion, qualifying: qualifyUnverifiedFirmware)
        guard let firmware = BLESlotWriter.normalizeFirmware(info.deviceVersion) else {
            throw CameraError.invalid("The camera reports firmware \"\(info.deviceVersion)\", not an exact version such as 1.31. Nothing was written.")
        }
        guard !info.serialNumber.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, await cam.canEditSlots else {
            throw CameraError.invalid("The camera's serial number or custom-slot editing could not be established. Nothing was written.")
        }
        let model = info.model.trimmingCharacters(in: .whitespacesAndNewlines)
        return Identity(model: model, firmware: firmware, info: info, verified: status == .verified)
    }

    // Do not touch a slot whose undo would itself fail the restore preflight.
    package static func requireRestorableBank(_ backup: SlotBackup, target: Int) throws {
        guard (1...7).contains(target), backup.slots.map(\.slot) == Array(1...target),
              (CameraCompatibility.knownSlotCount(model: backup.model) ?? target) == target,
              backup.hasCameraIdentity,
              BLESlotWriter.normalizeFirmware(backup.firmware) != nil else {
            throw CameraError.invalid("Qualification needs a complete bank and exact camera identity. Nothing was written.")
        }
        try backup.slots[target - 1].requireLosslessRestore(for: backup.model)
        for slot in backup.slots where !slot.isComplete(for: backup.model) {
            throw CameraError.invalid("C\(slot.slot) could not be fully backed up on this firmware. Nothing was written.")
        }
    }

    // A backup can be complete for the saved look but omit a hidden property
    // the test would overwrite, such as Kelvin or color under a monochrome sim.
    private static func checkedLookHash(_ look: Recipe, target: SlotSnapshot, model: String, full: Bool) throws -> String {
        try look.validate(for: model)
        let base = target.rawProps
        let saved = Set(base.map(\.id))
        let variants = full ? coverageLooks(look, kelvin: saved.contains(FujiProp.colorTemperature), model: model).map(\.look) : []
        let writes = SlotEncoder.writes(for: look, base: base, model: model)
        var required = Set(writes.map(\.propID))
        for variant in variants {
            required.formUnion(SlotEncoder.writes(for: variant, base: base, model: model).map(\.propID))
        }
        if let missing = required.subtracting(saved).min() {
            throw CameraError.invalid("C\(target.slot) lacks a backup of \(FujiProp.label(missing)) (\(hex16(missing))). Nothing was written.")
        }
        // Bind the restart to the effective writes, ignoring non-camera metadata.
        return sha256(Data(([look.slotName] + writes.map(\.description)).joined(separator: "\n").utf8))
    }

    // MARK: The bar

    /// Steps 1–5. Throws only before anything is written; once the write has begun, every failure is in the record.
    /// - Parameter cam: Connected camera for this supervised qualification.
    /// - Parameter look: Test recipe adapted for the selected model.
    /// - Parameter qualifyUnverifiedFirmware: Explicit owner opt-in for supported qualification candidates only.
    /// - Parameter host: Operating system and version for the evidence record. Omit personal identifiers.
    /// - Parameter date: Observation date in YYYY-MM-DD format.
    /// - Parameter log: Local progress messages. Keep paths and camera details private.
    /// - Parameter full: after the test look, also write and read back each film simulation, white balance, grain and
    ///   chrome value into the same slot (`Record.coverage`). It never changes `result`, which the four checks decide.
    /// - Parameter keepBackup: durably saves exactly `data` (the backup's JSON) privately and returns where; it must
    ///   throw if it can't. Nothing is written before it returns.
    public static func run(
        _ cam: FujiCamera, look: Recipe = testLook, full: Bool = false, qualifyUnverifiedFirmware: Bool, host: String,
        date: String = String(SlotBackup.timestamp().prefix(10)),
        keepBackup: @Sendable (SlotBackup, Data) throws -> String, log: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws -> Outcome {
        try await cam.withExclusiveWorkflow { owner in
            try await runReserved(cam, owner: owner, look: look, full: full, qualifyUnverifiedFirmware: qualifyUnverifiedFirmware,
                                  host: host, date: date, keepBackup: keepBackup, log: log)
        }
    }

    private static func runReserved(
        _ cam: FujiCamera, owner: UUID, look: Recipe, full: Bool, qualifyUnverifiedFirmware: Bool, host: String,
        date: String, keepBackup: @Sendable (SlotBackup, Data) throws -> String, log: @Sendable (String) -> Void
    ) async throws -> Outcome {
        let id = try await admit(cam, qualifyUnverifiedFirmware: qualifyUnverifiedFirmware)
        let look = adapted(look, model: id.model)
        try CameraCompatibility.requireRecipe(look, model: id.model)
        log("\(id.model) " + (id.verified ? "firmware \(id.firmware) has verified writes; running the bar as a re-check"
            : "\(CameraCompatibility.readOnlyNotice(firmware: id.firmware)): qualifying it on its last custom slot only"))
        let before = try await cam.readExistingSlots(owner: owner)
        let slot = before.count
        let backup = SlotBackup(model: id.info.model, serial: id.info.serialNumber, firmware: id.info.deviceVersion, slots: before)
        try requireRestorableBank(backup, target: slot)
        let lookHash = try checkedLookHash(look, target: before[slot - 1], model: id.model, full: full)
        let data = try backup.jsonData()
        let path = try keepBackup(backup, data) // Durable barrier: no name or value is written before this returns.
        log("backed up C1–C\(slot) (private file, sha256 \(sha256(data).prefix(12))…); the test uses C\(slot)")
        var record = Record(profile: "\(id.model.filter { !$0.isWhitespace })-\(id.firmware)", model: id.model, firmware: id.firmware,
                            host: host, date: date, backupSHA256: sha256(data), target: "C\(slot)", testLook: look.slotName,
                            testLookSHA256: lookHash, verifiedBeforeRun: id.verified, result: .notQualified,
                            checks: Checks(write: Check(.notRun, "not reached"), readback: Check(.notRun, "not reached"),
                                           exactRestore: Check(.notRun, "not reached"), restartPersistence: Check(.notRun, restartNotRun(slot))),
                            next: "")
        do {
            let written = try await writeAndReadBack(cam, owner: owner, look: look, base: before[slot - 1], slot: slot, log: log)
            record.checks.write = written.write
            record.checks.readback = written.readback
            var expected = written.snapshot
            if full, written.write.result == .passed, written.readback.result == .passed {
                let kelvin = before[slot - 1].rawProps.contains { $0.id == FujiProp.colorTemperature }
                let sweep = try await cover(cam, owner: owner, look: look, from: expected, slot: slot, kelvin: kelvin, log: log)
                record.coverage = sweep.coverage
                expected = sweep.final
                record.notCovered = record.notCovered.map { $0 == "values other than the test look" ? "values other than the test look and those under coverage" : $0 }
            }
            record.checks.exactRestore = try await restoreAndCompare(cam, owner: owner, backup: backup, checking: expected, log: log)
        } catch {
            stopped(&record, error)
        }
        record.result = record.checks.currentSessionPassed ? .passedCurrentSession : .notQualified
        record.next = next(record.result, slot: slot, checks: record.checks)
        return Outcome(record: record, backupPath: path)
    }

    /// `--full`: each variant goes into the slot as a whole look and is read back from a fresh snapshot. A value the
    /// camera refuses, or that reads back differently, is listed as failed and the sweep goes on.
    static func cover(_ cam: FujiCamera, owner: UUID, look: Recipe, from start: SlotSnapshot, slot: Int, kelvin: Bool,
                      log: @Sendable (String) -> Void) async throws -> (coverage: Coverage, final: SlotSnapshot) {
        var coverage = Coverage(result: .passed)
        if !kelvin { coverage.skipped.append(kelvinSkipped) }
        let model = await cam.model
        let missing = CameraCompatibility.missingFilmSimulations(model: model)
        if !missing.isEmpty {
            coverage.skipped.append("film simulations: " + FilmSimulation.allCases.filter(missing.contains).map(\.rawValue).joined(separator: ", ")
                + " (\(model) doesn't have them)")
        }
        let noWB = CameraCompatibility.missingWhiteBalances(model: model)
        if !noWB.isEmpty {
            coverage.skipped.append("white balances: " + WhiteBalance.allCases.filter(noWB.contains).map(\.rawValue).joined(separator: ", ")
                + " (\(model) doesn't have them)")
        }
        var current = start
        for item in coverageLooks(look, kelvin: kelvin, model: model) {
            let r = try await writeAndReadBack(cam, owner: owner, look: item.look, base: current, slot: slot, log: { _ in })
            current = r.snapshot
            if r.write.result == .passed, r.readback.result == .passed {
                coverage[keyPath: item.group].passed.append(item.label)
            } else {
                let why = r.write.result != .passed ? r.write.detail : r.readback.detail
                coverage[keyPath: item.group].failed.append("\(item.label): \(why)")
                coverage.result = .failed
            }
        }
        log("coverage: \(coverage.passedCount) value(s) written and read back" + (coverage.failed.isEmpty ? "" : "; not accepted: \(coverage.failed.count)"))
        return (coverage, current)
    }

    // MARK: Restart check (two runs around a power cycle)

    /// First run (record `passed_current_session`): the camera must be the backed-up body on the same firmware and still
    /// equal the backup; then the test look goes into C7 again and stays there for the power cycle.
    /// Second run (record `restart_pending`), after the camera was switched off and on: C7 must hold exactly what was
    /// written and C1–C6 the backup; then C7 goes back from the backup and all seven slots are compared again.
    /// Resumable guides set `stopOnDrift` so an edit made during the pause cannot be overwritten by recovery.
    public static func restartCheck(
        _ cam: FujiCamera, record input: Record, backup: SlotBackup, backupData: Data, look: Recipe = testLook,
        qualifyUnverifiedFirmware: Bool, stopOnDrift: Bool = false, log: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws -> Outcome {
        try await cam.withExclusiveWorkflow { owner in
            try await restartReserved(cam, owner: owner, record: input, backup: backup, backupData: backupData, look: look,
                                      qualifyUnverifiedFirmware: qualifyUnverifiedFirmware, stopOnDrift: stopOnDrift, log: log)
        }
    }

    private static func restartReserved(
        _ cam: FujiCamera, owner: UUID, record input: Record, backup: SlotBackup, backupData: Data, look: Recipe,
        qualifyUnverifiedFirmware: Bool, stopOnDrift: Bool, log: @Sendable (String) -> Void
    ) async throws -> Outcome {
        guard input.schemaVersion == schema, input.result == .passedCurrentSession || input.result == .restartPending else {
            throw CameraError.invalid("This record is \(input.result.rawValue); the restart check follows a passed qualification run. Nothing was written.")
        }
        guard sha256(backupData) == input.backupSHA256, (try? SlotBackup.decode(backupData)) == backup else {
            throw CameraError.invalid("This backup is not the one the record was made with. Nothing was written.")
        }
        let id = try await admit(cam, qualifyUnverifiedFirmware: qualifyUnverifiedFirmware)
        guard id.model == input.model, id.firmware == input.firmware else {
            throw CameraError.invalid("The record is for \(input.model) \(input.firmware); this camera is \(id.model) \(id.firmware). Nothing was written.")
        }
        try backup.requireSameCamera(as: SlotBackup(model: id.info.model, serial: id.info.serialNumber, firmware: id.info.deviceVersion, slots: []))
        let slot = input.targetSlot
        guard input.target == "C\(slot)", input.backupBeforeWrite, input.checks.currentSessionPassed else {
            throw CameraError.invalid("The record lacks a valid target or a passed current session. Nothing was written.")
        }
        try requireRestorableBank(backup, target: slot)
        let look = adapted(look, model: id.model)
        if input.result == .passedCurrentSession {
            let hash = try checkedLookHash(look, target: backup.slots[slot - 1], model: id.model, full: false)
            guard input.testLook == look.slotName, input.testLookSHA256 == nil || input.testLookSHA256 == hash else {
                throw CameraError.invalid("Use the same test look as the original qualification. Nothing was written.")
            }
        }
        var record = input
        let now = try await cam.readExistingSlots(owner: owner)
        guard now.count == backup.slots.count else {
            throw CameraError.invalid("The camera answers for \(now.count) custom slot(s); the backup holds \(backup.slots.count). Nothing was written.")
        }
        if input.result == .passedCurrentSession {
            let drift = differences(backup.slots, now)
            guard drift.isEmpty else {
                throw CameraError.invalid("The camera no longer matches the backup (\(drift.prefix(6).joined(separator: ", "))). Nothing was written; run the whole qualification again.")
            }
            // The previous restore verified the first run only. Once another write starts,
            // a disconnect must never be reported as a successful restore.
            record.checks.exactRestore = Check(.notRun, "Restart check in progress.")
            do {
                let written = try await writeAndReadBack(cam, owner: owner, look: look, base: now[slot - 1], slot: slot, log: log)
                guard written.write.result == .passed, written.readback.result == .passed else {
                    record.checks.write = written.write
                    record.checks.readback = written.readback
                    record.checks.exactRestore = try await restoreAndCompare(cam, owner: owner, backup: backup, checking: written.snapshot, log: log)
                    record.checks.restartPersistence = Check(.notRun, "Not started: the test look did not read back cleanly before the restart.")
                    record.result = .notQualified
                    record.next = next(.notQualified, slot: slot)
                    return Outcome(record: record)
                }
                record.restartProbeSHA256 = snapshotHash(written.snapshot)
                record.checks.exactRestore = input.checks.exactRestore
                record.checks.restartPersistence = Check(.notRun, "Pending: C\(slot) holds the test look, read back cleanly; switch the camera off and on, then run the restart check again.")
                record.result = .restartPending
            } catch {
                stopped(&record, error)
                record.result = .notQualified
            }
            record.next = next(record.result, slot: slot)
            return Outcome(record: record)
        }
        // Second run, after the power cycle.
        guard let probe = input.restartProbeSHA256 else { throw CameraError.invalid("The pending record has no restart probe. Nothing was written.") }
        let kept = snapshotHash(now[slot - 1]) == probe
        let others = differences(Array(backup.slots.prefix(slot - 1)), Array(now.prefix(slot - 1)))
        record.checks.restartPersistence = kept && others.isEmpty
            ? Check(.passed, "After the camera was switched off and on, C\(slot) still held the test look exactly as written over USB (name and every property) and C1–C\(slot - 1) still matched the backup.")
            : Check(.failed, "After the camera was switched off and on, " + [kept ? nil : "C\(slot) no longer held the test look as written",
                    others.isEmpty ? nil : "other slots differed from the backup (\(others.prefix(6).joined(separator: ", ")))"]
                    .compactMap { $0 }.joined(separator: " and ") + ".")
        record.restartProbeSHA256 = nil
        if stopOnDrift && (!kept || !others.isEmpty) {
            record.result = .notQualified
            record.checks.exactRestore = Check(.notRun, "Skipped to preserve possible changes during the power cycle.")
            record.next = "Settings changed during the restart. No slot was restored. Review the camera and private backup before deciding whether to recover C\(slot)."
            return Outcome(record: record)
        }
        // Invalidate the first session's pass before the final restore can throw.
        record.checks.exactRestore = Check(.notRun, "Restoring after the restart.")
        do {
            let restored = try await restoreAndCompare(cam, owner: owner, backup: backup, checking: now[slot - 1], log: log)
            record.checks.exactRestore = restored.result == .passed
                ? Check(.passed, input.checks.exactRestore.detail + " Re-confirmed after the restart check: C\(slot) put back again and \(allSlots(slot)) matched the backup (allowing equivalent Grain Off codes).")
                : restored
        } catch {
            stopped(&record, error)
        }
        record.result = record.checks.allPassed ? .qualified : .notQualified
        record.next = next(record.result, slot: slot, checks: record.checks)
        return Outcome(record: record)
    }

    // MARK: Steps

    /// Step 2: the look into C7, then an independent C7 snapshot against what the encoder sent.
    static func writeAndReadBack(_ cam: FujiCamera, owner: UUID, look: Recipe, base: SlotSnapshot, slot: Int, log: @Sendable (String) -> Void) async throws
        -> (write: Check, readback: Check, snapshot: SlotSnapshot) {
        let expected = SlotEncoder.writes(for: look, base: base.rawProps, model: await cam.model)
        guard base.slot == slot else { throw CameraError.invalid("Unexpected qualification target.") }
        let report = try await cam.writeQualification(base, recipe: look, owner: owner)
        let write: Check
        if !report.missingResponses.isEmpty {
            write = Check(.failed, "C\(slot) had \(report.missingResponses.count) missing PTP response(s). Readback is checked separately.")
        } else if report.rejected.isEmpty && report.written.count == report.attempted {
            write = Check(.passed, "The test look \"\(look.slotName)\" went into C\(slot) over USB: the name and all \(report.attempted) properties were acknowledged, none refused or stepped down.")
        } else {
            write = Check(.failed, "C\(slot) did not acknowledge the full test look. Refusals or adjustments: \(report.rejected.count).")
        }
        log("Checking C\(slot) with an independent readback")
        let now = try await cam.readSlot(slot, owner: owner)
        // WriteReport diagnostics can contain a private name or raw property bytes. Export
        // counts and the fresh comparison's property labels only, even on a failed run.
        var problems = report.mismatched.isEmpty ? [] : ["initial readback mismatches: \(report.mismatched.count)"]
        if now.name != look.slotName { problems.append("the name reads back differently") }
        let got = Dictionary(now.rawProps.map { ($0.id, $0.bytes) }, uniquingKeysWith: { first, _ in first })
        for w in expected {
            guard let bytes = got[w.propID] else { problems.append("\(hex16(w.propID)) is missing"); continue }
            if bytes != w.bytes && !FujiCamera.equivalentReadBack(w, bytes) { problems.append("\(hex16(w.propID)) differs") }
        }
        let written = Set(expected.map(\.propID))
        let old = Dictionary(base.rawProps.map { ($0.id, $0.bytes) }, uniquingKeysWith: { first, _ in first })
        for id in Set(old.keys).union(got.keys).sorted() where !written.contains(id) && old[id] != got[id] {
            problems.append("\(hex16(id)) changed although the look doesn't write it")
        }
        let readback = problems.isEmpty
            ? Check(.passed, "Every written property and the name read back from a fresh C\(slot) snapshot; only Grain Off may read 6 or 7 for a written 1. C\(slot)'s other properties did not move.")
            : Check(.failed, "C\(slot) read back differently: \(problems.prefix(10).joined(separator: "; ")).")
        log("C\(slot) readback: \(readback.result.rawValue)")
        return (write, readback, now)
    }

    /// Steps 3–4: recover only the tested slot, then compare all slots including untouched properties.
    static func restoreAndCompare(_ cam: FujiCamera, owner: UUID, backup: SlotBackup, checking expected: SlotSnapshot, log: @Sendable (String) -> Void) async throws -> Check {
        let slot = backup.slots.count
        let reports = try await cam.restoreQualification(backup.slots[slot - 1], checking: expected, owner: owner)
        let after = try await cam.readExistingSlots(owner: owner)
        let diffs = differences(backup.slots, after)
        let issues = reports.reduce(0) { $0 + $1.rejected.count + $1.mismatched.count }
        let missing = reports.flatMap(\.missingResponses).count
        var notes: [String] = []
        if issues > 0 { notes.append("restore issues: \(issues)") }
        if missing > 0 { notes.append("\(missing) missing PTP response(s) during restore") }
        log("C\(slot) restore: \(notes.isEmpty ? "clean" : notes.joined(separator: "; ")) · final comparison: \(diffs.isEmpty ? "identical" : diffs.joined(separator: ", "))")
        if notes.isEmpty && diffs.isEmpty {
            return Check(.passed, "C\(slot) was put back from the session's backup; a final read of \(allSlots(slot)) matched that backup (names and every property, allowing equivalent Grain Off codes).")
        }
        notes.append(diffs.isEmpty ? "the final comparison matched" : "the final comparison differs at \(diffs.prefix(10).joined(separator: ", "))")
        return Check(.failed, "Could not confirm exact restore of C\(slot): \(notes.joined(separator: "; ")). Keep the backup.")
    }

    /// Slot-by-slot differences: names and every property's presence and bytes. Labels only, never values.
    public static func differences(_ a: [SlotSnapshot], _ b: [SlotSnapshot]) -> [String] {
        guard a.map(\.slot) == b.map(\.slot) else { return ["the slot lists differ"] }
        var out: [String] = []
        for (x, y) in zip(a, b) {
            if x.name != y.name { out.append("C\(x.slot) name") }
            let px = Dictionary(x.rawProps.map { ($0.id, $0.bytes) }, uniquingKeysWith: { first, _ in first })
            let py = Dictionary(y.rawProps.map { ($0.id, $0.bytes) }, uniquingKeysWith: { first, _ in first })
            for id in Set(px.keys).union(py.keys).sorted() {
                if let vx = px[id], let vy = py[id], FujiCamera.samePropValue(id, vx, vy) { continue }
                if px[id] != py[id] { out.append("C\(x.slot) \(hex16(id))") }
            }
        }
        return out
    }

    /// sha256 over a slot's name and properties sorted by code: the same slot content, the same hash.
    static func snapshotHash(_ s: SlotSnapshot) -> String {
        let text = ([s.name] + s.props.sorted { $0.id < $1.id }.map { "\($0.id):\($0.hex)" }).joined(separator: "\n")
        return sha256(Data(text.utf8))
    }

    package static func sha256(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }

    static func restartNotRun(_ slot: Int) -> String {
        "Not run yet: switch nothing; run fuji qualify-usb --restart-check (it leaves the test look in C\(slot) for one power cycle, then puts C\(slot) back)."
    }

    /// "all seven slots" on a seven-slot body (the words every earlier record uses), "all 4 slots" otherwise.
    static func allSlots(_ count: Int) -> String { count == 7 ? "all seven slots" : "all \(count) slots" }

    /// After a write may have begun: whatever didn't finish is failed, with the reason; no retry, no blind restore.
    static func stopped(_ record: inout Record, _ error: any Error) {
        // Arbitrary errors may include owner paths, identifiers or transport payloads.
        let category = switch error as? CameraError {
        case .disconnected, .noCamera: "connection lost"
        case .timeout: "timeout"
        case .refused: "camera refused an operation"
        case .invalid: "validation failed"
        case .needsUSBMode: "USB mode"
        case .notAuthorized: "permission denied"
        case .transport: "transport error"
        case nil: error is CancellationError ? "cancelled" : "operation failed"
        }
        let why = "Stopped after writing may have begun (\(category)); camera state is not verified."
        if record.checks.write.result == .notRun { record.checks.write = Check(.failed, why) }
        if record.checks.readback.result == .notRun { record.checks.readback = Check(.failed, why) }
        if record.checks.exactRestore.result != .passed { record.checks.exactRestore = Check(.failed, why) }
        if record.checks.restartPersistence.result != .passed { record.checks.restartPersistence = Check(.notRun, why) }
    }

    /// True when `0xd18f` (image quality — never written by FujiKit) is the only mismatch after a clean write.
    /// Confirmed on X-T50 (#26) and X-T30 III (#29): the first write to a never-saved factory slot initializes
    /// `D18F` from the camera's live shooting quality, which restore intentionally never overwrites.
    public static func looksLikeUninitializedSlotImageQuality(_ checks: Checks, slot: Int) -> Bool {
        let d18f = hex16(FujiProp.imageQuality)
        guard checks.write.result == .passed,
              checks.readback.result == .failed,
              checks.exactRestore.result == .failed else { return false }
        return checks.readback.detail == "C\(slot) read back differently: \(d18f) changed although the look doesn't write it."
            && checks.exactRestore.detail.contains("differs at C\(slot) \(d18f).")
    }

    static func next(_ result: Result, slot: Int, checks: Checks? = nil) -> String {
        switch result {
        case .passedCurrentSession:
            return "For the restart check run fuji qualify-usb --restart-check --record <this record> --backup <backup file>; it leaves the test look in C\(slot), you switch the camera off and on, and you run the same command with the record it writes."
        case .restartPending:
            return "Switch the camera off and on now (C\(slot) holds the test look), set USB RAW CONV./BACKUP RESTORE again, then run fuji qualify-usb --restart-check --record <this record> --backup <backup file>."
        case .qualified:
            return "Check that it holds nothing private, then post it in an Add Camera issue at https://github.com/maam00/fujikit/issues/new?template=add_camera.yml (docs/COMPATIBILITY.md). This record authorizes nothing by itself."
        case .notQualified:
            let base = "Not qualified. Keep the backup. Inspect the settings first. To recover only C\(slot), use fuji restore <backup file> --slot \(slot) \(flag) with the private recovery receipt or a matching earlier --record. See docs/QUALIFICATION-GUIDE.md."
            if let checks, looksLikeUninitializedSlotImageQuality(checks, slot: slot) {
                return base + " Tip: 0xd18f (image quality, never written by FujiKit) often changes on a never-saved factory C\(slot) when the camera initializes it from live shooting state (docs/COMPATIBILITY.md). Save C\(slot) once in the camera menu (or match live image quality to C\(slot)) and re-run qualify-usb."
            }
            return base
        }
    }
}

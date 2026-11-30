// The USB write bar for firmware without verified writes (docs/ADD-YOUR-CAMERA.md, docs/COMPATIBILITY.md "Qualify
// new firmware"). It is the only way a desktop slot write reaches such firmware (CameraCompatibility.requireUSBWrite),
// it starts only with the explicit --qualify-unverified-firmware, and every run does the whole bar:
//   1. a fresh backup of C1–C7, durably kept by the caller before anything is written;
//   2. the test look into C7 only, then every written property and the name read back from a fresh C7 snapshot
//      (Grain Off: 1 written, 1/6/7 read; nothing else may differ, and C7's unwritten properties must not move);
//   3. C7 put back exactly from that backup (FujiCamera.restore, the path fuji restore uses);
//   4. all seven slots read again and compared with the backup byte for byte;
//   5. an evidence record holding outcomes only (no serial, no slot bytes), shaped like tests/fixtures/camera/*.hardware.json.
// The restart check is `restartCheck`, run twice: the first run checks the camera still equals the backup and writes
// the test look into C7 again; the camera is switched off and on; the second run finds C7 exactly as written and
// C1–C6 as backed up, puts C7 back and compares all seven slots again.
// A record is evidence for review, never permission: only a reviewed profile (modules/camera/profiles.ts and
// CameraCompatibility.usbVerifiedFirmware) makes a firmware writable.
import CryptoKit
import Foundation

public enum USBQualification {
    public static let flag = "--qualify-unverified-firmware"
    /// The one slot the bar writes.
    public static let slot = 7
    public static let schema = "dialin.camera-hardware-evidence.v1"

    /// Distinctive but harmless, like `fuji write-test`: DR100 (no ISO floor), clarity 0 (no save pause).
    public static let testLook = Recipe(
        name: "DialIn Test", filmSim: .classicChrome, grain: .weakSmall, colorChrome: .weak, colorChromeFxBlue: .off,
        whiteBalance: .daylight, kelvin: 0, wbShiftR: 2, wbShiftB: -3, dynamicRange: .dr100, highlight: -0.5, shadow: 1,
        color: 1, sharpness: -1, noiseReduction: -2, clarity: 0, why: "fuji qualify-usb")

    public struct Check: Codable, Equatable, Sendable {
        public enum Result: String, Codable, Sendable { case passed, failed, notRun = "not_run" }
        public var result: Result
        public var detail: String
        public init(_ result: Result, _ detail: String) {
            self.result = result
            self.detail = detail
        }
    }

    /// The four checks of the hardware bar, under the names modules/camera/profiles.ts `HARDWARE_CHECKS` uses.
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

    /// The evidence record. Outcomes only: tests/modules refuse serials, pairing data and raw slot bytes in a fixture.
    public struct Record: Codable, Equatable, Sendable {
        public var schemaVersion = USBQualification.schema
        public var profile: String
        public var model: String
        public var firmware: String
        public var transport = "usb"
        public var tool = "fuji qualify-usb"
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
        /// The firmware already had verified writes (a re-check), or not (a qualification).
        public var verifiedBeforeRun: Bool
        public var result: Result
        public var checks: Checks
        /// While the restart check is pending: sha256 of C7 as written (name and every property), never the bytes.
        public var restartProbeSHA256: String?
        public var notCovered = ["other bodies", "values other than the test look", "photographs", "Bluetooth writes", "Linux and Windows hosts"]
        public var privateMaterial = "The raw backup holds the camera's serial and slot bytes; it stays with the owner and is not part of this record."
        public var next: String

        enum CodingKeys: String, CodingKey {
            case schemaVersion = "schema_version", profile, model, firmware, transport, tool, host, date, supervised
            case operatorNote = "operator", backupBeforeWrite = "backup_before_write", backupSHA256 = "backup_sha256", target
            case testLook = "test_look", verifiedBeforeRun = "verified_before_run", result, checks
            case restartProbeSHA256 = "restart_probe_sha256", notCovered = "not_covered", privateMaterial = "private_material", next
        }

        public func jsonData() throws -> Data {
            let e = JSONEncoder()
            e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            return try e.encode(self)
        }

        public static func decode(_ data: Data) throws -> Record { try JSONDecoder().decode(Record.self, from: data) }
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

    /// Nothing is read or written unless: a recipe body, an exact firmware, a serial, slot editing, and, for firmware
    /// without verified writes, the explicit flag (otherwise the same refusal as every other slot write).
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

    // MARK: The bar

    /// Steps 1–5. Throws only before anything is written; once the write has begun, every failure is in the record.
    /// - Parameter keepBackup: durably saves exactly `data` (the backup's JSON) privately and returns where; it must
    ///   throw if it can't. Nothing is written before it returns.
    public static func run(
        _ cam: FujiCamera, look: Recipe = testLook, qualifyUnverifiedFirmware: Bool, host: String,
        date: String = String(SlotBackup.timestamp().prefix(10)),
        keepBackup: @Sendable (SlotBackup, Data) throws -> String, log: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws -> Outcome {
        let id = try await admit(cam, qualifyUnverifiedFirmware: qualifyUnverifiedFirmware)
        log("\(id.model) " + (id.verified ? "firmware \(id.firmware) has verified writes; running the bar as a re-check"
            : "\(CameraCompatibility.readOnlyNotice(firmware: id.firmware)): qualifying it on C\(slot) only"))
        var before: [SlotSnapshot] = []
        for s in 1...7 { before.append(try await cam.readSlot(s)) }
        for s in before {
            // Conditional properties may be unreadable while inactive (Kelvin under Auto WB): require what restoring
            // the OLD look needs, as CameraLink.load does.
            let needed = Set(SlotEncoder.writes(for: s.values).map(\.propID))
            guard needed.isSubset(of: Set(s.rawProps.map(\.id))) else {
                throw CameraError.invalid("C\(s.slot) could not be fully backed up on this firmware. Nothing was written.")
            }
        }
        let backup = SlotBackup(model: id.info.model, serial: id.info.serialNumber, firmware: id.info.deviceVersion, slots: before)
        let data = try backup.jsonData()
        let path = try keepBackup(backup, data) // Durable barrier: no name or value is written before this returns.
        log("backed up C1–C7 (private file, sha256 \(sha256(data).prefix(12))…)")
        var record = Record(profile: "\(id.model.filter { !$0.isWhitespace })-\(id.firmware)", model: id.model, firmware: id.firmware,
                            host: host, date: date, backupSHA256: sha256(data), testLook: look.slotName, verifiedBeforeRun: id.verified,
                            result: .notQualified,
                            checks: Checks(write: Check(.notRun, "not reached"), readback: Check(.notRun, "not reached"),
                                           exactRestore: Check(.notRun, "not reached"), restartPersistence: Check(.notRun, restartNotRun)),
                            next: "")
        do {
            let written = try await writeAndReadBack(cam, look: look, base: before[slot - 1], log: log)
            record.checks.write = written.write
            record.checks.readback = written.readback
            record.checks.exactRestore = try await restoreAndCompare(cam, backup: backup, log: log)
        } catch {
            stopped(&record, error)
        }
        record.result = record.checks.currentSessionPassed ? .passedCurrentSession : .notQualified
        record.next = next(record.result)
        return Outcome(record: record, backupPath: path)
    }

    // MARK: Restart check (two runs around a power cycle)

    /// First run (record `passed_current_session`): the camera must be the backed-up body on the same firmware and still
    /// equal the backup; then the test look goes into C7 again and stays there for the power cycle.
    /// Second run (record `restart_pending`), after the camera was switched off and on: C7 must hold exactly what was
    /// written and C1–C6 the backup; then C7 goes back from the backup and all seven slots are compared again.
    public static func restartCheck(
        _ cam: FujiCamera, record input: Record, backup: SlotBackup, backupData: Data, look: Recipe = testLook,
        qualifyUnverifiedFirmware: Bool, log: @escaping @Sendable (String) -> Void = { _ in }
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
        guard backup.slots.map(\.slot) == Array(1...7) else { throw CameraError.invalid("The backup doesn't hold C1–C7. Nothing was written.") }
        var record = input
        var now: [SlotSnapshot] = []
        for s in 1...7 { now.append(try await cam.readSlot(s)) }
        if input.result == .passedCurrentSession {
            let drift = differences(backup.slots, now)
            guard drift.isEmpty else {
                throw CameraError.invalid("The camera no longer matches the backup (\(drift.prefix(6).joined(separator: ", "))). Nothing was written; run the whole qualification again.")
            }
            do {
                let written = try await writeAndReadBack(cam, look: look, base: backup.slots[slot - 1], log: log)
                guard written.write.result == .passed, written.readback.result == .passed else {
                    record.checks.write = written.write
                    record.checks.readback = written.readback
                    record.checks.exactRestore = try await restoreAndCompare(cam, backup: backup, log: log)
                    record.checks.restartPersistence = Check(.notRun, "Not started: the test look did not read back cleanly before the restart.")
                    record.result = .notQualified
                    record.next = next(.notQualified)
                    return Outcome(record: record)
                }
                record.restartProbeSHA256 = snapshotHash(written.snapshot)
                record.checks.restartPersistence = Check(.notRun, "Pending: C\(slot) holds the test look, read back cleanly; switch the camera off and on, then run the restart check again.")
                record.result = .restartPending
            } catch {
                stopped(&record, error)
                record.result = .notQualified
            }
            record.next = next(record.result)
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
        do {
            let restored = try await restoreAndCompare(cam, backup: backup, log: log)
            record.checks.exactRestore = restored.result == .passed
                ? Check(.passed, input.checks.exactRestore.detail + " Re-confirmed after the restart check: C\(slot) put back again and all seven slots matched the backup byte for byte.")
                : restored
        } catch {
            stopped(&record, error)
        }
        record.result = record.checks.allPassed ? .qualified : .notQualified
        record.next = next(record.result)
        return Outcome(record: record)
    }

    // MARK: Steps

    /// Step 2: the look into C7, then an independent C7 snapshot against what the encoder sent.
    static func writeAndReadBack(_ cam: FujiCamera, look: Recipe, base: SlotSnapshot, log: @Sendable (String) -> Void) async throws
        -> (write: Check, readback: Check, snapshot: SlotSnapshot) {
        let expected = SlotEncoder.writes(for: look, base: base.rawProps)
        let report = try await cam.writeSlot(slot, recipe: look, base: base.rawProps) // FujiCamera logs its own line
        let write = report.rejected.isEmpty && report.written.count == report.attempted
            ? Check(.passed, "The test look \"\(look.slotName)\" went into C\(slot) over USB: the name and all \(report.attempted) properties were acknowledged, none refused or stepped down.")
            : Check(.failed, "The camera refused part of the test look in C\(slot): \(report.rejected.joined(separator: "; ")).")
        let now = try await cam.readSlot(slot)
        var problems = report.mismatched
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

    /// Steps 3–4: C7 from the backup, then all seven slots against the backup, byte for byte.
    static func restoreAndCompare(_ cam: FujiCamera, backup: SlotBackup, log: @Sendable (String) -> Void) async throws -> Check {
        let reports = try await cam.restore([backup.slots[slot - 1]])
        var after: [SlotSnapshot] = []
        for s in 1...7 { after.append(try await cam.readSlot(s)) }
        let diffs = differences(backup.slots, after)
        let notes = reports.flatMap { $0.rejected + $0.mismatched }
        log("C\(slot) restore: \(notes.isEmpty ? "clean" : notes.joined(separator: "; ")) · final comparison: \(diffs.isEmpty ? "identical" : diffs.joined(separator: ", "))")
        if notes.isEmpty && diffs.isEmpty {
            return Check(.passed, "C\(slot) was put back from the session's backup; a final read of all seven slots matched that backup byte for byte (names and every property).")
        }
        return Check(.failed, "C\(slot) was not put back exactly: " + (notes.isEmpty ? "" : "restore notes \(notes.prefix(6).joined(separator: "; ")); ")
            + (diffs.isEmpty ? "the final comparison matched." : "the final comparison differs at \(diffs.prefix(10).joined(separator: ", ")).") + " Keep the backup.")
    }

    /// Slot-by-slot differences: names and every property's presence and bytes. Labels only, never values.
    public static func differences(_ a: [SlotSnapshot], _ b: [SlotSnapshot]) -> [String] {
        guard a.map(\.slot) == b.map(\.slot) else { return ["the slot lists differ"] }
        var out: [String] = []
        for (x, y) in zip(a, b) {
            if x.name != y.name { out.append("C\(x.slot) name") }
            let px = Dictionary(x.rawProps.map { ($0.id, $0.bytes) }, uniquingKeysWith: { first, _ in first })
            let py = Dictionary(y.rawProps.map { ($0.id, $0.bytes) }, uniquingKeysWith: { first, _ in first })
            for id in Set(px.keys).union(py.keys).sorted() where px[id] != py[id] { out.append("C\(x.slot) \(hex16(id))") }
        }
        return out
    }

    /// sha256 over a slot's name and properties sorted by code: the same slot content, the same hash.
    static func snapshotHash(_ s: SlotSnapshot) -> String {
        let text = ([s.name] + s.props.sorted { $0.id < $1.id }.map { "\($0.id):\($0.hex)" }).joined(separator: "\n")
        return sha256(Data(text.utf8))
    }

    static func sha256(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }

    static let restartNotRun = "Not run yet: switch nothing; run fuji qualify-usb --restart-check (it leaves the test look in C7 for one power cycle, then puts C7 back)."

    /// After a write may have begun: whatever didn't finish is failed, with the reason; no retry, no blind restore.
    static func stopped(_ record: inout Record, _ error: any Error) {
        let why = "Stopped after writing may have begun (\((error as? CameraError)?.reason ?? "\(error)")); camera state is not verified."
        if record.checks.write.result == .notRun { record.checks.write = Check(.failed, why) }
        if record.checks.readback.result == .notRun { record.checks.readback = Check(.failed, why) }
        if record.checks.exactRestore.result != .passed { record.checks.exactRestore = Check(.failed, why) }
        if record.checks.restartPersistence.result != .passed { record.checks.restartPersistence = Check(.notRun, why) }
    }

    static func next(_ result: Result) -> String {
        switch result {
        case .passedCurrentSession:
            "For the restart check run fuji qualify-usb --restart-check --record <this record> --backup <backup file>; it leaves the test look in C\(slot), you switch the camera off and on, and you run the same command with the record it writes."
        case .restartPending:
            "Switch the camera off and on now (C\(slot) holds the test look), set USB RAW CONV./BACKUP RESTORE again, then run fuji qualify-usb --restart-check --record <this record> --backup <backup file>."
        case .qualified:
            "Review it, then copy it to tests/fixtures/camera/<MODEL>-<FIRMWARE>.hardware.json with \"profile\" set to the profile id it supports, and propose the profile change (docs/ADD-YOUR-CAMERA.md). This record authorizes nothing by itself."
        case .notQualified:
            "Not qualified. Keep the backup. If C\(slot) or any slot differs from it, put it back with fuji restore <backup file> --slot \(slot) \(flag) (omit --slot for all seven)."
        }
    }
}

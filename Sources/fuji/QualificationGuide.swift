#if os(macOS)
import Darwin
import Foundation
import FujiKit

/// Owner-supervised wrapper around the same qualification and restart checks as qualify-usb.
/// Only the power-cycle checkpoint can be resumed. No record changes write permissions.
@MainActor
enum QualificationGuide {
    static let usage = """
        fuji qualify-guide
            Read the connected camera's model, firmware and USB write status. No slot changes.
        fuji qualify-guide --rehearse [--backups directory]
            Simulate the full test offline. No camera, no hardware evidence.
        fuji qualify-guide \(USBQualification.flag) [--backups directory]
            Owner present, USB RAW CONV./BACKUP RESTORE. Type TEST to back up every slot,
            temporarily write the last one, verify and restore it, then test a power cycle.
            Do not disconnect or change settings until instructed. Keep the backup private.
        fuji qualify-guide --resume <session-directory> \(USBQualification.flag)
            Continue after switching the same camera off and on. Restores the last slot.
        Exit codes: 0 finished, 1 error, 2 paused or cancelled, 3 failed checks.
        """

    struct Session {
        let directory: URL
        var backup: URL { directory.appendingPathComponent("backup.json") }
        var pending: URL { directory.appendingPathComponent("pending.json") }
        var lock: URL { directory.appendingPathComponent("finish.started") }
        var resumeCommand: String {
            let quoted = directory.path.replacingOccurrences(of: "'", with: "'\\''")
            return "fuji qualify-guide --resume '\(quoted)' \(USBQualification.flag)"
        }

        func save(_ record: USBQualification.Record, as name: String) throws {
            let path = directory.appendingPathComponent(name).path
            try QualifyCLI.keepPrivate(try record.jsonData(), path)
        }
    }

    static func run(_ o: CLI.Options, transport injected: (any PTPTransport)? = nil,
                    answer: () -> String? = { readLine() }) async throws -> Int32 {
        if let error = o.parseError { throw error }
        if !o.flags.isDisjoint(with: ["--help", "-h"]) {
            print(usage)
            return 0
        }
        try CLI.rejectUnknownFlags(o, allowed: [USBQualification.flag, "--resume", "--rehearse"])
        let resume = o.flags.contains("--resume")
        let rehearse = o.flags.contains("--rehearse")
        let optIn = o.flags.contains(USBQualification.flag)
        guard o.positional.count == (resume ? 1 : 0), !resume || (optIn && o.values["--backups"] == nil),
              !rehearse || (!resume && !optIn) else {
            throw CameraError.invalid(usage)
        }
        if optIn && injected == nil && isatty(STDIN_FILENO) != 1 {
            throw CameraError.invalid("The owner must confirm in a terminal. Use --rehearse for an offline demonstration.")
        }
        let transport: (any PTPTransport)? = rehearse ? RehearsalSlotCamera(firmware: "1.33") : injected
        let session: Session
        if resume {
            session = Session(directory: URL(fileURLWithPath: (o.positional[0] as NSString).expandingTildeInPath))
        } else {
            let root = URL(fileURLWithPath: o.backupsDir, isDirectory: true)
            let parent = rehearse ? root.appendingPathComponent("rehearsal") : root
            session = Session(directory: parent.appendingPathComponent("guide-\(UUID().uuidString)"))
            let result = try await CLI.withCamera(o, requireSlotEditing: false, transport: transport) { cam -> Int32? in
                let info = await cam.deviceInfo
                let status = CameraCompatibility.usbWriteStatus(model: info.model, firmware: info.deviceVersion)
                print("\(info.model) · firmware \(info.deviceVersion) · USB slot writes: \(status.rawValue)")
                guard status != .unsupported, await cam.canEditSlots,
                      BLESlotWriter.normalizeFirmware(info.deviceVersion) != nil,
                      !info.serialNumber.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw CameraError.invalid("Cannot qualify this camera in this mode. Check USB RAW CONV./BACKUP RESTORE and docs/COMPATIBILITY.md. No slots changed.")
                }
                guard optIn || rehearse else {
                    print("Read-only check complete. To run the owner's test: fuji qualify-guide \(USBQualification.flag)")
                    return 0
                }
                print("""
                    1/3 · Back up all slots and test only the last slot. The full test cycles through
                    film simulations and other settings, restores the original and checks every slot.
                    2/3 · Write the test look again and leave it in place for a power cycle.
                    3/3 · After you restart, check persistence, restore and verify all slots.
                    If interrupted, the last slot may need manual recovery. Use a charged battery.
                    """)
                if !rehearse {
                    print("Type TEST to authorize these temporary changes, or press Return to cancel.")
                    guard answer() == "TEST" else { print("Cancelled. No slots changed."); return 2 }
                }
                try FileManager.default.createDirectory(at: session.directory, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                print("Private backup (never share): \(session.backup.path)")
                return try await start(cam, session: session, rehearse: rehearse)
            }
            if let result { return result }
        }
        // The first USB session is closed before the user switches the camera off.
        return try await finish(o, session: session, transport: transport, rehearse: rehearse, answer: answer)
    }

    /// nil only when the test look is armed and the resumable checkpoint is on disk.
    private static func start(_ cam: FujiCamera, session: Session, rehearse: Bool) async throws -> Int32? {
        let path = session.backup.path
        var first = try await USBQualification.run(cam, full: true, qualifyUnverifiedFirmware: true,
                                                   host: QualifyCLI.host(rehearse), keepBackup: { backup, data in
            guard backup.slots.allSatisfy({ $0.isComplete(for: backup.model) }) else {
                throw CameraError.invalid("Cannot save a restorable backup. No slots changed.")
            }
            try QualifyCLI.keepPrivate(data, path)
            return path
        }, log: { print($0) }).record
        first.tool = "fuji qualify-guide"
        first.operatorNote = "Owner-supervised USB test with explicit confirmation in fuji qualify-guide."
        if rehearse {
            first.supervised = false
            first.operatorNote = "Simulation only. Never submit as hardware evidence."
        }
        guard first.result == .passedCurrentSession else { return try failed(first, session: session) }
        print("2/3 · Original settings verified. Preparing the restart test on \(first.target).")
        let bytes = try Data(contentsOf: session.backup)
        let pending = try await USBQualification.restartCheck(cam, record: first, backup: SlotBackup.decode(bytes),
            backupData: bytes, qualifyUnverifiedFirmware: true).record
        guard pending.result == .restartPending else { return try failed(pending, session: session) }
        print("\(pending.target) now contains the test look. Keep the private backup until restore is verified.")
        try session.save(pending, as: "pending.json")
        return nil
    }

    private static func finish(_ o: CLI.Options, session: Session, transport: (any PTPTransport)?,
                               rehearse: Bool, answer: () -> String?) async throws -> Int32 {
        let pending = try USBQualification.Record.decode(Data(contentsOf: session.pending))
        guard pending.tool == "fuji qualify-guide", pending.result == .restartPending, pending.checks.currentSessionPassed,
              pending.testLook == USBQualification.testLook.slotName, pending.restartProbeSHA256 != nil,
              pending.supervised == !rehearse, pending.backupBeforeWrite, pending.coverage != nil,
              !FileManager.default.fileExists(atPath: session.lock.path) else {
            throw CameraError.invalid("Expected an unfinished guided restart checkpoint. Do not retry a completed or interrupted restore.")
        }
        let bytes = try Data(contentsOf: session.backup)
        let backup = try SlotBackup.decode(bytes)
        guard backup.slots.allSatisfy({ $0.isComplete(for: backup.model) }) else {
            throw CameraError.invalid("Incomplete backup. No slots changed.")
        }
        if !rehearse {
            print("""
                3/3 · Switch the \(pending.model) off and on, then reconnect in USB RAW CONV./BACKUP RESTORE.
                Do not edit any slots. The test look in \(pending.target) will be replaced with your original.
                To continue later, keep the private session folder and run:
                \(session.resumeCommand)
                After the power cycle, type RESTARTED to verify and restore, or press Return to pause.
                """)
            guard answer() == "RESTARTED" else {
                print("Paused with the test look in \(pending.target). Resume before using the camera.")
                return 2
            }
        }
        // Claim once before reconnecting. restartCheck throws only BEFORE a write.
        // After any possible write, retain the marker even if saving the result fails.
        try FileManager.default.createDirectory(at: session.lock, withIntermediateDirectories: false)
        let final: USBQualification.Record
        do {
            final = try await CLI.withCamera(o, transport: transport) { cam in
                try await USBQualification.restartCheck(cam, record: pending, backup: backup,
                    backupData: bytes, qualifyUnverifiedFirmware: true, stopOnDrift: true).record
            }
        } catch {
            _ = rmdir(session.lock.path)
            throw error
        }
        guard final.result == .qualified, final.checks.allPassed else { return try failed(final, session: session) }
        print("Restart verified. \(final.target) restored and all slots checked.")
        if rehearse {
            var simulation = final
            simulation.next = "Rehearsal only. No real camera was tested."
            try session.save(simulation, as: "simulation.json")
            print("Rehearsal complete. No hardware evidence was created.")
        } else {
            try session.save(final, as: "record.json")
            print("Review only \(session.directory.appendingPathComponent("record.json").path) for sharing.")
            print("Full sweep: \(final.coverage?.passedCount ?? 0) passed, \(final.coverage?.failed.count ?? 0) failed. Check skipped values too.")
            print(final.next)
        }
        return 0
    }

    private static func failed(_ record: USBQualification.Record, session: Session) throws -> Int32 {
        print("Qualification stopped. Check \(record.target) before using the camera. Keep \(session.backup.path) private.")
        print(record.next)
        try session.save(record, as: "failed.json")
        return 3
    }
}
#endif

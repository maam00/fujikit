// fuji qualify-usb: the USB write bar for firmware and bodies without verified writes (X100VI 1.30 and 1.33+, X-T5 and the
// other X-Processor 5 bodies in CameraCompatibility.qualifiableModels). The engine and
// every safety step are FujiKit USBQualification (USBQualification.swift); this file is arguments, private files
// and printing. Run it only with the camera's owner present.
#if os(macOS)
import FujiKit
import Foundation

@MainActor
enum QualifyCLI {
    static let commands: Set<String> = ["qualify-usb"]
    static let flag = USBQualification.flag

    static let usage = """
        fuji qualify-usb \(flag) [--full] [--recipe look.json] [--backup new.json] [--out record.json] [--rehearse]
            Camera: CONNECTION MODE › USB RAW CONV./BACKUP RESTORE, on the cable. Always the whole bar, on the
            body's last custom slot only (C7 on most bodies; "C7" below):
            1. backs up every slot to a NEW private file (mode 600; default backups/qualify-<model>-<fw>-<time>.json),
               flushed and read back before anything is written. It holds the serial: never share it.
            2. writes the test look into C7 and reads the name and every property back from a fresh snapshot
            3. puts C7 back exactly from that backup
            4. reads every slot and compares them with the backup byte for byte
            5. writes an evidence record (no serial, no slot bytes; default next to the backup, *.evidence.json)
            --full adds, between 2 and 3: each film simulation, white balance, grain and chrome value written into
            C7 and read back the same way (about a minute more). The record lists which ones the camera accepted.
            Without \(flag), firmware without verified writes is refused before anything is read, as every
            other slot write is. On verified firmware (X100VI 1.10/1.31/1.32, X-E5 1.12, X-T50 1.32, X-T30 III 1.10, X100V 3.01, X-T4 2.12) the flag isn't needed: the bar runs as a re-check.
            Runs on: \(CameraCompatibility.qualifiableModels.joined(separator: ", ")).
            Passing the bar changes nothing by itself: other slot writes stay refused until the record is reviewed.
            --rehearse runs against a pretend X100VI on firmware 1.33 in this process (files in backups/rehearsal/).
        fuji qualify-usb --restart-check --record record.json --backup the-same-backup.json [\(flag)] [--out new.json]
            Run it twice. First: checks this is the backed-up camera on the same firmware and that it still equals the
            backup, then writes the test look into C7 again and leaves it there. Switch the camera off and on, then run
            the same command with the record it wrote: C7 must still hold the look exactly and C1–C6 the backup; C7 is
            put back and all seven slots compared again. A record that passes everything ("qualified") goes in an
            Add Camera issue for review (docs/COMPATIBILITY.md). A record authorizes nothing.
        Exit: 0 passed so far (or restart check armed) · 3 not qualified (keep the backup; the record says why)
              1 refused or failed before anything was written.
        """

    static func run(_ argv: [String]) async throws -> Int32 {
        let o = CLI.Options(argv)
        if o.flags.contains("--help") || o.flags.contains("-h") {
            print(usage)
            return 0
        }
        try CLI.rejectUnknownFlags(o, allowed: [flag, "--full", "--recipe", "--backup", "--out", "--rehearse", "--restart-check", "--record"])
        guard o.positional.isEmpty else {
            throw CameraError.invalid("qualify-usb takes no file argument (got \(o.positional.joined(separator: " "))); nothing was written")
        }
        if let out = o.values["--out"], FileManager.default.fileExists(atPath: out) {
            throw CameraError.invalid("\(out) already exists; choose a new record file (nothing is overwritten)")
        }
        let qualify = o.flags.contains(flag)
        var look = USBQualification.testLook
        if let file = o.values["--recipe"] {
            look = try JSONDecoder().decode(Recipe.self, from: Data(contentsOf: URL(fileURLWithPath: file)))
        }
        let full = o.flags.contains("--full")
        if o.flags.contains("--restart-check") {
            guard !full else { throw CameraError.invalid("--full goes with the main run, not --restart-check; nothing was written") }
            return try await restartCheck(o, look: look, qualify: qualify)
        }
        guard o.values["--record"] == nil else { throw CameraError.invalid("--record goes with --restart-check; nothing was written") }

        let rehearse = o.flags.contains("--rehearse")
        let dir = rehearse ? "\(o.backupsDir)/rehearsal" : o.backupsDir
        let stamp = SlotBackup.fileStamp()
        let chosen = o.values["--backup"]
        if let chosen, FileManager.default.fileExists(atPath: chosen) {
            throw CameraError.invalid("\(chosen) already exists; choose a new backup file (nothing is overwritten)")
        }
        print("qualify-usb: test look \"\(look.slotName)\" into the last custom slot only (C7 on most bodies); every slot backed up first, that slot put back after")
        var outcome = try await CLI.withCamera(o, transport: rehearse ? RehearsalSlotCamera(firmware: "1.33") : nil) { cam in
            try await USBQualification.run(cam, look: look, full: full, qualifyUnverifiedFirmware: qualify, host: host(rehearse),
                keepBackup: { backup, data in
                    let fw = BLESlotWriter.normalizeFirmware(backup.firmware) ?? "unknown"
                    let path = chosen ?? "\(dir)/qualify-\(fileSafe(backup.model))-\(fw)-\(stamp).json"
                    try keepPrivate(data, path)
                    return path
                }, log: { print("  \($0)") })
        }
        if rehearse {
            // A rehearsal is never evidence: the fixture rules require a supervised session on a real body.
            outcome.record.supervised = false
            outcome.record.operatorNote = "REHEARSAL: a pretend camera in this process; not evidence"
        }
        let backupPath = outcome.backupPath ?? "<backup file>"
        let recordPath = o.values["--out"] ?? backupPath.replacingOccurrences(of: ".json", with: "") + ".evidence.json"
        try keepPrivate(try outcome.record.jsonData(), recordPath)
        report(outcome.record, recordPath: recordPath, backupPath: backupPath)
        return outcome.ok ? 0 : 3
    }

    static func restartCheck(_ o: CLI.Options, look: Recipe, qualify: Bool) async throws -> Int32 {
        guard !o.flags.contains("--rehearse") else {
            throw CameraError.invalid("--rehearse covers the main run; the restart check needs the real camera and a power cycle (the Swift tests rehearse it)")
        }
        guard let recordPath = o.values["--record"], let backupPath = o.values["--backup"] else {
            throw CameraError.invalid("--restart-check needs --record <record.json> and --backup <the backup it was made with>; nothing was written")
        }
        let record = try USBQualification.Record.decode(Data(contentsOf: URL(fileURLWithPath: recordPath)))
        let backupData = try Data(contentsOf: URL(fileURLWithPath: backupPath))
        let backup = try SlotBackup.decode(backupData)
        print("restart check (\(record.result == .restartPending ? "second run, after the power cycle" : "first run: \(record.target) gets the test look for the power cycle")) on \(record.model) \(record.firmware)")
        let outcome = try await CLI.withCamera(o) { cam in
            try await USBQualification.restartCheck(cam, record: record, backup: backup, backupData: backupData, look: look,
                                                    qualifyUnverifiedFirmware: qualify, log: { print("  \($0)") })
        }
        let out = o.values["--out"] ?? "\(o.backupsDir)/qualify-\(fileSafe(record.model))-\(record.firmware)-\(SlotBackup.fileStamp())-\(outcome.record.result.rawValue).evidence.json"
        try keepPrivate(try outcome.record.jsonData(), out)
        report(outcome.record, recordPath: out, backupPath: backupPath)
        return outcome.ok ? 0 : 3
    }

    static func report(_ r: USBQualification.Record, recordPath: String, backupPath: String) {
        print("")
        for (name, c) in [("write", r.checks.write), ("readback", r.checks.readback), ("exact_restore", r.checks.exactRestore),
                          ("restart_persistence", r.checks.restartPersistence)] {
            print("  \(name): \(c.result.rawValue.uppercased()) · \(c.detail)")
        }
        if let c = r.coverage {
            print("  coverage: \(c.result.rawValue.uppercased()) · \(c.passedCount) value(s) written and read back"
                + (c.failed.isEmpty ? "" : "; not accepted:"))
            for f in c.failed { print("    \(f)") }
            for s in c.skipped { print("    skipped · \(s)") }
        }
        print("result: \(r.result.rawValue) (\(r.model) \(r.firmware))")
        print("record: \(recordPath) (outcomes only; no serial or slot bytes)")
        print("backup: \(backupPath) (private: holds the serial)")
        switch r.result {
        case .passedCurrentSession, .restartPending:
            if r.result == .restartPending { print("NOW: switch the camera off and on. \(r.target) holds the test look until the next run puts it back.") }
            print("next: fuji qualify-usb --restart-check --record \(recordPath) --backup \(backupPath)\(r.verifiedBeforeRun ? "" : " \(flag)")")
        case .qualified:
            print("next: \(r.next)")
        case .notQualified:
            if USBQualification.looksLikeUninitializedSlotImageQuality(r.checks, slot: r.targetSlot) {
                print("tip: 0xd18f (image quality) is never written by FujiKit and often shifts on a never-saved factory \(r.target) (docs/COMPATIBILITY.md).")
                print("     Save \(r.target) once in the camera menu (or match live image quality to \(r.target)) and re-run qualify-usb.")
            }
            print("put \(r.target) back if it differs: fuji restore \(backupPath) --slot \(r.targetSlot)\(r.verifiedBeforeRun ? "" : " \(flag)")")
        }
    }

    /// A new file only, mode 600, flushed and read back (BLETrialCLI.durable); its folder mode 700.
    nonisolated static func keepPrivate(_ data: Data, _ path: String) throws {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try BLETrialCLI.durable(data, url)
    }

    nonisolated static func fileSafe(_ s: String) -> String { String(s.filter { $0.isLetter || $0.isNumber || $0 == "-" }) }

    nonisolated static func host(_ rehearse: Bool) -> String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return (rehearse ? "REHEARSAL (pretend camera) on " : "") + "macOS \(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }
}
#endif

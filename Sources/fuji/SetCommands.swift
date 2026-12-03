// fuji set: change one or a few settings of one custom slot (C1–C7), the rest of the slot left as it is.
// The engine and every safety step are FujiKit SlotEdit (SlotEdit.swift), which writes through FujiCamera.writeSlot,
// the writer `fuji load` uses; this file is arguments, the backup file and printing.
#if os(macOS)
import FujiKit
import Foundation
import Synchronization

/// Where this run kept its backup, set from the backup callback (nil until a backup has been saved).
private final class KeptBackup: Sendable {
    private let path = Mutex<String?>(nil)
    var value: String? {
        get { path.withLock { $0 } }
        set { path.withLock { $0 = newValue } }
    }
}

@MainActor
enum SetCLI {
    static let commands: Set<String> = ["set"]

    static let usage = """
        fuji set --slot N key=value [key=value …] [--dry-run] [--rehearse]
            Change one or a few settings of C<N> and leave the rest of the slot as it is.
            Camera: CONNECTION MODE › USB RAW CONV./BACKUP RESTORE, on the cable. Firmware with verified writes only.
            1. checks every key and value before the camera is contacted (unknown keys and out-of-range values stop here)
            2. reads C1–C7; stops, with nothing written, if the change doesn't apply to this slot or if writing it
               would change anything that wasn't asked for (for example a slot with D-Range Priority on)
            3. saves the backup of C1–C7 (default backups/slots-<time>.json), before anything is written
            4. writes C<N> through the same writer as fuji load and reads every written property back
            5. reads C1–C7 again: prints before → after for what changed in C<N>, checks that nothing else in C<N>
               moved and that the other slots still equal the backup, and prints the undo command
            Keys are the recipe JSON's:
              film_sim=\(list(sims.prefix(10)))
                       |\(list(sims.dropFirst(10)))
              white_balance=\(list(WhiteBalance.allCases.map(\.rawValue)))
              kelvin=2500…10000 (steps of 10; with white_balance=Kelvin, or alone on a slot already on Kelvin)
              wb_shift_r= wb_shift_b= -9…9        dynamic_range=DR100|DR200|DR400
              grain=\(list(Grain.allCases.map(\.rawValue)))
              color_chrome= color_chrome_fx_blue= Off|Weak|Strong
              highlight= shadow= -2…4 in 0.5 steps        color= sharpness= noise_reduction= -4…4        clarity= -5…5
              name="1–14 printable ASCII characters"
            Quote values with spaces: fuji set --slot 2 film_sim="Classic Chrome" wb_shift_b=-3
            Colour settings (color, color_chrome, color_chrome_fx_blue, wb_shift_r, wb_shift_b) are refused on a slot
            that holds a black-and-white film simulation: the writer doesn't send them there.
            Image quality and image size are never written.
            The writer sends the slot's whole look again, not only the changed setting. If the camera refuses a
            value the slot already holds, that is printed as a note; if it stores something else instead (dynamic
            range stepped down because the camera's ISO is too low for it), step 5 reports it and the exit is 3.
            --dry-run checks the keys and values and stops. It contacts no camera, so it can't show the slot's
            current values or run the checks in step 2.
            --rehearse runs the whole command against a pretend X100VI in this process (files in backups/rehearsal/).
            Unknown options are refused before anything happens.
        Exit: 0 changed as asked (or already so) · 3 written, but the read-back isn't what was asked: see the lines
              printed and the undo command · 1 refused or failed (the message says whether anything was written).
        """

    private static let sims = FilmSimulation.allCases.map(\.rawValue)
    private static func list(_ names: some Sequence<String>) -> String { names.joined(separator: "|") }

    static func run(_ argv: [String]) async throws -> Int32 {
        let o = CLI.Options(argv)
        if o.flags.contains("--help") || o.flags.contains("-h") {
            print(usage)
            return 0
        }
        try CLI.rejectUnknownFlags(o, allowed: ["--slot", "--dry-run", "--rehearse"])
        guard let s = o.values["--slot"], let slot = Int(s), (1...7).contains(slot) else {
            throw CameraError.invalid("set needs --slot 1–7; nothing was written")
        }
        // Keys, values and ranges: all checked here, before any camera.
        let changes = try SlotEdit.parse(o.positional)
        print("set C\(slot): " + changes.assignments.joined(separator: "  "))
        if o.flags.contains("--dry-run") {
            print("dry run: keys and values are valid. Would back up C1–C7, then write C\(slot) and read it back. No camera contacted.")
            return 0
        }
        let rehearse = o.flags.contains("--rehearse")
        let dir = rehearse ? "\(o.backupsDir)/rehearsal" : o.backupsDir
        let stamp = SlotBackup.fileStamp()
        let kept = KeptBackup()
        let outcome: SlotEdit.Outcome
        do {
            outcome = try await CLI.withCamera(o, transport: rehearse ? RehearsalSlotCamera() : nil) { cam in
                try await SlotEdit.run(cam, slot: slot, changes: changes, keepBackup: { backup in
                    // A new file every time: an earlier backup is never overwritten.
                    var path = "\(dir)/slots-\(stamp).json"
                    var n = 2
                    while FileManager.default.fileExists(atPath: path) {
                        path = "\(dir)/slots-\(stamp)-\(n).json"
                        n += 1
                    }
                    try CLI.makeParentSync(path)
                    try backup.jsonData().write(to: URL(fileURLWithPath: path), options: .withoutOverwriting)
                    kept.value = path
                    return path
                }, log: { print($0) })
            }
        } catch {
            // Once the backup is saved the write may have started: say how to put the slot back.
            if let path = kept.value, !rehearse {
                print("The write to C\(slot) did not finish. Check it with fuji show; to put it back: fuji restore \(path) --slot \(slot)")
            }
            throw error
        }
        let title = "C\(slot) \"\(outcome.after.name)\""
        guard let report = outcome.report else {
            print("\(title) already has " + changes.assignments.joined(separator: ", ") + ". Nothing was written.")
            return 0
        }
        print(title + (outcome.changes.isEmpty ? ": nothing reads back different" : ""))
        for c in outcome.changes {
            // Colour settings under a black-and-white simulation stay in the slot and are listed as "n/a".
            if c.before.hasPrefix("n/a") {
                print("  \(c.field): \(c.after) (already stored in the slot; shown again now the simulation is colour)")
            } else if c.after.hasPrefix("n/a") {
                print("  \(c.field): \(c.before) stays stored in the slot (not written under a black-and-white simulation)")
            } else {
                print("  \(c.field): \(c.before) → \(c.after)")
            }
        }
        if !report.isClean { (report.rejected + report.mismatched).forEach { print("  note from the writer: \($0)") } }
        for m in outcome.missed { print("  NOT AS ASKED: \(m)") }
        for s in outcome.stray { print("  NOT ASKED FOR, but changed: \(s)") }
        if !outcome.otherSlotsChanged.isEmpty {
            print("  OTHER SLOTS no longer equal the backup: " + outcome.otherSlotsChanged.map { "C\($0)" }.joined(separator: ", "))
        }
        if outcome.ok {
            print("read back: C\(slot) holds what was asked, nothing else in C\(slot) changed, the other slots equal the backup")
        } else {
            print("C\(slot) is NOT as asked: see the lines above. Nothing was undone automatically.")
        }
        if rehearse {
            print("Rehearsal: nothing to undo. That backup is of the pretend camera; never restore it to a real one.")
        } else {
            print("Undo: fuji restore \(outcome.backupPath ?? "<backup file>") --slot \(slot)")
        }
        return outcome.ok ? 0 : 3
    }
}
#endif

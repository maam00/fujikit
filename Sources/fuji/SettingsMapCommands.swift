// fuji settings-diff / settings-map: the labelling tools for the settings file (FUJIFILMX-BACKUP). Offline and
// read-only: no camera, and no file is changed. The engine is FujiKit SettingsDiff and SettingsMap
// (docs/SETTINGS-FILE-MAP.md); this file is arguments and printing.
#if os(macOS)
import FujiKit
import Foundation

@MainActor
enum SettingsMapCLI {
    static let commands: Set<String> = ["settings-diff", "settings-map", "settings-check-photos", "settings-session"]

    static let usage = """
        fuji settings-diff <before.dat> <after.dat> [--json] [--include-slot-names]
            OFFLINE, read-only. Lists every byte that differs between two downloads of one camera's settings file,
            grouped: slot records (C1…C7, offset relative to the slot's anchor), everything else (absolute offset),
            the camera's bookkeeping, the volatile spans and the checksum. Each change prints old → new, and the
            candidate label and decoded meaning where the map has one, with how sure that label is
            (VERIFIED-HW, CONSISTENT, HYPOTHESIS). A byte with no label lists the X-T5 fields that could sit there.
            To label a setting: download, change ONE menu item (in EDIT/SAVE CUSTOM SETTING, so the change lands in
            a slot), download again, run this. The header's identity string is never printed; slot names only
            with --include-slot-names.
        fuji settings-map <file.dat> [--json] [--include-slot-names]
            OFFLINE, read-only. Decodes C1…C7 of one file through the whole candidate map, shows the raw bytes at
            every candidate offset of the X-T5 fields whose position is not pinned yet, and counts how much of the
            non-zero file the map accounts for.
        fuji settings-map <file.dat> --experimental-xe5 --firmware 1.12 [--slot FS1|FS2|FS3] [--json]
            EXPERIMENTAL, OFFLINE. Read the X-E5 still-photo dial. Confirm the firmware on the camera first.
            Omit --slot for all three positions. Unknown values stay unknown.
        fuji settings-check-photos <folder> --settings <file.dat> [--json]
            OFFLINE, read-only. Reads how each RAF and JPEG under <folder> was taken (the first bytes of each file;
            nothing is changed or written) and compares it with what the map decodes from the settings file. The film
            simulation names the slot a frame came from, when exactly one slot holds it and the rest of the frame's
            look matches that slot. Per slot: the AUTO ISO presets against the highest ISO seen and the shutter times.
            Per field (image quality, size, aspect, focus area mode, pre-AF, release priorities, AF-C custom set,
            shutter type): confirmed, agrees (weak), contradicted (with the frames), not enough frames, or not
            applicable. "Confirmed" needs frames from slots that hold different values; agreement on a byte that
            never varies is reported as weak.
        fuji settings-session [--round N] [--json]
            OFFLINE. Prints the confirmation session: per round, one menu change on each of the seven slots.
        fuji settings-session --round N <before.dat> <after.dat>
            OFFLINE, read-only. Checks the download made after round N against the round's expectations.
        Exit: settings-check-photos 0 · 3 at least one contradiction · 1. settings-session 0 · 3 a step did not go as
        expected · 1.
        Exit: settings-diff 0 no setting changed · 3 at least one change that can be a setting · 1 a file could not
        be read or the two files have different layouts. settings-map 0 · 1.
        """

    static func run(_ argv: [String]) throws -> Int32 {
        let o = CLI.Options(argv)
        if o.flags.contains("--help") || o.flags.contains("-h") {
            print(usage)
            return 0
        }
        if let error = o.parseError { throw error }
        let allowedValues: Set<String> = switch o.command {
        case "settings-check-photos": ["--settings"]
        case "settings-session": ["--round"]
        case "settings-map": ["--firmware", "--slot"]
        default: []
        }
        var allowedFlags: Set<String> = ["--json", "--include-slot-names"]
        if o.command == "settings-map" { allowedFlags.insert("--experimental-xe5") }
        let unknown = o.flags.subtracting(allowedFlags).union(Set(o.values.keys).subtracting(allowedValues))
        guard unknown.isEmpty else {
            throw CameraError.invalid("\(o.command): unknown option(s) \(unknown.sorted().joined(separator: ", "))")
        }
        let names = o.flags.contains("--include-slot-names")
        func load(_ path: String) throws -> FujiSettingsFile { try FujiSettingsFile(Data(contentsOf: URL(fileURLWithPath: path))) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        if o.command == "settings-check-photos" {
            guard o.positional.count == 1, let path = o.values["--settings"], !path.isEmpty else {
                throw CameraError.invalid("settings-check-photos needs one folder of camera files and --settings <file.dat> (settings-check-photos --help)")
            }
            let check = try PhotoSettingsCheck.scan(folder: o.positional[0], settings: try load(path))
            if o.flags.contains("--json") {
                print(String(decoding: try encoder.encode(check), as: UTF8.self))
            } else {
                print(check.formattedText())
                print("Read-only: no photo and no settings file was changed.")
            }
            return check.contradictions == 0 ? 0 : 3
        }
        if o.command == "settings-session" {
            let round = try o.values["--round"].map { text -> Int in
                guard let n = Int(text), SettingsSession.rounds.contains(where: { $0.number == n }) else {
                    throw CameraError.invalid("--round \(text): the session has rounds 1…\(SettingsSession.rounds.count)")
                }
                return n
            }
            if o.positional.count == 2, let round {
                let diff = try SettingsDiff.compare(before: try load(o.positional[0]), after: try load(o.positional[1]))
                let result = SettingsSession.check(round: round, diff: diff)
                print(result.lines.joined(separator: "\n"))
                print("Read-only: nothing was patched or sent.")
                return result.asExpected ? 0 : 3
            }
            guard o.positional.isEmpty else {
                throw CameraError.invalid("settings-session takes no file, or --round N with two files: before, then after (settings-session --help)")
            }
            if o.flags.contains("--json") {
                print(String(decoding: try encoder.encode(SettingsSession.rounds.filter { round == nil || $0.number == round }), as: UTF8.self))
            } else {
                print(SettingsSession.formattedText(round: round))
            }
            return 0
        }
        if o.command == "settings-map" {
            guard o.positional.count == 1 else { throw CameraError.invalid("settings-map needs one settings .dat file (settings-map --help)") }
            if !o.values.isEmpty || o.flags.contains("--experimental-xe5") {
                guard o.flags.contains("--experimental-xe5"), let firmware = o.values["--firmware"], !names else {
                    throw CameraError.invalid("X-E5 film dial inspection requires --experimental-xe5 --firmware 1.12 and has no slot names.")
                }
                var slots = XE5FilmDial.Slot.allCases
                if let requested = o.values["--slot"] {
                    guard let slot = XE5FilmDial.Slot(rawValue: requested.uppercased()) else {
                        throw CameraError.invalid("Choose FS1, FS2 or FS3 for the X-E5 film dial.")
                    }
                    slots = [slot]
                }
                let dial = try XE5FilmDial(Data(contentsOf: URL(fileURLWithPath: o.positional[0])), experimentalFirmware: firmware)
                let report = Dictionary(uniqueKeysWithValues: slots.map { ($0.rawValue, dial.settings(for: $0)) })
                if !o.flags.contains("--json") {
                    print("Experimental X-E5 still-photo dial · owner-specified firmware \(firmware) · offline, read-only")
                }
                print(String(decoding: try encoder.encode(report), as: UTF8.self))
                return 0
            }
            let report = SettingsMap.report(for: try load(o.positional[0]), includeNames: names)
            if o.flags.contains("--json") {
                print(String(decoding: try encoder.encode(report), as: UTF8.self))
            } else {
                print(report.formattedText())
                print("Read-only: nothing was patched or sent. A candidate label never authorizes a write.")
            }
            return 0
        }
        guard o.positional.count == 2 else {
            throw CameraError.invalid("settings-diff needs two settings .dat files: before, then after (settings-diff --help)")
        }
        let diff = try SettingsDiff.compare(before: try load(o.positional[0]), after: try load(o.positional[1]), includeNames: names)
        if o.flags.contains("--json") {
            print(String(decoding: try encoder.encode(diff), as: UTF8.self))
        } else {
            print(diff.formattedText())
            print("Read-only: nothing was patched or sent.")
        }
        return diff.realChanges == 0 ? 0 : 3
    }
}
#endif

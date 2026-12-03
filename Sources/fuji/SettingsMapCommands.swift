// fuji settings-diff / settings-map: the labelling tools for the settings file (FUJIFILMX-BACKUP). Offline and
// read-only: no camera, and no file is changed. The engine is FujiKit SettingsDiff and SettingsMap
// (docs/SETTINGS-FILE-MAP.md); this file is arguments and printing.
#if os(macOS)
import FujiKit
import Foundation

@MainActor
enum SettingsMapCLI {
    static let commands: Set<String> = ["settings-diff", "settings-map"]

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
        Exit: settings-diff 0 no setting changed · 3 at least one change that can be a setting · 1 a file could not
        be read or the two files have different layouts. settings-map 0 · 1.
        """

    static func run(_ argv: [String]) throws -> Int32 {
        let o = CLI.Options(argv)
        if o.flags.contains("--help") || o.flags.contains("-h") {
            print(usage)
            return 0
        }
        let unknown = o.flags.subtracting(["--json", "--include-slot-names"]).union(o.values.keys)
        guard unknown.isEmpty else {
            throw CameraError.invalid("\(o.command): unknown option(s) \(unknown.sorted().joined(separator: ", "))")
        }
        let names = o.flags.contains("--include-slot-names")
        func load(_ path: String) throws -> FujiSettingsFile { try FujiSettingsFile(Data(contentsOf: URL(fileURLWithPath: path))) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        if o.command == "settings-map" {
            guard o.positional.count == 1 else { throw CameraError.invalid("settings-map needs one settings .dat file (settings-map --help)") }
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

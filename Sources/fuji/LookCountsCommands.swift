// fuji look-counts: frames shot (and kept) per film simulation in a folder tree of camera files. Offline and
// read-only: no camera, and no file is changed. The reader and the counting are FujiKit LookCounts
// (Import/LookCounts.swift, on top of ExifReader); this file is arguments and printing.
#if os(macOS)
import FujiKit
import Foundation

@MainActor
enum LookCountsCLI {
    static let commands: Set<String> = ["look-counts"]

    static let usage = """
        fuji look-counts <folder> [--kept <folder-or-list>] [--json]
            OFFLINE, read-only. Walks <folder> and everything under it, reads the film simulation from each RAF and
            JPEG's own metadata (the first bytes of each file; nothing is changed or written), and prints how many
            frames were shot with each film simulation, overall and per shooting day (the camera's clock).
            A RAF and its JPEG are one frame: same file name, same capture time, wherever they are in the tree.
            --kept <folder>  a folder of the frames you chose (any file type; matched by file name without the
                             extension, and by capture time when the kept file is a camera file)
            --kept <file>    a list of file names instead: a text file with one name or path per line, or a JSON
                             array of names (or an object with a "kept" or "files" array)
                             With --kept, every count is printed as kept/shot. No percentage is printed.
            --json           the same numbers as JSON on stdout
            What the numbers show: which film simulation was on the camera, frame by frame. What they don't: whether
            a look works better. Subject, place and day are mixed in, and a look used on one day or one trip says
            little. The report says so in one line every time.
            Film simulation only: this reader takes no custom slot or recipe name from a file, so neither is
            reported. A code it has no name for is counted under its number. Files from other cameras are left out
            and counted as left out. HEIF metadata isn't read: a HEIF frame is counted through its RAF.
        Exit: 0 counted · 1 the folder or the kept list could not be read.
        """

    static func run(_ argv: [String]) throws -> Int32 {
        let o = CLI.Options(argv)
        if o.flags.contains("--help") || o.flags.contains("-h") {
            print(usage)
            return 0
        }
        let unknown = o.flags.subtracting(["--json"]).union(Set(o.values.keys).subtracting(["--kept"]))
        guard unknown.isEmpty else {
            throw CameraError.invalid("look-counts: unknown option(s) \(unknown.sorted().joined(separator: ", "))")
        }
        guard o.positional.count == 1, let folder = o.positional.first else {
            throw CameraError.invalid("look-counts needs one folder of camera files (look-counts --help)")
        }
        if let k = o.values["--kept"], k.isEmpty { throw CameraError.invalid("--kept needs a folder or a list file") }
        let t = ContinuousClock.now
        let kept = try o.values["--kept"].map(LookCounts.keptSet(at:))
        let counts = try LookCounts.scan(folder: folder, kept: kept)
        if o.flags.contains("--json") {
            print(String(decoding: try counts.jsonData(), as: UTF8.self))
            return 0
        }
        print(counts.formattedText())
        print("Read \(counts.filesRead) file(s) in \(CLI.ms(since: t)). Read-only: nothing was changed, moved or written.")
        return 0
    }
}
#endif

// `fuji look-counts`: how many frames in a folder tree were shot with each film simulation, and optionally how many
// of them were kept. Read-only: every file is opened for reading and only its first bytes are read.
//
// The film simulation comes from each file's own metadata (`ExifReader`: the Fujifilm maker note's FilmMode, or its
// Saturation for the black-and-white simulations). A code without a name in the tables below is counted under its
// number, never guessed. No custom slot or recipe name is taken from a file, so neither is reported.
//
// These are counts, not a rating of a look: which simulation was on the camera depends on the subject, the place and
// the day. Every kept number is printed next to the number shot; no percentage is ever computed.
import Foundation

/// The film simulation a frame was shot with, as its file records it.
public enum ShotLook: Hashable, Sendable {
    case filmSimulation(FilmSimulation)
    /// The maker note holds codes that are in neither table.
    case unknownCode(filmMode: Int?, saturation: Int?)
    /// A Fujifilm file whose metadata holds no film simulation (no maker note, or neither tag).
    case notRecorded

    /// Maker note FilmMode (0x1401) → colour film simulation (`CITED` exiftool FujiFilm tag documentation;
    /// docs/FUJIFILM-PROTOCOL.md Appendix B). 0x200 and 0x400 are both Velvia there.
    static let filmModes: [Int: FilmSimulation] = [
        0x000: .provia, 0x120: .astia, 0x200: .velvia, 0x400: .velvia, 0x500: .proNegStd, 0x501: .proNegHi,
        0x600: .classicChrome, 0x700: .eterna, 0x800: .classicNeg, 0x900: .eternaBleachBypass, 0xA00: .nostalgicNeg,
        0xB00: .realaAce,
    ]

    /// Maker note Saturation (0x1003) → black-and-white film simulation (same source). Other Saturation values are
    /// the colour setting of a colour simulation and say nothing about the simulation.
    static let monochromeSaturations: [Int: FilmSimulation] = [
        0x300: .monochrome, 0x301: .monochromeR, 0x302: .monochromeYe, 0x303: .monochromeG, 0x310: .sepia,
        0x500: .acros, 0x501: .acrosR, 0x502: .acrosYe, 0x503: .acrosG,
    ]

    public init(filmMode: Int?, saturation: Int?) {
        if let s = saturation, let mono = Self.monochromeSaturations[s] {
            self = .filmSimulation(mono)
        } else if let f = filmMode {
            self = Self.filmModes[f].map(ShotLook.filmSimulation) ?? .unknownCode(filmMode: f, saturation: saturation)
        } else {
            self = .notRecorded
        }
    }

    public init(_ exif: ExifInfo) { self.init(filmMode: exif.fujiFilmMode, saturation: exif.fujiSaturation) }

    /// "Classic Chrome", "film mode code 0xC00" (a code without a name here), or "not recorded".
    public var label: String {
        switch self {
        case .filmSimulation(let sim): sim.rawValue
        case .unknownCode(let filmMode, let saturation):
            filmMode.map { String(format: "film mode code 0x%X", $0) } ?? saturation.map { String(format: "saturation code 0x%X", $0) } ?? "unknown code"
        case .notRecorded: "not recorded"
        }
    }
}

public struct LookCounts: Codable, Equatable, Sendable {
    /// What the numbers do and do not show. Printed with every report and carried in the JSON.
    public static let caveat = "Counts only: they show which film simulation was on the camera for each frame, not which look works "
        + "better; subject, place and day are mixed in, and a look used on one day or one trip says little."

    public struct Row: Codable, Equatable, Sendable {
        public var filmSimulation: String
        /// Frames shot (a RAF+JPG pair is one frame).
        public var shot: Int
        /// Of those, frames in the kept set. Nil without a kept set. Always shown beside `shot`.
        public var kept: Int?
        /// Shooting days this film simulation was used on (nil in a per-day row).
        public var days: Int?

        enum CodingKeys: String, CodingKey {
            case filmSimulation = "film_simulation", shot, kept, days
        }
    }

    public struct Day: Codable, Equatable, Sendable {
        /// "2026-10-09" from the camera's clock, or "no date" when the file holds none.
        public var day: String
        public var shot: Int
        public var kept: Int?
        public var filmSimulations: [Row]

        enum CodingKeys: String, CodingKey {
            case day, shot, kept, filmSimulations = "film_simulations"
        }
    }

    /// How the kept set matched the frames.
    public struct KeptSummary: Codable, Equatable, Sendable {
        public var source: String
        /// Distinct names in the kept folder or list.
        public var names: Int
        /// Frames counted as kept.
        public var matched: Int
        /// Names that matched no frame under the folder. Not counted.
        public var unmatched: Int
        /// Names that matched more than one frame (the same file number on different days). Not counted.
        public var ambiguous: Int
    }

    public var folder: String
    public var note = LookCounts.caveat
    /// Camera files read (RAF and JPEG).
    public var filesRead: Int
    /// Frames counted: Fujifilm files, a RAF+JPG pair counted once.
    public var frames: Int
    public var shootingDays: Int
    /// Files left out of the counts, by reason.
    public var notFujifilm: Int
    public var unreadable: Int
    /// HEIF files seen. Their metadata isn't read; a HEIF with a RAF beside it is counted through the RAF.
    public var heifSeen: Int
    public var filmSimulations: [Row]
    public var days: [Day]
    public var kept: KeptSummary?

    enum CodingKeys: String, CodingKey {
        case folder, note, frames, kept, days
        case filesRead = "files_read"
        case shootingDays = "shooting_days"
        case notFujifilm = "not_fujifilm"
        case unreadable
        case heifSeen = "heif_seen"
        case filmSimulations = "film_simulations"
    }

    // MARK: Frames

    /// One exposure: every file of it found under the folder (the RAF and its JPEG, or copies of either).
    public struct Frame: Equatable, Sendable {
        /// File name without its extension, lower-cased ("dscf1234").
        public var stem: String
        public var captured: CaptureTime?
        public var look: ShotLook
    }

    /// A camera file as read: what `frames(from:)` groups.
    public struct FileReading: Equatable, Sendable {
        public var name: String
        /// The folder it is in (only used to tell apart files that hold no capture time).
        public var directory: String
        public var exif: ExifInfo?

        public init(name: String, directory: String = "", exif: ExifInfo?) {
            self.name = name
            self.directory = directory
            self.exif = exif
        }
    }

    public static let rawExtensions: Set<String> = ["raf"]
    public static let jpegExtensions: Set<String> = ["jpg", "jpeg"]
    public static let heifExtensions: Set<String> = ["hif", "heif", "heic"]

    static func stem(_ name: String) -> String { ((name as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased() }

    /// Group files into frames: the same name (without extension) and the same capture time is one frame, wherever
    /// the files are in the tree. Files without a capture time pair up only inside their own folder. The RAF's
    /// reading is preferred when both files of a pair have one. Returns the frames and how many Fujifilm files were used.
    static func frames(from files: [FileReading]) -> (frames: [Frame], notFujifilm: Int, unreadable: Int) {
        struct Key: Hashable {
            var stem: String
            var time: String
        }
        var order: [Key] = []
        var found: [Key: (frame: Frame, fromRAW: Bool)] = [:]
        var notFujifilm = 0, unreadable = 0
        for f in files {
            guard let exif = f.exif else { unreadable += 1; continue }
            guard exif.isFujifilm else { notFujifilm += 1; continue }
            let stem = Self.stem(f.name)
            let captured = exif.captured
            let key = Key(stem: stem, time: captured?.iso ?? "no time in \(f.directory)")
            let isRAW = rawExtensions.contains((f.name as NSString).pathExtension.lowercased())
            let look = ShotLook(exif)
            if let have = found[key] {
                // The same frame again: keep the RAF's reading, or the first one that names a simulation.
                let better = (isRAW && !have.fromRAW && look != .notRecorded) || have.frame.look == .notRecorded
                if better { found[key] = (Frame(stem: stem, captured: captured, look: look), isRAW) }
            } else {
                order.append(key)
                found[key] = (Frame(stem: stem, captured: captured, look: look), isRAW)
            }
        }
        return (order.compactMap { found[$0]?.frame }, notFujifilm, unreadable)
    }

    // MARK: Kept set

    /// The chosen frames, by file name (extension and folder ignored), with the capture time when the kept file is a
    /// camera file that holds one.
    public struct KeptSet: Equatable, Sendable {
        public var source: String
        /// stem → capture times seen for it in the kept folder (empty when only the name is known).
        public var names: [String: Set<String>]

        public init(source: String, names: [String: Set<String>]) {
            self.source = source
            self.names = names
        }

        /// A text list (one file name or path per line; blank lines and lines starting with # are skipped) or a JSON
        /// list: an array of names, or an object with a "kept" or "files" array.
        public static func parseList(_ data: Data, source: String) throws -> KeptSet {
            var entries: [String] = []
            if let json = try? JSONSerialization.jsonObject(with: data) {
                let list = (json as? [Any]) ?? (json as? [String: Any]).flatMap { ($0["kept"] ?? $0["files"]) as? [Any] }
                guard let list, let strings = list as? [String] else {
                    throw CameraError.invalid("\(source): a JSON kept list is an array of file names, or an object with a \"kept\" or \"files\" array of file names")
                }
                entries = strings
            } else {
                entries = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init)
            }
            var names: [String: Set<String>] = [:]
            for raw in entries {
                let line = raw.trimmingCharacters(in: .whitespaces)
                guard !line.isEmpty, !line.hasPrefix("#") else { continue }
                let stem = LookCounts.stem(line)
                guard !stem.isEmpty else { continue }
                names[stem, default: []].formUnion([])
            }
            return KeptSet(source: source, names: names)
        }
    }

    // MARK: Counting

    static func count(folder: String, frames: [Frame], filesRead: Int, notFujifilm: Int, unreadable: Int, heifSeen: Int,
                      kept: KeptSet?) -> LookCounts {
        // Which frames are kept: a name that matches exactly one frame, or the frame with the same capture time.
        var keptIndexes = Set<Int>()
        var summary: KeptSummary?
        if let kept {
            var byStem: [String: [Int]] = [:]
            for (i, f) in frames.enumerated() { byStem[f.stem, default: []].append(i) }
            var unmatched = 0, ambiguous = 0
            for (stem, times) in kept.names {
                let candidates = byStem[stem] ?? []
                if candidates.isEmpty { unmatched += 1; continue }
                let timed = candidates.filter { i in frames[i].captured.map { times.contains($0.iso) } ?? false }
                if !timed.isEmpty {
                    keptIndexes.formUnion(timed)
                } else if candidates.count == 1 {
                    keptIndexes.insert(candidates[0])
                } else {
                    ambiguous += 1
                }
            }
            summary = KeptSummary(source: kept.source, names: kept.names.count, matched: keptIndexes.count, unmatched: unmatched, ambiguous: ambiguous)
        }

        struct Tally {
            var shot = 0
            var kept = 0
            var days = Set<String>()
        }
        var total: [String: Tally] = [:]
        var perDay: [String: [String: Tally]] = [:]
        for (i, f) in frames.enumerated() {
            let label = f.look.label
            let day = f.captured?.dayKey ?? "no date"
            let isKept = keptIndexes.contains(i)
            total[label, default: Tally()].shot += 1
            total[label, default: Tally()].days.insert(day)
            perDay[day, default: [:]][label, default: Tally()].shot += 1
            if isKept {
                total[label, default: Tally()].kept += 1
                perDay[day, default: [:]][label, default: Tally()].kept += 1
            }
        }
        func rows(_ tallies: [String: Tally], days: Bool) -> [Row] {
            tallies.map { Row(filmSimulation: $0.key, shot: $0.value.shot, kept: kept == nil ? nil : $0.value.kept, days: days ? $0.value.days.count : nil) }
                .sorted { ($0.shot, $1.filmSimulation) > ($1.shot, $0.filmSimulation) }
        }
        let dayList = perDay.keys.sorted().map { day -> Day in
            let r = rows(perDay[day] ?? [:], days: false)
            return Day(day: day, shot: r.reduce(0) { $0 + $1.shot }, kept: kept == nil ? nil : r.reduce(0) { $0 + ($1.kept ?? 0) }, filmSimulations: r)
        }
        return LookCounts(folder: folder, filesRead: filesRead, frames: frames.count, shootingDays: perDay.keys.filter { $0 != "no date" }.count,
                          notFujifilm: notFujifilm, unreadable: unreadable, heifSeen: heifSeen, filmSimulations: rows(total, days: true),
                          days: dayList, kept: summary)
    }

    // MARK: Text

    /// The report as lines of text. A kept number is always written as kept/shot.
    public func formattedText() -> String {
        func plural(_ n: Int, _ one: String, _ many: String) -> String { "\(n) \(n == 1 ? one : many)" }
        var lines: [String] = []
        lines.append("Frames shot per film simulation under \(folder)")
        lines.append("\(plural(frames, "frame", "frames")) on \(plural(shootingDays, "shooting day", "shooting days")), from \(plural(filesRead, "file", "files")) (a RAF+JPG pair is one frame)")
        lines.append(LookCounts.caveat)
        guard frames > 0 else {
            lines.append("No Fujifilm camera files with readable metadata were found.")
            lines += leftOutLines()
            return lines.joined(separator: "\n")
        }
        let hasKept = kept != nil
        let nameWidth = max(15, (filmSimulations.map(\.filmSimulation.count).max() ?? 0), 5)
        func pad(_ s: String, _ w: Int) -> String { s + String(repeating: " ", count: max(0, w - s.count)) }
        func right(_ s: String, _ w: Int) -> String { String(repeating: " ", count: max(0, w - s.count)) + s }
        lines.append("")
        lines.append("  " + pad("film simulation", nameWidth) + right("shot", 8) + right("days", 6) + (hasKept ? right("kept/shot", 12) : ""))
        for r in filmSimulations {
            var line = "  " + pad(r.filmSimulation, nameWidth) + right(String(r.shot), 8) + right(String(r.days ?? 0), 6)
            if hasKept { line += right("\(r.kept ?? 0)/\(r.shot)", 12) }
            if r.days == 1, shootingDays > 1 { line += "   one day only" }
            lines.append(line)
        }
        var totalLine = "  " + pad("all", nameWidth) + right(String(frames), 8) + right(String(shootingDays), 6)
        if hasKept { totalLine += right("\(filmSimulations.reduce(0) { $0 + ($1.kept ?? 0) })/\(frames)", 12) }
        lines.append(totalLine)
        lines.append("")
        lines.append("Per shooting day" + (hasKept ? " (kept/shot):" : " (frames shot):"))
        for d in days {
            let parts = d.filmSimulations.map { r in "\(r.filmSimulation) " + (hasKept ? "\(r.kept ?? 0)/\(r.shot)" : "\(r.shot)") }
            lines.append("  \(d.day)  " + (hasKept ? "\(d.kept ?? 0)/\(d.shot)" : plural(d.shot, "frame", "frames")) + "  ·  " + parts.joined(separator: " · "))
        }
        if let k = kept {
            lines.append("")
            var line = "Kept: \(plural(k.names, "name", "names")) in \(k.source); \(plural(k.matched, "frame", "frames")) counted as kept"
            if k.unmatched > 0 { line += "; \(plural(k.unmatched, "name", "names")) matched no frame here (not counted)" }
            if k.ambiguous > 0 { line += "; \(plural(k.ambiguous, "name", "names")) matched more than one frame (not counted)" }
            lines.append(line + ".")
        }
        lines += leftOutLines()
        return lines.joined(separator: "\n")
    }

    private func leftOutLines() -> [String] {
        var out: [String] = []
        if notFujifilm > 0 { out.append("Left out: \(notFujifilm) file(s) not from a Fujifilm camera.") }
        if unreadable > 0 { out.append("Left out: \(unreadable) file(s) whose metadata could not be read.") }
        if heifSeen > 0 { out.append("HEIF: \(heifSeen) file(s) seen. HEIF metadata isn't read, so a HEIF frame is counted only through its RAF.") }
        return out
    }

    public func jsonData() throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try enc.encode(self)
    }
}

// MARK: - Reading a folder (read-only)

extension LookCounts {
    /// How much of each file is read: enough for a RAF's header and its embedded JPEG's whole EXIF segment (64 KB at most).
    static let headBytes = 192 * 1024

    /// The first bytes of a file, opened read-only. Nil when it can't be opened.
    static func head(_ url: URL) -> Data? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        return try? h.read(upToCount: headBytes)
    }

    /// Every camera file under `folder` (hidden files and packages skipped), sorted by path.
    static func cameraFiles(under folder: URL) throws -> (files: [URL], heif: Int) {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDir), isDir.boolValue else {
            throw CameraError.invalid("\(folder.path) is not a folder")
        }
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey],
                                                          options: [.skipsHiddenFiles, .skipsPackageDescendants]) else {
            throw CameraError.invalid("\(folder.path) could not be read")
        }
        var files: [URL] = []
        var heif = 0
        for case let url as URL in walker {
            let ext = url.pathExtension.lowercased()
            if heifExtensions.contains(ext) { heif += 1 }
            guard rawExtensions.contains(ext) || jpegExtensions.contains(ext) else { continue }
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            files.append(url)
        }
        return (files.sorted { $0.path < $1.path }, heif)
    }

    /// The kept set from a folder of chosen files (any file type; a camera file also gives its capture time) or from a
    /// text or JSON list of file names.
    public static func keptSet(at path: String) throws -> KeptSet {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            throw CameraError.invalid("--kept \(path): no such folder or file")
        }
        guard isDir.boolValue else { return try KeptSet.parseList(Data(contentsOf: url), source: path) }
        guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isDirectoryKey],
                                                          options: [.skipsHiddenFiles, .skipsPackageDescendants]) else {
            throw CameraError.invalid("--kept \(path) could not be read")
        }
        var names: [String: Set<String>] = [:]
        for case let file as URL in walker {
            guard (try? file.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true else { continue }
            let stem = Self.stem(file.lastPathComponent)
            guard !stem.isEmpty else { continue }
            var times = Set<String>()
            let ext = file.pathExtension.lowercased()
            if rawExtensions.contains(ext) || jpegExtensions.contains(ext),
               let exif = head(file).flatMap(ExifReader.read), exif.isFujifilm, let t = exif.captured {
                times.insert(t.iso)
            }
            names[stem, default: []].formUnion(times)
        }
        return KeptSet(source: path, names: names)
    }

    /// Walk `folder`, read each camera file's metadata, and count. Nothing is written anywhere.
    public static func scan(folder path: String, kept: KeptSet? = nil) throws -> LookCounts {
        let folder = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        let (files, heif) = try cameraFiles(under: folder)
        let readings = files.map { url in
            FileReading(name: url.lastPathComponent, directory: url.deletingLastPathComponent().path, exif: head(url).flatMap(ExifReader.read))
        }
        let grouped = frames(from: readings)
        return count(folder: path, frames: grouped.frames, filesRead: files.count, notFujifilm: grouped.notFujifilm,
                     unreadable: grouped.unreadable, heifSeen: heif, kept: kept)
    }
}

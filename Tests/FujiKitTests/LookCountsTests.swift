// `fuji look-counts`: the film simulation from each file's own metadata, frames (not files) counted per simulation
// and per day, kept/shot with a kept set. Every file here is synthetic (SyntheticJPEG); nothing is a photograph.
import Foundation
import Testing
@testable import FujiKit

/// A folder tree of synthetic camera files, removed when the test ends.
private final class Tree {
    let root: URL

    init() throws { root = try TempDir.make("look-counts") }
    deinit { try? FileManager.default.removeItem(at: root) }

    static let classicChrome = (filmMode: 0x600 as Int?, saturation: 0xE0 as Int?)
    static let acrosR = (filmMode: nil as Int?, saturation: 0x501 as Int?)
    static let provia = (filmMode: 0x000 as Int?, saturation: 0x000 as Int?)

    func jpeg(_ look: (filmMode: Int?, saturation: Int?), _ time: String, make: String = "FUJIFILM") -> Data {
        SyntheticJPEG.make(make: make, dateTimeOriginal: time, payloadBytes: 64, filmMode: look.filmMode, saturation: look.saturation)
    }

    func write(_ path: String, _ data: Data) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    /// A RAF and its JPEG with the same name and capture time.
    func pair(_ path: String, _ look: (filmMode: Int?, saturation: Int?), _ time: String) throws {
        let j = jpeg(look, time)
        try write(path + ".JPG", j)
        try write(path + ".RAF", SyntheticJPEG.raf(embedding: j, cfaBytes: 64))
    }

    /// Two days: day 1 has two Classic Chrome frames and one Acros+R, day 2 has one Classic Chrome and two Provia.
    func fill() throws {
        try pair("card/DSCF0001", Tree.classicChrome, "2026:10:09 10:00:00")
        try write("card/DSCF0002.JPG", jpeg(Tree.classicChrome, "2026:10:09 10:05:00"))
        try pair("card/DSCF0003", Tree.acrosR, "2026:10:09 18:30:00")
        try pair("card/DSCF0004", Tree.classicChrome, "2026:10:10 09:00:00")
        try pair("card/DSCF0005", Tree.provia, "2026:10:10 09:01:00")
        try pair("card/DSCF0006", Tree.provia, "2026:10:10 09:02:00")
    }

    func counts(kept: LookCounts.KeptSet? = nil) throws -> LookCounts { try LookCounts.scan(folder: root.path, kept: kept) }
}

@Suite("Film simulation from a file's metadata")
struct ShotLookTests {
    @Test("FilmMode and Saturation are read from the maker note of a JPEG and of a RAF; the other EXIF fields still read")
    func readsMakerNote() throws {
        let jpeg = SyntheticJPEG.make(dateTimeOriginal: "2026:10:09 10:00:00", offset: "+02:00", filmMode: 0x600, saturation: 0xE0)
        let info = try #require(ExifReader.read(jpeg))
        #expect(info.fujiFilmMode == 0x600 && info.fujiSaturation == 0xE0)
        #expect(info.isX100VI && info.dateTimeOriginal == "2026:10:09 10:00:00" && info.offsetTimeOriginal == "+02:00")
        #expect(info.thumbnail == Data([0xFF, 0xD8, 0xFF, 0xD9]))
        #expect(ShotLook(info) == .filmSimulation(.classicChrome))

        let raf = SyntheticJPEG.raf(embedding: jpeg)
        #expect(ExifReader.read(raf) == info)
        #expect(ExifReader.read(raf.prefix(LookCounts.headBytes)) == info, "the head of the file is enough")

        // Without a maker note nothing is invented.
        let plain = try #require(ExifReader.read(SyntheticJPEG.make(dateTimeOriginal: "2026:10:09 10:00:00")))
        #expect(plain.fujiFilmMode == nil && plain.fujiSaturation == nil)
        #expect(ShotLook(plain) == .notRecorded)
    }

    @Test("A maker note that isn't a well-formed Fujifilm one is ignored, never read out of bounds")
    func malformedMakerNote() {
        func nothing(_ b: [UInt8], at: Int = 0, end: Int? = nil) -> Bool {
            let r = ExifReader.fujifilmMakerNote(b, at: at, end: end ?? b.count)
            return r.filmMode == nil && r.saturation == nil
        }
        let good = SyntheticJPEG.makerNote(filmMode: 0x600, saturation: 0xE0) ?? []
        #expect(ExifReader.fujifilmMakerNote(good, at: 0, end: good.count).filmMode == 0x600)
        var other = good
        other[0] = UInt8(ascii: "X")
        #expect(nothing(other))
        for cut in 0..<good.count {
            _ = ExifReader.fujifilmMakerNote(Array(good.prefix(cut)), at: 0, end: cut)   // must not trap
        }
        #expect(ExifReader.fujifilmMakerNote(good, at: 0, end: 20).filmMode == nil, "entries beyond the note's end are not read")
        var far = good
        far[8] = 0xFF; far[9] = 0xFF; far[10] = 0xFF; far[11] = 0x7F   // IFD offset far outside
        #expect(nothing(far))
        #expect(nothing(good, at: 5))
    }

    @Test("Every film simulation a recipe can name has a code; black and white comes from Saturation")
    func tables() {
        let named = Set(ShotLook.filmModes.values).union(ShotLook.monochromeSaturations.values)
        #expect(named == Set(FilmSimulation.allCases))
        #expect(ShotLook.filmModes.values.allSatisfy { !$0.isMonochrome })
        #expect(ShotLook.monochromeSaturations.values.allSatisfy { $0.isMonochrome })
        #expect(ShotLook(filmMode: nil, saturation: 0x501) == .filmSimulation(.acrosR))
        #expect(ShotLook(filmMode: 0x000, saturation: 0x302) == .filmSimulation(.monochromeYe), "a black-and-white Saturation wins")
        #expect(ShotLook(filmMode: 0x600, saturation: 0x100) == .filmSimulation(.classicChrome), "a colour Saturation says nothing")
        #expect(ShotLook(filmMode: 0x400, saturation: nil) == .filmSimulation(.velvia))
        #expect(ShotLook(filmMode: 0x200, saturation: nil) == .filmSimulation(.velvia))
    }

    @Test("A code without a name is counted under its number, never guessed")
    func unknownCodes() {
        #expect(ShotLook(filmMode: 0xC00, saturation: 0).label == "film mode code 0xC00")
        #expect(ShotLook(filmMode: 0x110, saturation: nil).label == "film mode code 0x110")
        #expect(ShotLook(filmMode: nil, saturation: 0x8000).label == "not recorded", "no film mode and a colour Saturation: nothing to report")
        #expect(ShotLook(filmMode: nil, saturation: nil).label == "not recorded")
    }
}

@Suite("Look counts (fuji look-counts)")
struct LookCountsTests {
    @Test("Frames, not files: a RAF+JPG pair is one frame; counts per film simulation overall and per shooting day")
    func counts() throws {
        let tree = try Tree()
        try tree.fill()
        let c = try tree.counts()
        #expect(c.filesRead == 11 && c.frames == 6 && c.shootingDays == 2)
        #expect(c.filmSimulations == [
            .init(filmSimulation: "Classic Chrome", shot: 3, kept: nil, days: 2),
            .init(filmSimulation: "Provia", shot: 2, kept: nil, days: 1),
            .init(filmSimulation: "Acros+R", shot: 1, kept: nil, days: 1),
        ])
        #expect(c.days.map(\.day) == ["2026-10-09", "2026-10-10"])
        #expect(c.days[0].shot == 3)
        #expect(c.days[0].filmSimulations == [
            .init(filmSimulation: "Classic Chrome", shot: 2, kept: nil, days: nil),
            .init(filmSimulation: "Acros+R", shot: 1, kept: nil, days: nil),
        ])
        #expect(c.days[1].filmSimulations.map(\.shot) == [2, 1])
        #expect(c.kept == nil && c.notFujifilm == 0 && c.unreadable == 0 && c.heifSeen == 0)
    }

    @Test("A pair split across folders is still one frame; the same file number on another day is another frame")
    func pairing() throws {
        let tree = try Tree()
        let j = tree.jpeg(Tree.classicChrome, "2026:10:09 10:00:00")
        try tree.write("jpg/DSCF0001.JPG", j)
        try tree.write("raw/DSCF0001.RAF", SyntheticJPEG.raf(embedding: j, cfaBytes: 64))
        try tree.write("copy/dscf0001.jpg", j)                                                  // a copy: the same frame
        try tree.write("later/DSCF0001.JPG", tree.jpeg(Tree.acrosR, "2027:03:01 08:00:00"))    // the counter came round again
        let c = try tree.counts()
        #expect(c.filesRead == 4 && c.frames == 2)
        #expect(Set(c.filmSimulations.map(\.filmSimulation)) == ["Classic Chrome", "Acros+R"])
        #expect(c.filmSimulations.allSatisfy { $0.shot == 1 })
    }

    @Test("Other cameras, unreadable files, hidden files and HEIF are left out and counted as left out")
    func leftOut() throws {
        let tree = try Tree()
        try tree.fill()
        try tree.write("card/IMG_0001.JPG", tree.jpeg((nil, nil), "2026:10:09 12:00:00", make: "Other Maker"))
        try tree.write("card/BROKEN.JPG", Data("not a jpeg".utf8))
        try tree.write("card/._DSCF0001.JPG", Data([0, 5, 22, 7]))
        try tree.write("card/notes.txt", Data("hello".utf8))
        try tree.write("card/DSCF0007.HIF", Data([0, 0, 0, 24]))
        let c = try tree.counts()
        #expect(c.frames == 6, "none of them is a frame")
        #expect(c.filesRead == 13 && c.notFujifilm == 1 && c.unreadable == 1 && c.heifSeen == 1)
        let text = c.formattedText()
        #expect(text.contains("Left out: 1 file(s) not from a Fujifilm camera."))
        #expect(text.contains("Left out: 1 file(s) whose metadata could not be read."))
        #expect(text.contains("HEIF: 1 file(s) seen."))
    }

    @Test("A Fujifilm file without a film simulation, and a code without a name, get their own rows")
    func unknownRows() throws {
        let tree = try Tree()
        try tree.write("DSCF0001.JPG", tree.jpeg((nil, nil), "2026:10:09 10:00:00"))
        try tree.write("DSCF0002.JPG", tree.jpeg((0xC00, 0), "2026:10:09 10:01:00"))
        let c = try tree.counts()
        #expect(Set(c.filmSimulations.map(\.filmSimulation)) == ["not recorded", "film mode code 0xC00"])
    }

    @Test("--kept as a folder: matched by name without the extension; unmatched names are reported, not counted")
    func keptFolder() throws {
        let tree = try Tree()
        try tree.fill()
        let picks = try Tree()
        try picks.write("DSCF0001.JPG", tree.jpeg(Tree.classicChrome, "2026:10:09 10:00:00"))
        try picks.write("print/dscf0003.tif", Data("an export, no camera metadata".utf8))
        try picks.write("DSCF0006.RAF", SyntheticJPEG.raf(embedding: tree.jpeg(Tree.provia, "2026:10:10 09:02:00"), cfaBytes: 64))
        try picks.write("DSCF9999.JPG", tree.jpeg(Tree.provia, "2026:10:11 09:00:00"))
        let c = try tree.counts(kept: try LookCounts.keptSet(at: picks.root.path))
        #expect(c.kept == .init(source: picks.root.path, names: 4, matched: 3, unmatched: 1, ambiguous: 0))
        #expect(c.filmSimulations == [
            .init(filmSimulation: "Classic Chrome", shot: 3, kept: 1, days: 2),
            .init(filmSimulation: "Provia", shot: 2, kept: 1, days: 1),
            .init(filmSimulation: "Acros+R", shot: 1, kept: 1, days: 1),
        ])
        #expect(c.days.map(\.kept) == [2, 1])
    }

    @Test("--kept as a list: text (one name or path per line) or JSON (an array, or an object with kept/files)")
    func keptLists() throws {
        let tree = try Tree()
        try tree.fill()
        let text = "# picks\nDSCF0001.RAF\n\n  some/folder/DSCF0003.JPG  \r\ndscf0004\n"
        let fromText = try LookCounts.KeptSet.parseList(Data(text.utf8), source: "picks.txt")
        #expect(Set(fromText.names.keys) == ["dscf0001", "dscf0003", "dscf0004"])
        let fromArray = try LookCounts.KeptSet.parseList(Data(#"["DSCF0001.JPG", "DSCF0003.JPG", "DSCF0004.JPG"]"#.utf8), source: "picks.json")
        let fromObject = try LookCounts.KeptSet.parseList(Data(#"{"kept": ["DSCF0001.JPG", "DSCF0003.JPG", "DSCF0004.JPG"]}"#.utf8), source: "picks.json")
        #expect(fromArray.names == fromText.names && fromObject.names == fromText.names)
        #expect(throws: CameraError.self) { try LookCounts.KeptSet.parseList(Data(#"{"picks": 3}"#.utf8), source: "bad.json") }
        #expect(throws: CameraError.self) { try LookCounts.KeptSet.parseList(Data("[1, 2]".utf8), source: "bad.json") }

        let c = try tree.counts(kept: fromText)
        #expect(c.kept?.matched == 3)
        #expect(c.filmSimulations.map(\.kept) == [2, 0, 1])

        let file = tree.root.appendingPathComponent("picks.txt")
        try Data(text.utf8).write(to: file)
        #expect(try LookCounts.keptSet(at: file.path).names == fromText.names)
        #expect(throws: CameraError.self) { try LookCounts.keptSet(at: tree.root.appendingPathComponent("missing.txt").path) }
    }

    @Test("A kept name that fits two frames is not counted, unless the kept file's own capture time settles it")
    func ambiguousNames() throws {
        let tree = try Tree()
        try tree.write("a/DSCF0001.JPG", tree.jpeg(Tree.classicChrome, "2026:10:09 10:00:00"))
        try tree.write("b/DSCF0001.JPG", tree.jpeg(Tree.acrosR, "2027:03:01 08:00:00"))
        let byName = try tree.counts(kept: try LookCounts.KeptSet.parseList(Data("DSCF0001.JPG".utf8), source: "list"))
        #expect(byName.kept == .init(source: "list", names: 1, matched: 0, unmatched: 0, ambiguous: 1))
        #expect(byName.filmSimulations.allSatisfy { $0.kept == 0 })
        #expect(byName.formattedText().contains("1 name matched more than one frame (not counted)"))

        let picks = try Tree()
        try picks.write("DSCF0001.JPG", tree.jpeg(Tree.acrosR, "2027:03:01 08:00:00"))
        let byTime = try tree.counts(kept: try LookCounts.keptSet(at: picks.root.path))
        #expect(byTime.kept?.matched == 1 && byTime.kept?.ambiguous == 0)
        #expect(byTime.filmSimulations.first { $0.filmSimulation == "Acros+R" }?.kept == 1)
        #expect(byTime.filmSimulations.first { $0.filmSimulation == "Classic Chrome" }?.kept == 0)
    }

    @Test("The report says in one line what the numbers do and don't show, and never prints a ratio without its denominator")
    func honestText() throws {
        let tree = try Tree()
        try tree.fill()
        let plain = try tree.counts().formattedText()
        let lines = plain.split(separator: "\n").map(String.init)
        #expect(lines.filter { $0 == LookCounts.caveat }.count == 1)
        #expect(LookCounts.caveat.contains("subject, place and day") && LookCounts.caveat.contains("one day or one trip says little"))
        #expect(!LookCounts.caveat.contains("\n"))
        #expect(plain.contains("6 frames on 2 shooting days, from 11 files (a RAF+JPG pair is one frame)"))
        #expect(lines.contains { $0.hasPrefix("  Acros+R") && $0.hasSuffix("one day only") })
        #expect(lines.contains { $0.hasPrefix("  Classic Chrome") && !$0.contains("one day only") })
        #expect(!plain.contains("%") && !plain.contains("kept"))
        #expect(lines.contains("  2026-10-09  3 frames  ·  Classic Chrome 2 · Acros+R 1"))

        let kept = try LookCounts.KeptSet.parseList(Data("DSCF0001\nDSCF0003\n".utf8), source: "picks.txt")
        let withKept = try tree.counts(kept: kept).formattedText()
        #expect(!withKept.contains("%"))
        let rows = withKept.split(separator: "\n").map(String.init)
        #expect(rows.contains { $0.hasPrefix("  Classic Chrome") && $0.contains("1/3") })
        #expect(rows.contains { $0.hasPrefix("  Provia") && $0.contains("0/2") })
        #expect(rows.contains { $0.hasPrefix("  all") && $0.contains("2/6") })
        #expect(rows.contains("  2026-10-09  2/3  ·  Classic Chrome 1/2 · Acros+R 1/1"))
        #expect(rows.contains("Kept: 2 names in picks.txt; 2 frames counted as kept."))
    }

    @Test("--json carries the same numbers, the note, and counts only: no rate or percentage field")
    func json() throws {
        let tree = try Tree()
        try tree.fill()
        let kept = try LookCounts.KeptSet.parseList(Data("DSCF0001\n".utf8), source: "picks.txt")
        let c = try tree.counts(kept: kept)
        let obj = try #require(try JSONSerialization.jsonObject(with: c.jsonData()) as? [String: Any])
        #expect(obj["note"] as? String == LookCounts.caveat)
        #expect(obj["frames"] as? Int == 6 && obj["files_read"] as? Int == 11 && obj["shooting_days"] as? Int == 2)
        let rows = try #require(obj["film_simulations"] as? [[String: Any]])
        #expect(Set(rows[0].keys) == ["film_simulation", "shot", "kept", "days"])
        #expect(rows[0]["film_simulation"] as? String == "Classic Chrome" && rows[0]["shot"] as? Int == 3 && rows[0]["kept"] as? Int == 1)
        let days = try #require(obj["days"] as? [[String: Any]])
        #expect(days.count == 2 && days[0]["day"] as? String == "2026-10-09")
        #expect(try JSONDecoder().decode(LookCounts.self, from: c.jsonData()) == c)
        // Without a kept set there is no kept number anywhere.
        let none = try #require(try JSONSerialization.jsonObject(with: tree.counts().jsonData()) as? [String: Any])
        #expect(none["kept"] == nil)
        #expect((none["film_simulations"] as? [[String: Any]])?.allSatisfy { $0["kept"] == nil } == true)
    }

    @Test("Read-only: the folder and the kept folder are exactly as they were")
    func readOnly() throws {
        let tree = try Tree()
        try tree.fill()
        func state(_ root: URL) throws -> [String: [String]] {
            var out: [String: [String]] = [:]
            let walker = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
            for case let url as URL in walker {
                let a = try FileManager.default.attributesOfItem(atPath: url.path)
                let bytes = (a[.type] as? FileAttributeType) == .typeRegular ? try Data(contentsOf: url).base64EncodedString() : ""
                out[url.path] = ["\(a[.size] ?? 0)", "\(a[.modificationDate] ?? "")", bytes]
            }
            return out
        }
        let before = try state(tree.root)
        _ = try tree.counts(kept: try LookCounts.keptSet(at: tree.root.appendingPathComponent("card").path))
        #expect(try state(tree.root) == before)
    }

    @Test("A folder that doesn't exist, and an empty one")
    func edges() throws {
        #expect(throws: CameraError.self) { try LookCounts.scan(folder: "/nonexistent/look-counts-\(UUID().uuidString)") }
        let tree = try Tree()
        let c = try tree.counts()
        #expect(c.frames == 0 && c.filmSimulations.isEmpty)
        #expect(c.formattedText().contains("No Fujifilm camera files with readable metadata were found."))
        #expect(c.formattedText().contains(LookCounts.caveat))
    }
}

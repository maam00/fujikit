// `fuji settings-check-photos` (PhotoSettingsCheck), the ExifReader tags it reads, the ranked candidates and the
// confirmation session. Synthetic files only: SyntheticJPEG frames and syntheticSettings() with known bytes written
// over it. No photograph, real settings file, serial or slot name appears here.
import Foundation
import Testing
@testable import FujiKit

/// A synthetic settings file whose seven slots hold a known look and known behaviour bytes. Slots 1 and 2 hold
/// different film simulations (Classic Chrome, Velvia); the rest hold Provia.
private func plannedSettings(_ edit: (inout [UInt8]) -> Void = { _ in }) throws -> FujiSettingsFile {
    var b = syntheticSettings()
    for (i, a) in stride(from: 0xF800, through: 0x11000, by: 0x400).enumerated() {
        b[a - 0x0F] = 0                                                  // WB Auto
        for k in 0..<14 { b[a - 0x0D + 4 * k] = 9; b[a - 0x0B + 4 * k] = 9 }   // every WB shift neutral
        b[a + 0x2E] = 6                                                  // clarity 0
        b[a + 0x2F] = 0; b[a + 0x31] = 1; b[a + 0x32] = 2                // L 3:2 Fine+RAW
        b[a + 0x64] = [15, 4, 1, 1, 1, 1, 1][i]                          // Classic Chrome, Velvia, Provia …
        b[a + 0x74] = 1; b[a + 0x76] = 4                                 // DR100, D-Range Priority off
        b[a + 0x7B] = 4; b[a + 0x7D] = 4                                 // highlight 0, shadow 0
        b[a + 0x7F] = 0; b[a + 0x80] = 0; b[a + 0x81] = 2; b[a + 0x82] = 0   // chrome off, grain off
        b[a + 0x84] = 3; b[a + 0x88] = 0                                 // Zone
        b[a + 0xA2] = 1; b[a + 0xA3] = 0; b[a + 0xA4] = 0                // pre-AF off, release, release
        for n in 0..<3 { b[a + 0xAA + n] = 20; b[a + 0xAD + n] = 2; b[a + 0xB0 + n] = 10 }   // 125 / 3200 / 1/125
        b[a + 0x127] = 0
        for (n, v) in [2, 3, 2, 0, 3, 2].enumerated() { b[a + 0x128 + n] = UInt8(v) }
        for (n, v) in [0, 0, 2, 1, 2, 0].enumerated() { b[a + 0x12F + n] = UInt8(v) }
        for (n, v) in [1, 0, 1, 2, 1, 1].enumerated() { b[a + 0x135 + n] = UInt8(v) }
        b[a + 0x145] = 2
    }
    // Slot 2 differs where the tests want a second value.
    b[0xFC00 + 0x32] = 3            // Normal+RAW
    b[0xFC00 + 0x84] = 2            // Single point
    b[0xFC00 + 0x127] = 3           // AF-C set 4: tracking 0, speed 1, zone front
    edit(&b)
    return try FujiSettingsFile(bytes: b)
}

/// One synthetic frame. `count` is the body's frame number (maker note ImageCount).
private func frame(_ name: String, count: Int, filmMode: Int = 0x600, iso: Int = 125, shutter: (Int, Int) = (10, 5000), quality: String = "FINE",
                   afMode: Int = 256, priority: Int = 0x11, afc: Int = 0x102, dr: Int = 100, program: Int = 2, size: (Int, Int)? = (7728, 5152),
                   crop: Int = 0, shadow: Int = 0, shutterType: Int = 0, make: String = "FUJIFILM", raf: Bool = false) -> LookCounts.FileReading {
    let note: [Int: SyntheticJPEG.Shot.NoteValue] = [
        0x0010: .ascii("SYNTHETIC-BODY-SERIAL"), 0x1000: .ascii(quality), 0x1002: .shorts([0]), 0x100A: .slongs([0, 0]), 0x100F: .slongs([0]),
        0x1021: .shorts([0]), 0x1022: .shorts([afMode]), 0x102B: .shorts([priority]), 0x102D: .longs([0x0101]), 0x102E: .longs([afc]),
        0x1040: .slongs([shadow]), 0x1041: .slongs([0]), 0x1047: .longs([0]), 0x1048: .longs([0]), 0x104C: .longs([0]), 0x104D: .longs([crop]),
        0x104E: .longs([0]), 0x1050: .shorts([shutterType]), 0x1103: .longs([0]), 0x1403: .shorts([dr]), 0x1438: .longs([count]), 0x4100: .shorts([0]),
    ]
    let shot = SyntheticJPEG.Shot(iso: iso, exposure: shutter, fNumber: (280, 100), program: program, metering: 5, flash: 0,
                                  width: size?.0, height: size?.1, note: note)
    let jpeg = SyntheticJPEG.make(make: make, dateTimeOriginal: String(format: "2026:10:09 10:%02d:%02d", count / 60 % 60, count % 60),
                                  payloadBytes: 32, filmMode: filmMode, saturation: 0, shot: shot)
    let data = raf ? SyntheticJPEG.raf(embedding: jpeg, cfaBytes: 32) : jpeg
    return LookCounts.FileReading(name: name + (raf ? ".RAF" : ".JPG"), directory: "card", exif: ExifReader.read(data))
}

private let velvia = 0x200

@Suite("How a frame was taken, from its metadata")
struct ShotMetadataTests {
    @Test("Exposure tags and the maker note's entries are read from a JPEG and from a RAF; the serial is never kept")
    func read() throws {
        let f = frame("DSCF0001", count: 1, iso: 800, shutter: (10, 1250), quality: "NORMAL", afMode: 1, priority: 0x12, afc: 0x112, dr: 400, crop: 8, shadow: -32)
        let e = try #require(f.exif)
        #expect(e.iso == 800 && e.exposureTime == 0.008 && e.fNumber == 2.8 && e.exposureProgram == 2 && e.meteringMode == 5 && e.flash == 0)
        #expect(e.pixelWidth == 7728 && e.pixelHeight == 5152 && e.fujiFilmMode == 0x600 && e.isX100VI)
        let n = try #require(e.fuji)
        #expect(n.quality == "NORMAL" && n.whiteBalance == "Auto" && n.afMode == "Single point" && n.focusMode == "Auto")
        #expect(n.afsPriority == "Focus" && n.afcPriority == "Release" && n.preAF == "Off" && n.focusModeDetail == "AF-S")
        #expect(n.afcSettings?.tracking == 2 && n.afcSettings?.speed == 1 && n.afcSettings?.zone == 1)
        #expect(n.shadow == 2 && n.highlight == 0 && n.dynamicRange == 400 && n.cropped == true && n.shutterUsed == "Mechanical")
        #expect(n.wbShift?.red == 0 && n.clarity == 0 && n.grainStrength == "Off" && n.drive == "Single" && n.facesDetected == 0)
        #expect(n.strings[0x0010] == nil && n.ints[0x0010] == nil, "the internal serial number is skipped")
        let raw = try #require(frame("DSCF0001", count: 1, iso: 800, raf: true).exif)
        #expect(raw.iso == 800 && raw.fuji?.afMode == "Zone")
        // A frame without the extra tags reads as before.
        let plain = try #require(ExifReader.read(SyntheticJPEG.make(dateTimeOriginal: "2026:10:09 10:00:00", filmMode: 0x600)))
        #expect(plain.iso == nil && plain.exposureTime == nil && plain.fuji?.afMode == nil && plain.fujiFilmMode == 0x600)
    }

    @Test("A maker note cut anywhere, or pointing outside itself, never traps and never reads beyond its end")
    func bounds() {
        let note = SyntheticJPEG.makerNote(filmMode: 0x600, saturation: 0x80, more: [0x100A: .slongs([40, -20]), 0x1000: .ascii("FINE")]) ?? []
        #expect(ExifReader.fujifilmMakerNoteEntries(note, at: 0, end: note.count)?.wbShift?.red == 2)
        #expect(ExifReader.fujifilmMakerNoteEntries(note, at: 0, end: note.count)?.wbShift?.blue == -1)
        for cut in 0..<note.count { _ = ExifReader.fujifilmMakerNoteEntries(Array(note.prefix(cut)), at: 0, end: cut) }
        // With the out-of-line values cut off, the eight-byte entry is skipped and the inline ones still read.
        let short = ExifReader.fujifilmMakerNoteEntries(note, at: 0, end: note.count - 8)
        #expect(short?.wbShift == nil && short?.first(0x1401) == 0x600)
        #expect(ExifReader.fujifilmMakerNoteEntries(Array("NOTFUJI!".utf8) + note.dropFirst(8), at: 0, end: note.count) == nil)
    }
}

@Suite("settings-check-photos (offline)")
struct PhotoSettingsCheckTests {
    /// C1: four frames with ISO raised and the shutter at 1/125, three at the maximum; C2: three frames.
    private func outing() -> [LookCounts.FileReading] {
        var files: [LookCounts.FileReading] = []
        for (i, iso) in [400, 640, 800, 1600].enumerated() { files.append(frame("DSCF000\(i + 1)", count: i + 1, iso: iso, shutter: (10, 1250))) }
        for i in 5...7 { files.append(frame("DSCF000\(i)", count: i, iso: 3200, shutter: (10, 600))) }
        for i in 8...10 {
            files.append(frame("DSCF00\(i)", count: i, filmMode: velvia, quality: "NORMAL", afMode: 1, afc: 0x010))
        }
        return files
    }

    @Test("Frames from two slots that hold different values confirm a field; a value that never varies only agrees")
    func confirmed() throws {
        let check = PhotoSettingsCheck.run(files: outing(), settings: try plannedSettings())
        #expect(check.frames == 10 && check.slots.map(\.slot) == [1, 2] && check.slots.map(\.frames) == [7, 3] && check.unattributed.isEmpty)
        func field(_ key: String) throws -> PhotoSettingsCheck.Field { try #require(check.fields.first { $0.key == key }) }
        for key in ["image_quality", "af_mode", "afc_custom"] {
            let f = try field(key)
            #expect(f.verdict == .confirmed && f.slots.count == 2 && f.summary.contains("10 frames from 2 slots"), "\(key)")
        }
        #expect(try field("afc_custom").slots[1].slotValue == "tracking 0, speed 1, zone Front")
        #expect(try field("image_quality").slots.map(\.slotValue) == ["Fine", "Normal"])
        for key in ["pre_af", "release_priority_afs", "image_size", "aspect_ratio"] {
            let f = try field(key)
            #expect(f.verdict == .agrees && f.summary.contains("cannot tell this byte from any other"), "\(key)")
        }
        // Mechanical+Electronic allows either shutter: a photo says nothing about it.
        #expect(try field("shutter_type").verdict == .notApplicable)
        #expect(check.contradictions == 0)
        // AUTO ISO on C1: three frames at the maximum, four with ISO raised and the shutter held at the minimum.
        let c1 = try #require(check.autoISO.first { $0.slot == 1 })
        #expect(c1.banks.count == 1 && c1.banks[0].name == "AUTO1-3" && c1.highestISO == 3200 && c1.lowestISO == 400)
        #expect(c1.banks[0].maxVerdict == .confirmed && c1.banks[0].maxSummary.contains("3 frames exactly at ISO 3200"))
        #expect(c1.banks[0].minVerdict == .confirmed && c1.banks[0].minSummary.contains("4 frames") && c1.banks[0].minSummary.contains("1/125"))
        // C2 never left the default ISO: nothing confirms its limits.
        let c2 = try #require(check.autoISO.first { $0.slot == 2 })
        #expect(c2.banks[0].maxVerdict == .notEnough && c2.banks[0].maxSummary.contains("never reached") && c2.banks[0].minVerdict == .notEnough)
        let text = check.formattedText()
        #expect(text.contains("CONFIRMED") && text.contains("AGREES, WEAK") && !text.contains("SERIAL") && !text.contains("Harbor"))
        #expect(text.contains("metering") && text.contains("Multi 10") && text.contains("AF-S 10"))
        #expect(try JSONDecoder().decode(PhotoSettingsCheck.self, from: JSONEncoder().encode(check)) == check)
    }

    @Test("A second value seen in too few frames is not a confirmation, and two frames are not enough for anything")
    func weak() throws {
        let files = Array(outing().prefix(9))        // C2 now has two frames
        let check = PhotoSettingsCheck.run(files: files, settings: try plannedSettings())
        let quality = try #require(check.fields.first { $0.key == "image_quality" })
        #expect(quality.verdict == .agrees && quality.summary.contains("Normal: 2") && quality.summary.contains("3 needed"))
        let two = PhotoSettingsCheck.run(files: Array(outing().suffix(2)), settings: try plannedSettings())
        #expect(two.fields.first { $0.key == "af_mode" }?.verdict == .notEnough)
        #expect(two.fields.first { $0.key == "af_mode" }?.summary.contains("2 frames agree") == true)
    }

    @Test("A frame that disagrees is a contradiction, shown with the frames; so is ISO above the maximum or a shutter below the minimum")
    func contradicted() throws {
        var files = outing()
        files.append(frame("DSCF0011", count: 11, iso: 6400, shutter: (10, 1250)))               // above the 3200 maximum
        files.append(frame("DSCF0012", count: 12, iso: 800, shutter: (10, 300)))                  // 1/30 with ISO to spare
        let settings = try plannedSettings { $0[0xF800 + 0xA3] = 1; $0[0xFC00 + 0xA3] = 1 }       // the slots claim Focus
        let check = PhotoSettingsCheck.run(files: files, settings: settings)
        let afs = try #require(check.fields.first { $0.key == "release_priority_afs" })
        #expect(afs.verdict == .contradicted && afs.summary.contains("12 of 12") && afs.slots[0].examples == ["dscf0001", "dscf0002", "dscf0003"])
        #expect(afs.slots[0].photoValues == ["Release": 9] && afs.mapStatus == "VERIFIED-HW")
        let bank = try #require(check.autoISO.first { $0.slot == 1 }?.banks.first)
        #expect(bank.maxVerdict == .contradicted && bank.maxSummary.contains("dscf0011") && bank.maxSummary.contains("set by hand"))
        #expect(bank.minVerdict == .contradicted && bank.minSummary.contains("dscf0012 1/30 at ISO 800"))
        #expect(check.contradictions == 3 && check.formattedText().contains("CONTRADICTED"))
        // A shutter the photographer chose says nothing about the minimum.
        let manual = PhotoSettingsCheck.run(files: [frame("DSCF0001", count: 1, iso: 800, shutter: (10, 300), program: 1)], settings: try plannedSettings())
        #expect(manual.autoISO.first?.banks.first?.minVerdict == .notEnough && manual.autoISO.first?.banks.first?.minSummary.contains("set by hand") == true)
    }

    @Test("Frames that cannot be tied to one slot are left out, and with none left the answer is not applicable")
    func notApplicable() throws {
        // Provia is on five slots; the Classic Chrome frames have another look than C1; one file is from another maker.
        let files = [frame("DSCF0001", count: 1, filmMode: 0x000), frame("DSCF0002", count: 2, shadow: -16), frame("DSCF0003", count: 3, dr: 200),
                     frame("IMG_0004", count: 4, make: "OTHER")]
        let check = PhotoSettingsCheck.run(files: files, settings: try plannedSettings())
        #expect(check.frames == 3 && check.notFujifilm == 1)
        #expect(check.unattributed.count == 1 && check.unattributed[0].filmSimulation == "Provia" && check.unattributed[0].reason.contains("C3 and C4"))
        #expect(check.slots.count == 1 && check.slots[0].frames == 0 && check.slots[0].leftOut == 2)
        #expect(check.slots[0].lookDifferences == ["shadow +1 in the photo, 0 in the slot", "dynamic range DR200 in the photo, DR100 in the slot"])
        #expect(check.fields.allSatisfy { $0.verdict == .notApplicable } && check.autoISO.isEmpty && check.contradictions == 0)
        let text = check.formattedText()
        #expect(text.contains("Not applicable") && text.contains("2 left out") && !text.contains("CONFIRMED"))
    }

    @Test("A RAF, its JPEG and a renamed copy are one frame; a cropped frame is not held against the image size")
    func frames() throws {
        var files = [frame("DSCF0001", count: 1, raf: true), frame("DSCF0001", count: 1), frame("best-of-day", count: 1)]
        files += [frame("DSCF0002", count: 2, size: (5472, 3648), crop: 8), frame("DSCF0003", count: 3), frame("DSCF0004", count: 4)]
        let check = PhotoSettingsCheck.run(files: files, settings: try plannedSettings())
        #expect(check.filesRead == 6 && check.frames == 4 && check.slots[0].frames == 4)
        let size = try #require(check.fields.first { $0.key == "image_size" })
        #expect(size.slots[0].compared == 3 && size.slots[0].photoValues == ["L": 3])
        #expect(PhotoSettingsCheck.imageSizes["3264x2592"]?.aspect == "5:4" && PhotoSettingsCheck.imageSizes.count == 15)
        #expect(PhotoSettingsCheck.seconds("1/125") == 0.008 && PhotoSettingsCheck.seconds("1s") == 1 && PhotoSettingsCheck.seconds("AUTO") == nil)
    }

    @Test("A folder is walked read-only")
    func folder() throws {
        let root = try TempDir.make("settings-check-photos")
        defer { try? FileManager.default.removeItem(at: root) }
        let shot = SyntheticJPEG.Shot(iso: 400, exposure: (10, 1250), program: 2, width: 7728, height: 5152, note: [0x1438: .longs([7]), 0x1022: .shorts([256])])
        let jpeg = SyntheticJPEG.make(dateTimeOriginal: "2026:10:09 10:00:00", payloadBytes: 32, filmMode: 0x600, shot: shot)
        try jpeg.write(to: root.appendingPathComponent("DSCF0007.JPG"))
        try Data("not a photo".utf8).write(to: root.appendingPathComponent("notes.txt"))
        let before = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
        let check = try PhotoSettingsCheck.scan(folder: root.path, settings: try plannedSettings())
        #expect(check.filesRead == 1 && check.frames == 1 && check.slots.first?.slot == 1 && check.fields.first { $0.key == "af_mode" }?.verdict == .notEnough)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() == before)
        #expect(try Data(contentsOf: root.appendingPathComponent("DSCF0007.JPG")) == jpeg)
        #expect(throws: CameraError.self) { try PhotoSettingsCheck.scan(folder: root.appendingPathComponent("missing").path, settings: try plannedSettings()) }
    }
}

@Suite("Ranked candidates and the confirmation session")
struct CandidateAndSessionTests {
    @Test("Candidates: never on a pinned byte, ranked 1…n per byte, each with its reasoning")
    func candidates() throws {
        var ranks: [Int: [Int]] = [:]
        for c in SettingsMap.candidates {
            #expect(SettingsMap.slotField(atRel: c.rel) == nil, "\(c.label) sits on a pinned byte")
            #expect(!c.reasoning.isEmpty && !c.label.isEmpty)
            ranks[c.rel, default: []].append(c.rank)
        }
        for (rel, r) in ranks { #expect(r.sorted() == Array(1...r.count), "ranks at \(rel)") }
        #expect(SettingsMap.candidates(atRel: 0x121).map(\.rank) == [1, 2] && SettingsMap.candidates(atRel: 0x127).isEmpty)
        #expect(Set(SettingsMap.candidates.map(\.confidence)) == [.medium, .low], "nothing unconfirmed is ranked high")
        // The diff names the candidates of an unlabelled byte, with the new value decoded.
        let f = try plannedSettings()
        var after = f.bytes
        after[0xF800 + 0x121] = 1
        let d = try SettingsDiff.compare(before: f, after: try FujiSettingsFile(bytes: after))
        let hints = try #require(d.slots.first { $0.rel == 0x121 }).hints
        #expect(hints.contains { $0.contains("candidate 1 for +0x121 (medium): eye detection") && $0.hasSuffix("Right") })
        #expect(hints.contains { $0.contains("candidate 2") && $0.hasSuffix("Bird") })
        let report = SettingsMap.report(for: f)
        #expect(report.candidates.count == SettingsMap.candidates.count && report.candidates.allSatisfy { $0.raw.count == 7 })
        #expect(report.formattedText().contains("Ranked candidates"))
    }

    @Test("The AF-C tables and AF-S priority are hardware-verified and writable; AF-C priority stays behind allowHypothesis")
    func afc() throws {
        let f = try plannedSettings()
        let rows = SettingsMap.report(for: f).rows
        #expect(rows.first { $0.key == "afc_custom" }?.values[1] == "Set 4" && rows.first { $0.key == "afc_custom" }?.status == "VERIFIED-HW")
        #expect(rows.first { $0.key == "afc_zone_set4" }?.values.first == "Front" && rows.first { $0.key == "afc_tracking_set2" }?.values.first == "3")
        #expect(SettingsMap.slotField("afc_speed_custom")?.rel == 0x134 && SettingsMap.slotField("afc_zone_custom")?.status == .hypothesis)
        #expect(!SettingsMap.floating.contains { $0.key == "afc_custom" })
        #expect(SettingsMap.slotField("release_priority_afs")?.status == .verifiedHW)
        #expect(FujiSettingsFile.slotField("release_priority_afs")?.status == .verified)
        #expect(FujiSettingsFile.slotField("afc_custom")?.status == .verified)
        #expect(FujiSettingsFile.slotField("release_priority_afc")?.status == .hypothesis)
        #expect(throws: Never.self) {
            try f.applyingSlotPlan(SlotPlan(slots: [.init(slot: 1, behaviour: ["release_priority_afs": "Release", "afc_custom": "Set 4"])]))
        }
        #expect(throws: SettingsFileError.self) {
            try f.applyingSlotPlan(SlotPlan(slots: [.init(slot: 1, behaviour: ["release_priority_afc": "Focus"])]), allowHypothesis: false)
        }
    }

    @Test("Every round changes a different item on each of the seven slots, with at most one camera-wide change")
    func rounds() {
        #expect(SettingsSession.rounds.map(\.number) == Array(1...8) && SettingsSession.coreRounds == 7)
        for r in SettingsSession.rounds {
            #expect(r.steps.filter { $0.slot > 0 }.map(\.slot) == Array(1...7), "round \(r.number)")
            #expect(r.steps.filter { $0.slot == 0 }.count <= 1 && r.steps.allSatisfy { !$0.otherwise.isEmpty && !$0.set.isEmpty })
            for step in r.steps {
                #expect(step.slot > 0 || step.expect.isEmpty)
                for x in step.expect {
                    let known = SettingsMap.slotField(atRel: x.rel) != nil || !SettingsMap.candidates(atRel: x.rel).isEmpty
                    #expect(known, "round \(r.number) C\(step.slot) expects a byte the map does not name")
                }
            }
        }
        // Every candidate above low is put to the test by some step.
        let tested = Set(SettingsSession.rounds.flatMap(\.steps).flatMap(\.expect).map(\.rel))
        for c in SettingsMap.candidates where c.confidence != .low && c.rel != 0x144 { #expect(tested.contains(c.rel), "\(c.label)") }
        let text = SettingsSession.formattedText()
        #expect(text.contains("about 70 minutes") && text.contains("Round 1: Focus area and detection") && text.contains("C7  AF/MF SETTING > AF-C CUSTOM SETTINGS = SET 4"))
        #expect(SettingsSession.formattedText(round: 3).contains("+0x144 → 0") && !SettingsSession.formattedText(round: 3).contains("Round 1"))
    }

    @Test("Checking a round: as expected, another byte moved, nothing moved, and the camera-wide change")
    func check() throws {
        let f = try plannedSettings { $0[0x10400 + 0x124] = 1; $0[0x6E8] = 0 }
        var after = f.bytes
        after[0xF800 + 0x84] = 2                                    // C1 AF MODE = SINGLE POINT, as expected
        after[0xFC00 + 0x84] = 0                                    // C2 WIDE/TRACKING: +0x84 moved, the companion did not
        after[0x10000 + 0x84] = 0; after[0x10000 + 0x88] = 1        // C3 ALL, as expected
        after[0x10400 + 0x124] = 0                                  // C4 face/eye off: another byte than expected
        after[0x11000 + 0x127] = 3                                  // C7 SET 4, as expected
        after[0x6E8] = 2                                            // the selector, outside the slots
        let diff = try SettingsDiff.compare(before: f, after: try FujiSettingsFile(bytes: after))
        let result = SettingsSession.check(round: 1, diff: diff)
        let text = result.lines.joined(separator: "\n")
        #expect(!result.asExpected)
        #expect(text.contains("C1  AF MODE = SINGLE POINT: as expected") && text.contains("C7  AF-C CUSTOM SETTINGS = SET 4: as expected"))
        #expect(text.contains("C2  AF MODE = WIDE/TRACKING: NOT as expected") && text.contains("read it as the AF point display flag"))
        #expect(text.contains("C4  FACE/EYE DETECTION SETTING = OFF: NOT as expected") && text.contains("+0x124 01 → 00"))
        #expect(text.contains("C5  SUBJECT DETECTION SETTING") && text.contains("nothing moved in the slot record"))
        #expect(text.contains("camera-wide  focus mode selector = from S to C: moved outside the slot records: 0x006E8"))
        // A step with no candidate reports the byte that moved as the item's home; a right byte with another value says so.
        var third = f.bytes
        third[0x10000 + 0x90] &+= 9
        third[0x11000 + 0xAC] = 15; third[0x11000 + 0xAF] = 3; third[0x11000 + 0xB2] = 9
        let r3 = SettingsSession.check(round: 3, diff: try SettingsDiff.compare(before: f, after: try FujiSettingsFile(bytes: third)))
        let t3 = r3.lines.joined(separator: "\n")
        #expect(t3.contains("C3  PHOTOMETRY = SPOT: moved: +0x090") && t3.contains("Right byte, another value at +0x0B2"))
        #expect(SettingsSession.check(round: 99, diff: diff).asExpected == false)
    }
}

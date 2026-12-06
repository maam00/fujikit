// `fuji settings-check-photos`: what a folder of photographs says about the behaviour bytes of a settings file.
// Offline and read-only: every photo is opened for reading and only its first bytes are read; nothing is written.
//
// Each frame records how it was taken (ExifReader: ISO, shutter time, exposure program, pixel size, and the Fujifilm
// maker note's focus, priority, AF-C and look tags). The film simulation says which custom slot the frame came from,
// when exactly one slot of the file holds that simulation and the rest of the frame's look agrees with that slot. For
// such frames the recorded values are compared with what the map (SettingsMap) decodes from the slot record.
//
// What it will not do: call a field confirmed because nothing disagreed. A byte that holds the same value on every
// photographed slot "agrees" with any photo, and so would any other constant byte; that is reported as weak. Confirmed
// needs frames from slots that hold different values, or (AUTO ISO) frames whose numbers show the limit at work.
import Foundation

public struct PhotoSettingsCheck: Codable, Sendable, Equatable {
    public enum Verdict: String, Codable, Sendable {
        case confirmed
        /// Nothing disagrees, but the frames cannot tell this byte from any other byte that never varies.
        case agrees = "agrees, weak"
        case contradicted
        case notEnough = "not enough frames"
        case notApplicable = "not applicable"
    }

    /// One field in one slot.
    public struct SlotLine: Codable, Sendable, Equatable {
        public var slot: Int
        /// What the map decodes from the slot record.
        public var slotValue: String
        public var compared: Int
        public var agreeing: Int
        /// What the frames recorded, with how many frames each.
        public var photoValues: [String: Int]
        /// Up to three frames that disagree, by file name without extension.
        public var examples: [String]
    }

    public struct Field: Codable, Sendable, Equatable {
        public var key: String
        public var label: String
        /// The map's status for this byte: VERIFIED-HW, CONSISTENT, HYPOTHESIS, IMPLAUSIBLE or CANDIDATE.
        public var mapStatus: String
        public var verdict: Verdict
        public var summary: String
        public var slots: [SlotLine]
    }

    /// One AUTO ISO preset of one slot against that slot's frames.
    public struct Bank: Codable, Sendable, Equatable {
        /// "AUTO1", or "AUTO1-3" when the three presets hold the same values.
        public var name: String
        public var defaultISO: String
        public var maxISO: String
        public var minShutter: String
        public var maxVerdict: Verdict
        public var maxSummary: String
        public var minVerdict: Verdict
        public var minSummary: String
    }

    public struct AutoISO: Codable, Sendable, Equatable {
        public var slot: Int
        public var frames: Int
        public var lowestISO: Int?
        public var highestISO: Int?
        public var banks: [Bank]
    }

    public struct SlotFrames: Codable, Sendable, Equatable {
        public var slot: Int
        public var filmSimulation: String
        /// Frames used for the comparisons.
        public var frames: Int
        /// Frames with this slot's film simulation whose look differs from the slot's: taken under other settings.
        public var leftOut: Int
        public var lookDifferences: [String]
    }

    public struct Unattributed: Codable, Sendable, Equatable {
        public var filmSimulation: String
        public var frames: Int
        public var reason: String
    }

    /// Something every frame records for which the file has no located byte yet.
    public struct Observed: Codable, Sendable, Equatable {
        public var label: String
        public var values: [String: Int]
    }

    public static let assumptions = [
        "A frame belongs to a slot when exactly one slot holds its film simulation and the rest of its recorded look matches that slot.",
        "The settings file is taken to describe the camera at the time of the photos; frames whose look differs are left out.",
        "AUTO ISO lines assume the ISO dial was on A. A frame taken at a hand-set ISO looks like a contradiction.",
        "A photo records the shutter that fired and the faces found, not the menu setting behind them.",
    ]

    public var folder: String
    public var filesRead: Int
    public var frames: Int
    public var notFujifilm: Int
    public var unreadable: Int
    public var minFrames: Int
    public var slots: [SlotFrames]
    public var unattributed: [Unattributed]
    public var autoISO: [AutoISO]
    public var fields: [Field]
    public var observed: [Observed]
    public var assumptions = PhotoSettingsCheck.assumptions

    /// Any field or AUTO ISO line contradicted.
    public var contradictions: Int {
        fields.filter { $0.verdict == .contradicted }.count
            + autoISO.flatMap(\.banks).reduce(0) { $0 + ($1.maxVerdict == .contradicted ? 1 : 0) + ($1.minVerdict == .contradicted ? 1 : 0) }
    }

    // MARK: Frames

    /// One exposure with the files found for it.
    struct Frame: Sendable {
        var stem: String
        var exif: ExifInfo
        var hasJPEG: Bool
        var look: ShotLook
    }

    /// One frame is one capture time plus the maker note's ImageCount (0x1438, the body's running frame number), so a
    /// RAF, its JPEG and any renamed copy of either count once. Without that tag: the same file name and capture time.
    /// The JPEG's reading is kept when there is one: only it carries the JPEG's pixel size.
    static func frames(from files: [LookCounts.FileReading]) -> (frames: [Frame], notFujifilm: Int, unreadable: Int) {
        var order: [String] = []
        var found: [String: Frame] = [:]
        var notFujifilm = 0, unreadable = 0
        for f in files {
            guard let exif = f.exif else { unreadable += 1; continue }
            guard exif.isFujifilm else { notFujifilm += 1; continue }
            let stem = LookCounts.stem(f.name)
            let time = exif.captured?.iso ?? "no time in \(f.directory)"
            let key = exif.fuji?.first(0x1438).map { "#\($0)|\(time)" } ?? stem + "|" + time
            let isJPEG = LookCounts.jpegExtensions.contains((f.name as NSString).pathExtension.lowercased())
            if let have = found[key] {
                if isJPEG && !have.hasJPEG { found[key] = Frame(stem: have.stem, exif: exif, hasJPEG: true, look: ShotLook(exif)) }
            } else {
                order.append(key)
                found[key] = Frame(stem: stem, exif: exif, hasJPEG: isJPEG, look: ShotLook(exif))
            }
        }
        return (order.compactMap { found[$0] }, notFujifilm, unreadable)
    }

    // MARK: Reading the slot

    private struct Slot: Sendable {
        var file: FujiSettingsFile
        var number: Int

        var anchor: Int { file.anchors[number - 1] }
        func raw(_ rel: Int) -> Int { Int(file.bytes[anchor + rel]) }
        /// The map's name for a pinned field's value, nil when the map has none.
        func value(_ key: String) -> String? {
            guard let f = SettingsMap.slotField(key) else { return nil }
            return f.decode(file.bytes[anchor + f.rel..<anchor + f.rel + f.length])
        }
        func number(_ key: String) -> Double? { value(key).flatMap { Double($0) } }
    }

    /// Where the recorded look of a frame differs from the slot's, in words. Only tags with a plain encoding.
    private static func lookDifferences(_ exif: ExifInfo, _ slot: Slot) -> [String] {
        guard let note = exif.fuji else { return [] }
        var out: [String] = []
        func compare(_ what: String, _ photo: String?, _ file: String?) {
            if let photo, let file, photo != file { out.append("\(what) \(photo) in the photo, \(file) in the slot") }
        }
        func compare(_ what: String, _ photo: Double?, _ file: Double?) {
            if let photo, let file, photo != file { out.append("\(what) \(signed(photo)) in the photo, \(signed(file)) in the slot") }
        }
        if slot.value("d_range_priority") == "Off", let dr = slot.value("dynamic_range"), dr != "Auto" {
            compare("dynamic range", note.dynamicRange.map { "DR\($0)" }, dr)
        }
        let wb = slot.value("white_balance")
        compare("white balance", note.whiteBalance, wb.flatMap { note.whiteBalance == nil || comparableWB.contains($0) ? $0 : nil })
        if let wb, let entry = SettingsMap.wbShiftEntries.firstIndex(of: wb), let shift = note.wbShift, note.whiteBalance == wb {
            compare("WB shift red", Double(shift.red), slot.number("wb_shift_red_\(entry)"))
            compare("WB shift blue", Double(shift.blue), slot.number("wb_shift_blue_\(entry)"))
        }
        compare("grain", note.grainStrength, slot.value("grain_strength"))
        if note.grainStrength != "Off" { compare("grain size", note.grainSize, slot.value("grain_size")) }
        compare("color chrome", note.colorChrome, slot.value("color_chrome"))
        compare("color chrome FX blue", note.colorChromeFXBlue, slot.value("color_chrome_fx_blue"))
        compare("highlight", note.highlight, slot.number("highlight"))
        compare("shadow", note.shadow, slot.number("shadow"))
        compare("clarity", note.clarity.map(Double.init), slot.number("clarity"))
        return out
    }

    private static let comparableWB: Set<String> = [
        "Auto", "Auto White Priority", "Auto Ambience Priority", "Daylight", "Shade", "Fluorescent 1", "Incandescent", "Underwater", "Kelvin",
    ]

    private static func signed(_ v: Double) -> String {
        let text = v == v.rounded() ? "\(Int(abs(v)))" : "\(abs(v))"
        return v > 0 ? "+" + text : v < 0 ? "-" + text : "0"
    }

    /// IMAGE SIZE options: pixel size → (size, aspect). `CITED` FUJIFILM X100VI owner's manual, IMAGE SIZE.
    static let imageSizes: [String: (size: String, aspect: String)] = {
        var t: [String: (String, String)] = [:]
        for (size, rows) in [("L", [(7728, 5152, "3:2"), (6864, 5152, "4:3"), (7728, 4344, "16:9"), (6432, 5152, "5:4"), (5152, 5152, "1:1")]),
                             ("M", [(5472, 3648, "3:2"), (4864, 3648, "4:3"), (5472, 3080, "16:9"), (4560, 3648, "5:4"), (3648, 3648, "1:1")]),
                             ("S", [(3888, 2592, "3:2"), (3456, 2592, "4:3"), (3888, 2184, "16:9"), (3264, 2592, "5:4"), (2592, 2592, "1:1")])] {
            for (w, h, aspect) in rows { t["\(w)x\(h)"] = (size, aspect) }
        }
        return t
    }()

    // MARK: The fields a photo can speak to

    private struct Probe: Sendable {
        var key: String
        var label: String
        var status: String
        /// The slot's value in the map's words; nil when this slot cannot be compared.
        var slot: @Sendable (Slot) -> String?
        /// The frame's value in the same words; nil when this frame says nothing about the field.
        var photo: @Sendable (Frame, Slot) -> String?
    }

    private static func status(_ key: String) -> String { SettingsMap.slotField(key)?.status.rawValue ?? "CANDIDATE" }

    private static let probes: [Probe] = [
        Probe(key: "image_quality", label: "Image quality (JPEG part)", status: status("image_quality"),
              slot: { s in s.value("image_quality").flatMap { ["Fine": "Fine", "Fine+RAW": "Fine", "Normal": "Normal", "Normal+RAW": "Normal"][$0] } },
              photo: { f, _ in f.hasJPEG ? f.exif.fuji?.quality.flatMap { ["FINE": "Fine", "NORMAL": "Normal"][$0] } : nil }),
        Probe(key: "image_size", label: "Image size", status: status("image_size"),
              slot: { $0.value("image_size") }, photo: { f, _ in uncroppedSize(f)?.size }),
        Probe(key: "aspect_ratio", label: "Aspect ratio", status: status("aspect_ratio"),
              slot: { $0.value("aspect_ratio") }, photo: { f, _ in uncroppedSize(f)?.aspect }),
        Probe(key: "af_mode", label: "Focus area mode", status: status("af_mode"),
              slot: { $0.value("af_all") == "On" ? nil : $0.value("af_mode") },
              photo: { f, _ in f.exif.fuji?.focusMode == "Manual" ? nil : f.exif.fuji?.afMode }),
        Probe(key: "pre_af", label: "Pre-AF", status: status("pre_af"), slot: { $0.value("pre_af") }, photo: { f, _ in f.exif.fuji?.preAF }),
        Probe(key: "release_priority_afs", label: "Release/focus priority AF-S", status: status("release_priority_afs"),
              slot: { $0.value("release_priority_afs") }, photo: { f, _ in f.exif.fuji?.afsPriority }),
        Probe(key: "release_priority_afc", label: "Release/focus priority AF-C", status: status("release_priority_afc"),
              slot: { $0.value("release_priority_afc") }, photo: { f, _ in f.exif.fuji?.afcPriority }),
        // The selected AF-C set, through the slot's own tables: the photo records the three parameters, not the set.
        Probe(key: "afc_custom", label: "AF-C custom settings (parameters of the selected set)", status: status("afc_custom"),
              slot: { s in
                  let set = s.raw(0x127)
                  guard (0...5).contains(set), let zone = SettingsMap.afcZoneCodes[s.raw(0x135 + set)] else { return nil }
                  return "tracking \(s.raw(0x128 + set)), speed \(s.raw(0x12F + set)), zone \(zone)"
              },
              photo: { f, _ in
                  guard let a = f.exif.fuji?.afcSettings, let zone = [0: "Front", 1: "Auto", 2: "Center"][a.zone] else { return nil }
                  return "tracking \(a.tracking), speed \(a.speed), zone \(zone)"
              }),
        // A photo shows the shutter that fired. On the leaf-shutter X100VI both 0 and 3 at +0x144 are Mechanical (MS); 1 is Electronic (ES).
        Probe(key: "shutter_type", label: "Shutter type", status: status("shutter_type"),
              slot: { s in [0: "Mechanical", 1: "Electronic", 3: "Mechanical"][s.raw(0x144)] },
              photo: { f, _ in f.exif.fuji?.shutterUsed.map { $0.hasPrefix("Electronic") ? "Electronic" : $0 } }),
    ]

    private static func uncroppedSize(_ f: Frame) -> (size: String, aspect: String)? {
        guard f.hasJPEG, f.exif.fuji?.cropped != true, let w = f.exif.pixelWidth, let h = f.exif.pixelHeight else { return nil }
        return imageSizes["\(max(w, h))x\(min(w, h))"]
    }

    // MARK: Run

    /// Walk `folder` (read-only) and compare with `settings`.
    public static func scan(folder path: String, settings: FujiSettingsFile, minFrames: Int = 3) throws -> PhotoSettingsCheck {
        let folder = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        let files = try LookCounts.cameraFiles(under: folder).files
        let readings = files.map { url in
            LookCounts.FileReading(name: url.lastPathComponent, directory: url.deletingLastPathComponent().path,
                                   exif: LookCounts.head(url).flatMap(ExifReader.read))
        }
        return run(files: readings, settings: settings, folder: path, minFrames: minFrames)
    }

    public static func run(files: [LookCounts.FileReading], settings: FujiSettingsFile, folder: String = "", minFrames: Int = 3) -> PhotoSettingsCheck {
        let grouped = frames(from: files)
        let slots = (1...7).map { Slot(file: settings, number: $0) }
        let sims = slots.map { $0.value("film_simulation") }

        // Attribute frames to slots.
        var bySlot: [Int: [Frame]] = [:]
        var leftOut: [Int: (count: Int, why: [String])] = [:]
        var loose: [String: (count: Int, reason: String)] = [:]
        for f in grouped.frames {
            let holders = slots.filter { sims[$0.number - 1] == f.look.label }
            guard case .filmSimulation = f.look, holders.count == 1, let slot = holders.first else {
                let reason: String = switch f.look {
                case .filmSimulation where holders.count > 1: "slots \(holders.map { "C\($0.number)" }.joined(separator: " and ")) both hold this film simulation"
                case .filmSimulation: "no slot of the file holds this film simulation"
                default: "the frame records no film simulation the map names"
                }
                loose[f.look.label, default: (0, reason)].count += 1
                continue
            }
            let differences = lookDifferences(f.exif, slot)
            if differences.isEmpty {
                bySlot[slot.number, default: []].append(f)
            } else {
                var entry = leftOut[slot.number] ?? (0, [])
                entry.count += 1
                for d in differences where !entry.why.contains(d) { entry.why.append(d) }
                leftOut[slot.number] = entry
            }
        }

        var out = PhotoSettingsCheck(
            folder: folder, filesRead: files.count, frames: grouped.frames.count, notFujifilm: grouped.notFujifilm, unreadable: grouped.unreadable,
            minFrames: minFrames, slots: [], unattributed: [], autoISO: [], fields: [], observed: [])
        for s in slots where bySlot[s.number] != nil || leftOut[s.number] != nil {
            out.slots.append(SlotFrames(slot: s.number, filmSimulation: sims[s.number - 1] ?? "?", frames: bySlot[s.number]?.count ?? 0,
                                        leftOut: leftOut[s.number]?.count ?? 0, lookDifferences: leftOut[s.number]?.why ?? []))
        }
        out.unattributed = loose.keys.sorted().map { Unattributed(filmSimulation: $0, frames: loose[$0]!.count, reason: loose[$0]!.reason) }
        out.autoISO = slots.compactMap { s in bySlot[s.number].map { autoISO(s, $0, minFrames: minFrames) } }
        out.fields = probes.map { field($0, slots: slots, bySlot: bySlot, minFrames: minFrames) }
        out.observed = observed(bySlot.values.flatMap { $0 } + [])
        return out
    }

    private static func field(_ p: Probe, slots: [Slot], bySlot: [Int: [Frame]], minFrames: Int) -> Field {
        var lines: [SlotLine] = []
        for s in slots {
            guard let frames = bySlot[s.number], let slotValue = p.slot(s) else { continue }
            var line = SlotLine(slot: s.number, slotValue: slotValue, compared: 0, agreeing: 0, photoValues: [:], examples: [])
            for f in frames {
                guard let photo = p.photo(f, s) else { continue }
                line.compared += 1
                line.photoValues[photo, default: 0] += 1
                if photo == slotValue { line.agreeing += 1 } else if line.examples.count < 3 { line.examples.append(f.stem) }
            }
            if line.compared > 0 { lines.append(line) }
        }
        let compared = lines.reduce(0) { $0 + $1.compared }, agreeing = lines.reduce(0) { $0 + $1.agreeing }
        let slotCount = "\(lines.count) slot\(lines.count == 1 ? "" : "s")"
        // Frames per value the slots hold: a value counts as shown only with at least `minFrames` frames behind it.
        var perValue: [String: Int] = [:]
        for l in lines { perValue[l.slotValue, default: 0] += l.agreeing }
        let shown = perValue.filter { $0.value >= minFrames }
        let (verdict, summary): (Verdict, String)
        if compared == 0 {
            (verdict, summary) = (.notApplicable, "no frame that belongs to a slot records this, or the slot's value cannot be compared")
        } else if agreeing < compared {
            (verdict, summary) = (.contradicted, "\(compared - agreeing) of \(compared) frames record another value than the slot byte decodes to")
        } else if compared < minFrames {
            (verdict, summary) = (.notEnough, "\(compared) frame\(compared == 1 ? "" : "s") agree; fewer than \(minFrames)")
        } else if shown.count > 1 {
            (verdict, summary) = (.confirmed, "\(compared) frames from \(slotCount) agree, with at least \(minFrames) frames behind each of "
                + "\(shown.count) different values: the byte follows the setting")
        } else if perValue.count > 1 {
            let thin = perValue.filter { $0.value < minFrames }.keys.sorted().map { "\($0): \(perValue[$0] ?? 0)" }.joined(separator: ", ")
            (verdict, summary) = (.agrees, "\(compared) frames from \(slotCount) agree and the slots hold \(perValue.count) different values, "
                + "but too few frames show the other value (\(thin); \(minFrames) needed)")
        } else {
            (verdict, summary) = (.agrees, "\(compared) frames from \(slotCount) agree, but every photographed slot holds the same value, "
                + "so the frames cannot tell this byte from any other byte that never varies")
        }
        return Field(key: p.key, label: p.label, mapStatus: p.status, verdict: verdict, summary: summary, slots: lines)
    }

    // MARK: AUTO ISO

    static func seconds(_ shutter: String) -> Double? {
        if shutter.hasSuffix("s"), let v = Double(shutter.dropLast()) { return v }
        let parts = shutter.split(separator: "/")
        if parts.count == 2, let n = Double(parts[0]), let d = Double(parts[1]), d > 0 { return n / d }
        return nil
    }

    static func shutterText(_ t: Double) -> String { t >= 0.3 ? "\((t * 10).rounded() / 10)s" : "1/\(Int((1 / t).rounded()))" }

    private static func autoISO(_ s: Slot, _ frames: [Frame], minFrames: Int) -> AutoISO {
        let usable = frames.filter { $0.exif.iso != nil }
        let isos = usable.compactMap(\.exif.iso)
        func bank(_ n: Int) -> (def: String?, max: String?, min: String?) {
            (s.value("auto_iso\(n)_default"), s.value("auto_iso\(n)_max"), s.value("auto_iso\(n)_min_shutter"))
        }
        let all = (1...3).map(bank)
        let same = all.allSatisfy { $0 == all[0] }
        var banks: [Bank] = []
        for n in same ? [1] : [1, 2, 3] {
            let b = all[n - 1]
            var out = Bank(name: same ? "AUTO1-3" : "AUTO\(n)", defaultISO: b.def ?? "?", maxISO: b.max ?? "?", minShutter: b.min ?? "?",
                           maxVerdict: .notApplicable, maxSummary: "", minVerdict: .notApplicable, minSummary: "")
            guard !usable.isEmpty else {
                out.maxSummary = "no frame of this slot records an ISO"
                out.minSummary = out.maxSummary
                banks.append(out)
                continue
            }
            let highest = isos.max() ?? 0
            // Maximum sensitivity: the highest ISO seen against it.
            if let maxISO = b.max.flatMap({ Int($0) }) {
                let above = usable.filter { ($0.exif.iso ?? 0) > maxISO }
                let atMax = usable.filter { $0.exif.iso == maxISO }
                if !above.isEmpty {
                    out.maxVerdict = .contradicted
                    out.maxSummary = "\(above.count) frame\(above.count == 1 ? "" : "s") above \(maxISO) (highest ISO \(highest): "
                        + above.prefix(3).map(\.stem).joined(separator: ", ") + "); the byte is not this slot's maximum, or ISO was set by hand"
                } else if atMax.count >= minFrames {
                    out.maxVerdict = .confirmed
                    out.maxSummary = "\(atMax.count) frames exactly at ISO \(maxISO) and none above"
                } else if !atMax.isEmpty {
                    out.maxVerdict = .notEnough
                    out.maxSummary = "\(atMax.count) frame\(atMax.count == 1 ? "" : "s") at ISO \(maxISO), none above; fewer than \(minFrames)"
                } else {
                    out.maxVerdict = .notEnough
                    out.maxSummary = "highest ISO seen \(highest), below \(maxISO): the limit was never reached, so nothing confirms it"
                }
            } else {
                out.maxSummary = "the maximum's code has no name in the map"
            }
            // Minimum shutter: frames whose shutter the camera chose (program and aperture priority).
            if b.min == "AUTO" {
                out.minSummary = "AUTO: the camera picks the speed, a photo cannot check it"
            } else if let minT = b.min.flatMap(seconds), let maxISO = b.max.flatMap({ Int($0) }), let def = b.def.flatMap({ Int($0) }) {
                let auto = usable.filter { [2, 3].contains($0.exif.exposureProgram ?? 0) && $0.exif.exposureTime != nil }
                // The lowest ISO the camera could use: the default, or what the frame's dynamic range needs (DR200 250, DR400 500).
                func floor(_ f: Frame) -> Int { max(def, 125 * (f.exif.fuji?.dynamicRange ?? 100) / 100) }
                let slower = auto.filter { ($0.exif.iso ?? 0) < maxISO && ($0.exif.exposureTime ?? 0) > minT * 1.08 }
                let raised = auto.filter { f in (f.exif.iso ?? 0) > floor(f) && (f.exif.iso ?? 0) < maxISO }
                // Held at the minimum, or up to about a third of a stop faster (ISO moves in thirds).
                let held = raised.filter { f in (f.exif.exposureTime ?? 0) <= minT * 1.08 && (f.exif.exposureTime ?? 0) >= minT / 1.33 }
                let faster = raised.count - held.count - raised.filter { ($0.exif.exposureTime ?? 0) > minT * 1.08 }.count
                let range = held.compactMap(\.exif.iso)
                if !slower.isEmpty {
                    out.minVerdict = .contradicted
                    out.minSummary = "\(slower.count) frame\(slower.count == 1 ? "" : "s") slower than \(b.min ?? "?") with ISO still below the maximum ("
                        + slower.prefix(3).map { "\($0.stem) \(shutterText($0.exif.exposureTime ?? 0)) at ISO \($0.exif.iso ?? 0)" }.joined(separator: ", ") + ")"
                } else if held.count >= minFrames {
                    out.minVerdict = .confirmed
                    out.minSummary = "\(held.count) frames with ISO raised (\(range.min() ?? 0) to \(range.max() ?? 0)) and the shutter held at \(b.min ?? "?")"
                } else if !held.isEmpty {
                    out.minVerdict = .notEnough
                    out.minSummary = "\(held.count) frame\(held.count == 1 ? "" : "s") with ISO raised and the shutter held at \(b.min ?? "?"); fewer than \(minFrames)"
                } else {
                    out.minVerdict = .notEnough
                    out.minSummary = auto.isEmpty ? "no frame in program or aperture priority: the shutter was set by hand"
                        : "no frame had ISO raised above its floor with the shutter at \(b.min ?? "?"): the minimum never came into play"
                }
                if faster > 0 {
                    out.minSummary += "; \(faster) frame\(faster == 1 ? "" : "s") had ISO raised with a faster shutter (ISO set by hand, or another preset)"
                }
            } else {
                out.minSummary = "the minimum shutter's code has no name in the map"
            }
            banks.append(out)
        }
        return AutoISO(slot: s.number, frames: usable.count, lowestISO: isos.min(), highestISO: isos.max(), banks: banks)
    }

    // MARK: What the frames show that the file has no byte for yet

    private static func observed(_ frames: [Frame]) -> [Observed] {
        func tally(_ label: String, _ value: (Frame) -> String?) -> Observed? {
            var counts: [String: Int] = [:]
            for f in frames { if let v = value(f) { counts[v, default: 0] += 1 } }
            return counts.isEmpty ? nil : Observed(label: label, values: counts)
        }
        return [
            tally("focus mode (the selector on the body)") { $0.exif.fuji?.focusModeDetail },
            tally("metering") { $0.exif.meteringMode.flatMap { [1: "Average", 2: "Center weighted", 3: "Spot", 5: "Multi"][$0] } },
            tally("exposure mode") { $0.exif.exposureProgram.flatMap { [1: "Manual", 2: "Program", 3: "Aperture priority", 4: "Shutter priority"][$0] } },
            tally("shutter that fired") { $0.exif.fuji?.shutterUsed },
            tally("drive") { $0.exif.fuji?.drive },
            tally("flash") { $0.exif.flash.map { $0 & 1 == 1 ? "fired" : "did not fire" } },
            tally("faces found by the camera") { $0.exif.fuji?.facesDetected.map { $0 > 0 ? "at least one" : "none" } },
            tally("crop (sports finder or digital teleconverter)") { $0.exif.fuji?.cropped.map { $0 ? "cropped" : "full frame" } },
        ].compactMap { $0 }
    }

    // MARK: Text

    public func formattedText() -> String {
        func pad(_ s: String, _ n: Int) -> String { s.count >= n ? s : s + String(repeating: " ", count: n - s.count) }
        func counts(_ v: [String: Int]) -> String { v.keys.sorted().map { "\($0) \(v[$0] ?? 0)" }.joined(separator: ", ") }
        var lines = ["Settings check from photos: \(frames) frame\(frames == 1 ? "" : "s") in \(filesRead) file\(filesRead == 1 ? "" : "s")"
            + (notFujifilm > 0 ? ", \(notFujifilm) not from a Fujifilm camera" : "") + (unreadable > 0 ? ", \(unreadable) unreadable" : "")]
        lines += ["", "Frames per slot (the film simulation names the slot)"]
        for s in slots {
            var line = "  C\(s.slot)  " + pad(s.filmSimulation, 22) + "\(s.frames) compared"
            if s.leftOut > 0 {
                line += ", \(s.leftOut) left out: the look differs from the slot (" + s.lookDifferences.prefix(3).joined(separator: "; ")
                    + (s.lookDifferences.count > 3 ? "; …" : "") + ")"
            }
            lines.append(line)
        }
        for u in unattributed { lines.append("  --  " + pad(u.filmSimulation, 22) + "\(u.frames) frame\(u.frames == 1 ? "" : "s") not used: \(u.reason)") }
        let used = slots.reduce(0) { $0 + $1.frames }
        guard used > 0 else {
            lines += ["", "Not applicable: no frame can be tied to a slot of this settings file, so nothing is confirmed and nothing is contradicted.",
                      "(Photos taken before the file's settings were written look exactly like this.)"]
            return lines.joined(separator: "\n")
        }
        lines += ["", "AUTO ISO (default, maximum, minimum shutter per preset; which preset a slot uses is not located in the file)"]
        for a in autoISO {
            lines.append("  C\(a.slot)  \(a.frames) frame\(a.frames == 1 ? "" : "s")" + (a.lowestISO.map { ", ISO \($0) to \(a.highestISO ?? $0)" } ?? ""))
            for b in a.banks {
                lines.append("      \(b.name) (\(b.defaultISO) / \(b.maxISO) / \(b.minShutter))")
                lines.append("        maximum: \(b.maxVerdict.rawValue): \(b.maxSummary)")
                lines.append("        minimum shutter: \(b.minVerdict.rawValue): \(b.minSummary)")
            }
        }
        lines += ["", "Fields"]
        for f in fields {
            lines.append("  " + pad(f.key, 22) + pad("[\(f.mapStatus)]", 15) + f.verdict.rawValue.uppercased() + ": " + f.summary)
            for l in f.slots {
                var line = "      C\(l.slot) slot says \(l.slotValue); photos: \(counts(l.photoValues))"
                if !l.examples.isEmpty { line += "  (e.g. \(l.examples.joined(separator: ", ")))" }
                lines.append(line)
            }
        }
        if !observed.isEmpty {
            lines += ["", "Recorded by the frames, with no located byte to compare yet"]
            for o in observed { lines.append("  " + pad(o.label, 46) + counts(o.values)) }
        }
        lines += ["", "Read with these assumptions:"] + assumptions.map { "  - " + $0 }
        return lines.joined(separator: "\n")
    }
}

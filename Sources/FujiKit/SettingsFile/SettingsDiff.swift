// `fuji settings-diff` and `fuji settings-map`: two downloads of one camera's settings file compared byte by byte and
// named from SettingsMap, and one file's slots decoded through the whole candidate map. Offline and read-only: files
// in, text or JSON out. The purpose is labelling: change one menu item on the camera, download, and the diff names
// the byte that moved.
//
// What never appears in the output: the header's identity string (the body's serial), and slot names unless asked.
import Foundation

public struct SettingsDiff: Codable, Sendable, Equatable {
    /// One changed field, or one run of adjacent changed bytes the map has no field for.
    public struct Entry: Codable, Sendable, Equatable {
        /// 1…7 for a byte inside a slot record.
        public var slot: Int?
        /// Offset relative to that slot's anchor (negative in the preamble).
        public var rel: Int?
        public var offset: Int
        public var length: Int
        /// Hex of the whole field or run; "(hidden)" for a slot name unless names were asked for.
        public var old: String
        public var new: String
        public var key: String?
        public var label: String?
        public var status: String?
        public var oldMeaning: String?
        public var newMeaning: String?
        /// What else the bytes could be: X-T5 fields whose shift window covers them, or the slot field a
        /// current-settings byte lines up with.
        public var hints: [String]
    }

    public struct Checksum: Codable, Sendable, Equatable {
        public var changed: Bool
        public var oldStored: Int
        public var newStored: Int
        /// (new − old) mod 2¹⁶.
        public var storedDelta: Int
        /// Σ(new − old) over the changed payload bytes outside the checksum field and the volatile spans, mod 2¹⁶.
        public var coveredDelta: Int
        /// The two deltas agree: every changed byte is explained by the additive model of §4.6.
        public var additive: Bool
        /// The field's high u16 differs (it was 0 on every X100VI capture so far; a counter on the X-T5).
        public var highHalfChanged: Bool
    }

    public var layout: String
    public var size: Int
    public var bytesChanged: Int
    /// Header bytes that differ. Their values are never reported.
    public var headerBytesChanged: Int
    /// The identity string differs: the files are from different bodies, or from different firmware of one body.
    public var identityDiffers: Bool
    public var checksum: Checksum
    /// Changes inside C1…C7.
    public var slots: [Entry]
    /// Changes outside the slot records that are not bookkeeping, volatile or the checksum.
    public var global: [Entry]
    /// Camera bookkeeping that moves with any menu edit.
    public var bookkeeping: [Entry]
    /// The spans that differ between any two downloads.
    public var volatile: [Entry]

    /// Changes that can be a setting.
    public var realChanges: Int { slots.count + global.count }

    // MARK: Compare

    public static func compare(before: FujiSettingsFile, after: FujiSettingsFile, includeNames: Bool = false) throws -> SettingsDiff {
        guard before.layout.key == after.layout.key, before.bytes.count == after.bytes.count else {
            throw SettingsFileError.invalid("the two files have different layouts (\(before.layout.key) and \(after.layout.key)); nothing compared")
        }
        let a = before.bytes, b = after.bytes
        let changed = a.indices.filter { a[$0] != b[$0] }
        let header = changed.filter { $0 < before.payloadStart }
        let payload = changed.filter { $0 >= before.payloadStart }

        enum Group { case checksum, volatile, bookkeeping, slot, global }
        func group(_ o: Int) -> Group {
            if SettingsMap.checksumField.contains(o) { return .checksum }
            if SettingsMap.volatileSpans.contains(where: { $0.contains(o) }) { return .volatile }
            if SettingsMap.slotPosition(of: o, anchors: before.anchors) != nil { return .slot }
            return SettingsMap.globalField(at: o)?.kind == .bookkeeping ? .bookkeeping : .global
        }
        /// The whole span a changed byte is reported as: its mapped field, else itself.
        func unit(_ o: Int) -> Range<Int> {
            if let p = SettingsMap.slotPosition(of: o, anchors: before.anchors) {
                if let f = SettingsMap.slotField(atRel: p.rel) {
                    let anchor = before.anchors[p.slot - 1]
                    return anchor + f.rel..<anchor + f.rel + f.length
                }
                return o..<o + 1
            }
            return SettingsMap.globalField(at: o)?.range ?? o..<o + 1
        }

        var covered = 0
        var spans: [(range: Range<Int>, group: Group, mapped: Bool)] = []
        for o in payload {
            let g = group(o)
            if g != .checksum && g != .volatile { covered += Int(b[o]) - Int(a[o]) }
            if g == .checksum { continue }
            if let last = spans.last, last.range.contains(o) { continue }
            let u = unit(o)
            let mapped = u.count > 1 || SettingsMap.globalField(at: o) != nil
                || SettingsMap.slotPosition(of: o, anchors: before.anchors).map { SettingsMap.slotField(atRel: $0.rel) != nil } == true
            // Adjacent unmapped bytes of one group (and one slot) are one run.
            if !mapped, let last = spans.last, !last.mapped, last.group == g, last.range.upperBound == o,
               SettingsMap.slotPosition(of: o, anchors: before.anchors)?.slot == SettingsMap.slotPosition(of: o - 1, anchors: before.anchors)?.slot {
                spans[spans.count - 1].range = last.range.lowerBound..<o + 1
            } else {
                spans.append((u, g, mapped))
            }
        }

        var out = SettingsDiff(
            layout: before.layout.key, size: a.count, bytesChanged: changed.count, headerBytesChanged: header.count,
            identityDiffers: header.contains { (0x34..<0x54).contains($0) },
            checksum: Checksum(changed: before.storedChecksum != after.storedChecksum, oldStored: Int(before.storedChecksum),
                               newStored: Int(after.storedChecksum),
                               storedDelta: (Int(after.storedChecksum) - Int(before.storedChecksum)) & 0xFFFF,
                               coveredDelta: covered & 0xFFFF, additive: false,
                               highHalfChanged: a[SettingsMap.checksumField.lowerBound + 2..<SettingsMap.checksumField.upperBound]
                                   != b[SettingsMap.checksumField.lowerBound + 2..<SettingsMap.checksumField.upperBound]),
            slots: [], global: [], bookkeeping: [], volatile: [])
        out.checksum.additive = out.checksum.storedDelta == out.checksum.coveredDelta
        for s in spans {
            let e = entry(s.range, before: before, after: after, includeNames: includeNames)
            switch s.group {
            case .slot: out.slots.append(e)
            case .global: out.global.append(e)
            case .bookkeeping: out.bookkeeping.append(e)
            case .volatile: out.volatile.append(e)
            case .checksum: break
            }
        }
        return out
    }

    private static func hex(_ bytes: ArraySlice<UInt8>) -> String { bytes.map { String(format: "%02x", $0) }.joined(separator: " ") }

    private static func entry(_ r: Range<Int>, before: FujiSettingsFile, after: FujiSettingsFile, includeNames: Bool) -> Entry {
        let old = before.bytes[r], new = after.bytes[r]
        var e = Entry(slot: nil, rel: nil, offset: r.lowerBound, length: r.count, old: hex(old), new: hex(new), key: nil, label: nil,
                      status: nil, oldMeaning: nil, newMeaning: nil, hints: [])
        if let p = SettingsMap.slotPosition(of: r.lowerBound, anchors: before.anchors) {
            e.slot = p.slot
            e.rel = p.rel
            if let f = SettingsMap.slotField(atRel: p.rel) {
                e.key = f.key
                e.label = f.label
                e.status = f.status.rawValue
                if f.key == "name" && !includeNames {
                    e.old = "(hidden)"
                    e.new = "(hidden)"
                    e.hints = ["a slot name changed; --include-slot-names shows it"]
                } else {
                    e.oldMeaning = f.decode(old)
                    e.newMeaning = f.decode(new)
                    if f.isIllegal(new) { e.hints.append("the new value has no name in the \(f.label) table") }
                }
            } else {
                e.hints = candidateHints(rels: p.rel..<p.rel + r.count, new: Array(new)) + floatingHints(rels: p.rel..<p.rel + r.count, new: Array(new))
            }
            return e
        }
        if let g = SettingsMap.globalField(at: r.lowerBound) {
            e.key = g.key
            e.label = g.label
            e.status = g.status.rawValue
            e.oldMeaning = globalMeaning(g.key, Array(old))
            e.newMeaning = globalMeaning(g.key, Array(new))
        } else if let rel = SettingsMap.mirroredRel(ofLive: r.lowerBound) {
            e.label = "current-settings block"
            var hint = String(format: "lines up with slot offset %@", relText(rel))
            if r.count == 1, let f = SettingsMap.slotField(atRel: rel), f.length == 1 {
                hint += " (\(f.label)"
                if let o = f.decode(old), let n = f.decode(new) { hint += ": \(o) → \(n)" }
                hint += ")"
            }
            e.hints = [hint + " [alignment is a HYPOTHESIS]"]
        } else if let region = SettingsMap.regions.first(where: { $0.range.contains(r.lowerBound) }) {
            e.label = region.name
        }
        return e
    }

    /// "candidate 1 for +0x141 (medium): instant AF setting (0 AF-S, 1 AF-C): AF-C"
    private static func candidateHints(rels: Range<Int>, new: [UInt8]) -> [String] {
        var hints: [String] = []
        for (i, rel) in rels.enumerated() {
            for c in SettingsMap.candidates(atRel: rel) {
                var text = "candidate \(c.rank) for \(relText(rel)) (\(c.confidence.rawValue)): \(c.label)"
                if let name = c.codes[Int(new[i])] { text += ": \(name)" }
                hints.append(text)
            }
        }
        return hints
    }

    /// "could be shutter type (X-T5 +0x12E, shift +0x17): Mechanical+Electronic"
    private static func floatingHints(rels: Range<Int>, new: [UInt8]) -> [String] {
        var hints: [String] = []
        for (i, rel) in rels.enumerated() {
            for c in SettingsMap.floatingCandidates(atRel: rel) {
                var text = "could be \(c.label) (X-T5 \(c.xt5), shift +0x\(String(rel - c.xt5Rel, radix: 16, uppercase: true)))"
                if !c.codes.isEmpty { text += c.codes[Int(new[i])].map { ": \($0)" } ?? ": new value not in its table" }
                if !hints.contains(text) { hints.append(text) }
            }
        }
        return hints.count > 6 ? Array(hints.prefix(6)) + ["… \(hints.count - 6) more candidates"] : hints
    }

    static func globalMeaning(_ key: String, _ b: [UInt8]) -> String? {
        switch key {
        case "custom_slot_index": return b.count == 1 && b[0] < 7 ? "C\(b[0] + 1)" : nil
        case "frame_counter": return b.count == 2 ? "\(Int(b[0]) | Int(b[1]) << 8)" : nil
        case "clock":
            guard b.count == 4 else { return nil }
            let seconds = Int(LE.u32(b, 0))
            // 2000-01-01 00:00:00 is 946,684,800 s after the Unix epoch.
            let f = ISO8601DateFormatter()
            f.timeZone = TimeZone(identifier: "UTC")
            return f.string(from: Date(timeIntervalSince1970: TimeInterval(946_684_800 + seconds)))
        default: return nil
        }
    }

    static func relText(_ rel: Int) -> String { String(format: "%@0x%03X", rel < 0 ? "-" : "+", abs(rel)) }

    // MARK: Text

    public func formattedText() -> String {
        var lines = ["\(layout): \(bytesChanged) byte\(bytesChanged == 1 ? "" : "s") differ"]
        if headerBytesChanged > 0 {
            lines.append("Header: \(headerBytesChanged) byte(s) differ"
                + (identityDiffers ? ", the identity string among them (other body, or other firmware). Values not shown." : ". Values not shown."))
        }
        func row(_ e: Entry) -> String {
            var s = "  "
            if let slot = e.slot, let rel = e.rel { s += "C\(slot) \(Self.relText(rel))  " }
            s += String(format: "@0x%05X  ", e.offset)
            let clip: (String) -> String = { $0.count > 47 ? String($0.prefix(47)) + " …" : $0 }
            s += "\(clip(e.old)) → \(clip(e.new))"
            if let label = e.label {
                s += "   \(e.key.map { "\($0): " } ?? "")"
                if let o = e.oldMeaning, let n = e.newMeaning { s += "\(o) → \(n)" } else { s += label }
                if let status = e.status { s += "  [\(status)]" }
            } else {
                s += "   unmapped"
            }
            for h in e.hints { s += "\n        " + h }
            return s
        }
        func section(_ title: String, _ entries: [Entry]) {
            guard !entries.isEmpty else { return }
            lines.append(title)
            lines += entries.map(row)
        }
        section("Slot records: \(slots.count) change\(slots.count == 1 ? "" : "s")", slots)
        section("Outside the slot records: \(global.count) change\(global.count == 1 ? "" : "s")", global)
        if realChanges == 0 { lines.append("No setting changed: every difference is bookkeeping, volatile or the checksum.") }
        section("Camera bookkeeping (moves with any menu edit; not the setting you changed)", bookkeeping)
        section("Volatile (differs between any two downloads)", volatile)
        if checksum.changed {
            lines.append(String(format: "Checksum @0x108: 0x%04X → 0x%04X (moved by 0x%04X). The changed covered bytes sum to 0x%04X: %@",
                                checksum.oldStored, checksum.newStored, checksum.storedDelta, checksum.coveredDelta,
                                checksum.additive ? "the additive model explains every change"
                                    : "NOT what the additive model predicts; a changed byte lies outside it"))
        } else if checksum.coveredDelta != 0 {
            lines.append(String(format: "Checksum @0x108 unchanged at 0x%04X although the changed covered bytes sum to 0x%04X: not a camera-made pair",
                                checksum.oldStored, checksum.coveredDelta))
        }
        if checksum.highHalfChanged { lines.append("The checksum field's high half (0x10A) changed too: never seen on an X100VI download before.") }
        return lines.joined(separator: "\n")
    }
}

// MARK: - One file through the whole map

extension SettingsMap {
    /// One mapped field decoded for the seven slots.
    public struct Row: Codable, Sendable, Equatable {
        public var key: String
        public var label: String
        public var rel: Int
        public var length: Int
        public var status: String
        public var xt5: String?
        /// Hex per slot, C1…C7 ("(hidden)" for names unless asked).
        public var raw: [String]
        /// Decoded per slot; "?" where the map has no name for the value.
        public var values: [String]
        /// A slot holds a value the field's code table has no name for.
        public var illegal: Bool
        public var evidence: String
        public var confirm: String
    }

    /// One floating X-T5 field at one candidate shift.
    public struct FloatingRow: Codable, Sendable, Equatable {
        public var key: String
        public var label: String
        public var xt5: String
        public var shift: Int
        public var rel: Int
        public var raw: [String]
        /// Every slot's value is in the field's X-T5 table (always true for a flag with no table).
        public var legal: Bool
        /// A pinned field already owns this byte, so the candidate is ruled out.
        public var taken: String?
        /// IMPLAUSIBLE when a slot holds a value the field cannot have (or the byte is taken), else HYPOTHESIS.
        public var status: String
    }

    public struct Coverage: Codable, Sendable, Equatable {
        public var region: String
        public var bytes: Int
        public var nonZero: Int
        /// Non-zero bytes that a pinned field, a labelled global or the current-settings alignment accounts for.
        public var explainedNonZero: Int
    }

    /// One ranked candidate with what C1…C7 hold at its byte.
    public struct CandidateRow: Codable, Sendable, Equatable {
        public var rel: Int
        public var rank: Int
        public var label: String
        public var confidence: String
        public var raw: [String]
        public var reasoning: String
    }

    public struct Report: Codable, Sendable, Equatable {
        public var layout: String
        public var rows: [Row]
        public var floating: [FloatingRow]
        public var candidates: [CandidateRow]
        public var coverage: [Coverage]
    }

    public static func report(for file: FujiSettingsFile, includeNames: Bool = false) -> Report {
        let b = file.bytes
        func hex(_ r: Range<Int>) -> String { b[r].map { String(format: "%02x", $0) }.joined(separator: " ") }
        let rows = slotFields.map { f -> Row in
            let spans = file.anchors.map { $0 + f.rel..<$0 + f.rel + f.length }
            let hidden = f.key == "name" && !includeNames
            return Row(key: f.key, label: f.label, rel: f.rel, length: f.length, status: f.status.rawValue, xt5: f.xt5,
                       raw: spans.map { hidden ? "(hidden)" : hex($0) },
                       values: spans.map { hidden ? "(hidden)" : f.decode(b[$0]) ?? (f.length == 1 ? "\(f.isRaw ? "raw " : "?")\(b[$0.lowerBound])" : "?") },
                       illegal: spans.contains { f.isIllegal(b[$0]) }, evidence: f.evidence, confirm: f.confirm)
        }
        var floatingRows: [FloatingRow] = []
        for c in floating {
            for shift in c.shifts {
                let rel = c.xt5Rel + shift
                let values = file.anchors.map { b[$0 + rel] }
                let legal = c.codes.isEmpty ? values.allSatisfy { $0 <= 1 } : values.allSatisfy { c.codes[Int($0)] != nil }
                let taken = slotField(atRel: rel)?.key
                floatingRows.append(FloatingRow(
                    key: c.key, label: c.label, xt5: c.xt5, shift: shift, rel: rel, raw: values.map { String(format: "%02x", $0) },
                    legal: legal, taken: taken, status: (legal && taken == nil ? Status.hypothesis : .implausible).rawValue))
            }
        }
        // Coverage: how much of the non-zero file the map accounts for.
        var explained = Set<Int>()
        for a in file.anchors {
            for f in slotFields { explained.formUnion(a + f.rel..<a + f.rel + f.length) }
            for t in slotStructure { explained.formUnion(a + t.range.lowerBound..<a + t.range.upperBound) }
        }
        for g in globalFields { explained.formUnion(g.range) }
        for s in liveMirror { explained.formUnion(s.live..<s.live + s.length) }
        explained.formUnion(0..<0xA8)
        var coverage: [Coverage] = []
        for region in regions where region.name != "slot records" {
            let r = region.range.clamped(to: 0..<b.count)
            let nonZero = r.filter { b[$0] != 0 }
            coverage.append(Coverage(region: region.name, bytes: r.count, nonZero: nonZero.count, explainedNonZero: nonZero.filter(explained.contains).count))
        }
        for (i, a) in file.anchors.enumerated() {
            let r = (a - recordLead..<a + recordTail).clamped(to: 0..<b.count)
            let nonZero = r.filter { b[$0] != 0 }
            coverage.append(Coverage(region: "C\(i + 1) record", bytes: r.count, nonZero: nonZero.count, explainedNonZero: nonZero.filter(explained.contains).count))
        }
        let candidateRows = candidates.sorted { ($0.rel, $0.rank) < ($1.rel, $1.rank) }.map { c in
            CandidateRow(rel: c.rel, rank: c.rank, label: c.label, confidence: c.confidence.rawValue,
                         raw: file.anchors.map { String(format: "%02x", b[$0 + c.rel]) }, reasoning: c.reasoning)
        }
        return Report(layout: file.layout.key, rows: rows, floating: floatingRows, candidates: candidateRows, coverage: coverage)
    }
}

extension SettingsMap.Report {
    public func formattedText() -> String {
        func pad(_ s: String, _ n: Int) -> String { s.count >= n ? s : s + String(repeating: " ", count: n - s.count) }
        var lines = ["\(layout): the candidate map, decoded for C1…C7 (docs/SETTINGS-FILE-MAP.md)", ""]
        lines.append(pad("field", 26) + pad("offset", 8) + pad("status", 13) + "C1 | C2 | C3 | C4 | C5 | C6 | C7")
        for r in rows {
            lines.append(pad(r.key, 26) + pad(SettingsDiff.relText(r.rel), 8) + pad(r.status, 13) + r.values.joined(separator: " | ")
                + (r.illegal ? "   << a value outside the table" : ""))
        }
        lines += ["", "Floating X-T5 fields (shift not pinned): where C1…C7 all hold a value the field allows"]
        var keys: [String] = []
        for r in floating where !keys.contains(r.key) { keys.append(r.key) }
        for key in keys {
            let rows = floating.filter { $0.key == key }
            guard let first = rows.first else { continue }
            let legal = rows.filter { $0.legal && $0.taken == nil }.map { SettingsDiff.relText($0.rel) }
            lines.append("  " + pad(key, 24) + pad("X-T5 \(first.xt5)", 34)
                + (legal.isEmpty ? "no legal offset in its window" : "legal at " + legal.joined(separator: " "))
                + (legal.count == rows.count ? "" : "   (\(rows.count - legal.count) of \(rows.count) offsets IMPLAUSIBLE)"))
        }
        lines += ["", "The bytes of C1…C7 across the two floating windows (rows that are zero on every slot left out)"]
        var seen = Set<Int>()
        for r in floating.sorted(by: { $0.rel < $1.rel }) where seen.insert(r.rel).inserted && r.raw.contains(where: { $0 != "00" }) {
            lines.append("  " + pad(SettingsDiff.relText(r.rel), 8) + r.raw.joined(separator: " ") + (r.taken.map { "   \($0)" } ?? ""))
        }
        lines += ["", "Ranked candidates for bytes no field owns (none is a confirmation; docs/SETTINGS-FILE-MAP.md section 8)"]
        for c in candidates {
            lines.append("  " + pad(SettingsDiff.relText(c.rel), 8) + c.raw.joined(separator: " ") + "   \(c.rank). \(c.label)  [\(c.confidence)]")
        }
        lines += ["", "Non-zero bytes the map accounts for"]
        for c in coverage {
            lines.append("  " + pad(c.region, 18) + "\(c.explainedNonZero) of \(c.nonZero) non-zero (\(c.bytes) bytes)")
        }
        return lines.joined(separator: "\n")
    }
}

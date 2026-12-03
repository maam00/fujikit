// What each C slot stores for image quality (D18F) and image size (D18E), for `fuji show`.
// Read-only: both properties are in every slot read and every backup, and no writer ever sends them
// (FujiProp.neverWritten; docs/FUJIFILM-PROTOCOL.md §2.3, §2.6). Only codes seen on hardware get a name; any other
// code is shown as its number, never guessed.
import Foundation

/// Slot image quality (D18F, u16).
public enum FujiImageQuality {
    /// Codes read on hardware (docs/FUJIFILM-PROTOCOL.md §2.3: both `VERIFIED-HW 2026-10-13`).
    public static let verifiedNames: [Int: String] = [4: "RAW+FINE", 5: "RAW+NORMAL"]

    /// "RAW+FINE", or "code:9" for a code without a hardware-verified name (the form SlotFields uses for unknown codes).
    public static func label(_ code: Int) -> String { verifiedNames[code] ?? "code:\(code)" }

    /// The same for a line of text: "RAW+FINE", or "image quality code 9".
    public static func text(_ code: Int?) -> String {
        guard let code else { return "image quality not read" }
        return verifiedNames[code] ?? "image quality code \(code)"
    }
}

/// Slot image size (D18E, u16).
public enum FujiImageSize {
    /// The one code read on hardware (docs/FUJIFILM-PROTOCOL.md §2.3: `7` on all seven slots, `VERIFIED-HW 2026-10-09`).
    public static let verifiedNames: [Int: String] = [7: "L 3:2"]

    public static func label(_ code: Int) -> String { verifiedNames[code] ?? "code:\(code)" }

    public static func text(_ code: Int?) -> String {
        guard let code else { return "image size not read" }
        return verifiedNames[code] ?? "image size code \(code)"
    }
}

extension SlotSnapshot {
    private func code(_ id: UInt16) -> Int? {
        rawProps.first { $0.id == id }?.intValue.map { $0 & 0xFFFF }
    }

    /// D18F as the slot stores it; nil when the camera didn't give it.
    public var imageQualityCode: Int? { code(FujiProp.imageQuality) }

    /// D18E as the slot stores it; nil when the camera didn't give it.
    public var imageSizeCode: Int? { code(FujiProp.imageSize) }

    /// `line` plus what the slot stores for image quality: `C3 "Warm Gold"  Classic Chrome · … · RAW+FINE`.
    public var showLine: String { line + " · " + FujiImageQuality.text(imageQualityCode) }
}

public enum SlotImageQuality {
    /// One plain line per property the slots don't agree on, naming the odd slots. Empty when they all agree.
    /// "Image quality is not the same in every slot: C3 has RAW+NORMAL; the other 6 have RAW+FINE."
    public static func notes(_ slots: [SlotSnapshot]) -> [String] {
        let sorted = slots.sorted { $0.slot < $1.slot }
        func value(_ code: Int?, _ names: [Int: String]) -> String {
            guard let code else { return "no readable value" }
            return names[code] ?? "code \(code)"
        }
        return [
            note("Image quality", sorted.map { ($0.slot, value($0.imageQualityCode, FujiImageQuality.verifiedNames)) }),
            note("Image size", sorted.map { ($0.slot, value($0.imageSizeCode, FujiImageSize.verifiedNames)) }),
        ].compactMap { $0 }
    }

    /// `values` in slot order. Nil when every slot holds the same value.
    static func note(_ what: String, _ values: [(slot: Int, text: String)]) -> String? {
        var order: [String] = []
        var groups: [String: [Int]] = [:]
        for v in values {
            if groups[v.text] == nil { order.append(v.text) }
            groups[v.text, default: []].append(v.slot)
        }
        guard order.count > 1 else { return nil }
        func group(_ text: String) -> String {
            let slots = groups[text] ?? []
            return slots.map { "C\($0)" }.joined(separator: ", ") + (slots.count == 1 ? " has " : " have ") + text
        }
        let head = "\(what) is not the same in every slot: "
        let biggest = order.map { groups[$0]?.count ?? 0 }.max() ?? 0
        let most = order.filter { groups[$0]?.count == biggest }
        // A clear majority: name the odd slots against it. Otherwise list every group.
        if most.count == 1, let common = most.first {
            let odd = order.filter { $0 != common }.map(group)
            return head + odd.joined(separator: "; ") + "; the other \(biggest) have \(common)."
        }
        return head + order.map(group).joined(separator: "; ") + "."
    }
}

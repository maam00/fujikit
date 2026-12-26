import FujiKit

/// Five display-only checks before converting a slot into a portable Recipe.
/// Retain neither the snapshot nor its name, identity, property IDs or raw bytes.
struct RecipeLossReport: Equatable {
    enum Finding: Equatable {
        case represented(String)  // This individual setting has a Recipe equivalent.
        case omitted(String)      // Active setting unavailable in Recipe.
        case neutral(String)      // Off or zero, also absent from the format.
        case inactive             // Monochrome toning on a color simulation.
        case missing              // No such property in this snapshot.
        case unknown              // Ambiguous, unsupported or malformed.
    }

    let whiteBalance: Finding
    let smoothSkin: Finding
    let dRangePriority: Finding
    let warmCool: Finding
    let magentaGreen: Finding

    init(_ slot: SlotSnapshot) {
        let raw = slot.rawProps
        let values = PresetValues(props: raw)

        // PresetValues has UI defaults. Verify presence and width before trusting
        // them. rawProps itself skips invalid hex, so check the original list too.
        func read(_ id: UInt16, _ decode: (UInt16) -> Finding) -> Finding {
            let entries = slot.props.filter { $0.id == Int(id) }
            guard !entries.isEmpty else { return .missing }
            guard entries.count == 1, entries[0].hex.utf8.count == 4,
                  let prop = raw.first(where: { $0.id == id }), prop.bytes.count == 2,
                  let signed = prop.intValue else { return .unknown }
            return decode(UInt16(truncatingIfNeeded: signed))
        }

        whiteBalance = read(FujiProp.whiteBalance) { code in
            if code == LiveWB.autoWhitePriority.rawValue { return .omitted("Auto White Priority") }
            if let wb = WhiteBalance(code: values.whiteBalance) { return .represented(wb.rawValue) }
            guard let other = LiveWB(rawValue: code) else { return .unknown }
            return .omitted(other.label)
        }
        smoothSkin = read(FujiProp.smoothSkin) { code in
            guard let skin = LiveEffect(rawValue: code) else { return .unknown }
            return skin == .off ? .neutral(skin.label) : .omitted(skin.label)
        }
        // The priority is in the slot itself. PresetValues(props:) does not decode it.
        dRangePriority = read(FujiProp.dRangePriority) { code in
            guard let priority = LiveDRangePriority(rawValue: code),
                  priority != .level3 else { return .unknown } // No documented slot mapping.
            return priority == .off ? .neutral(priority.label) : .omitted(priority.label)
        }

        func tint(_ id: UInt16, _ dial: Double) -> Finding {
            read(id) { code in
                let signed = Int16(bitPattern: code)
                guard (-180...180).contains(signed), signed.isMultiple(of: 10) else { return .unknown }
                let result = read(FujiProp.filmSimulation) { _ in
                    guard let sim = FilmSimulation(code: values.filmSimulation) else { return .unknown }
                    guard sim.isMonochrome else { return .inactive }
                    return dial == 0 ? .neutral("0") : .omitted(String(Int(dial)))
                }
                return result == .missing ? .unknown : result
            }
        }
        warmCool = tint(FujiProp.monoWarmCool, values.monoWC)
        magentaGreen = tint(FujiProp.monoMagentaGreen, values.monoMG)
    }
}

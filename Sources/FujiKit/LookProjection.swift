// Offline look translation. The encoders own wire decisions. This layer labels their output.
import Foundation

extension D185Profile: Codable {
    public init(from decoder: any Decoder) throws {
        try self.init(decoder.singleValueContainer().decode(Data.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(bytes)
    }
}

public enum LookProjection {
    public enum Source: Codable, Sendable, Equatable {
        case recipe(Recipe)
        case extracted(ExtractedRecipe)
        case slot(SlotSnapshot)
    }

    public enum Target: Codable, Sendable, Equatable {
        case slot(model: String?, firmware: String? = nil, existing: SlotSnapshot? = nil)
        case rawConv(base: D185Profile, layout: D185Layout = .filmKit)
        case rawConvBase(dynamicRange: DynamicRange, dRangePriority: Int = 0, filmSim: FilmSimulation = .provia)
        case live(model: String? = "X100VI", capabilities: LiveCapabilities? = nil)
        case recipe
    }

    public enum FieldOutcome: String, Codable, Sendable, Equatable {
        case preserved, skipped, forced, defaulted, rounded, dropped, retained, unsupported
    }

    public struct FieldDecision: Codable, Sendable, Equatable {
        public var field: String
        public var outcome: FieldOutcome
        public var sourceValue: String?
        public var targetValue: String?
        public var reason: String

        /// Explicit when activity depends on the destination or another field.
        public var isActive: Bool?

        var unresolved: Bool {
            switch outcome {
            case .unsupported, .dropped, .defaulted, .forced: true
            case .skipped: isActive ?? (![nil, "0", "Off", "DR100", "Auto"].contains(sourceValue))
            case .retained: isActive == true
            case .preserved, .rounded: false
            }
        }
    }

    public enum WriteAuthorization: String, Codable, Sendable, Equatable {
        case verified, readOnly = "read_only", unsupported, offlineOnly = "offline_only"
    }

    public struct Result: Codable, Sendable, Equatable {
        public var sourceKind: String
        public var targetKind: String
        public var targetModel: String?
        public var targetFirmware: String?
        /// The input look in Recipe form, before any target-specific losses.
        public var recipe: Recipe?
        /// In order of processing. A field can incur both extraction and target losses.
        public var decisions: [FieldDecision]
        /// Unsupported, dropped, defaulted, forced, or skipped with an active, non-default request.
        public var unresolved: [FieldDecision]
        public var isRepresentable: Bool
        public var isLossless: Bool
        /// Rounding and inactive skips are acceptable. This is never a camera write permit.
        public var isStrictSafe: Bool
        public var writeAuthorization: WriteAuthorization
        public var summary: String
    }

    public static func compile(source: Source, target: Target) -> Result {
        compile(source: source, target: target, slotWrites: nil)
    }

    // A targeted edit can preserve slot values that Recipe cannot represent, such as tint.
    static func compile(source: Source, target: Target, slotWrites: [PropWrite]?) -> Result {
        var projection = Compiler()
        projection.read(source)
        projection.project(target, slotWrites: slotWrites)
        return projection.result
    }

    private struct Compiler {
        var source = ""
        var target = ""
        var model: String?
        var firmware: String?
        var auth = WriteAuthorization.offlineOnly
        var recipe: Recipe?
        var priority: String?
        var skin: String?
        var decisions: [FieldDecision] = []

        mutating func add(_ field: String, _ outcome: FieldOutcome, _ from: String?, _ to: String?, _ reason: String, active: Bool? = nil) {
            decisions.append(.init(field: field, outcome: outcome, sourceValue: from, targetValue: to, reason: reason, isActive: active))
        }

        mutating func read(_ input: Source) {
            switch input {
            case .recipe(let r):
                source = "recipe"
                recipe = r
            case .slot(let slot):
                source = "slot"
                recipe = slot.recipe
                priority = Self.activePriority(slot)
                let v = slot.values
                if v.smoothSkin != 0 { skin = Effect(level: v.smoothSkin)?.rawValue ?? String(v.smoothSkin) }
                for (key, value) in [("mono_wc", v.monoWC), ("mono_mg", v.monoMG)] where value != 0 {
                    add(key, .dropped, jsNumber(value), nil, "Recipe cannot carry monochrome tint.")
                }
                for (key, value) in [("color", v.color), ("sharpness", v.sharpness), ("clarity", v.clarity)] where value != value.rounded() {
                    add(key, .rounded, jsNumber(value), jsNumber(value.rounded()), "Recipe uses whole steps.")
                }
                // PresetValues deliberately has UI fallbacks for absent/unknown codes (notably NR and
                // grain). Round-trip through the real writer to expose these without another code table.
                if let recipe, (try? recipe.validate()) != nil {
                    let raw = slot.rawProps
                    let encoded = SlotEncoder.writes(for: recipe, base: raw)
                    for (id, key, value) in Self.fields(recipe) {
                        guard let write = encoded.first(where: { $0.propID == id }),
                              !decisions.contains(where: { $0.field == key }) else { continue }
                        if let stored = raw.first(where: { $0.id == id }) {
                            if !FujiCamera.samePropValue(id, write.bytes, stored.bytes) {
                                add(key, .dropped, stored.bytes.hexString, value, "Recipe cannot reproduce the stored slot value.")
                            }
                        } else {
                            add(key, .defaulted, nil, value, "Slot property absent from the snapshot.")
                        }
                    }
                }
            case .extracted(let e):
                source = "extracted"
                recipe = e.recipe
                priority = e.dRangePriority
                for n in e.fieldNotes {
                    if n.field == "d_range_priority", priority != nil { continue }
                    let outcome: FieldOutcome = switch n.kind {
                    case .defaulted: .defaulted
                    case .rounded: .rounded
                    case .clamped, .overridden: .forced
                    case .dropped, .unrepresentable, .unmapped: .dropped
                    }
                    add(n.field, outcome, n.sourceValue, n.resolvedValue, n.reason)
                }
                for (key, value) in [("mono_wc", e.monoWarmCool), ("mono_mg", e.monoMagentaGreen)] {
                    if let value, value != 0, !e.fieldNotes.contains(where: { $0.field == key }) {
                        add(key, .dropped, String(value), nil, "Recipe cannot carry monochrome tint.")
                    }
                }
                if e.fieldNotes.isEmpty && (!e.warnings.isEmpty || !e.unmappedTags.isEmpty) {
                    add("extraction", .unsupported, nil, nil, "Legacy extraction has unclassified caveats. Extract the original again.")
                }
            }
        }

        static func activePriority(_ slot: SlotSnapshot?) -> String? {
            guard let p = slot?.rawProps.first(where: { $0.id == FujiProp.dRangePriority }) else { return nil }
            let value = LiveDRangePriority(bytes: p.bytes)
            return value == .off ? nil : value?.label ?? p.bytes.hexString
        }

        mutating func project(_ destination: Target, slotWrites: [PropWrite]?) {
            switch destination {
            case .slot(let m, let fw, _):
                target = "slot"
                model = m
                firmware = fw
                if let m {
                    switch CameraCompatibility.usbWriteStatus(model: m, firmware: fw) {
                    case .verified: auth = .verified
                    case .readOnly: auth = .readOnly
                    case .unsupported: auth = .unsupported
                    }
                    do { try CameraCompatibility.requireRecipeModel(m) }
                    catch {
                        add("model", .unsupported, m, nil, error.localizedDescription)
                    }
                }
            case .live(let m, _):
                target = "live"
                model = m
                do { try CameraCompatibility.requireLiveModel(m ?? "") }
                catch {
                    auth = .unsupported
                    add("model", .unsupported, m, nil, error.localizedDescription)
                }
            case .rawConv, .rawConvBase: target = "rawconv"
            case .recipe: target = "recipe"
            }
            guard let r = recipe else {
                add("recipe", .unsupported, nil, nil, "The source cannot be expressed as a recipe.")
                return
            }
            do {
                try r.validate()
                if r.whiteBalance != .kelvin && r.kelvin != 0 {
                    add("kelvin", .skipped, String(r.kelvin), nil, "Inactive unless white balance is Kelvin.", active: false)
                }
                switch destination {
                case .slot(_, _, let existing):
                    let plan = slotWrites ?? SlotEncoder.writes(for: r, base: existing?.rawProps ?? [], model: model)
                    wire(r, plan, existing: existing)
                case .live(_, let capabilities):
                    wire(r, LiveLook.plan(for: r), capabilities: capabilities)
                case .rawConv(let base, let layout):
                    try render(r, base, layout)
                case .rawConvBase(let dr, let drp, let sim):
                    let layout = D185Layout.filmKit
                    var base = try D185Profile(PTPPack.u16(29) + Data(count: 623))
                    let seed = RenderSettings(filmSim: sim, dynamicRange: dr, dRangePriority: drp)
                    base = try D185Patch.apply(seed, to: base, layout: layout).profile
                    try render(r, base, layout)
                case .recipe:
                    if let priority { add("d_range_priority", .dropped, priority, nil, "Recipe cannot store D-Range Priority.") }
                    if let skin { add("smooth_skin", .dropped, skin, nil, "Recipe cannot store Smooth Skin.") }
                    for (_, key, value) in Self.fields(r) { preserve(key, value) }
                }
            } catch {
                add("recipe", .unsupported, nil, nil, error.localizedDescription)
            }
        }

        mutating func preserve(_ key: String, _ value: String) {
            if !decisions.contains(where: { $0.field == key }) {
                add(key, .preserved, value, value, "Carried through unchanged.")
            }
        }

        // Names and user-facing values only. Never calculate property bytes here.
        static func fields(_ r: Recipe) -> [(UInt16, String, String)] {
            var fields: [(UInt16, String, String)] = [
                (FujiProp.filmSimulation, "film_sim", r.filmSim.rawValue),
                (FujiProp.dynamicRange, "dynamic_range", r.dynamicRange.rawValue),
                (FujiProp.grain, "grain", r.grain.rawValue),
                (FujiProp.colorChrome, "color_chrome", r.colorChrome.rawValue),
                (FujiProp.colorChromeFxBlue, "color_chrome_fx_blue", r.colorChromeFxBlue.rawValue),
                (FujiProp.whiteBalance, "white_balance", r.whiteBalance.rawValue),
                (FujiProp.wbShiftR, "wb_shift_r", String(r.wbShiftR)), (FujiProp.wbShiftB, "wb_shift_b", String(r.wbShiftB)),
                (FujiProp.highlight, "highlight", jsNumber(r.highlight)), (FujiProp.shadow, "shadow", jsNumber(r.shadow)),
                (FujiProp.color, "color", String(r.color)), (FujiProp.sharpness, "sharpness", String(r.sharpness)),
                (FujiProp.highISONR, "noise_reduction", String(r.noiseReduction)), (FujiProp.clarity, "clarity", String(r.clarity)),
            ]
            if r.whiteBalance == .kelvin { fields.append((FujiProp.colorTemperature, "kelvin", String(r.kelvin))) }
            return fields
        }

        mutating func wire(_ r: Recipe, _ writes: [PropWrite], existing: SlotSnapshot? = nil, capabilities: LiveCapabilities? = nil) {
            let live = target == "live"
            let payloads = Dictionary(uniqueKeysWithValues: writes.map { ($0.propID, $0.bytes) })
            let unavailable = CameraCompatibility.unwritableSlotProps(model: model)
            let before = existing?.rawProps ?? []
            if !live, r.name != r.slotName {
                add("name", .forced, r.name, r.slotName, "Slot names use up to 14 printable ASCII characters.")
            }
            if let priority { add("d_range_priority", .dropped, priority, nil, "Recipes cannot transfer source D-Range Priority.") }
            if let skin { add("smooth_skin", .dropped, skin, nil, "Recipes cannot transfer source Smooth Skin.") }
            let oldPriority = existing == nil ? priority : Self.activePriority(existing)
            let oldSkin = existing.map { SlotFields(snapshot: $0).smoothSkin } ?? skin
            let extras: [(UInt16, String, String)] = [
                (FujiProp.dRangePriority, "d_range_priority", oldPriority ?? "Off"),
                (FujiProp.smoothSkin, "smooth_skin", oldSkin ?? "Off"),
            ]
            for (id, key, value) in Self.fields(r) + extras {
                let code = live ? LiveProps.liveCodeForSlotCode[id] : id
                if id == FujiProp.filmSimulation && CameraCompatibility.missingFilmSimulations(model: model).contains(r.filmSim) {
                    add(key, .unsupported, value, nil, "Film simulation unavailable on this model.")
                } else if id == FujiProp.whiteBalance && CameraCompatibility.missingWhiteBalances(model: model).contains(r.whiteBalance) {
                    add(key, .unsupported, value, nil, "White balance unavailable on this model.")
                } else if CameraCompatibility.needsWholeToneSteps(model: model),
                          (id == FujiProp.highlight && r.highlight != r.highlight.rounded()) || (id == FujiProp.shadow && r.shadow != r.shadow.rounded()) {
                    add(key, .unsupported, value, nil, "This model requires whole tone steps.")
                } else if let code, let bytes = payloads[code] {
                    if let capabilities, !capabilities.advertised.isEmpty, !capabilities.advertised.contains(code) {
                        add(key, .unsupported, value, nil, "Live property \(hex16(code)) was not advertised.")
                    } else if id == FujiProp.dRangePriority || id == FujiProp.smoothSkin {
                        let label = id == FujiProp.dRangePriority ? LiveDRangePriority(bytes: bytes)?.label : LiveEffect(bytes: bytes)?.label
                        let effective = label ?? bytes.hexString
                        if effective == value { preserve(key, value) }
                        else { add(key, .forced, value, effective, "The recipe writer sets this property automatically.") }
                    } else { preserve(key, value) }
                } else if id == FujiProp.smoothSkin, unavailable.contains(id), existing != nil, value != "Off" {
                    add(key, .retained, value, value, "Smooth Skin is active and cannot be changed on this model.", active: true)
                } else {
                    let why = unavailable.contains(id) ? "This property is unwritable on the model." :
                        (FujiProp.colorOnly.contains(id) ? "Inactive under a monochrome simulation." : "Inactive in this write plan.")
                    add(key, .skipped, value, nil, why)
                }
            }
            let unmanaged: [(UInt16, String)] = [
                (FujiProp.imageSize, "image_size"), (FujiProp.imageQuality, "image_quality"),
                (FujiProp.lensModulationOptimiser, "lmo"), (FujiProp.colorSpace, "color_space"),
                (FujiProp.monoWarmCool, "mono_wc"), (FujiProp.monoMagentaGreen, "mono_mg"),
            ]
            let managed = (Self.fields(r) + extras).map { ($0.0, $0.1) }
            for (id, key) in unmanaged + managed {
                if FujiProp.monoTint.contains(id), let planned = payloads[id],
                   let old = before.first(where: { $0.id == id }) {
                    if old.bytes == planned { preserve(key, planned.hexString) }
                    else if auth == .verified {
                        add(key, .forced, old.bytes.hexString, planned.hexString, "The monochrome recipe clears the stored tint.")
                    } else {
                        add(key, .retained, old.bytes.hexString, old.bytes.hexString,
                            "The slot keeps its tint until a verified writer can clear it.", active: true)
                    }
                    continue
                }
                if payloads[id] == nil, let prop = before.first(where: { $0.id == id }) {
                    if id == FujiProp.smoothSkin, oldSkin != "Off" { continue }
                    let tint = r.filmSim.isMonochrome && FujiProp.monoTint.contains(id) && prop.bytes != PTPPack.u16(0)
                    add(key, .retained, prop.bytes.hexString, prop.bytes.hexString,
                        tint ? "The monochrome look inherits non-neutral slot tint." : "The slot keeps its stored bytes.",
                        active: tint ? true : nil)
                }
            }
        }

        mutating func render(_ r: Recipe, _ base: D185Profile, _ layout: D185Layout) throws {
            let settings = RenderSettings(recipe: r)
            if layout.wbShootCondition == nil, base.contains(index: 11), base[11] == 1 {
                add("white_balance", .forced, r.whiteBalance.rawValue, "As Shot",
                    "This layout leaves index 11 (wbShootCondition = 1) untouched. As-shot WB may override the requested mode.")
            }
            let patch = try D185Patch.apply(settings, to: base, layout: layout)
            let drp = base[layout.dRangePriority]
            if let priority {
                add("d_range_priority", .dropped, priority, nil, "Recipe rendering cannot transfer source D-Range Priority.")
            }
            if let skin { add("smooth_skin", .dropped, skin, nil, "Recipe rendering does not transfer Smooth Skin.") }
            add("d_range_priority", .retained, String(drp), String(drp), "Kept the RAF profile's D-Range Priority.")
            for n in patch.fieldNotes {
                add(n.field, n.kind == .skipped ? .skipped : .forced, n.requested, n.effective, n.reason)
            }
            for (_, key, value) in Self.fields(r) { preserve(key, value) }
        }

        var result: Result {
            let unresolved = decisions.filter { $0.unresolved }
            let representable = !decisions.contains { $0.outcome == .unsupported }
            let lossless = unresolved.isEmpty && decisions.allSatisfy { $0.outcome == .preserved || $0.outcome == .retained || $0.isActive == false }
            let status = !representable ? "unsupported" : (lossless ? "lossless" : "\(unresolved.count) unresolved")
            return Result(sourceKind: source, targetKind: target, targetModel: model, targetFirmware: firmware, recipe: recipe,
                          decisions: decisions, unresolved: unresolved, isRepresentable: representable, isLossless: lossless,
                          isStrictSafe: representable && unresolved.isEmpty, writeAuthorization: auth,
                          summary: "\(source) → \(model.map { $0 + " " } ?? "")\(target), \(status). Write status \(auth.rawValue).")
        }
    }
}

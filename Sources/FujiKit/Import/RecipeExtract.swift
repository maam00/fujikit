// RecipeExtract: honest offline extraction of a Fujifilm Recipe from a SOOC JPEG or .RAF's EXIF MakerNote.
// Never silently guesses on stripped MakerNotes, D-Range Priority overrides, DR Auto, unrepresentable white balances,
// or unknown MakerNote codes. Structured field notes also cover absent neutral settings.
import Foundation

public struct ExtractionNote: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable, Equatable {
        case defaulted, rounded, clamped, dropped, unrepresentable, overridden, unmapped
    }
    public var field: String
    public var kind: Kind
    public var sourceValue: String?
    public var resolvedValue: String?
    public var reason: String

    public init(field: String, kind: Kind, sourceValue: String? = nil, resolvedValue: String? = nil, reason: String) {
        self.field = field
        self.kind = kind
        self.sourceValue = sourceValue
        self.resolvedValue = resolvedValue
        self.reason = reason
    }
}

public struct ExtractedRecipe: Codable, Sendable, Equatable {
    /// Reconstructed FujiKit `Recipe`, or nil when the frame lacks a recognized film simulation.
    public var recipe: Recipe?
    public var cameraModel: String?
    public var captured: String?
    /// Monochrome warm/cool tint (MakerNote 0x1049), when recorded (not part of `Recipe`).
    public var monoWarmCool: Int?
    /// Monochrome magenta/green tint (MakerNote 0x104B), when recorded (not part of `Recipe`).
    public var monoMagentaGreen: Int?
    /// D-Range Priority setting (MakerNote 0x1443–0x1445), when active (overrides DR/Highlight/Shadow; not part of `Recipe`).
    public var dRangePriority: String?
    /// Plain-English caveats about fields that couldn't be represented losslessly or were absent from the file.
    public var warnings: [String]
    /// Present MakerNote tags whose raw integer value was not in FujiKit's known table (never silently defaulted).
    public var unmappedTags: [String]

    public var fieldNotes: [ExtractionNote] = []

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(recipe: c.decodeIfPresent(Recipe.self, forKey: .recipe),
                      cameraModel: c.decodeIfPresent(String.self, forKey: .cameraModel),
                      captured: c.decodeIfPresent(String.self, forKey: .captured),
                      monoWarmCool: c.decodeIfPresent(Int.self, forKey: .monoWarmCool),
                      monoMagentaGreen: c.decodeIfPresent(Int.self, forKey: .monoMagentaGreen),
                      dRangePriority: c.decodeIfPresent(String.self, forKey: .dRangePriority),
                      warnings: c.decodeIfPresent([String].self, forKey: .warnings) ?? [],
                      unmappedTags: c.decodeIfPresent([String].self, forKey: .unmappedTags) ?? [],
                      fieldNotes: c.decodeIfPresent([ExtractionNote].self, forKey: .fieldNotes) ?? [])
    }

    enum CodingKeys: String, CodingKey {
        case recipe, captured, warnings
        case cameraModel = "camera_model"
        case monoWarmCool = "mono_warm_cool"
        case monoMagentaGreen = "mono_magenta_green"
        case dRangePriority = "d_range_priority"
        case unmappedTags = "unmapped_tags"
        case fieldNotes = "field_notes"
    }

    public init(
        recipe: Recipe?,
        cameraModel: String? = nil,
        captured: String? = nil,
        monoWarmCool: Int? = nil,
        monoMagentaGreen: Int? = nil,
        dRangePriority: String? = nil,
        warnings: [String] = [],
        unmappedTags: [String] = [],
        fieldNotes: [ExtractionNote] = []
    ) {
        self.recipe = recipe
        self.cameraModel = cameraModel
        self.captured = captured
        self.monoWarmCool = monoWarmCool
        self.monoMagentaGreen = monoMagentaGreen
        self.dRangePriority = dRangePriority
        self.warnings = warnings
        self.unmappedTags = unmappedTags
        self.fieldNotes = fieldNotes
    }
}

extension ExifInfo {
    /// Reconstructs a `Recipe` from this frame's Fujifilm MakerNote, reporting every caveat honestly.
    /// Throws `CameraError.invalid` when the file has no Fujifilm MakerNote (e.g. non-Fujifilm or re-exported image).
    public func extractRecipe(name: String? = nil) throws -> ExtractedRecipe {
        guard let note = fuji else {
            throw CameraError.invalid(
                "No Fujifilm MakerNote found in EXIF. Use an unedited SOOC JPEG or .RAF directly from a Fujifilm camera."
            )
        }
        var warnings: [String] = []
        var unmapped: [String] = []

        var fields: [ExtractionNote] = []
        func warn(_ field: String, _ kind: ExtractionNote.Kind, _ source: String?, _ resolved: String?, _ reason: String) {
            warnings.append(reason)
            fields.append(.init(field: field, kind: kind, sourceValue: source, resolvedValue: resolved, reason: reason))
        }

        func recordUnmapped(_ tag: Int, _ label: String, _ field: String) {
            if let raw = note.ints[tag]?.first {
                let reason = String(format: "0x%04X (%@) = 0x%X", tag, label, raw)
                unmapped.append(reason)
                fields.append(.init(field: field, kind: .unmapped, sourceValue: String(raw), reason: reason))
            }
        }

        // 1. Film simulation (required).
        let shotLook = ShotLook(self)
        let filmSim: FilmSimulation
        switch shotLook {
        case .filmSimulation(let sim):
            filmSim = sim
        case .unknownCode(let fm, let sat):
            if let fm { unmapped.append(String(format: "0x1401 (FilmMode) = 0x%X", fm)) }
            if let sat { unmapped.append(String(format: "0x1003 (Saturation) = 0x%X", sat)) }
            warn("film_sim", .unmapped, shotLook.label, nil, "Film simulation code (\(shotLook.label)) is not recognized by FujiKit.")
            return ExtractedRecipe(
                recipe: nil, cameraModel: model, captured: captured?.iso,
                monoWarmCool: note.monoWarmCool, monoMagentaGreen: note.monoMagentaGreen,
                dRangePriority: note.dRangePriority, warnings: warnings, unmappedTags: unmapped, fieldNotes: fields
            )
        case .notRecorded:
            warn("film_sim", .unrepresentable, nil, nil, "No film simulation tag (0x1401 FilmMode or monochrome 0x1003 Saturation) was recorded in the MakerNote.")
            return ExtractedRecipe(
                recipe: nil, cameraModel: model, captured: captured?.iso,
                monoWarmCool: note.monoWarmCool, monoMagentaGreen: note.monoMagentaGreen,
                dRangePriority: note.dRangePriority, warnings: warnings, unmappedTags: unmapped, fieldNotes: fields
            )
        }

        // 2. Grain.
        let grain: Grain
        if let strength = note.grainStrength {
            switch strength {
            case "Off":
                grain = .off
            case "Weak":
                if note.grainSize == "Large" { grain = .weakLarge }
                else {
                    if note.grainSize == nil {
                        warn("grain", .defaulted, "Weak", Grain.weakSmall.rawValue, "Grain size tag (0x104C) absent; defaulted Weak grain to Weak Small.")
                    }
                    grain = .weakSmall
                }
            case "Strong":
                if note.grainSize == "Large" { grain = .strongLarge }
                else {
                    if note.grainSize == nil {
                        warn("grain", .defaulted, "Strong", Grain.strongSmall.rawValue, "Grain size tag (0x104C) absent; defaulted Strong grain to Strong Small.")
                    }
                    grain = .strongSmall
                }
            default:
                grain = .off
            }
        } else {
            if note.ints[0x1047] != nil { recordUnmapped(0x1047, "GrainEffectRoughness", "grain") }
            else { warn("grain", .defaulted, nil, "Off", "Grain roughness tag (0x1047) absent; defaulted to Off.") }
            grain = .off
        }

        // 3. Color Chrome & Color Chrome FX Blue.
        func parseEffect(_ val: String?, tag: Int, label: String, field: String) -> Effect {
            if let val, let e = Effect(rawValue: val) { return e }
            if note.ints[tag] != nil { recordUnmapped(tag, label, field) }
            else if !filmSim.isMonochrome { warn(field, .defaulted, nil, "Off", "\(label) tag (0x\(String(tag, radix: 16, uppercase: true))) absent; defaulted to Off.") }
            return .off
        }
        let colorChrome = parseEffect(note.colorChrome, tag: 0x1048, label: "ColorChromeEffect", field: "color_chrome")
        let colorChromeFxBlue = parseEffect(note.colorChromeFXBlue, tag: 0x104E, label: "ColorChromeFXBlue", field: "color_chrome_fx_blue")

        // 4. White Balance & Kelvin.
        let whiteBalance: WhiteBalance
        if let rawWB = note.first(0x1002) {
            switch rawWB {
            case 0x0: whiteBalance = .auto
            case 0x2: whiteBalance = .autoAmbience
            case 0x100: whiteBalance = .daylight
            case 0x200: whiteBalance = .shade
            case 0x300: whiteBalance = .fluorescent1
            case 0x301: whiteBalance = .fluorescent2
            case 0x302: whiteBalance = .fluorescent3
            case 0x400: whiteBalance = .incandescent
            case 0xFF0: whiteBalance = .kelvin
            case 0x1:
                whiteBalance = .auto
                warn("white_balance", .unrepresentable, "Auto White Priority", "Auto", "White balance was \"Auto White Priority\" (0x1), which FujiKit's Recipe schema cannot represent yet; set to Auto.")
            case 0x600:
                whiteBalance = .auto
                warn("white_balance", .unrepresentable, "Underwater", "Auto", "White balance was \"Underwater\" (0x600), which FujiKit's Recipe schema cannot represent; set to Auto.")
            case 0xF00...0xF02:
                whiteBalance = .auto
                warn("white_balance", .unrepresentable, "Custom \(rawWB - 0xEFF)", "Auto", "White balance was \"Custom \(rawWB - 0xEFF)\" (0x\(String(rawWB, radix: 16, uppercase: true))), which cannot be stored in a Recipe; set to Auto.")
            default:
                whiteBalance = .auto
                recordUnmapped(0x1002, "WhiteBalance", "white_balance")
                warn("white_balance", .defaulted, String(rawWB), "Auto", "Unrecognized white balance code; defaulted to Auto.")
            }
        } else {
            whiteBalance = .auto
            warn("white_balance", .defaulted, nil, "Auto", "WhiteBalance tag (0x1002) absent; defaulted to Auto.")
        }

        let kelvin: Int
        if whiteBalance == .kelvin {
            if let k = note.kelvin, (2500...10000).contains(k) {
                kelvin = (k / 10) * 10
                if kelvin != k {
                    warn("kelvin", .rounded, String(k), String(kelvin), "Kelvin \(k)K rounded to 10K step (\(kelvin)K).")
                }
            } else {
                kelvin = 5500
                warn("kelvin", .defaulted, note.kelvin.map(String.init), "5500", "White balance is Kelvin, but ColorTemperature (0x1005) was absent or out of range; defaulted to 5500K.")
            }
        } else {
            kelvin = 0
        }

        // 5. WB Shift.
        let wbShiftR: Int
        let wbShiftB: Int
        if let shift = note.wbShift {
            wbShiftR = max(-9, min(9, shift.red))
            wbShiftB = max(-9, min(9, shift.blue))
            if wbShiftR != shift.red || wbShiftB != shift.blue {
                let reason = "WB shift R\(shift.red) B\(shift.blue) exceeded -9…+9 and was clamped."
                warnings.append(reason)
                if shift.red != wbShiftR {
                    fields.append(.init(field: "wb_shift_r", kind: .clamped, sourceValue: String(shift.red), resolvedValue: String(wbShiftR), reason: reason))
                }
                if shift.blue != wbShiftB {
                    fields.append(.init(field: "wb_shift_b", kind: .clamped, sourceValue: String(shift.blue), resolvedValue: String(wbShiftB), reason: reason))
                }
            }
        } else {
            if note.ints[0x100A] != nil { recordUnmapped(0x100A, "WhiteBalanceFineTune", "wb_shift") }
            wbShiftR = 0
            wbShiftB = 0
        }

        // 6. Dynamic Range & D-Range Priority.
        let drPriority = note.dRangePriority
        if let drPriority {
            warn("d_range_priority", .dropped, drPriority, nil, "D-Range Priority (\(drPriority)) was active on this frame; it overrides Dynamic Range, Highlight, and Shadow and is not stored in Recipe.")
        }
        if note.dynamicRangeSetting == "Auto" {
            warn("dynamic_range", .overridden, "Auto", "DR\(note.dynamicRange ?? 100)", "Dynamic Range menu setting was DR Auto (0x1402=0); Recipe records the applied value (\(note.dynamicRange.map { "DR\($0)" } ?? "DR100")) for this frame.")
        }
        let dynamicRange: DynamicRange
        switch note.dynamicRange {
        case 100: dynamicRange = .dr100
        case 200: dynamicRange = .dr200
        case 400: dynamicRange = .dr400
        default:
            if note.ints[0x1403] != nil { recordUnmapped(0x1403, "DevelopmentDynamicRange", "dynamic_range") }
            else { warn("dynamic_range", .defaulted, nil, "DR100", "DevelopmentDynamicRange (0x1403) absent; defaulted to DR100.") }
            dynamicRange = .dr100
        }

        // 7. Highlight & Shadow Tone.
        func parseTone(_ value: Double?, tag: Int, label: String, field: String) -> Double {
            guard let v = value else {
                if note.ints[tag] != nil { recordUnmapped(tag, label, field) }
                return 0
            }
            let clamped = max(-2.0, min(4.0, (v * 2).rounded() / 2))
            if clamped != v { warn(field, (-2...4).contains(v) ? .rounded : .clamped, jsNumber(v), jsNumber(clamped), "\(label) \(v) normalized to \(clamped).") }
            return clamped == 0 ? 0 : clamped
        }
        let highlight = parseTone(note.highlight, tag: 0x1041, label: "HighlightTone", field: "highlight")
        let shadow = parseTone(note.shadow, tag: 0x1040, label: "ShadowTone", field: "shadow")

        // 8. Color, Sharpness, High ISO NR, Clarity.
        let color: Int
        if filmSim.isMonochrome {
            color = 0
        } else if let c = note.color {
            color = c
        } else {
            if note.ints[0x1003] != nil { recordUnmapped(0x1003, "Saturation", "color") }
            color = 0
        }

        let sharpness: Int
        if let s = note.sharpness {
            sharpness = s
        } else {
            if let raw = note.first(0x1001), raw != 0x8000, raw != 0xFFFF { recordUnmapped(0x1001, "Sharpness", "sharpness") }
            sharpness = 0
        }

        let noiseReduction: Int
        if let nr = note.noiseReduction {
            noiseReduction = nr
        } else {
            if note.ints[0x100E] != nil { recordUnmapped(0x100E, "NoiseReduction", "noise_reduction") }
            else if note.ints[0x100B] != nil {
                warn("noise_reduction", .defaulted, nil, "0", "Legacy NoiseReduction tag (0x100B) found; High ISO NR (0x100E) absent and defaulted to 0.")
            }
            noiseReduction = 0
        }

        let clarity: Int
        if let cl = note.clarity {
            clarity = max(-5, min(5, cl))
            if clarity != cl { warn("clarity", .clamped, String(cl), String(clarity), "Clarity \(cl) clamped to \(clarity).") }
        } else {
            if note.ints[0x100F] != nil { recordUnmapped(0x100F, "Clarity", "clarity") }
            clarity = 0
        }

        // Preserve the historical human warning list. A neutral fallback is still a
        // projection loss even when the camera normally omits that MakerNote tag.
        var required = [(0x1041, "highlight"), (0x1040, "shadow"), (0x1001, "sharpness"), (0x100F, "clarity")]
        if !filmSim.isMonochrome {
            required += [(0x100A, "wb_shift_r"), (0x100A, "wb_shift_b"), (0x1003, "color")]
        }
        // 100E is High ISO NR. Legacy 100B alone already produces a default note above.
        if note.first(0x100E) == nil { required.append((0x100B, "noise_reduction")) }
        for (tag, key) in required where note.first(tag) == nil {
            fields.append(.init(field: key, kind: .defaulted, resolvedValue: "0",
                                reason: String(format: "MakerNote 0x%04X absent. Assumed zero.", tag)))
        }

        // 9. Monochrome WC / MG tint caveat.
        if (note.monoWarmCool ?? 0) != 0 || (note.monoMagentaGreen ?? 0) != 0 {
            let wc = note.monoWarmCool ?? 0
            let mg = note.monoMagentaGreen ?? 0
            let reason = "Monochromatic Color tint (WC \(wc), MG \(mg)) is preserved on ExtractedRecipe but not part of Recipe JSON."
            warnings.append(reason)
            if wc != 0 {
                fields.append(.init(field: "mono_wc", kind: .dropped, sourceValue: String(wc), resolvedValue: nil, reason: reason))
            }
            if mg != 0 {
                fields.append(.init(field: "mono_mg", kind: .dropped, sourceValue: String(mg), resolvedValue: nil, reason: reason))
            }
        }

        let recipeName = Recipe.slotName(name ?? filmSim.rawValue)
        let recipe = Recipe(
            name: recipeName,
            filmSim: filmSim,
            grain: grain,
            colorChrome: colorChrome,
            colorChromeFxBlue: colorChromeFxBlue,
            whiteBalance: whiteBalance,
            kelvin: kelvin,
            wbShiftR: wbShiftR,
            wbShiftB: wbShiftB,
            dynamicRange: dynamicRange,
            highlight: highlight,
            shadow: shadow,
            color: color,
            sharpness: sharpness,
            noiseReduction: noiseReduction,
            clarity: clarity,
            why: ""
        )
        return ExtractedRecipe(
            recipe: recipe,
            cameraModel: model,
            captured: captured?.iso,
            monoWarmCool: note.monoWarmCool,
            monoMagentaGreen: note.monoMagentaGreen,
            dRangePriority: drPriority,
            warnings: warnings,
            unmappedTags: unmapped, fieldNotes: fields
        )
    }
}

extension ExifReader {
    /// Extract a FujiKit `Recipe` (with honest caveats) directly from a Fujifilm JPEG or `.RAF` file on disk.
    public static func extractRecipe(from url: URL, name: String? = nil) throws -> ExtractedRecipe {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw CameraError.invalid("File not found: \(url.path)")
        }
        guard let exif = read(url: url) else {
            throw CameraError.invalid("No readable EXIF found in \(url.lastPathComponent). Supported: Fujifilm JPEG and .RAF.")
        }
        let defaultName = name ?? url.deletingPathExtension().lastPathComponent
        return try exif.extractRecipe(name: defaultName)
    }
}

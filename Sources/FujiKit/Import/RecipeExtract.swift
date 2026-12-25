// RecipeExtract: honest offline extraction of a Fujifilm Recipe from a SOOC JPEG or .RAF's EXIF MakerNote.
// Never silently guesses on stripped MakerNotes, D-Range Priority overrides, DR Auto, unrepresentable white balances,
// or unknown MakerNote codes: every caveat is returned explicitly in `warnings` and `unmappedTags`.
import Foundation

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

    enum CodingKeys: String, CodingKey {
        case recipe, captured, warnings
        case cameraModel = "camera_model"
        case monoWarmCool = "mono_warm_cool"
        case monoMagentaGreen = "mono_magenta_green"
        case dRangePriority = "d_range_priority"
        case unmappedTags = "unmapped_tags"
    }

    public init(
        recipe: Recipe?,
        cameraModel: String? = nil,
        captured: String? = nil,
        monoWarmCool: Int? = nil,
        monoMagentaGreen: Int? = nil,
        dRangePriority: String? = nil,
        warnings: [String] = [],
        unmappedTags: [String] = []
    ) {
        self.recipe = recipe
        self.cameraModel = cameraModel
        self.captured = captured
        self.monoWarmCool = monoWarmCool
        self.monoMagentaGreen = monoMagentaGreen
        self.dRangePriority = dRangePriority
        self.warnings = warnings
        self.unmappedTags = unmappedTags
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

        func recordUnmapped(_ tag: Int, _ label: String) {
            if let raw = note.ints[tag]?.first {
                unmapped.append(String(format: "0x%04X (%@) = 0x%X", tag, label, raw))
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
            warnings.append("Film simulation code (\(shotLook.label)) is not recognized by FujiKit.")
            return ExtractedRecipe(
                recipe: nil, cameraModel: model, captured: captured?.iso,
                monoWarmCool: note.monoWarmCool, monoMagentaGreen: note.monoMagentaGreen,
                dRangePriority: note.dRangePriority, warnings: warnings, unmappedTags: unmapped
            )
        case .notRecorded:
            warnings.append("No film simulation tag (0x1401 FilmMode or monochrome 0x1003 Saturation) was recorded in the MakerNote.")
            return ExtractedRecipe(
                recipe: nil, cameraModel: model, captured: captured?.iso,
                monoWarmCool: note.monoWarmCool, monoMagentaGreen: note.monoMagentaGreen,
                dRangePriority: note.dRangePriority, warnings: warnings, unmappedTags: unmapped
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
                        warnings.append("Grain size tag (0x104C) absent; defaulted Weak grain to Weak Small.")
                    }
                    grain = .weakSmall
                }
            case "Strong":
                if note.grainSize == "Large" { grain = .strongLarge }
                else {
                    if note.grainSize == nil {
                        warnings.append("Grain size tag (0x104C) absent; defaulted Strong grain to Strong Small.")
                    }
                    grain = .strongSmall
                }
            default:
                grain = .off
            }
        } else {
            if note.ints[0x1047] != nil { recordUnmapped(0x1047, "GrainEffectRoughness") }
            else { warnings.append("Grain roughness tag (0x1047) absent; defaulted to Off.") }
            grain = .off
        }

        // 3. Color Chrome & Color Chrome FX Blue.
        func parseEffect(_ val: String?, tag: Int, label: String) -> Effect {
            if let val, let e = Effect(rawValue: val) { return e }
            if note.ints[tag] != nil { recordUnmapped(tag, label) }
            else if !filmSim.isMonochrome { warnings.append("\(label) tag (0x\(String(tag, radix: 16, uppercase: true))) absent; defaulted to Off.") }
            return .off
        }
        let colorChrome = parseEffect(note.colorChrome, tag: 0x1048, label: "ColorChromeEffect")
        let colorChromeFxBlue = parseEffect(note.colorChromeFXBlue, tag: 0x104E, label: "ColorChromeFXBlue")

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
                warnings.append("White balance was \"Auto White Priority\" (0x1), which FujiKit's Recipe schema cannot represent yet; set to Auto.")
            case 0x600:
                whiteBalance = .auto
                warnings.append("White balance was \"Underwater\" (0x600), which FujiKit's Recipe schema cannot represent; set to Auto.")
            case 0xF00...0xF02:
                whiteBalance = .auto
                warnings.append("White balance was \"Custom \(rawWB - 0xEFF)\" (0x\(String(rawWB, radix: 16, uppercase: true))), which cannot be stored in a Recipe; set to Auto.")
            default:
                whiteBalance = .auto
                recordUnmapped(0x1002, "WhiteBalance")
                warnings.append("Unrecognized white balance code; defaulted to Auto.")
            }
        } else {
            whiteBalance = .auto
            warnings.append("WhiteBalance tag (0x1002) absent; defaulted to Auto.")
        }

        let kelvin: Int
        if whiteBalance == .kelvin {
            if let k = note.kelvin, (2500...10000).contains(k) {
                kelvin = (k / 10) * 10
                if kelvin != k {
                    warnings.append("Kelvin \(k)K rounded to 10K step (\(kelvin)K).")
                }
            } else {
                kelvin = 5500
                warnings.append("White balance is Kelvin, but ColorTemperature (0x1005) was absent or out of range; defaulted to 5500K.")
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
                warnings.append("WB shift R\(shift.red) B\(shift.blue) exceeded -9…+9 and was clamped.")
            }
        } else {
            if note.ints[0x100A] != nil { recordUnmapped(0x100A, "WhiteBalanceFineTune") }
            wbShiftR = 0
            wbShiftB = 0
        }

        // 6. Dynamic Range & D-Range Priority.
        let drPriority = note.dRangePriority
        if let drPriority {
            warnings.append("D-Range Priority (\(drPriority)) was active on this frame; it overrides Dynamic Range, Highlight, and Shadow and is not stored in Recipe.")
        }
        if note.dynamicRangeSetting == "Auto" {
            warnings.append("Dynamic Range menu setting was DR Auto (0x1402=0); Recipe records the applied value (\(note.dynamicRange.map { "DR\($0)" } ?? "DR100")) for this frame.")
        }
        let dynamicRange: DynamicRange
        switch note.dynamicRange {
        case 100: dynamicRange = .dr100
        case 200: dynamicRange = .dr200
        case 400: dynamicRange = .dr400
        default:
            if note.ints[0x1403] != nil { recordUnmapped(0x1403, "DevelopmentDynamicRange") }
            else { warnings.append("DevelopmentDynamicRange (0x1403) absent; defaulted to DR100.") }
            dynamicRange = .dr100
        }

        // 7. Highlight & Shadow Tone.
        func parseTone(_ value: Double?, tag: Int, label: String) -> Double {
            guard let v = value else {
                if note.ints[tag] != nil { recordUnmapped(tag, label) }
                return 0
            }
            let clamped = max(-2.0, min(4.0, (v * 2).rounded() / 2))
            if clamped != v { warnings.append("\(label) \(v) normalized to \(clamped).") }
            return clamped == 0 ? 0 : clamped
        }
        let highlight = parseTone(note.highlight, tag: 0x1041, label: "HighlightTone")
        let shadow = parseTone(note.shadow, tag: 0x1040, label: "ShadowTone")

        // 8. Color, Sharpness, High ISO NR, Clarity.
        let color: Int
        if filmSim.isMonochrome {
            color = 0
        } else if let c = note.color {
            color = c
        } else {
            if note.ints[0x1003] != nil { recordUnmapped(0x1003, "Saturation") }
            color = 0
        }

        let sharpness: Int
        if let s = note.sharpness {
            sharpness = s
        } else {
            if let raw = note.first(0x1001), raw != 0x8000, raw != 0xFFFF { recordUnmapped(0x1001, "Sharpness") }
            sharpness = 0
        }

        let noiseReduction: Int
        if let nr = note.noiseReduction {
            noiseReduction = nr
        } else {
            if note.ints[0x100E] != nil { recordUnmapped(0x100E, "NoiseReduction") }
            else if note.ints[0x100B] != nil {
                warnings.append("Legacy NoiseReduction tag (0x100B) found; High ISO NR (0x100E) absent and defaulted to 0.")
            }
            noiseReduction = 0
        }

        let clarity: Int
        if let cl = note.clarity {
            clarity = max(-5, min(5, cl))
            if clarity != cl { warnings.append("Clarity \(cl) clamped to \(clarity).") }
        } else {
            if note.ints[0x100F] != nil { recordUnmapped(0x100F, "Clarity") }
            clarity = 0
        }

        // 9. Monochrome WC / MG tint caveat.
        if (note.monoWarmCool ?? 0) != 0 || (note.monoMagentaGreen ?? 0) != 0 {
            let wc = note.monoWarmCool ?? 0
            let mg = note.monoMagentaGreen ?? 0
            warnings.append("Monochromatic Color tint (WC \(wc), MG \(mg)) is preserved on ExtractedRecipe but not part of Recipe JSON.")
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
            unmappedTags: unmapped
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

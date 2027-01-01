// Just enough EXIF to date and identify a Fujifilm file: Make, Model, DateTimeOriginal (+ offset), the
// embedded thumbnail, and the film simulation the frame was shot with (two values from the Fujifilm maker note).
// Works on a truncated head (the first 64 KB of a JPEG), on a whole JPEG, and on a RAF
// (whose header points at an embedded JPEG). Pure Swift, bounds-checked, no ImageIO, so it runs anywhere.
//
// Layouts: JPEG markers and the "Exif\0\0" APP1 (EXIF 2.32 §4.5.4 / §4.6), TIFF IFDs (TIFF 6.0 §2). The JPEG walk is
// the same shape as fuji-bridge's `Exif.orientation` (FujiBridge/Bytes.swift, MIT, Copyright (c) 2026 Thomas
// Marchand). RAF header: "FUJIFILMCCD-RAW " magic, embedded JPEG offset/length as big-endian u32 at 84/88 (the layout
// dcraw, LibRaw and exiftool document for Fujifilm RAF).
// Fujifilm maker note (EXIF tag 0x927C): "FUJIFILM", a little-endian u32 offset to its IFD, then a little-endian IFD
// whose offsets count from the start of the note, whatever the byte order of the surrounding TIFF (the layout
// exiftool's FujiFilm tag documentation and LibRaw describe). FilmMode (0x1401) and Saturation (0x1003) give the film
// simulation; `FujiMakerNote` keeps every short integer and string entry of the note for `fuji settings-check-photos`,
// with the few tags that command reads named there.
import Foundation

public struct ExifInfo: Sendable, Equatable {
    public var make: String?
    public var model: String?
    /// EXIF DateTimeOriginal (0x9003), "YYYY:MM:DD HH:MM:SS".
    public var dateTimeOriginal: String?
    /// EXIF OffsetTimeOriginal (0x9011), "+HH:MM".
    public var offsetTimeOriginal: String?
    /// IFD0 DateTime (0x0132): last resort when DateTimeOriginal is missing.
    public var dateTime: String?
    /// IFD1 JPEG thumbnail (0x0201/0x0202), when the bytes are inside the data we were given.
    public var thumbnail: Data?
    /// Fujifilm maker note FilmMode (0x1401): the colour film simulation's code. Nil when the note or the tag is absent
    /// (black-and-white simulations are recorded in `fujiSaturation` instead).
    public var fujiFilmMode: Int?
    /// Fujifilm maker note Saturation (0x1003): the colour setting, or the black-and-white simulation's code.
    public var fujiSaturation: Int?
    /// EXIF ExposureTime (0x829A), seconds.
    public var exposureTime: Double?
    /// EXIF FNumber (0x829D).
    public var fNumber: Double?
    /// EXIF PhotographicSensitivity (0x8827): the ISO the frame was taken at.
    public var iso: Int?
    /// EXIF ExposureProgram (0x8822): 1 manual, 2 program, 3 aperture priority, 4 shutter priority (EXIF 2.32 §4.6.5).
    public var exposureProgram: Int?
    /// EXIF MeteringMode (0x9207): 1 average, 2 centre-weighted, 3 spot, 5 pattern (EXIF 2.32 §4.6.5).
    public var meteringMode: Int?
    /// EXIF Flash (0x9209); bit 0 says the flash fired (EXIF 2.32 §4.6.5).
    public var flash: Int?
    /// EXIF PixelXDimension / PixelYDimension (0xA002 / 0xA003).
    public var pixelWidth: Int?
    public var pixelHeight: Int?
    /// EXIF FocalLength (0x920A), millimetres.
    public var focalLength: Double?
    /// EXIF FocalLengthIn35mmFilm (0xA405), millimetres.
    public var focalLength35mm: Int?
    /// EXIF LensModel (0xA434).
    public var lensModel: String?
    /// EXIF GPS IFD (0x8825) coordinates, when recorded.
    public var gps: GPSInfo?
    /// The Fujifilm maker note's integer and string entries, when the note is present.
    public var fuji: FujiMakerNote?

    public struct GPSInfo: Codable, Sendable, Equatable {
        /// Decimal degrees, north positive / south negative.
        public var latitude: Double
        /// Decimal degrees, east positive / west negative.
        public var longitude: Double
        /// Metres relative to sea level (negative when below sea level).
        public var altitude: Double?

        public init(latitude: Double, longitude: Double, altitude: Double? = nil) {
            self.latitude = latitude
            self.longitude = longitude
            self.altitude = altitude
        }
    }

    public var captured: CaptureTime? {
        if let d = dateTimeOriginal, let t = CaptureTime.parseEXIF(d, offset: offsetTimeOriginal) { return t }
        if let d = dateTime { return CaptureTime.parseEXIF(d) }
        return nil
    }

    /// EXIF Make contains FUJIFILM.
    public var isFujifilm: Bool { make?.uppercased().contains("FUJIFILM") == true }
    /// Make FUJIFILM, Model X100VI.
    public var isX100VI: Bool {
        isFujifilm && model?.uppercased().replacingOccurrences(of: " ", with: "") == "X100VI"
    }
}

/// A Fujifilm maker note as read: every entry that is a string or at most four SHORT / LONG / SLONG values. The named
/// accessors are the tags `fuji settings-check-photos` compares; tag numbers and code tables are facts from the public
/// exiftool FujiFilm tag documentation (https://exiftool.org/TagNames/FujiFilm.html), `CITED`, no code. Each table was
/// checked against X100VI frames whose settings were known from a settings file taken the same hour.
public struct FujiMakerNote: Sendable, Equatable {
    public var ints: [Int: [Int]] = [:]
    public var strings: [Int: String] = [:]

    public init(ints: [Int: [Int]] = [:], strings: [Int: String] = [:]) {
        self.ints = ints
        self.strings = strings
    }

    func first(_ tag: Int) -> Int? { ints[tag]?.first }

    /// Quality (0x1000): "FINE" or "NORMAL", the JPEG compression.
    public var quality: String? { strings[0x1000]?.trimmingCharacters(in: .whitespaces).uppercased() }
    /// Sharpness (0x1001): Fujifilm's non-linear menu scale (-4…+4).
    public var sharpness: Int? {
        first(0x1001).flatMap {
            [0x0: -4, 0x1: -3, 0x2: -2, 0x82: -1, 0x3: 0, 0x84: 1, 0x4: 2, 0x5: 3, 0x6: 4][$0]
        }
    }
    /// WhiteBalance (0x1002) as the camera menu names it. Only the codes that map to one menu entry without doubt.
    public var whiteBalance: String? {
        first(0x1002).flatMap {
            [0x0: "Auto", 0x1: "Auto White Priority", 0x2: "Auto Ambience Priority", 0x100: "Daylight", 0x200: "Shade",
             0x300: "Fluorescent 1", 0x301: "Fluorescent 2", 0x302: "Fluorescent 3", 0x400: "Incandescent",
             0x600: "Underwater", 0xF00: "Custom 1", 0xF01: "Custom 2", 0xF02: "Custom 3", 0xFF0: "Kelvin"][$0]
        }
    }
    /// Saturation / Color (0x1003) when a colour film simulation is active (-4…+4). Nil for monochrome codes (0x300…/0x500…).
    public var color: Int? {
        first(0x1003).flatMap {
            [0x4E0: -4, 0x4C0: -3, 0x400: -2, 0x180: -1, 0x0: 0, 0x80: 1, 0x100: 2, 0xC0: 3, 0xE0: 4][$0]
        }
    }
    /// ColorTemperature (0x1005): Kelvin value (e.g. 5600) when WhiteBalance is Kelvin.
    public var kelvin: Int? { first(0x1005).flatMap { $0 > 0 ? $0 : nil } }
    /// WhiteBalanceFineTune (0x100A): red and blue, stored in steps of 20 on current bodies.
    public var wbShift: (red: Int, blue: Int)? {
        guard let v = ints[0x100A], v.count == 2, v[0] % 20 == 0, v[1] % 20 == 0 else { return nil }
        return (v[0] / 20, v[1] / 20)
    }
    /// High ISO Noise Reduction (0x100E) on X-Trans III/IV/V bodies (-4…+4).
    public var noiseReduction: Int? {
        first(0x100E).flatMap {
            [0x2E0: -4, 0x2C0: -3, 0x200: -2, 0x280: -1, 0x0: 0, 0x180: 1, 0x100: 2, 0x1C0: 3, 0x1E0: 4][$0]
        }
    }
    /// Clarity (0x100F): the setting times 1000.
    public var clarity: Int? { first(0x100F).flatMap { $0 % 1000 == 0 ? $0 / 1000 : nil } }
    /// FocusMode (0x1021): 0 Auto, 1 Manual.
    public var focusMode: String? { first(0x1021).flatMap { [0: "Auto", 1: "Manual"][$0] } }
    /// AFMode (0x1022): 1 Single Point, 256 Zone, 512 Wide/Tracking (0 = no autofocus).
    public var afMode: String? { first(0x1022).flatMap { [1: "Single point", 256: "Zone", 512: "Wide/Tracking"][$0] } }
    /// PrioritySettings (0x102B): AF-S priority in bits 0-3, AF-C priority in bits 4-7; 1 Release, 2 Focus.
    public var afsPriority: String? { first(0x102B).flatMap { [1: "Release", 2: "Focus"][$0 & 0xF] } }
    public var afcPriority: String? { first(0x102B).flatMap { [1: "Release", 2: "Focus"][$0 >> 4 & 0xF] } }
    /// FocusSettings (0x102D): bits 0-3 the focus mode (0 manual, 1 AF-S, 2 AF-C), bits 4-7 pre-AF (0 Off, 1 On).
    public var focusModeDetail: String? { first(0x102D).flatMap { [0: "MF", 1: "AF-S", 2: "AF-C"][$0 & 0xF] } }
    public var preAF: String? { first(0x102D).flatMap { [0: "Off", 1: "On"][$0 >> 4 & 0xF] } }
    /// AFCSettings (0x102E): tracking sensitivity in bits 0-3, speed tracking sensitivity in bits 4-7, zone area
    /// switching in bits 8-11 (0 front, 1 auto, 2 centre).
    public var afcSettings: (tracking: Int, speed: Int, zone: Int)? {
        first(0x102E).map { ($0 & 0xF, $0 >> 4 & 0xF, $0 >> 8 & 0xF) }
    }
    /// ShadowTone (0x1040) and HighlightTone (0x1041): the setting times -16.
    public var shadow: Double? { first(0x1040).map { $0 == 0 ? 0 : -Double($0) / 16 } }
    public var highlight: Double? { first(0x1041).map { $0 == 0 ? 0 : -Double($0) / 16 } }
    /// GrainEffectRoughness (0x1047), ColorChromeEffect (0x1048), ColorChromeFXBlue (0x104E): 0 Off, 32 Weak, 64 Strong.
    public var grainStrength: String? { first(0x1047).flatMap { Self.strength[$0] } }
    public var colorChrome: String? { first(0x1048).flatMap { Self.strength[$0] } }
    public var colorChromeFXBlue: String? { first(0x104E).flatMap { Self.strength[$0] } }
    /// BWAdjustment (0x1049) & BWMagentaGreen (0x104B): monochrome warm/cool & magenta/green tint (SBYTE).
    public var monoWarmCool: Int? { first(0x1049) }
    public var monoMagentaGreen: Int? { first(0x104B) }
    /// GrainEffectSize (0x104C): 16 Small, 32 Large (0 with grain off).
    public var grainSize: String? { first(0x104C).flatMap { [16: "Small", 32: "Large"][$0] } }
    /// CropMode (0x104D): non-zero when the frame is a crop (sports finder, digital teleconverter).
    public var cropped: Bool? { first(0x104D).map { $0 != 0 } }
    /// ShutterType (0x1050): the shutter the frame was taken with, not the menu setting.
    public var shutterUsed: String? { first(0x1050).flatMap { [0: "Mechanical", 1: "Electronic", 2: "Electronic", 3: "Electronic front curtain"][$0] } }
    /// DriveSettings (0x1103), bits 0-7: 0 single, 1 continuous low, 2 continuous high.
    public var drive: String? { first(0x1103).flatMap { [0: "Single", 1: "Continuous low", 2: "Continuous high"][$0 & 0xFF] } }
    /// DynamicRange (0x1400): 1 Standard, 3 Wide.
    public var dynamicRangeMode: String? { first(0x1400).flatMap { [1: "Standard", 3: "Wide"][$0] } }
    /// DynamicRangeSetting (0x1402): 0 Auto, 1 Manual, 0x100 Standard (100%), 0x200 Wide1 (230%), 0x201 Wide2 (400%).
    public var dynamicRangeSetting: String? {
        first(0x1402).flatMap {
            [0x0: "Auto", 0x1: "Manual", 0x100: "Standard (100%)", 0x200: "Wide1 (230%)", 0x201: "Wide2 (400%)", 0x8000: "Film Simulation"][$0]
        }
    }
    /// DevelopmentDynamicRange (0x1403): 100, 200 or 400.
    public var dynamicRange: Int? { first(0x1403).flatMap { [100, 200, 400].contains($0) ? $0 : nil } }
    /// DRangePriority (0x1443): 1 Auto, 2 Fixed. Sub-strengths in 0x1444 (Auto) and 0x1445 (Fixed): 1 Weak, 2 Strong.
    public var dRangePriority: String? {
        guard let mode = first(0x1443) else { return nil }
        switch mode {
        case 1:
            let level = first(0x1444).flatMap { [1: "Weak", 2: "Strong"][$0] }
            return level.map { "Auto (\($0))" } ?? "Auto"
        case 2:
            let level = first(0x1445).flatMap { [1: "Weak", 2: "Strong"][$0] }
            return level ?? "Fixed"
        default:
            return nil
        }
    }
    /// FacesDetected (0x4100): how many faces the camera had found. Zero does not say detection was off.
    public var facesDetected: Int? { first(0x4100) }

    static let strength: [Int: String] = [0: "Off", 32: "Weak", 64: "Strong"]
}

public enum ExifReader {
    /// Reads EXIF from a JPEG (or its first bytes), a RAF (or its first bytes, if they reach the embedded JPEG's
    /// EXIF), a HEIF with a reachable Exif item, or a bare TIFF.
    public static func read(_ data: Data) -> ExifInfo? {
        if data.dropFirst(4).prefix(4).elementsEqual("ftyp".utf8) {
            guard let metadata = HEIFMetadata(data) else { return nil }
            return heifExif(metadata)
        }
        let b = [UInt8](data)
        if b.count >= 16, b[0..<15].elementsEqual(Array("FUJIFILMCCD-RAW".utf8)) {
            guard let range = rafEmbeddedJPEG(b), range.lowerBound < b.count else { return nil }
            return jpeg(Array(b[range.lowerBound..<min(range.upperBound, b.count)]))
        }
        if b.count >= 4, b[0] == 0xFF, b[1] == 0xD8 { return jpeg(b) }
        if b.count >= 8, (b[0] == 0x49 && b[1] == 0x49) || (b[0] == 0x4D && b[1] == 0x4D) { return tiff(b, base: 0, end: b.count) }
        return nil
    }

    private static func heifExif(_ metadata: HEIFMetadata) -> ExifInfo? {
        guard let bytes = metadata.exifTIFF(), var info = tiff([UInt8](bytes), base: 0, end: bytes.count, allowMetadataOnly: true) else { return nil }
        if info.thumbnail == nil { info.thumbnail = metadata.jpegThumbnail() }
        return info
    }

    /// An IFD1 JPEG or a separately referenced JPEG thumbnail. No HEVC decoding required.
    public static func heifThumbnail(_ data: Data) -> Data? {
        guard let metadata = HEIFMetadata(data) else { return nil }
        return heifExif(metadata)?.thumbnail ?? metadata.jpegThumbnail()
    }

    /// Prefer the EXIF thumbnail in a RAF preview, even if only its first bytes are
    /// available. Return the preview itself only when the complete JPEG is present.
    public static func rafThumbnail(_ data: Data) -> Data? {
        guard let range = rafEmbeddedJPEG(data), range.lowerBound < data.count else { return nil }
        let preview = data.dropFirst(range.lowerBound).prefix(range.count)
        guard preview.starts(with: [0xFF, 0xD8]) else { return nil }
        if let thumbnail = jpeg([UInt8](preview), allowMetadataOnly: true)?.thumbnail { return thumbnail }
        guard preview.count == range.count, preview.suffix(2).elementsEqual([0xFF, 0xD9]) else { return nil }
        return Data(preview)
    }

    /// Reads EXIF directly from a file URL without loading the full image into memory. For a `.RAF`, follows the
    /// header pointer at byte 84 directly to the embedded JPEG's APP1 segment.
    public static func read(url: URL) -> ExifInfo? {
        guard let h = try? ImportDirectory.readFile(at: url) else { return nil }
        defer { try? h.close() }
        guard let head = try? h.read(upToCount: 65_536) else { return nil }
        if let range = rafEmbeddedJPEG(head) {
            try? h.seek(toOffset: UInt64(range.lowerBound))
            guard let jpeg = try? h.read(upToCount: min(131_072, range.count)) else { return nil }
            return read(jpeg)
        }
        return read(head)
    }

    /// Where a RAF keeps its embedded full-size JPEG preview (which carries the EXIF): BE u32 offset @84, length @88.
    public static func rafEmbeddedJPEG(_ data: Data) -> Range<Int>? { rafEmbeddedJPEG([UInt8](data)) }

    static func rafEmbeddedJPEG(_ b: [UInt8]) -> Range<Int>? {
        guard b.count >= 92, b[0..<15].elementsEqual(Array("FUJIFILMCCD-RAW".utf8)) else { return nil }
        let off = Int(be32(b, 84)), len = Int(be32(b, 88))
        guard off > 0, len > 0 else { return nil }
        return off..<(off + len)
    }

    /// Walks JPEG markers up to SOS looking for the EXIF APP1.
    static func jpeg(_ b: [UInt8], allowMetadataOnly: Bool = false) -> ExifInfo? {
        guard b.count >= 4, b[0] == 0xFF, b[1] == 0xD8 else { return nil }
        var i = 2
        while i + 4 <= b.count {
            guard b[i] == 0xFF else { return nil }
            let marker = b[i + 1]
            if marker == 0xFF { i += 1; continue }                       // fill byte
            if marker == 0xD8 || marker == 0x01 || (0xD0...0xD7).contains(marker) { i += 2; continue }
            if marker == 0xDA || marker == 0xD9 { return nil }           // image data / end: no EXIF before it
            let length = Int(b[i + 2]) << 8 | Int(b[i + 3])
            guard length >= 2 else { return nil }
            let segEnd = min(i + 2 + length, b.count)
            if marker == 0xE1, i + 10 <= b.count, b[(i + 4)..<(i + 10)].elementsEqual([0x45, 0x78, 0x69, 0x66, 0, 0]) {
                return tiff(b, base: i + 10, end: segEnd, allowMetadataOnly: allowMetadataOnly)
            }
            i += 2 + length
        }
        return nil
    }

    /// TIFF header + IFD0 (+ Exif IFD, + IFD1 for the thumbnail). Offsets are relative to `base`.
    static func tiff(_ b: [UInt8], base: Int, end: Int, allowMetadataOnly: Bool = false) -> ExifInfo? {
        guard base + 8 <= end, end <= b.count else { return nil }
        let little: Bool
        switch (b[base], b[base + 1]) {
        case (0x49, 0x49): little = true
        case (0x4D, 0x4D): little = false
        default: return nil
        }
        func u16(_ at: Int) -> Int? {
            guard at >= 0, at + 2 <= end else { return nil }
            return little ? Int(b[at]) | Int(b[at + 1]) << 8 : Int(b[at]) << 8 | Int(b[at + 1])
        }
        func u32(_ at: Int) -> Int? {
            guard let lo = u16(little ? at : at + 2), let hi = u16(little ? at + 2 : at) else { return nil }
            return lo | hi << 16
        }
        guard u16(base + 2) == 42, let ifd0 = u32(base + 4) else { return nil }

        struct Entry { var tag: Int; var type: Int; var count: Int; var valueAt: Int }
        func entries(_ ifdOffset: Int) -> (list: [Entry], next: Int?) {
            let at = base + ifdOffset
            guard ifdOffset > 0, let n = u16(at), n < 1000 else { return ([], nil) }
            var list: [Entry] = []
            for k in 0..<n {
                let e = at + 2 + k * 12
                guard let tag = u16(e), let type = u16(e + 2), let count = u32(e + 4) else { break }
                list.append(Entry(tag: tag, type: type, count: count, valueAt: e + 8))
            }
            return (list, u32(at + 2 + n * 12))
        }
        func string(_ e: Entry) -> String? {
            guard e.type == 2, e.count > 0, e.count < 4096 else { return nil }
            let start: Int
            if e.count <= 4 { start = e.valueAt } else { guard let off = u32(e.valueAt) else { return nil }; start = base + off }
            guard start >= 0, start + e.count <= end else { return nil }
            let bytes = b[start..<(start + e.count)].prefix { $0 != 0 }
            let s = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
            return s.isEmpty ? nil : s
        }
        func long(_ e: Entry) -> Int? {
            if e.type == 4 || e.type == 13 { return u32(e.valueAt) }
            if e.type == 3 { return u16(e.valueAt) }
            return nil
        }
        /// One RATIONAL (two LONGs at an offset), as a number.
        func rational(_ e: Entry) -> Double? {
            guard e.type == 5, e.count == 1, let off = u32(e.valueAt), let n = u32(base + off), let d = u32(base + off + 4), d != 0 else { return nil }
            return Double(n) / Double(d)
        }
        /// Up to 4 RATIONALs at an offset (e.g. GPS latitude/longitude DMS triples).
        func rationals(_ e: Entry) -> [Double]? {
            guard e.type == 5, (1...4).contains(e.count), let off = u32(e.valueAt) else { return nil }
            var out: [Double] = []
            for idx in 0..<e.count {
                guard let n = u32(base + off + idx * 8), let d = u32(base + off + idx * 8 + 4), d != 0 else { return nil }
                out.append(Double(n) / Double(d))
            }
            return out
        }

        var info = ExifInfo()
        let (ifd0Entries, ifd1) = entries(ifd0)
        var exifIFD: Int?
        var gpsIFD: Int?
        for e in ifd0Entries {
            switch e.tag {
            case 0x010F: info.make = string(e)
            case 0x0110: info.model = string(e)
            case 0x0132: info.dateTime = string(e)
            case 0x8769: exifIFD = long(e)
            case 0x8825: gpsIFD = long(e)
            default: break
            }
        }
        if let exifIFD {
            var digitized: String?
            for e in entries(exifIFD).list {
                switch e.tag {
                case 0x9003: info.dateTimeOriginal = string(e)
                case 0x9004: digitized = string(e)
                case 0x9011: info.offsetTimeOriginal = string(e)
                case 0x829A: info.exposureTime = rational(e)
                case 0x829D: info.fNumber = rational(e)
                case 0x8822: info.exposureProgram = long(e)
                case 0x8827: info.iso = long(e)
                case 0x9207: info.meteringMode = long(e)
                case 0x9209: info.flash = long(e)
                case 0x920A: info.focalLength = rational(e)
                case 0xA002: info.pixelWidth = long(e)
                case 0xA003: info.pixelHeight = long(e)
                case 0xA405: info.focalLength35mm = long(e)
                case 0xA434: info.lensModel = string(e)
                case 0x927C:
                    // MakerNote: UNDEFINED bytes at an offset from the TIFF header.
                    if e.count >= 12, let off = u32(e.valueAt) {
                        let noteEnd = min(end, base + off + e.count)
                        let note = fujifilmMakerNote(b, at: base + off, end: noteEnd)
                        info.fujiFilmMode = note.filmMode
                        info.fujiSaturation = note.saturation
                        info.fuji = fujifilmMakerNoteEntries(b, at: base + off, end: noteEnd)
                    }
                default: break
                }
            }
            if info.dateTimeOriginal == nil { info.dateTimeOriginal = digitized }
        }
        if let gpsIFD {
            var latRef: String?, lonRef: String?, latDMS: [Double]?, lonDMS: [Double]?
            var altRef: Int?, altVal: Double?
            for e in entries(gpsIFD).list {
                switch e.tag {
                case 0x0001: latRef = string(e)?.uppercased()
                case 0x0002: latDMS = rationals(e)
                case 0x0003: lonRef = string(e)?.uppercased()
                case 0x0004: lonDMS = rationals(e)
                case 0x0005: if e.type == 1, e.count >= 1, e.valueAt < end { altRef = Int(b[e.valueAt]) }
                case 0x0006: altVal = rational(e)
                default: break
                }
            }
            if let latDMS, latDMS.count == 3, let lonDMS, lonDMS.count == 3 {
                var lat = latDMS[0] + latDMS[1] / 60 + latDMS[2] / 3600
                var lon = lonDMS[0] + lonDMS[1] / 60 + lonDMS[2] / 3600
                if latRef == "S" { lat = -lat }
                if lonRef == "W" { lon = -lon }
                if (-90...90).contains(lat), (-180...180).contains(lon) {
                    let alt = altVal.map { altRef == 1 ? -$0 : $0 }
                    info.gps = ExifInfo.GPSInfo(latitude: lat, longitude: lon, altitude: alt)
                }
            }
        }
        if let ifd1, ifd1 > 0 {
            var thumbOffset: Int?, thumbLength: Int?
            for e in entries(ifd1).list {
                if e.tag == 0x0201 { thumbOffset = long(e) }
                if e.tag == 0x0202 { thumbLength = long(e) }
            }
            if let o = thumbOffset, let l = thumbLength, l > 0, base + o + l <= end {
                info.thumbnail = Data(b[(base + o)..<(base + o + l)])
            }
        }
        let empty = info.make == nil && info.model == nil && info.dateTimeOriginal == nil && info.dateTime == nil
        if allowMetadataOnly, info.thumbnail != nil || info.fuji != nil { return info }
        return empty ? nil : info
    }

    /// FilmMode (0x1401) and Saturation (0x1003) from a Fujifilm maker note that starts at `at`. Both are single
    /// SHORT values held in the entry itself. Anything that isn't a well-formed Fujifilm note gives (nil, nil).
    static func fujifilmMakerNote(_ b: [UInt8], at: Int, end: Int) -> (filmMode: Int?, saturation: Int?) {
        guard at >= 0, end <= b.count, at + 12 <= end, b[at..<(at + 8)].elementsEqual(Array("FUJIFILM".utf8)) else { return (nil, nil) }
        func le16(_ o: Int) -> Int? { o >= at && o + 2 <= end ? Int(b[o]) | Int(b[o + 1]) << 8 : nil }
        func le32(_ o: Int) -> Int? {
            guard let lo = le16(o), let hi = le16(o + 2) else { return nil }
            return lo | hi << 16
        }
        guard let ifdOffset = le32(at + 8), ifdOffset >= 12, let n = le16(at + ifdOffset), n < 1000 else { return (nil, nil) }
        var filmMode: Int?, saturation: Int?
        for k in 0..<n {
            let e = at + ifdOffset + 2 + k * 12
            guard let tag = le16(e), let type = le16(e + 2), let count = le32(e + 4) else { break }
            guard type == 3, count == 1, let value = le16(e + 8) else { continue }
            if tag == 0x1401 { filmMode = value }
            if tag == 0x1003 { saturation = value }
        }
        return (filmMode, saturation)
    }

    /// Every entry of a Fujifilm maker note that is ASCII (up to 64 bytes) or one to four SHORT, LONG or SLONG values.
    /// Values longer than four bytes sit at an offset from the start of the note. Nil when it isn't a Fujifilm note.
    static func fujifilmMakerNoteEntries(_ b: [UInt8], at: Int, end: Int) -> FujiMakerNote? {
        guard at >= 0, end <= b.count, at + 12 <= end, b[at..<(at + 8)].elementsEqual(Array("FUJIFILM".utf8)) else { return nil }
        func le16(_ o: Int) -> Int? { o >= at && o + 2 <= end ? Int(b[o]) | Int(b[o + 1]) << 8 : nil }
        func le32(_ o: Int) -> Int? {
            guard let lo = le16(o), let hi = le16(o + 2) else { return nil }
            return lo | hi << 16
        }
        guard let ifdOffset = le32(at + 8), ifdOffset >= 12, let n = le16(at + ifdOffset), n < 1000 else { return nil }
        var note = FujiMakerNote()
        for k in 0..<n {
            let e = at + ifdOffset + 2 + k * 12
            guard let tag = le16(e), let type = le16(e + 2), let count = le32(e + 4) else { break }
            let size = [2: 1, 3: 2, 4: 4, 6: 1, 8: 2, 9: 4][type].map { $0 * count } ?? 0
            // 0x0010 is the body's internal serial number: never kept.
            guard tag != 0x0010, size > 0, count <= (type == 2 ? 64 : 4) else { continue }
            var start = e + 8
            if size > 4 {
                guard let off = le32(e + 8) else { continue }
                start = at + off
            }
            guard start >= at, start + size <= end else { continue }
            switch type {
            case 2:
                let text = String(decoding: b[start..<(start + size)].prefix { $0 != 0 }, as: UTF8.self)
                if !text.isEmpty { note.strings[tag] = text }
            case 3: note.ints[tag] = (0..<count).compactMap { le16(start + 2 * $0) }
            case 4: note.ints[tag] = (0..<count).compactMap { le32(start + 4 * $0) }
            case 6: note.ints[tag] = (0..<count).map { Int(Int8(bitPattern: b[start + $0])) }
            case 8: note.ints[tag] = (0..<count).compactMap { le16(start + 2 * $0).map { Int(Int16(bitPattern: UInt16($0))) } }
            default: note.ints[tag] = (0..<count).compactMap { le32(start + 4 * $0).map { Int(Int32(truncatingIfNeeded: $0)) } }
            }
        }
        return note
    }

    static func be32(_ b: [UInt8], _ o: Int) -> UInt32 {
        UInt32(b[o]) << 24 | UInt32(b[o + 1]) << 16 | UInt32(b[o + 2]) << 8 | UInt32(b[o + 3])
    }
}

/// Builds a small JPEG with real EXIF (Make, Model, DateTimeOriginal, OffsetTimeOriginal, an IFD1 thumbnail).
/// Not a decodable picture, but every marker is well-formed: SOI, APP1 "Exif", a stub SOS, EOI. The fake camera
/// serves these and the tests parse them; the byte layout follows EXIF 2.32 §4.6 (big-endian "MM" TIFF here, the
/// byte order Fujifilm bodies write).
public enum SyntheticJPEG {
    /// What a synthetic frame says about how it was taken: the EXIF exposure tags and extra maker-note entries
    /// (`fuji settings-check-photos` tests). Everything is optional.
    public struct Shot: Sendable {
        public enum NoteValue: Sendable { case shorts([Int]), longs([Int]), slongs([Int]), sbytes([Int]), ascii(String) }
        public var iso: Int?
        /// ExposureTime as numerator / denominator, the way the camera writes it (10/1250 for 1/125 s).
        public var exposure: (Int, Int)?
        public var fNumber: (Int, Int)?
        public var focalLength: (Int, Int)?
        public var focalLength35mm: Int?
        public var lensModel: String?
        public var gps: ExifInfo.GPSInfo?
        public var program: Int?
        public var metering: Int?
        public var flash: Int?
        public var width: Int?
        public var height: Int?
        /// Maker-note entries by tag, beside FilmMode and Saturation.
        public var note: [Int: NoteValue]

        public init(iso: Int? = nil, exposure: (Int, Int)? = nil, fNumber: (Int, Int)? = nil,
                    focalLength: (Int, Int)? = nil, focalLength35mm: Int? = nil, lensModel: String? = nil,
                    gps: ExifInfo.GPSInfo? = nil, program: Int? = nil, metering: Int? = nil,
                    flash: Int? = nil, width: Int? = nil, height: Int? = nil, note: [Int: NoteValue] = [:]) {
            self.iso = iso
            self.exposure = exposure
            self.fNumber = fNumber
            self.focalLength = focalLength
            self.focalLength35mm = focalLength35mm
            self.lensModel = lensModel
            self.gps = gps
            self.program = program
            self.metering = metering
            self.flash = flash
            self.width = width
            self.height = height
            self.note = note
        }
    }

    /// `filmMode` / `saturation` add a Fujifilm maker note holding those two values (see `ExifReader`); `shot` adds
    /// exposure tags and more maker-note entries.
    public static func make(make: String = "FUJIFILM", model: String = "X100VI", dateTimeOriginal: String,
                            offset: String? = nil, payloadBytes: Int = 4096, seed: UInt8 = 0,
                            filmMode: Int? = nil, saturation: Int? = nil, shot: Shot? = nil) -> Data {
        // --- TIFF (big-endian) ---
        var t = [UInt8]()
        func p16(_ v: Int) { t += [UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
        func p32(_ v: Int) { t += [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
        func b32(_ v: Int) -> [UInt8] { [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
        let thumb: [UInt8] = [0xFF, 0xD8, 0xFF, 0xD9]
        func ascii(_ s: String) -> [UInt8] { Array(s.utf8) + [0] }
        let makeB = ascii(make), modelB = ascii(model), dtoB = ascii(dateTimeOriginal), offB = offset.map(ascii)
        let lensB = shot?.lensModel.map(ascii)
        // The exposure tags: SHORT / LONG values sit in the entry, a RATIONAL is eight bytes in the data area.
        var inline: [(tag: Int, type: Int, value: Int)] = []
        var rationals: [(tag: Int, n: Int, d: Int)] = []
        if let shot {
            for (tag, v) in [(0x8822, shot.program), (0x8827, shot.iso), (0x9207, shot.metering), (0x9209, shot.flash), (0xA405, shot.focalLength35mm)] {
                if let v { inline.append((tag, 3, v << 16)) }
            }
            for (tag, v) in [(0xA002, shot.width), (0xA003, shot.height)] { if let v { inline.append((tag, 4, v)) } }
            if let e = shot.exposure { rationals.append((0x829A, e.0, e.1)) }
            if let f = shot.fNumber { rationals.append((0x829D, f.0, f.1)) }
            if let fl = shot.focalLength { rationals.append((0x920A, fl.0, fl.1)) }
        }
        // Optional GPS IFD (LatRef, Lat, LonRef, Lon, plus optional AltRef, Alt).
        let gps = shot?.gps
        let gpsCount = gps == nil ? 0 : (gps?.altitude == nil ? 4 : 6)
        let gpsSize = gps == nil ? 0 : (2 + gpsCount * 12 + 4)
        let ifd0Count = gps == nil ? 3 : 4
        // Offsets: header 8, IFD0 at 8, then Exif IFD, optional GPS IFD, IFD1, then data.
        let ifd0At = 8
        let ifd0Size = 2 + ifd0Count * 12 + 4
        let exifAt = ifd0At + ifd0Size
        let note = makerNote(filmMode: filmMode, saturation: saturation, more: shot?.note ?? [:])
        let exifCount = (offB == nil ? 1 : 2) + (lensB == nil ? 0 : 1) + (note == nil ? 0 : 1) + inline.count + rationals.count
        let exifSize = 2 + exifCount * 12 + 4
        let gpsAt = exifAt + exifSize
        let ifd1At = gpsAt + gpsSize
        let ifd1Size = 2 + 2 * 12 + 4
        var dataAt = ifd1At + ifd1Size
        let makeAt = dataAt; dataAt += makeB.count
        let modelAt = dataAt; dataAt += modelB.count
        let dtoAt = dataAt; dataAt += dtoB.count
        let offAt = dataAt; dataAt += offB?.count ?? 0
        let lensAt = dataAt; dataAt += lensB?.count ?? 0
        let thumbAt = dataAt; dataAt += thumb.count
        let rationalAt = dataAt; dataAt += rationals.count * 8
        let gpsLatAt = dataAt; dataAt += gps == nil ? 0 : 24
        let gpsLonAt = dataAt; dataAt += gps == nil ? 0 : 24
        let gpsAltAt = dataAt; dataAt += gps?.altitude == nil ? 0 : 8
        let noteAt = dataAt
        t += [0x4D, 0x4D]; p16(42); p32(ifd0At)
        p16(ifd0Count)
        p16(0x010F); p16(2); p32(makeB.count); p32(makeAt)
        p16(0x0110); p16(2); p32(modelB.count); p32(modelAt)
        p16(0x8769); p16(4); p32(1); p32(exifAt)
        if gps != nil { p16(0x8825); p16(4); p32(1); p32(gpsAt) }
        p32(ifd1At)
        p16(exifCount)
        p16(0x9003); p16(2); p32(dtoB.count); p32(dtoAt)
        if let offB { p16(0x9011); p16(2); p32(offB.count); p32(offAt) }
        for e in inline { p16(e.tag); p16(e.type); p32(1); p32(e.value) }
        for (i, r) in rationals.enumerated() { p16(r.tag); p16(5); p32(1); p32(rationalAt + i * 8) }
        if let lensB {
            p16(0xA434); p16(2); p32(lensB.count)
            if lensB.count <= 4 {
                let padded = lensB + [UInt8](repeating: 0, count: 4 - lensB.count)
                t += padded
            } else {
                p32(lensAt)
            }
        }
        if let note { p16(0x927C); p16(7); p32(note.count); p32(noteAt) }
        p32(0)
        func dmsBytes(_ degrees: Double) -> [UInt8] {
            let a = abs(degrees)
            let d = Int(a)
            let mf = (a - Double(d)) * 60
            let m = Int(mf)
            let s = Int(((mf - Double(m)) * 60 * 1000).rounded())
            return b32(d) + b32(1) + b32(m) + b32(1) + b32(s) + b32(1000)
        }
        if let gps {
            p16(gpsCount)
            let latRefByte: UInt8 = gps.latitude < 0 ? 0x53 : 0x4E // 'S' / 'N'
            let lonRefByte: UInt8 = gps.longitude < 0 ? 0x57 : 0x45 // 'W' / 'E'
            p16(0x0001); p16(2); p32(2); t += [latRefByte, 0, 0, 0]
            p16(0x0002); p16(5); p32(3); p32(gpsLatAt)
            p16(0x0003); p16(2); p32(2); t += [lonRefByte, 0, 0, 0]
            p16(0x0004); p16(5); p32(3); p32(gpsLonAt)
            if let alt = gps.altitude {
                let ref: UInt8 = alt < 0 ? 1 : 0
                p16(0x0005); p16(1); p32(1); t += [ref, 0, 0, 0]
                p16(0x0006); p16(5); p32(1); p32(gpsAltAt)
            }
            p32(0)
        }
        p16(2)
        p16(0x0201); p16(4); p32(1); p32(thumbAt)
        p16(0x0202); p16(4); p32(1); p32(thumb.count)
        p32(0)
        // One append per part: a single chained `+` over optionals is slow for the type checker.
        t += makeB
        t += modelB
        t += dtoB
        if let offB { t += offB }
        if let lensB { t += lensB }
        t += thumb
        for r in rationals { t += b32(r.n); t += b32(r.d) }
        if let gps {
            t += dmsBytes(gps.latitude)
            t += dmsBytes(gps.longitude)
            if let alt = gps.altitude {
                t += b32(Int((abs(alt) * 100).rounded())); t += b32(100)
            }
        }
        if let note { t += note }
        // --- JPEG ---
        var j: [UInt8] = [0xFF, 0xD8, 0xFF, 0xE1]
        let app1Len = 2 + 6 + t.count
        j += [UInt8(app1Len >> 8), UInt8(app1Len & 0xFF)]
        j += [0x45, 0x78, 0x69, 0x66, 0, 0] + t
        j += [0xFF, 0xDA, 0x00, 0x02]                          // stub SOS header
        var x = UInt32(seed) &+ 0x9E37_79B9
        for _ in 0..<max(0, payloadBytes) {                    // scan data: no 0xFF, so no false markers
            x = x &* 1_664_525 &+ 1_013_904_223
            j.append(UInt8(truncatingIfNeeded: x >> 24) & 0xFE)
        }
        j += [0xFF, 0xD9]
        return Data(j)
    }

    /// A Fujifilm maker note: "FUJIFILM", IFD offset 12, a little-endian IFD sorted by tag, then the values that do
    /// not fit an entry (offsets count from the start of the note). Nil when there is nothing to put in it.
    static func makerNote(filmMode: Int?, saturation: Int?, more: [Int: Shot.NoteValue] = [:]) -> [UInt8]? {
        var values = more
        if let saturation { values[0x1003] = .shorts([saturation]) }
        if let filmMode { values[0x1401] = .shorts([filmMode]) }
        guard !values.isEmpty else { return nil }
        func l16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF)] }
        func l32(_ v: Int) -> [UInt8] { let u = UInt32(truncatingIfNeeded: v); return [UInt8(u & 0xFF), UInt8(u >> 8 & 0xFF), UInt8(u >> 16 & 0xFF), UInt8(u >> 24)] }
        let tags = values.keys.sorted()
        var entries = [UInt8](), data = [UInt8]()
        let dataAt = 12 + 2 + tags.count * 12 + 4
        for tag in tags {
            let (type, count, bytes): (Int, Int, [UInt8]) = switch values[tag]! {
            case .shorts(let v): (3, v.count, v.flatMap(l16))
            case .longs(let v): (4, v.count, v.flatMap(l32))
            case .slongs(let v): (9, v.count, v.flatMap(l32))
            case .sbytes(let v): (6, v.count, v.map { UInt8(bitPattern: Int8(clamping: $0)) })
            case .ascii(let text): (2, text.utf8.count + 1, Array(text.utf8) + [0])
            }
            entries += l16(tag) + l16(type) + l32(count)
            if bytes.count <= 4 {
                entries += bytes + [UInt8](repeating: 0, count: 4 - bytes.count)
            } else {
                entries += l32(dataAt + data.count)
                data += bytes
            }
        }
        var out = Array("FUJIFILM".utf8)
        out += [12, 0, 0, 0]
        out += l16(tags.count)
        out += entries
        out += [0, 0, 0, 0]
        out += data
        return out
    }

    /// A minimal RAF: header with the embedded-JPEG pointer at 84/88, then `jpeg`, then filler "CFA" bytes.
    public static func raf(embedding jpeg: Data, model: String = "X100VI", cfaBytes: Int = 2048) -> Data {
        var h = [UInt8](repeating: 0, count: 160)
        let magic = Array("FUJIFILMCCD-RAW 0201FF383501".utf8)
        h.replaceSubrange(0..<magic.count, with: magic)
        let name = Array(model.utf8.prefix(31))
        h.replaceSubrange(28..<(28 + name.count), with: name)
        func put(_ v: Int, _ at: Int) { h[at] = UInt8(v >> 24 & 0xFF); h[at + 1] = UInt8(v >> 16 & 0xFF); h[at + 2] = UInt8(v >> 8 & 0xFF); h[at + 3] = UInt8(v & 0xFF) }
        put(h.count, 84)
        put(jpeg.count, 88)
        return Data(h) + jpeg + Data(repeating: 0x5A, count: cfaBytes)
    }
}

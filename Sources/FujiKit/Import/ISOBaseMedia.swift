import Foundation

/// Big-endian cursor over a slice. Keep offsets relative to the supplied slice, including
/// when the caller passed a Data subsequence whose startIndex isn't zero.
struct MediaCursor {
    private(set) var remaining: Data

    init(_ data: Data) { remaining = data }

    mutating func uint(_ width: Int) -> UInt64? {
        guard (0...8).contains(width), width <= remaining.count else { return nil }
        var value: UInt64 = 0
        for byte in remaining.prefix(width) { value = (value << 8) | UInt64(byte) }
        remaining = remaining.dropFirst(width)
        return value
    }

    mutating func int(_ width: Int) -> Int? { uint(width).flatMap { Int(exactly: $0) } }

    mutating func fourCC() -> String? {
        guard remaining.count >= 4 else { return nil }
        defer { remaining = remaining.dropFirst(4) }
        return String(decoding: remaining.prefix(4), as: UTF8.self)
    }

    mutating func fullBoxVersion() -> Int? {
        guard let version = int(1), uint(3) != nil else { return nil }
        return version
    }

    /// Return complete siblings only. A truncated mdat after a complete meta/moov is
    /// normal for a head read. No recursive walk: both probes descend at most three levels.
    func boxes() -> [MediaBox] {
        var cursor = self
        var result: [MediaBox] = []
        while !cursor.remaining.isEmpty && result.count < 1024 {
            guard let short = cursor.int(4), let type = cursor.fourCC() else { break }
            let header = short == 1 ? 16 : 8
            guard let size = short == 1 ? cursor.int(8) : short,
                  size >= header, size - header <= cursor.remaining.count else { break }
            let length = size - header
            result.append(MediaBox(type: type, data: cursor.remaining.prefix(length)))
            cursor.remaining = cursor.remaining.dropFirst(length)
        }
        return result
    }
}

struct MediaBox {
    let type: String
    let data: Data
}

extension Array where Element == MediaBox {
    func payload(_ type: String) -> Data? { first { $0.type == type }?.data }
}

/// HEIF item locations refer to either the file or the contents of meta/idat. Never
/// dereference external data references, protected items, or item-relative constructions.
struct HEIFMetadata {
    private let file: Data
    private let boxes: [MediaBox]
    private let items: [Int: String]

    init?(_ data: Data) {
        let top = MediaCursor(data).boxes()
        guard let ftyp = top.payload("ftyp"), Self.recognized(ftyp),
              let meta = top.payload("meta") else { return nil }
        var header = MediaCursor(meta)
        guard header.fullBoxVersion() == 0 else { return nil }
        boxes = header.boxes()
        guard let iinf = boxes.payload("iinf") else { return nil }
        var info = MediaCursor(iinf)
        guard let version = info.fullBoxVersion(), version <= 1,
              let count = info.int(version == 0 ? 2 : 4), count <= 1024 else { return nil }
        let entries = info.boxes()
        guard entries.count == count else { return nil }
        var types: [Int: String] = [:]
        for entry in entries where entry.type == "infe" {
            var item = MediaCursor(entry.data)
            guard let v = item.fullBoxVersion(), v == 2 || v == 3,
                  let id = item.int(v == 2 ? 2 : 4), id != 0, item.int(2) == 0,
                  let type = item.fourCC() else { continue }
            guard types.updateValue(type, forKey: id) == nil else { return nil }
        }
        items = types
        file = data
    }

    private static func recognized(_ data: Data) -> Bool {
        var ftyp = MediaCursor(data)
        guard let major = ftyp.fourCC(), ftyp.uint(4) != nil else { return false }
        let brands = ["heic", "heix", "mif1", "msf1", "hevc", "hevx", "heif", "hif ", "hif\0"]
        if brands.contains(major) { return true }
        for _ in 0..<64 {
            guard let brand = ftyp.fourCC() else { break }
            if brands.contains(brand) { return true }
        }
        return false
    }

    func exifTIFF() -> Data? {
        guard let id = items.filter({ $0.value == "Exif" }).keys.min(),
              let bytes = itemData(id) else { return nil }
        var item = MediaCursor(bytes)
        // exif_tiff_header_offset is measured from the end of the offset field itself.
        guard let offset = item.int(4), offset <= item.remaining.count else { return nil }
        return item.remaining.dropFirst(offset)
    }

    /// Some containers reference a JPEG thumbnail separately from the EXIF IFD1.
    func jpegThumbnail() -> Data? {
        guard let refs = boxes.payload("iref"), let primary = boxes.payload("pitm") else { return nil }
        var pitm = MediaCursor(primary)
        var iref = MediaCursor(refs)
        guard let p = pitm.fullBoxVersion(), p <= 1, let mainID = pitm.int(p == 0 ? 2 : 4),
              let v = iref.fullBoxVersion(), v <= 1 else { return nil }
        let width = v == 0 ? 2 : 4
        for ref in iref.boxes() where ref.type == "thmb" {
            var cursor = MediaCursor(ref.data)
            guard let id = cursor.int(width), items[id] == "jpeg",
                  let count = cursor.int(2), count <= 1024 else { continue }
            for _ in 0..<count {
                guard let target = cursor.int(width) else { return nil }
                if target == mainID {
                    guard let bytes = itemData(id), bytes.starts(with: [0xFF, 0xD8]),
                          bytes.suffix(2).elementsEqual([0xFF, 0xD9]) else { return nil }
                    return bytes
                }
            }
        }
        return nil
    }

    private func itemData(_ wanted: Int) -> Data? {
        guard let iloc = boxes.payload("iloc") else { return nil }
        var cursor = MediaCursor(iloc)
        guard let version = cursor.fullBoxVersion(), version <= 2,
              let sizes = cursor.int(1), let baseAndIndex = cursor.int(1) else { return nil }
        let offsetWidth = sizes >> 4, lengthWidth = sizes & 15
        let baseWidth = baseAndIndex >> 4, indexWidth = version == 0 ? 0 : baseAndIndex & 15
        let idWidth = version == 2 ? 4 : 2
        guard offsetWidth <= 8, (1...8).contains(lengthWidth), baseWidth <= 8, indexWidth <= 8,
              let count = cursor.int(idWidth), count <= 1024 else { return nil }
        var budget = 4096
        for _ in 0..<count {
            guard let id = cursor.int(idWidth), let method = cursor.int(version == 0 ? 0 : 2),
                  let reference = cursor.int(2), let base = cursor.int(baseWidth),
                  let extents = cursor.int(2), extents <= budget else { return nil }
            budget -= extents
            var result = Data()
            for _ in 0..<extents {
                guard cursor.uint(indexWidth) != nil, let offset = cursor.int(offsetWidth),
                      let length = cursor.int(lengthWidth) else { return nil }
                guard id == wanted else { continue }
                let source: Data
                if method == 0 { source = file }
                else if method == 1, let idat = boxes.payload("idat") { source = idat }
                else { return nil }
                guard reference == 0, base <= source.count, offset <= source.count - base,
                      length > 0, length <= source.count - base - offset,
                      length <= 4 * 1024 * 1024 - result.count else { return nil }
                result.append(source.dropFirst(base + offset).prefix(length))
            }
            if id == wanted { return result.isEmpty ? nil : result }
        }
        return nil
    }
}

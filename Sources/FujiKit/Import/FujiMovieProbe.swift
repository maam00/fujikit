import Foundation

/// Metadata-only MOV/MP4 probe. Supply a complete movie or a buffer containing its moov
/// box. A head buffer ending in mdat cannot reveal a moov stored at the end of the movie.
public enum FujiMovieProbe {
    public struct MovieInfo: Sendable, Equatable {
        public let durationSeconds: Double?
        public let created: Date?
        public let thumbnailJPEG: Data?
    }

    public static func read(_ data: Data) -> MovieInfo? {
        // Older QuickTime movies can omit ftyp.
        guard let movie = MediaCursor(data).boxes().payload("moov") else { return nil }
        let children = MediaCursor(movie).boxes()
        let timing = children.payload("mvhd").flatMap(movieHeader)
        let thumbnail = children.payload("udta").flatMap { MediaCursor($0).boxes().payload("MVTG") }
            .flatMap(embeddedJPEG)
        guard timing != nil || thumbnail != nil else { return nil }
        return MovieInfo(durationSeconds: timing?.duration, created: timing?.date, thumbnailJPEG: thumbnail)
    }

    private static func movieHeader(_ data: Data) -> (duration: Double?, date: Date?)? {
        var header = MediaCursor(data)
        guard let version = header.fullBoxVersion(), version <= 1 else { return nil }
        let width = version == 1 ? 8 : 4
        guard let creation = header.uint(width), header.uint(width) != nil,
              let timescale = header.uint(4), let duration = header.uint(width) else { return nil }
        let unknown = width == 4 ? UInt64(UInt32.max) : UInt64.max
        let seconds = timescale > 0 && duration != unknown ? Double(duration) / Double(timescale) : nil
        // Seconds since 1904-01-01 UTC. Zero is commonly written for an unset camera clock.
        let date = creation > 0 && creation != unknown ? Date(timeIntervalSince1970: Double(creation) - 2_082_844_800) : nil
        return (seconds, date)
    }

    private static func embeddedJPEG(_ data: Data) -> Data? {
        let bytes = data.prefix(4 * 1024 * 1024)
        guard let start = bytes.range(of: Data([0xFF, 0xD8])),
              let end = bytes.range(of: Data([0xFF, 0xD9]), options: .backwards,
                                    in: start.upperBound..<bytes.endIndex) else { return nil }
        return bytes.subdata(in: start.lowerBound..<end.upperBound)
    }
}

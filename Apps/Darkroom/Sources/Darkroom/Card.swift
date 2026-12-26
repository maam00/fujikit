import Foundation
import FujiKit
import ImageIO

/// Read-only card intake. The caller owns the destination, which must already exist.
enum Card {
    private static let fileLimit = 512 * 1024 * 1024

    /// Pick the latest day of still photography before filtering by format. Never silently
    /// choose an earlier shoot when the latest one has no files in the requested format.
    static func latest(_ catalog: [ImportItem], raw: Bool) throws -> [ImportItem] {
        let photos = catalog.filter { [.jpeg, .raw, .heif].contains($0.kind) }
        guard let day = photos.compactMap(\.captured).max()?.dayKey else {
            throw Failure("No dated photos found on this card.")
        }
        var paired = [String: Set<CaptureTime>]()
        var rawCount = [String: Int]()
        for photo in photos {
            if photo.kind == .raw {
                rawCount[photo.stem, default: 0] += 1
            } else if let date = photo.captured {
                paired[photo.stem, default: []].insert(date)
            }
        }
        var selected = [ImportItem]()
        for var item in photos where item.kind == (raw ? .raw : .jpeg) {
            if raw, item.captured == nil, rawCount[item.stem] == 1, let dates = paired[item.stem], dates.count == 1 {
                item.captured = dates.first
            }
            if item.dayKey == day { selected.append(item) }
        }
        guard !selected.isEmpty else {
            throw Failure("The latest photo day (\(day)) has no dated \(raw ? "RAF" : "JPEG") files. Choose another format or a local folder.")
        }
        selected.sort {
            if let a = $0.captured, let b = $1.captured, a != b { return a > b }
            if $0.name != $1.name { return $0.name > $1.name }
            return $0.id < $1.id
        }
        return Array(selected.prefix(100))
    }

    /// Download only to an isolated staging directory. PhotoSource implementations can
    /// replace their destination, so never give one the path of a user's existing file.
    static func copy(from source: any PhotoSource, raw: Bool, into folder: URL,
                     progress: @Sendable (String) async -> Void) async throws -> [URL] {
        try Task.checkCancellation()
        let catalog = try await source.list(hint: ListHint())
        try Task.checkCancellation()
        if let usb = source as? ImageCaptureFileSource, !(await usb.catalogComplete) {
            throw Failure("The camera did not finish listing its card. Reconnect in USB CARD READER mode and try again.")
        }
        let items = try latest(catalog, raw: raw)
        let fm = FileManager.default
        let attrs = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard folder.isFileURL, attrs.isDirectory == true, attrs.isSymbolicLink != true else {
            throw Failure("Choose a local destination folder.")
        }
        var required: Int64 = 0
        var names = Set<String>()
        var identifiers = Set<String>()
        var destinations = [URL]()
        for (index, item) in items.enumerated() {
            guard let size = item.size, ((raw ? 64 : 4)...fileLimit).contains(size) else {
                throw Failure("Cannot verify the size of \(item.name). Each photo must have a known size up to 512 MiB.")
            }
            required += Int64(size)
            guard identifiers.insert(item.id).inserted,
                  !item.name.hasPrefix("."), !item.name.contains("/"), !item.name.contains("\\"),
                  !item.name.contains(":"), item.name.rangeOfCharacter(from: .controlCharacters) == nil else {
                throw Failure("The card contains an ambiguous or invalid file name. No photos were copied.")
            }
            var name = item.name
            if !names.insert(name.lowercased()).inserted {
                name = "\(index + 1)-\(name)"
                guard names.insert(name.lowercased()).inserted else { throw Failure("Duplicate file names on the card.") }
            }
            let destination = folder.appendingPathComponent(name)
            guard !fm.fileExists(atPath: destination.path) else { throw Failure("Already exists: \(name). Choose a fresh folder.") }
            destinations.append(destination)
        }
        let attributes = try fm.attributesOfFileSystem(forPath: folder.path)
        guard let free = (attributes[.systemFreeSize] as? NSNumber)?.int64Value,
              free >= required + 64 * 1024 * 1024 else {
            throw Failure("Free up disk space to copy \(ByteCountFormatter.string(fromByteCount: required, countStyle: .file)) of originals.")
        }
        let staging = try Session.newFolder(in: folder, prefix: ".incoming")
        defer { try? fm.removeItem(at: staging) }
        for (i, item) in items.enumerated() {
            try Task.checkCancellation()
            await progress("\(item.dayKey)  ·  Copying \(i + 1) of \(items.count)  ·  \(item.name)")
            try Task.checkCancellation()
            let temp = staging.appendingPathComponent(UUID().uuidString).appendingPathExtension(raw ? "RAF" : "JPG")
            let bytes = try await source.download(item, to: temp) { _, _ in }
            try Task.checkCancellation()
            let copy = try temp.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard copy.isRegularFile == true, copy.isSymbolicLink != true, bytes == item.size, bytes == copy.fileSize else {
                throw Failure("The copy of \(item.name) was incomplete. The card is unchanged.")
            }
            if raw {
                try Session.checkRAF(temp)
            } else {
                guard JPEGCheck.isComplete(temp), let image = CGImageSourceCreateWithURL(temp as CFURL, nil),
                      CGImageSourceGetStatus(image) == .statusComplete,
                      CGImageSourceCreateThumbnailAtIndex(image, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceThumbnailMaxPixelSize: 32
                      ] as CFDictionary) != nil, CGImageSourceGetStatusAtIndex(image, 0) == .statusComplete else {
                    throw Failure("The copy of \(item.name) is not a complete JPEG.")
                }
            }
            try Task.checkCancellation()
            try fm.moveItem(at: temp, to: destinations[i])
        }
        return destinations
    }

    @MainActor
    static func usb(raw: Bool, into folder: URL,
                    progress: @Sendable (String) async -> Void) async throws -> [URL] {
        let source = ImageCaptureFileSource(catalogTimeout: .seconds(180))
        let initial = source.removalCount
        await progress("Connect in USB CARD READER mode. Waiting for the complete photo list…")
        let urls: [URL]
        do {
            urls = try await copy(from: source, raw: raw, into: folder, progress: progress)
            guard source.catalogComplete, source.removalCount == initial else {
                throw Failure("The camera disconnected during import. Check the copied photos before continuing.")
            }
        } catch {
            await source.close()
            throw error
        }
        await source.close()
        try Task.checkCancellation()
        guard raw else { return urls }
        await progress("Copies saved. Unplug the X100VI, select USB RAW CONV./BACKUP RESTORE, then reconnect the same camera.")
        try await waitForRemoval { source.removalCount != initial }
        return urls
    }

    @MainActor
    static func waitForRemoval(timeout: Duration = .seconds(180), removed: () -> Bool) async throws {
        let end = ContinuousClock.now + timeout
        while !removed() {
            guard ContinuousClock.now < end else {
                throw Failure("No camera disconnect detected. Your RAF copies are safe. Reconnect in USB RAW CONV./BACKUP RESTORE to develop them.")
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        try Task.checkCancellation()
    }
}

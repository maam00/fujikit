import Foundation
import CryptoKit
import FujiKit

/// USB access is only reachable through the photographer's explicit choice in the app.
/// A folder of Dial In results is an exact, verified sequence, never a request to re-rank it.
enum Trip {
    typealias Update = @Sendable (String) async -> Void
    struct Output: Sendable {
        let frames: [Frame]
        let picks: [URL]
        let folder: URL
        let title: String
    }
    struct Input {
        let files: [URL]
        let reviewed: Bool
        let title: String?
        var reviewedHashes: [String] = []
    }
    private struct Results: Decodable {
        let schema_version: String
        let proposals: [Proposal]
        struct Proposal: Decodable {
            let kind: String
            let title: String
            let files: [Photo]
        }
        struct Photo: Decodable { let file: String; let sha256: String }
    }

    static func checkFile(_ url: URL) throws {
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true,
              (1...512*1024*1024).contains(info.fileSize ?? 0) else {
            throw Failure("Choose a regular local image up to 512 MiB.")
        }
    }

    static func digest(_ url: URL) throws -> String {
        try checkFile(url)
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let chunk = try file.read(upToCount: 1024*1024), !chunk.isEmpty {
            try Task.checkCancellation()
            hash.update(data: chunk)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func input(_ root: URL, raw: Bool) throws -> Input {
        let fm = FileManager.default
        let folder = root.standardizedFileURL.resolvingSymlinksInPath()
        if fm.fileExists(atPath: folder.appendingPathComponent(".darkroom-run").path) {
            throw Failure("Choose Picks, Renders or Imports inside this earlier edit.")
        }
        let receipt = folder.appendingPathComponent("results.json")
        let review = !raw && fm.fileExists(atPath: receipt.path)
        let supported = ["jpg", "jpeg", "png"]
        if review {
            try checkFile(receipt)
            guard (try receipt.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) <= 8*1024*1024 else {
                throw Failure("Dial In results.json exceeds 8 MiB.")
            }
            let results = try JSONDecoder().decode(Results.self, from: Data(contentsOf: receipt))
            let sequences = results.proposals.filter { $0.kind == "sequence" }
            guard results.schema_version == "dialin.photo-results.v1", sequences.count == 1,
                  let proposal = sequences.first, (1...20).contains(proposal.files.count) else {
                throw Failure("Choose a Dial In finish folder with one reviewed Sequence of 1–20 photographs.")
            }
            let dir = folder.appendingPathComponent("Sequence", isDirectory: true)
            guard try dir.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                throw Failure("The Dial In Sequence must be a local directory.")
            }
            var seen = Set<String>()
            let urls = try proposal.files.map { record -> URL in
                let parts = record.file.components(separatedBy: "/")
                guard parts.count == 2, parts[0] == "Sequence", !parts[1].hasPrefix("."),
                      !parts[1].contains("\\"), !parts[1].contains("\0"), seen.insert(record.sha256).inserted else {
                    throw Failure("Unsafe or repeated file in the reviewed sequence.")
                }
                let url = dir.appendingPathComponent(parts[1])
                guard supported.contains(url.pathExtension.lowercased()), try digest(url) == record.sha256 else {
                    throw Failure("A file differs from the reviewed Dial In sequence. Run photos finish again.")
                }
                return url
            }
            return Input(files: urls, reviewed: true, title: proposal.title, reviewedHashes: proposal.files.map(\.sha256))
        }
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey]
        var error: Error?
        guard let scan = fm.enumerator(at: folder, includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, e in error = e; return false }) else {
            throw Failure("Cannot open the photo folder.")
        }
        var urls: [URL] = []
        for case let url as URL in scan {
            try Task.checkCancellation()
            let attrs = try url.resourceValues(forKeys: Set(keys))
            if attrs.isSymbolicLink == true { scan.skipDescendants(); continue }
            if attrs.isDirectory == true {
                if fm.fileExists(atPath: url.appendingPathComponent(".darkroom-run").path) ||
                    fm.fileExists(atPath: url.appendingPathComponent("results.json").path) { scan.skipDescendants() }
                continue
            }
            let ext = url.pathExtension.lowercased()
            guard attrs.isRegularFile == true, raw ? ext == "raf" : supported.contains(ext) else { continue }
            guard (try? checkFile(url)) != nil else { continue }
            urls.append(url)
            if urls.count > 2000 { throw Failure("Choose a smaller shoot with up to 2,000 files.") }
        }
        if let error { throw error }
        guard !urls.isEmpty else {
            throw Failure(raw ? "No RAFs here. Choose a folder of X100VI RAFs." : "No JPEGs or PNGs here. For RAFs, choose Camera looks.")
        }
        return Input(files: urls.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending },
                     reviewed: false, title: nil)
    }

    // Dial In's planner wraps the camera fields in a human brief, exposure advice and provenance.
    // Import only the look settings and subject them to the same checks as a recipe file.
    static func palette(_ file: URL) throws -> [RenderVariant] {
        struct Planner: Decodable {
            let schema_version: String
            let plan: Plan
            struct Plan: Decodable { let kind: String; let plan: Palette }
            struct Palette: Decodable { let looks: [Recipe] }
        }
        try checkFile(file)
        let stream = try FileHandle(forReadingFrom: file)
        defer { try? stream.close() }
        let bytes = try stream.read(upToCount: 4*1024*1024+1) ?? Data()
        guard bytes.count <= 4*1024*1024 else { throw Failure("Choose a plan up to 4 MiB.") }
        guard let plan = try? JSONDecoder().decode(Planner.self, from: bytes),
              plan.schema_version == "dialin.planner.v1", plan.plan.kind == "dialin.plan/1" else {
            return try Session.recipes(from: file)
        }
        let payload = try RecipeExchange.encode(.list(plan.plan.plan.looks))
        let checked = try RecipeExchange.decode(payload, model: "X100VI")
        return try checked.document.recipes.enumerated().map { i, look in
            let settings = RenderSettings(recipe: look)
            try settings.validate()
            return RenderVariant(name: "plan-\(i+1)", label: look.name, kind: "recipe", settings: settings)
        }
    }

    @MainActor private static func camera(reconnecting: Bool, progress: Update) async throws -> ImageCaptureTransport {
        let link = ImageCaptureTransport()
        link.startBrowsing()
        await progress(reconnecting ? "Reconnect your X100VI in USB RAW CONV./BACKUP RESTORE. The edit will resume automatically." :
                       "Waiting for your X100VI in USB RAW CONV./BACKUP RESTORE…")
        let deadline = ContinuousClock.now + .seconds(reconnecting ? 180 : 45)
        while !link.hasCamera {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw Failure("No X100VI detected. Connect in USB RAW CONV./BACKUP RESTORE and use your saved RAF folder.") }
            try await Task.sleep(for: .milliseconds(300))
        }
        return link
    }

    static func run(source: URL?, raw: Bool, looks: [RenderVariant], limit: Int, title: String,
                    into root: URL, rehearsal: FakeRawConvCamera? = nil, useTaste: Bool = false, progress: @escaping Update) async throws -> Output {
        guard (1...20).contains(limit) else { throw Failure("Choose 1–20 photographs.") }
        guard !raw || (1...7).contains(looks.count) else { throw Failure("Choose 1–7 camera looks.") }
        let fm = FileManager.default
        try Data().write(to: root.appendingPathComponent(".darkroom-run"), options: .withoutOverwriting)
        let input: Input
        if rehearsal != nil && (source == nil || !raw) { throw Failure("A rehearsal requires a local RAF folder.") }
        if let source {
            await progress("Reading your shoot…")
            input = try Self.input(source, raw: raw)
        } else {
            let originals = root.appendingPathComponent("Imports")
            try fm.createDirectory(at: originals, withIntermediateDirectories: false)
            let urls = try await Card.usb(raw: raw, into: originals, progress: progress)
            input = Input(files: urls, reviewed: false, title: nil)
        }
        let taste = useTaste && !input.reviewed ? await Taste.shared.snapshot() : nil
        let selected: [URL]
        if input.reviewed {
            selected = input.files
            await progress("Verified \(selected.count) Dial In picks. Keeping your sequence.")
        } else {
            selected = try await Curator.select(input.files, limit: limit, taste: taste, progress: progress)
        }
        try Task.checkCancellation()
        let groups: [[Frame]]
        if raw {
            let renders = root.appendingPathComponent("Renders")
            try fm.createDirectory(at: renders, withIntermediateDirectories: false)
            for url in selected { try Session.checkRAF(url) }
            let transport: any PTPTransport
            if let rehearsal { transport = rehearsal }
            else { transport = try await camera(reconnecting: source == nil, progress: progress) }
            groups = try await Session.batch(selected, variants: looks, into: renders, via: transport, progress: progress)
        } else {
            groups = selected.map { [Frame(url: $0, label: $0.lastPathComponent,
                note: input.reviewed ? "Verified Dial In sequence." : "Local photo. No new RAW conversion.")] }
        }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let output = try await finish(groups, title: name.isEmpty ? (input.title ?? "Field Notes") : name,
            into: root, reviewedHashes: input.reviewedHashes, taste: taste, route: raw ? (rehearsal == nil ? "camera" : "simulation") : (input.reviewed ? "dialin" : "local"), progress: progress)
        // Keep local alternatives available for a second edit. Only the picks are copied.
        guard !raw, !input.reviewed else { return output }
        let winners = Set(selected)
        let alternatives = input.files.filter { !winners.contains($0) }.map {
            Frame(url: $0, label: $0.lastPathComponent, note: "Unpicked source file. Keep this folder available while reviewing.")
        }
        return Output(frames: output.frames + alternatives, picks: output.picks, folder: root, title: output.title)
    }

    static func finish(_ groups: [[Frame]], title: String, into root: URL, reviewedHashes: [String] = [], taste: Taste.Profile? = nil, route: String,
                       progress: @escaping Update) async throws -> Output {
        guard (1...20).contains(groups.count), let width = groups.first?.count,
              (1...7).contains(width), groups.allSatisfy({ $0.count == width }) else {
            throw Failure("The camera set is incomplete. Inspect the saved files before trying again.")
        }
        let fm = FileManager.default
        var picks: [URL] = []
        for (i, group) in groups.enumerated() {
            try Task.checkCancellation()
            if width > 1 { await progress("Comparing camera looks for photograph \(i+1) of \(groups.count)…") }
            picks.append(width == 1 ? group[0].url : try Curator.best(group.map(\.url), taste: taste))
        }
        // The full-resolution copies and their metadata stay outside the shareable layouts.
        struct Receipt: Codable {
            let version: Int, route: String, title: String, personalized: Bool, editions: [String: String], picks: [Pick]
            struct Pick: Codable { let file, source, look, sha256: String }
        }
        let originals = root.appendingPathComponent("Picks")
        try fm.createDirectory(at: originals, withIntermediateDirectories: false)
        var records: [Receipt.Pick] = []
        var copies: [URL] = []
        var display = groups
        guard reviewedHashes.isEmpty || reviewedHashes.count == picks.count else { throw Failure("Incomplete reviewed sequence.") }
        await progress("Verifying full-resolution picks…")
        for (i, url) in picks.enumerated() {
            try Task.checkCancellation()
            let target = originals.appendingPathComponent(String(format: "%02d.", i+1) + url.pathExtension.lowercased())
            let hash = try digest(url)
            guard reviewedHashes.isEmpty || reviewedHashes[i] == hash else {
                throw Failure("A reviewed file changed during import. Run photos finish again.")
            }
            try fm.copyItem(at: url, to: target)
            guard try digest(target) == hash else { throw Failure("Cannot verify your full-resolution pick.") }
            copies.append(target)
            let relative = url.pathComponents.starts(with: root.pathComponents)
                ? url.pathComponents.dropFirst(root.pathComponents.count).joined(separator: "/") : url.lastPathComponent
            if let j = display[i].firstIndex(where: { $0.url == url }) {
                let frame = display[i][j]
                display[i][j] = Frame(url: target, label: frame.label, note: frame.note)
            }
            records.append(.init(file: target.lastPathComponent, source: relative,
                look: groups[i].first { $0.url == url }?.label ?? "", sha256: hash))
        }
        var editions = ["Edition": width > 1 ? "Automatic selection" : "Selected photos"]
        if width > 1 {
            for i in 0..<width { editions[String(format: "Look %02d", i+1)] = groups[0][i].label }
        }
        let receipt = Receipt(version: 1, route: route, title: title, personalized: taste != nil, editions: editions, picks: records)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let share = root.appendingPathComponent("Edition")
        try fm.createDirectory(at: share, withIntermediateDirectories: false)
        try await Edition.export(copies, title: title, into: share, progress: progress)
        if width > 1 {
            for i in 0..<width {
                try Task.checkCancellation()
                let alt = root.appendingPathComponent(String(format: "Look %02d", i+1))
                try fm.createDirectory(at: alt, withIntermediateDirectories: false)
                await progress("Making the \(groups[0][i].label) edition…")
                try await Edition.export(groups.map { $0[i].url }, title: title, into: alt, progress: progress)
            }
        }
        try encoder.encode(receipt).write(to: root.appendingPathComponent("edit.json"), options: .withoutOverwriting)
        return Output(frames: display.flatMap { $0 }, picks: copies, folder: root, title: title)
    }
}

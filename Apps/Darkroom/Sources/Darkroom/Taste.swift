import CoreGraphics
import CryptoKit
import Foundation

/// Learn only from an explicit comparison made by the photographer. Selection and rendering
/// receive an immutable snapshot and have no training path back into this actor.
actor Taste {
    static let shared = Taste(storage: URL.applicationSupportDirectory
        .appendingPathComponent("FujiKit Darkroom", isDirectory: true)
        .appendingPathComponent("taste-v1.json"))

    struct Status: Sendable, Equatable {
        let enabled: Bool
        let count: Int
    }

    struct Evaluation: Sendable {
        let pairs: Int
        let baseline: Double
        let personalized: Double
    }

    /// Every coordinate is a bounded summary, not a pixel position or identity feature.
    /// Keep this order fixed for a given file version.
    private static let dimensions = 12
    struct Profile: Sendable {
        fileprivate let weights: [Double]
        static let maximumAdjustment = 0.16

        fileprivate func adjustment(_ features: [Double]) -> Double {
            let dot = zip(features, weights).reduce(0.0) { $0 + $1.0 * $1.1 }
            return Self.maximumAdjustment * tanh(dot * 2)
        }

        func adjustment(for image: CGImage) throws -> Double {
            adjustment(try Taste.features(image).values)
        }
    }

    private struct State: Codable {
        var version = 1
        var enabled = false
        var count = 0
        var evidence = 0.0
        var direction = Array(repeating: 0.0, count: dimensions)

        var valid: Bool {
            version == 1 && (0...1_000_000_000).contains(count) &&
                (0...96).contains(evidence) && evidence <= Double(count) &&
                (count == 0) == (evidence == 0) &&
                direction.count == dimensions && direction.allSatisfy { $0.isFinite && abs($0) <= 2.001 }
        }
    }

    private let storage: URL?
    private var state: State
    private var generation = 0

    /// No storage URL means an isolated session, useful for an offline validation run.
    init(storage: URL? = nil) {
        self.storage = storage
        if let storage, let attrs = try? storage.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
           attrs.isRegularFile == true, attrs.isSymbolicLink != true, (attrs.fileSize ?? .max) < 8192,
           let data = try? Data(contentsOf: storage),
           let saved = try? JSONDecoder().decode(State.self, from: data), saved.valid {
            state = saved
        } else {
            state = State()
        }
    }

    func status() -> Status { Status(enabled: state.enabled, count: state.count) }

    func snapshot() -> Profile? {
        guard state.enabled, state.count > 0 else { return nil }
        // Shrink weak or contradictory signals and leave the original quality score in control.
        let norm = sqrt(state.direction.reduce(0) { $0 + $1 * $1 })
        let confidence = sqrt(state.evidence / (state.evidence + 4))
        return Profile(weights: state.direction.map { $0 * confidence / max(1, norm) })
    }

    func setEnabled(_ enabled: Bool) throws {
        var next = state
        next.enabled = enabled
        try save(next)
        generation += 1
    }

    func reset() throws {
        if let storage, try existingModel(at: storage) {
            try FileManager.default.removeItem(at: storage)
        }
        generation += 1
        state = State()
    }

    private func existingModel(at url: URL) throws -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true else {
            throw Failure("The local preferences path is not a regular file. Nothing was replaced.")
        }
        return true
    }

    private func save(_ next: State) throws {
        guard next.valid else { throw Failure("Could not save the local photo preferences.") }
        if let storage {
            let fm = FileManager.default
            let parent = storage.deletingLastPathComponent()
            try fm.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let temporary = parent.appendingPathComponent(".taste-" + UUID().uuidString)
            defer { try? fm.removeItem(at: temporary) }
            let data = try JSONEncoder().encode(next)
            guard fm.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
                throw Failure("Could not write local photo preferences.")
            }
            var url = temporary
            var flags = URLResourceValues()
            flags.isExcludedFromBackup = true
            try url.setResourceValues(flags)
            if try existingModel(at: storage) {
                _ = try fm.replaceItemAt(storage, withItemAt: temporary, options: .usingNewMetadataOnly)
            } else {
                try fm.moveItem(at: temporary, to: storage)
            }
        }
        state = next
    }

    @discardableResult
    func train(favoritesFolder: URL, othersFolder: URL) async throws -> Status {
        guard state.enabled else { throw Failure("Enable local photo preferences first.") }
        let favorites = try Trip.input(favoritesFolder, raw: false).files
        let others = try Trip.input(othersFolder, raw: false).files
        return try await train(preferred: favorites, others: others)
    }

    @discardableResult
    func train(preferred: [URL], others: [URL]) async throws -> Status {
        guard state.enabled else { throw Failure("Enable local photo preferences first.") }
        let revision = generation
        let (yes, no) = try await examples(preferred: preferred, others: others, assessing: false)
        try Task.checkCancellation()
        guard generation == revision, state.enabled else { throw CancellationError() }
        // Mean preferred minus mean passed equals the mean of every pairwise difference.
        // One favorite versus 100 alternatives contributes only one unit of evidence.
        let mass = Double(min(24, min(yes.count, no.count)))
        let total = min(96, state.evidence + mass)
        var next = state
        for i in next.direction.indices {
            let preferredMean = yes.reduce(0.0) { $0 + $1.values[i] } / Double(yes.count)
            let passedMean = no.reduce(0.0) { $0 + $1.values[i] } / Double(no.count)
            next.direction[i] += (preferredMean - passedMean - state.direction[i]) * (mass / total)
        }
        next.evidence = total
        next.count += yes.count
        try save(next)
        return status()
    }

    /// Caller supplies a separate held-out shoot. No persistent image identifiers are available
    /// to check independence across calls. Scores are pairwise win rates with half credit for ties.
    func evaluate(preferred: [URL], others: [URL]) async throws -> Evaluation {
        guard let profile = snapshot() else { throw Failure("Train and enable local photo preferences first.") }
        let revision = generation
        let (yes, no) = try await examples(preferred: preferred, others: others, assessing: true)
        guard generation == revision, state.enabled else { throw CancellationError() }
        func wins(_ a: Double, _ b: Double) -> Double { a == b ? 0.5 : a > b ? 1 : 0 }
        let alternatives = no.map { ($0.quality, $0.quality + profile.adjustment($0.values)) }
        var baseline = 0.0, personalized = 0.0
        for row in yes {
            try Task.checkCancellation()
            let score = row.quality + profile.adjustment(row.values)
            for alternate in alternatives {
                baseline += wins(row.quality, alternate.0)
                personalized += wins(score, alternate.1)
            }
        }
        let n = yes.count * no.count
        return Evaluation(pairs: n, baseline: baseline / Double(n), personalized: personalized / Double(n))
    }

    private struct Example: Sendable {
        let values: [Double]
        let quality: Double
    }

    /// Hash only reduced, oriented pixels in memory, so renamed copies of favorites are not
    /// treated as negatives. Never write these hashes, individual examples or URLs to disk.
    private func examples(preferred: [URL], others: [URL], assessing: Bool) async throws -> ([Example], [Example]) {
        let revision = generation
        var seen = Set<SHA256.Digest>()
        var sets = [[Example](), [Example]()]
        for (i, urls) in [preferred, others].enumerated() {
            for url in urls {
                await Task.yield()
                try Task.checkCancellation()
                guard generation == revision, state.enabled else { throw CancellationError() }
                guard let result = try? autoreleasepool(invoking: { () throws -> (Example, SHA256.Digest) in
                    try Trip.checkFile(url)
                    let image = try Curator.thumbnail(url, pixels: 768)
                    let style = try Self.features(image)
                    let quality = assessing ? try Curator.quality(of: image).score : 0
                    return (Example(values: style.values, quality: quality), style.digest)
                }), seen.insert(result.1).inserted else { continue }
                sets[i].append(result.0)
            }
        }
        guard !sets[0].isEmpty, !sets[1].isEmpty else {
            throw Failure("Choose at least one readable favorite and a different photo you passed over.")
        }
        return (sets[0], sets[1])
    }

    /// Temporary split check for offline evaluation. No digest is retained in the model.
    static func fingerprint(_ url: URL) throws -> SHA256.Digest {
        try features(Curator.thumbnail(url, pixels: 768)).digest
    }

    private static func features(_ image: CGImage) throws -> (values: [Double], digest: SHA256.Digest) {
        let size = 64
        var rgba = try Curator.raster(image, width: size, height: size, color: true)
        var luma = [Double](repeating: 0, count: size * size)
        var light = 0.0, squared = 0.0, shadows = 0.0, highlights = 0.0
        var chroma = 0.0, warmth = 0.0, tint = 0.0, neutral = 0.0
        var detail = 0.0, center = 0.0, horizon = 0.0
        for i in luma.indices {
            let x = i % size, y = i / size
            let r = Double(rgba[i*4]) / 255, g = Double(rgba[i*4+1]) / 255, b = Double(rgba[i*4+2]) / 255
            rgba[i*4+3] = 0 // Ignore potentially uninitialized padding when deduplicating.
            let range = max(r,g,b) - min(r,g,b)
            let value = 0.213*r + 0.715*g + 0.072*b
            luma[i] = value
            chroma += range
            warmth += r - b
            tint += g - (r + b) / 2
            if range < 0.025 { neutral += 1 }
            light += value
            squared += value * value
            if value < 0.2 { shadows += 1 }
            if value > 0.8 { highlights += 1 }
            let edge = (x > 0 ? abs(value - luma[i-1]) : 0) + (y > 0 ? abs(value - luma[i-size]) : 0)
            detail += edge
            if (16..<48).contains(x) && (16..<48).contains(y) { center += edge }
            horizon += y < 32 ? value : -value
        }
        let count = Double(luma.count), mean = light / count
        let contrast = sqrt(max(0, squared / count - mean * mean))
        let orientation = log2(Double(image.width) / Double(image.height))
        let values = [
            2 * neutral / count - 1, 4 * chroma / count - 0.6, 5 * warmth / count, 5 * tint / count,
            3 * (mean - 0.5), 5 * (contrast - 0.2), 2 * shadows / count - 0.5,
            2 * highlights / count - 0.5, 7 * detail / count - 0.5,
            detail > 1 ? 3 * (center / detail - 0.25) : 0, 4 * horizon / count, orientation
        ]
        return (values.map { min(1, max(-1, $0)) }, SHA256.hash(data: Data(rgba)))
    }
}

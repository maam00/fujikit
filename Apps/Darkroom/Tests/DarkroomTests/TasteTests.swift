import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Darkroom

@Suite("Local photo preferences")
struct TasteTests {
    private func image(_ name: String, warm: Bool, shift: Double = 0, in directory: URL) throws -> URL {
        let ctx = try #require(CGContext(data: nil, width: 320, height: 240, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.setFillColor(red: warm ? 0.74 : 0.26, green: warm ? 0.43 : 0.53, blue: warm ? 0.26 : 0.74, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 320, height: 240))
        ctx.setFillColor(gray: 0.72, alpha: 1)
        ctx.fillEllipse(in: CGRect(x: 70 + shift, y: 60, width: 100, height: 100))
        let url = directory.appendingPathComponent(name + ".png")
        let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try #require(ctx.makeImage()), nil)
        try #require(CGImageDestinationFinalize(dest))
        return url
    }

    @Test func explicitOptInRetentionAndReset() async throws {
        let folder = try Session.newFolder(in: FileManager.default.temporaryDirectory, prefix: "Local")
        defer { try? FileManager.default.removeItem(at: folder) }
        let a = try image("MyOriginal", warm: true, in: folder)
        let b = try image("MyAlternate", warm: false, in: folder)
        let storage = folder.appendingPathComponent("Private/preferences.json")
        let t = Taste(storage: storage)
        #expect(await t.status() == .init(enabled: false, count: 0))
        await #expect(throws: Failure.self) { _ = try await t.train(preferred: [a], others: [b]) }
        #expect(!FileManager.default.fileExists(atPath: storage.path))
        try await t.setEnabled(true)
        #expect(await t.snapshot() == nil)
        let learned = try await t.train(preferred: [a, a], others: [a, b])
        #expect(learned == .init(enabled: true, count: 1))
        let data = try Data(contentsOf: storage)
        let stored = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(stored.keys) == ["enabled", "version", "count", "evidence", "direction"])
        let weights = try #require(stored["direction"] as? [Double])
        #expect(weights.count == 12)
        let attrs = try FileManager.default.attributesOfItem(atPath: storage.path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let reopened = Taste(storage: storage)
        #expect(await reopened.status() == learned)
        try await reopened.setEnabled(false)
        #expect(await reopened.snapshot() == nil)
        #expect(await reopened.status() == .init(enabled: false, count: 1))
        try await reopened.setEnabled(true)
        #expect(await reopened.snapshot() != nil)
        try await reopened.reset()
        #expect(await reopened.status() == .init(enabled: false, count: 0))
        #expect(!FileManager.default.fileExists(atPath: storage.path))
        #expect(FileManager.default.fileExists(atPath: a.path))
    }

    @Test func compareOppositePreferencesOnNewPhotos() async throws {
        let dir = try Session.newFolder(in: FileManager.default.temporaryDirectory, prefix: "Colors")
        defer { try? FileManager.default.removeItem(at: dir) }
        let favorites = try Session.newFolder(in: dir, prefix: "Favorites")
        let remaining = try Session.newFolder(in: dir, prefix: "Other")
        let warm = try image("one", warm: true, in: favorites)
        let cool = try image("two", warm: false, in: remaining)
        try FileManager.default.copyItem(at: warm, to: remaining.appendingPathComponent("copy.png"))
        let a = try image("new-a", warm: true, shift: 38, in: dir)
        let b = try image("new-b", warm: false, shift: 38, in: dir)
        let t = Taste()
        try await t.setEnabled(true)
        try await t.train(favoritesFolder: favorites, othersFolder: remaining)
        let p = try #require(await t.snapshot())
        let warmBonus = try p.adjustment(for: Curator.thumbnail(a, pixels: 768))
        let coolBonus = try p.adjustment(for: Curator.thumbnail(b, pixels: 768))
        #expect(warmBonus > coolBonus)
        #expect(abs(warmBonus) <= Taste.Profile.maximumAdjustment)
        #expect(abs(coolBonus) <= Taste.Profile.maximumAdjustment)
        let reversed = Taste()
        try await reversed.setEnabled(true)
        try await reversed.train(preferred: [cool], others: [warm])
        let q = try #require(await reversed.snapshot())
        #expect(try q.adjustment(for: Curator.thumbnail(a, pixels: 768)) == -warmBonus)
        #expect(try q.adjustment(for: Curator.thumbnail(b, pixels: 768)) == -coolBonus)
        let pair = [a, b]
        let base = try Curator.best(pair)
        #expect(try Curator.best(pair, taste: nil) == base)
        for profile in [p, q] {
            let rated = try pair.map { url -> (URL, Double) in
                let image = try Curator.thumbnail(url, pixels: 768)
                return (url, try Curator.quality(of: image).score + profile.adjustment(for: image))
            }
            let expected = rated[1].1 > rated[0].1 ? b : a
            #expect(try Curator.best(pair, taste: profile) == expected)
            let selected = try await Curator.select(pair, limit: 1, taste: profile) { _ in }
            #expect(selected == [expected])
        }
        let report = try await t.evaluate(preferred: [a], others: [a, b])
        #expect(report.pairs == 1)
        #expect(report.personalized >= report.baseline)
        #expect(await t.status().count == 1)
        try await t.train(preferred: [cool], others: [warm])
        let canceled = try #require(await t.snapshot())
        #expect(try canceled.adjustment(for: Curator.thumbnail(a, pixels: 768)) == 0)
    }

    @Test func invalidSavedDataFailsClosedAndResetDoesNotRemoveDirectories() async throws {
        let dir = try Session.newFolder(in: FileManager.default.temporaryDirectory, prefix: "Malformed")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("bad.json")
        try Data(#"{"version":1,"enabled":true,"count":1,"evidence":1,"direction":[]}"#.utf8).write(to: file)
        let invalid = Taste(storage: file)
        #expect(await invalid.status() == .init(enabled: false, count: 0))
        let folder = Taste(storage: dir)
        await #expect(throws: Failure.self) { try await folder.reset() }
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test func unusableOrIdenticalGroupsDoNotTrain() async throws {
        let dir = try Session.newFolder(in: FileManager.default.temporaryDirectory, prefix: "Guard")
        defer { try? FileManager.default.removeItem(at: dir) }
        let good = try image("one", warm: true, in: dir)
        let copy = dir.appendingPathComponent("copy.png")
        try FileManager.default.copyItem(at: good, to: copy)
        let t = Taste()
        try await t.setEnabled(true)
        await #expect(throws: Failure.self) { _ = try await t.train(preferred: [good], others: [copy, dir]) }
        #expect(await t.status().count == 0)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await t.train(preferred: [good], others: [copy])
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await t.snapshot() == nil)
    }
}

// Opt in with four deliberately separated folders. Use a different shoot for evaluation.
// Only this harness resolves symlinks to explicitly selected files. No photo or path is logged.
private let archiveKeys = ["TRAIN_FAVORITES", "TRAIN_OTHERS", "TEST_FAVORITES", "TEST_OTHERS"].map { "DARKROOM_TASTE_" + $0 }
@Test(.enabled(if: archiveKeys.contains { ProcessInfo.processInfo.environment[$0] != nil }))
func archivedTasteEvaluation() async throws {
    let fm = FileManager.default
    let sets = try archiveKeys.map { key -> [URL] in
        guard let path = ProcessInfo.processInfo.environment[key], !path.isEmpty else {
            throw Failure("Set all four DARKROOM_TASTE train and test directories.")
        }
        let root = URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath()
        let urls = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            .map { $0.resolvingSymlinksInPath() }
            .filter { ["jpg", "jpeg", "png", "raf"].contains($0.pathExtension.lowercased()) }
        guard (1...2000).contains(urls.count) else { throw Failure("Each evaluation folder needs 1–2000 photos.") }
        return urls
    }
    let fingerprints = try sets.map { urls in
        try Set(urls.map { url in try autoreleasepool { try Taste.fingerprint(url) } })
    }
    let training = fingerprints[0].union(fingerprints[1])
    let heldOut = fingerprints[2].union(fingerprints[3])
    try #require(training.isDisjoint(with: heldOut), "A reduced photo is in both training and test splits.")
    let t = Taste()
    try await t.setEnabled(true)
    let trained = try await t.train(preferred: sets[0], others: sets[1])
    let report = try await t.evaluate(preferred: sets[2], others: sets[3])
    let n = fingerprints[2].count, m = heldOut.count - n
    try #require(trained.count == fingerprints[0].count && report.pairs == n * m)
    print("Local evaluation · train \(trained.count) favorites / \(training.count - trained.count) others · held out \(n) favorites / \(m) others")
    print("Pairwise comparisons \(report.pairs) · baseline \(report.baseline) · personalized \(report.personalized)")
}

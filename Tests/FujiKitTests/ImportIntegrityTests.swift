import Foundation
import Testing
@testable import FujiKit
#if os(macOS)
@testable import fuji
#endif

@Suite("Import file and metadata integrity")
struct ImportIntegrityTests {
    private let day = "2026-10-09"

    @Test func importThroughSearchOnlyAncestor() async throws {
        let root = try TempDir.make("search-only")
        let fm = FileManager.default
        defer {
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
            try? fm.removeItem(at: root)
        }
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        try fm.createDirectory(at: documents, withIntermediateDirectories: false)
        // Model an app container whose ancestors allow traversal but not listing.
        try fm.setAttributes([.posixPermissions: 0o100], ofItemAtPath: root.path)

        let library = ImportLibrary(root: documents.appendingPathComponent("Library", isDirectory: true))
        let bytes = SyntheticJPEG.make(dateTimeOriginal: exifDate(day))
        let item = ImportItem(id: "1", name: "A.JPG", size: bytes.count, captured: CaptureTime.parsePTP(ptpDate(day)))
        let source = ScriptedSource(items: [item], bodies: ["1": bytes])
        let first = try await PhotoImporter.importItems([item], from: source, into: library)
        #expect(first.saved.map(\.file) == [item.name])
        #expect(try Data(contentsOf: library.folder(for: day).appendingPathComponent(item.name)) == bytes)
        let second = try await PhotoImporter.importItems([item], from: source, into: library)
        #expect(second.plan.already == 1)
    }

    @Test func intermediateSymlinkCannotRedirectDirectoryCreation() throws {
        let root = try TempDir.make("ancestor-link")
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let target = root.appendingPathComponent("target")
        try fm.createDirectory(at: target.appendingPathComponent("existing"), withIntermediateDirectories: true)
        let link = root.appendingPathComponent("link")
        try fm.createSymbolicLink(at: link, withDestinationURL: target)
        let existing = link.appendingPathComponent("existing")
        #expect(throws: ImportError.self) { try ImportDirectory.pin(existing) }
        #expect(throws: ImportError.self) { try ImportDirectory.pin(existing.appendingPathComponent("new"), create: true) }
        #expect(throws: CameraError.self) { _ = try DevelopBatch.Output(existing.appendingPathComponent("dev"), creating: true) }
        #expect(!fm.fileExists(atPath: target.appendingPathComponent("existing/new").path))
        #expect(!fm.fileExists(atPath: target.appendingPathComponent("existing/dev").path))
    }

    @Test("DevelopBatch output succeeds through a search-only ancestor directory")
    func developOutputThroughSearchOnlyAncestor() throws {
        let root = try TempDir.make("develop-search-only")
        let fm = FileManager.default
        defer {
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
            try? fm.removeItem(at: root)
        }
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        try fm.createDirectory(at: documents, withIntermediateDirectories: false)
        try fm.setAttributes([.posixPermissions: 0o100], ofItemAtPath: root.path)
        let devOut = documents.appendingPathComponent("Developed/Sub", isDirectory: true)
        #expect(try DevelopBatch.Output(devOut, creating: false) == nil)
        let output = try #require(try DevelopBatch.Output(devOut, creating: true))
        try output.verify()
    }

    @Test("Percent-encoded separators, combining-slash bytes, and non-local file URLs are rejected")
    func encodedAndByteLevelPathSeparatorsRejected() throws {
        let root = try TempDir.make("separators")
        defer { try? FileManager.default.removeItem(at: root) }
        let combiningSlash = "bad/\u{0301}name"
        #expect(throws: ImportError.self) { try ImportDirectory.checkName(combiningSlash) }
        #expect(throws: ImportError.self) { try ImportPath.check(combiningSlash) }
        if let encodedSlash = URL(string: "file://\(root.path)/foo%2Fbar") {
            #expect(throws: ImportError.self) { try ImportDirectory.components(encodedSlash) }
        }
        if let encodedNul = URL(string: "file://\(root.path)/foo%00bar") {
            #expect(throws: ImportError.self) { try ImportDirectory.components(encodedNul) }
        }
        if let remoteHost = URL(string: "file://example.com/tmp/photos") {
            #expect(throws: ImportError.self) { try ImportDirectory.components(remoteHost) }
        }
    }

    @Test func dryRunDoesNotAdoptFilesOrRewriteManifests() async throws {
        let root = try TempDir.make("plan")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = ImportLibrary(root: root)
        let bytes = SyntheticJPEG.make(dateTimeOriginal: exifDate(day))
        let item = ImportItem(id: "1", name: "DSCF2000.JPG", size: bytes.count, captured: CaptureTime.parsePTP(ptpDate(day)))
        let source = ScriptedSource(items: [item], bodies: ["1": bytes])
        let dir = library.folder(for: day)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try bytes.write(to: dir.appendingPathComponent(item.name))
        let plan = try await PhotoImporter.run(source: source, library: library, options: .init(since: day, dryRun: true))
        #expect(plan.plan.already == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == [item.name])
        #expect(!FileManager.default.fileExists(atPath: library.incoming.path))
    }

    @Test func exifDayChangeHonorsReimport() async throws {
        let root = try TempDir.make("again")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = ImportLibrary(root: root)
        let bytes = SyntheticJPEG.make(dateTimeOriginal: exifDate(day))
        let item = ImportItem(id: "2", name: "DSCF2000.JPG", size: bytes.count)
        let source = ScriptedSource(items: [item], bodies: ["2": bytes])
        for name in ["DSCF2000.JPG", "DSCF2000_2.JPG"] {
            let result = try await PhotoImporter.importItems([item], from: source, into: library, options: .init(reimport: true))
            #expect(result.saved.map(\.file) == [name])
            #expect(try Data(contentsOf: library.folder(for: day).appendingPathComponent(name)) == bytes)
        }
    }

    @Test("EXIF day correction cannot discard different bytes with the same name, size and timestamp")
    func collidingEXIFCopies() async throws {
        let root = try TempDir.make("exif-collision")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = ImportLibrary(root: root)
        let a = SyntheticJPEG.make(dateTimeOriginal: exifDate(day), payloadBytes: 1024, seed: 1)
        let b = SyntheticJPEG.make(dateTimeOriginal: exifDate(day), payloadBytes: 1024, seed: 2)
        #expect(a.count == b.count && a != b)
        let item = ImportItem(id: "1", name: "A.JPG", size: a.count)
        let source = ScriptedSource(items: [item], bodies: ["1": a])
        var options = ImportOptions(since: nil, thumbnails: false)
        let first = try await PhotoImporter.importItems([item], from: source, into: library, options: options)
        #expect(first.saved.map(\.file) == ["A.JPG"])
        source.bodies["1"] = b
        for strict in [false, true] {
            options.requireOriginal = strict
            let again = try await PhotoImporter.importItems([item], from: source, into: library, options: options)
            #expect(again.saved.map(\.file) == (strict ? [] : ["A_2.JPG"]))
            #expect(again.failures.isEmpty)
        }
        let dir = library.folder(for: day)
        #expect(try Data(contentsOf: dir.appendingPathComponent("A.JPG")) == a)
        #expect(try Data(contentsOf: dir.appendingPathComponent("A_2.JPG")) == b)
        #expect(try await library.manifest(for: day).files.count == 2)
    }

    @Test("A lost link during the last date probe must not look like a successful empty import")
    func lostDateProbe() async throws {
        let root = try TempDir.make("exif-disconnect")
        defer { try? FileManager.default.removeItem(at: root) }
        let item = ImportItem(id: "1", name: "A.JPG", size: 1000)
        let source = ScriptedSource(items: [item], bodies: [:])
        source.readError = .link("disconnected")
        await #expect(throws: ImportError.link("disconnected")) {
            try await PhotoImporter.run(source: source, library: ImportLibrary(root: root), options: .init(since: day))
        }
        source.readError = .unsupported("no partial reads")
        let result = try await PhotoImporter.run(source: source, library: ImportLibrary(root: root), options: .init(since: day))
        #expect(result.plan.undated == 1 && result.saved.isEmpty)
    }

    @Test func invalidDateAndOversizedOffsetCannotRedirectImports() {
        #expect(ImportDay.parse("2024-02-29") == "2024-02-29")
        #expect(ImportDay.parse("2100-02-29") == nil)
        #expect(ImportDay.parse("2024--2-1") == nil)
        #expect(CaptureTime.parsePTP("20260431T120000") == nil)
        #expect(CaptureTime.parsePTP("20260430T120000+0890") == nil)
        #expect(CaptureTime.parseEXIF(exifDate(day), offset: "+\(Int.max):00")?.utcOffset == nil)
        #expect(CaptureTime.parseEXIF(exifDate(day), offset: "-04:00")?.utcOffset == -14400)
    }

    @Test func chooseKnownCaptureOverUndatedAndRejectNegativeLimit() async throws {
        let root = try TempDir.make("limits")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = ImportLibrary(root: root)
        let jpeg = SyntheticJPEG.make(dateTimeOriginal: exifDate(day))
        let items = [ImportItem(id: "2", name: "Z.JPG"), ImportItem(id: "1", name: "A.JPG", captured: CaptureTime.parsePTP(ptpDate(day)))]
        let source = ScriptedSource(items: items, bodies: ["1": jpeg, "2": jpeg])
        await #expect(throws: ImportError.self) {
            try await PhotoImporter.importItems(items, from: source, into: library, options: .init(limit: -1))
        }
        let result = try await PhotoImporter.run(source: source, library: library, options: .init(since: nil, includeUndated: true, last: 1))
        #expect(result.saved.map(\.file) == ["A.JPG"])
    }

    @Test func dayAndManifestStayBoundToLibrary() async throws {
        let root = try TempDir.make("names")
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        let library = ImportLibrary(root: root)
        for name in ["../photo.jpg", "sub/photo.raf", "manifest.json", "", "photo\0.jpg"] {
            await #expect(throws: ImportError.self) {
                try await library.stagingURL(for: ImportItem(id: "x", name: name))
            }
        }
        let a = try await library.stagingURL(for: .init(id: "a/b", name: "same.JPG"))
        let b = try await library.stagingURL(for: .init(id: "a_b", name: "same.JPG"))
        #expect(a != b)
        let long = try await library.stagingURL(for: .init(id: String(repeating: "long-path/", count: 50), name: "a.JPG"))
        #expect(long.lastPathComponent.utf8.count < 255)
        let dir = library.folder(for: day)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let manifest = ImportManifest(day: "2026-10-10")
        try JSONEncoder().encode(manifest).write(to: library.manifestURL(for: day))
        await #expect(throws: ImportError.self) { try await library.manifest(for: day) }
        try fm.createSymbolicLink(at: library.folder(for: "2026-10-11"), withDestinationURL: dir)
        await #expect(throws: ImportError.self) { try await library.manifest(for: "2026-10-11") }
    }

    @Test func ignoreUnrelatedOrConflictingCompanionDates() async throws {
        let dir = try TempDir.make("companions")
        defer { try? FileManager.default.removeItem(at: dir) }
        let items: [ImportItem] = [
            .init(id: "1", name: "A.JPG", captured: CaptureTime.parsePTP(ptpDate(day))),
            .init(id: "2", name: "A.JPG", captured: CaptureTime.parsePTP(ptpDate("2026-10-10"))),
            .init(id: "3", name: "A.RAF"),
            .init(id: "4", name: "B.MOV", captured: CaptureTime.parsePTP(ptpDate(day))),
            .init(id: "5", name: "B.RAF"),
            .init(id: "6", name: "C.JPG", captured: CaptureTime.parsePTP(ptpDate(day))),
            .init(id: "7", name: "C.RAF"),
            .init(id: "8", name: "C.MOV")
        ]
        let plan = try await PhotoImporter.run(source: ScriptedSource(items: items, bodies: [:]),
            library: ImportLibrary(root: dir), options: .init(since: day, includeMovies: true, dryRun: true))
        #expect(plan.plan.undated == 3)
        #expect(plan.plan.inRange == 5)
    }

    @Test func staleTransfersAreNeverErased() async throws {
        let dir = try TempDir.make("stale")
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = ImportLibrary(root: dir)
        let item = ImportItem(id: "1", name: "A.RAF")
        let old = try await library.stagingURL(for: item)
        try Data([9]).write(to: old)
        #expect(throws: ImportError.self) { try PartialFile(destination: old, expected: 20, identity: ["test", "ptp:1", "original"]) }
        let next = try await library.stagingURL(for: item)
        #expect(next != old)
        #expect(try Data(contentsOf: old) == Data([9]))
        let temp = try PartialFile(destination: next, expected: 20, identity: ["test", "ptp:1", "original"])
        try FileManager.default.removeItem(at: temp.partURL)
        try Data([8]).write(to: temp.partURL)
        #expect(throws: ImportError.self) { try temp.finish() }
        temp.discard()
        #expect(try Data(contentsOf: temp.partURL) == Data([8]))
    }

    @Test func partialMustBeAnExclusiveFile() throws {
        let dir = try TempDir.make("partial")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fm = FileManager.default
        let target = dir.appendingPathComponent("item")
        let part = target.appendingPathExtension("part")
        let saved = dir.appendingPathComponent("saved")
        let original = Data(repeating: 42, count: 655)
        try original.write(to: saved)
        try fm.createSymbolicLink(at: part, withDestinationURL: saved)
        #expect(throws: ImportError.self) { try PartialFile(destination: target, expected: 512, identity: ["test", "ptp:1", "original"]) }
        try fm.removeItem(at: part)
        try fm.linkItem(at: saved, to: part)
        #expect(throws: ImportError.self) { try PartialFile(destination: target, expected: 512, identity: ["test", "ptp:1", "original"]) }
        #expect(try Data(contentsOf: saved) == original)
        try fm.removeItem(at: part)
        let first = try PartialFile(destination: target, expected: 512, identity: ["test", "ptp:1", "original"])
        defer { first.close() }
        #expect(throws: ImportError.self) { try PartialFile(destination: target, expected: 512, identity: ["test", "ptp:1", "original"]) }
    }

    #if os(macOS)
    @Test @MainActor func usbCatalogTimeout() throws {
        let ptp = ["import-usb", "--ptp"]
        #expect(ImportCLI.Args(ptp).catalogTimeout == .zero)
        #expect(ImportCLI.Args(["import-usb"]).catalogTimeout == .seconds(180))
        for seconds in [0, 45, 86400] {
            let args = ImportCLI.Args(ptp + ["--catalog", String(seconds)])
            try args.validate()
            #expect(args.catalogTimeout == .seconds(seconds))
        }
        for option in [["--timeout", "0"], ["--catalog", "-1"], ["--catalog", "86401"]] {
            #expect(throws: ImportError.self) { try ImportCLI.Args(["import-usb"] + option).validate() }
        }
    }

    @Test @MainActor func invalidCLIOptionsRejectedBeforeConnecting() throws {
        for args in [["--port", "65536"], ["--function", "-1"], ["--limit", "-1"], ["--limit", "many"],
                     ["--client-state", "-3"], ["--catalog", "-1"], ["--all", "--since", day],
                     ["--dest", "--require-original"], ["--name", "--dry-run"], ["--ssid", "--rehearse"], ["--dest"],
                     ["--thumbs-only", "--no-thumbs"], ["--dryrun"]] {
            #expect(throws: ImportError.self) { try ImportCLI.Args(["import-wifi"] + args).validate() }
        }
        try ImportCLI.Args(["import-wifi", "--port", "55740", "--last", "3", "--dry-run"]).validate()
    }
    #endif
}

extension ImportIntegrityTests {
    @Test("A resized copy satisfies the default, never a request for the original")
    func requireOriginal() async throws {
        let root = try TempDir.make("original-policy")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = ImportLibrary(root: root)
        let small = SyntheticJPEG.make(dateTimeOriginal: exifDate(day), payloadBytes: 1024)
        let full = SyntheticJPEG.make(dateTimeOriginal: exifDate(day), payloadBytes: 4096)
        let item = ImportItem(id: "1", name: "A.JPG", size: full.count, captured: CaptureTime.parsePTP(ptpDate(day)))
        let source = ScriptedSource(route: .wifi, items: [item], bodies: ["1": small])
        var options = ImportOptions(since: day, thumbnails: false)
        #expect(!options.requireOriginal)
        let resized = try await PhotoImporter.run(source: source, library: library, options: options)
        #expect(resized.saved.first?.listedSize == full.count)
        options.requireOriginal = true
        let rejected = try await PhotoImporter.run(source: source, library: library, options: options)
        #expect(rejected.saved.isEmpty && rejected.failures.count == 1)
        source.bodies["1"] = full
        let original = try await PhotoImporter.run(source: source, library: library, options: options)
        #expect(original.saved.map(\.file) == ["A_2.JPG"])
        let dir = library.folder(for: day)
        #expect(try Data(contentsOf: dir.appendingPathComponent("A.JPG")) == small)
        #expect(try Data(contentsOf: dir.appendingPathComponent("A_2.JPG")) == full)
        let again = try await PhotoImporter.run(source: source, library: ImportLibrary(root: root), options: options)
        #expect(again.plan.already == 1 && again.saved.isEmpty)
        var unknown = item
        unknown.size = nil
        let noSize = try await PhotoImporter.importItems([unknown], from: source, into: library, options: options)
        #expect(noSize.saved.isEmpty && noSize.failures.count == 1)
    }

    @Test("Missing, truncated and replaced local files don't suppress recovery or get overwritten")
    func replacedCopy() async throws {
        let fm = FileManager.default
        let root = try TempDir.make("replacement")
        defer { try? fm.removeItem(at: root) }
        let library = ImportLibrary(root: root)
        let jpeg = SyntheticJPEG.make(dateTimeOriginal: exifDate(day), payloadBytes: 1024, seed: 1)
        let item = ImportItem(id: "1", name: "A.JPG", size: jpeg.count, captured: CaptureTime.parsePTP(ptpDate(day)))
        let source = ScriptedSource(items: [item], bodies: ["1": jpeg])
        let options = ImportOptions(since: day)
        var result = try await PhotoImporter.run(source: source, library: library, options: options)
        let other = SyntheticJPEG.make(dateTimeOriginal: exifDate(day), payloadBytes: 1024, seed: 2)
        #expect(other.count == jpeg.count && other != jpeg)
        for replacement: Data? in [other, Data(jpeg.prefix(54)), nil] {
            let saved = try #require(result.saved.first)
            let url = library.folder(for: day).appendingPathComponent(saved.file)
            if let replacement { try replacement.write(to: url) } else { try fm.removeItem(at: url) }
            result = try await PhotoImporter.run(source: source, library: library, options: options)
            #expect(result.saved.count == 1 && result.plan.already == 0)
            if let replacement { #expect(try Data(contentsOf: url) == replacement) }
        }
    }

    @Test("Strict imports recheck the embedded time when the listing rounded the capture second")
    func roundedListingTime() async throws {
        let root = try TempDir.make("rounded-time")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = ImportLibrary(root: root)
        let jpeg = SyntheticJPEG.make(dateTimeOriginal: exifDate(day, "12:00:31"))
        let item = ImportItem(id: "1", name: "A.JPG", size: jpeg.count, captured: CaptureTime.parsePTP(ptpDate(day)))
        let source = ScriptedSource(items: [item], bodies: ["1": jpeg])
        var options = ImportOptions(since: day, thumbnails: false)
        options.requireOriginal = true
        let first = try await PhotoImporter.run(source: source, library: library, options: options)
        let second = try await PhotoImporter.run(source: source, library: library, options: options)
        #expect(first.saved.count == 1 && second.saved.isEmpty && second.failures.isEmpty)
        #expect(try await library.manifest(for: day).files.count == 1)
    }

    @Test("Preserve adopted copies and older digest-free records when an original is requested")
    func adoptedCopy() async throws {
        let root = try TempDir.make("adopted-original")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = ImportLibrary(root: root)
        let dir = library.folder(for: day)
        let jpeg = SyntheticJPEG.make(dateTimeOriginal: exifDate(day), payloadBytes: 1024, seed: 1)
        let other = SyntheticJPEG.make(dateTimeOriginal: exifDate(day), payloadBytes: 1024, seed: 2)
        let item = ImportItem(id: "1", name: "A.JPG", size: jpeg.count, captured: CaptureTime.parsePTP(ptpDate(day)))
        let source = ScriptedSource(items: [item], bodies: ["1": jpeg])
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try other.write(to: dir.appendingPathComponent("A.JPG"))
        var options = ImportOptions(since: day, thumbnails: false)
        let adopted = try await PhotoImporter.run(source: source, library: library, options: options)
        #expect(adopted.plan.already == 1 && adopted.saved.isEmpty)
        let records = try await library.manifest(for: day)
        #expect(records.files.count == 1 && records.files[0].contentSHA256 == nil)
        options.requireOriginal = true
        let full = try await PhotoImporter.run(source: source, library: library, options: options)
        #expect(full.saved.map(\.file) == ["A_2.JPG"])
        #expect(full.saved.first?.contentSHA256?.count == 64)
        #expect(try Data(contentsOf: dir.appendingPathComponent("A.JPG")) == other)
        #expect(try Data(contentsOf: dir.appendingPathComponent("A_2.JPG")) == jpeg)
    }

    @Test("An ambiguous legacy transfer remains untouched and visible to the caller")
    func retainLegacyPartial() async throws {
        let root = try TempDir.make("legacy")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = ImportLibrary(root: root)
        let jpeg = SyntheticJPEG.make(dateTimeOriginal: exifDate(day), payloadBytes: 4096)
        let item = ImportItem(id: "ptp:34", name: "A.JPG", size: jpeg.count, captured: CaptureTime.parsePTP(ptpDate(day)))
        let source = ScriptedSource(route: .usb, items: [item], bodies: [item.id: jpeg])
        let legacy = library.incoming.appendingPathComponent("ptp_34-\(jpeg.count)-A.JPG.part")
        let old = Data(repeating: 0xAA, count: 700)
        try FileManager.default.createDirectory(at: library.incoming, withIntermediateDirectories: true)
        try old.write(to: legacy)
        let box = EventBox()
        let result = try await PhotoImporter.run(source: source, library: library, options: .init(since: day), events: box.add)
        #expect(result.saved.count == 1)
        #expect(try Data(contentsOf: legacy) == old)
        #expect(try Data(contentsOf: library.folder(for: day).appendingPathComponent("A.JPG")) == jpeg)
        #expect(box.events.contains { if case .note(let text) = $0 { text.contains("older partial") } else { false } })
        let normal = try await library.stagingURL(for: item)
        let strict = try await library.stagingURL(for: item, route: .usb, requireOriginal: true)
        let wireless = try await library.stagingURL(for: item, route: .wifi, requireOriginal: false)
        #expect(Set([normal, strict, wireless]).count == 3)
    }

    #if os(macOS)
    @Test @MainActor func requireOriginalCLI() throws {
        let args = ImportCLI.Args(["import-usb", "--require-original"])
        try args.validate()
        #expect(try ImportCLI.options(args).requireOriginal)
        #expect(throws: ImportError.self) {
            try ImportCLI.Args(["import-wifi", "--require-original", "--thumbs-only"]).validate()
        }
    }
    #endif
}

extension ImportIntegrityTests {
    @Test func staleDescriptorCannotTruncatePublishedPhoto() throws {
        let root = try TempDir.make("locked")
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appendingPathComponent("photo.jpg")
        let a = try PartialFile(destination: target, expected: 755, identity: ["test", "ptp:1", "original"])
        let original = Data(repeating: 0xab, count: 755)
        try a.append(original)
        let b = try FileHandle(forUpdating: a.partURL)
        defer { try? b.close() }
        try a.finish()
        let directory = try ImportDirectory.pin(root)
        #expect(throws: ImportError.self) {
            try PartialFile.lockPartial(b.fileDescriptor, parent: directory, name: a.partURL.lastPathComponent, target: target.lastPathComponent)
        }
        #expect(try Data(contentsOf: target) == original)
    }

    @Test func transferOwnerIncludesSourceHandleAndSize() throws {
        let root = try TempDir.make("owner")
        defer { try? FileManager.default.removeItem(at: root) }
        let identity = ["camera", "ptp:1", "original"]
        let original = Data(repeating: 0xaa, count: 700)
        for (i, pair) in [(identity, 2048), (["other", "ptp:1", "original"], 1024),
                          (["camera", "ptp:2", "original"], 1024)].enumerated() {
            let target = root.appendingPathComponent("photo-\(i)")
            let a = try PartialFile(destination: target, expected: 1024, identity: identity)
            try a.append(original)
            a.close()
            let b = try PartialFile(destination: target, expected: pair.1, identity: pair.0)
            #expect(b.resumedAt == 0)
            #expect(a.partURL != b.partURL)
            b.discard()
            #expect(try Data(contentsOf: a.partURL) == original)
        }
    }

    @Test func substitutedDayCannotRedirectPublication() async throws {
        let root = try TempDir.make("day")
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let library = ImportLibrary(root: root.appendingPathComponent("library"))
        let item = ImportItem(id: "file", name: "A.RAF", size: 4)
        let staged = try await library.stagingURL(for: item)
        let bytes = Data([1, 2, 3, 4])
        try bytes.write(to: staged)
        let folder = library.folder(for: day)
        let outside = root.appendingPathComponent("external")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let provider = try SourceDownload(destination: folder.appendingPathComponent("copy"))
        try bytes.write(to: provider.file)
        try fm.moveItem(at: folder, to: root.appendingPathComponent("old"))
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: folder, withDestinationURL: outside)
        #expect(throws: ImportError.self) { try provider.publish() }
        await #expect(throws: ImportError.self) {
            try await library.commit(staged: staged, item: item, fileName: item.name, day: day,
                                     captured: nil, route: .folder, camera: nil)
        }
        #expect(try fm.contentsOfDirectory(atPath: outside.path).isEmpty)
        #expect(try Data(contentsOf: staged) == bytes)
    }
}

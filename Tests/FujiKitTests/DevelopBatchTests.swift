// Adapted from kostanye/fujikit through d16c8a0 (MIT).
// Batch development (`fuji develop`) against the fake RAW-conversion camera: one connection, one upload per RAF, resumable
// output, and stopping cleanly when the camera wedges or the task is cancelled.
import Foundation
import Synchronization
import Testing
@testable import FujiKit
#if os(macOS)
@testable import fuji
#endif

/// Passes everything to the fake, after letting a test act on a command first (throw a timeout, cancel a task).
private final class HookedTransport: PTPTransport {
    let fake: FakeRawConvCamera
    let hook: @Sendable (UInt16, [UInt32]) throws -> Void

    init(_ fake: FakeRawConvCamera, hook: @escaping @Sendable (UInt16, [UInt32]) throws -> Void) {
        self.fake = fake
        self.hook = hook
    }

    func open(timeout: Duration) async throws { try await fake.open(timeout: timeout) }
    func close() async { await fake.close() }
    func transact(_ op: UInt16, params: [UInt32], dataOut: Data?, timeout: Duration?) async throws -> PTPResult {
        try hook(op, params)
        return try await fake.transact(op, params: params, dataOut: dataOut, timeout: timeout)
    }
}

private final class Bench: Sendable {
    let dir: URL
    let out: URL

    init() throws {
        dir = try TempDir.make("develop")
        out = dir.appendingPathComponent("out")
    }

    deinit { try? FileManager.default.removeItem(at: dir) }

    @discardableResult
    func raf(_ path: String, model: String = "X100VI", size: Int = 4096) throws -> URL {
        let url = dir.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FakeRawConvCamera.tinyRAF(model: model, size: size).write(to: url)
        return url
    }

    func batch(_ inputs: [URL], looks: [DevelopBatch.Look] = Bench.twoLooks,
               options: DevelopBatch.Options = .init()) throws -> DevelopBatch {
        try DevelopBatch(inputs: inputs, looks: looks, out: out, options: options)
    }

    static let twoLooks = [
        DevelopBatch.Look(name: "classic", label: "Classic", settings: RenderSettings(filmSim: .classicChrome)),
        DevelopBatch.Look(name: "acros", label: "Acros", settings: RenderSettings(filmSim: .acros)),
    ]

    func files() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: out.path).sorted()
    }
}

private let timing = FujiRawConverter.Timing(pollInterval: .milliseconds(1), renderTimeout: .seconds(45))

// Exercise the ordinary file names via a custom test-only transport. Direct use of
// FakeRawConvCamera requires rehearsal mode and cannot ever prime a real resume.
private func run(_ batch: DevelopBatch, _ transport: any PTPTransport) async throws -> (DevelopBatch.Summary, [DevelopBatch.Progress]) {
    let seen = Mutex<[DevelopBatch.Progress]>([])
    let testCamera: any PTPTransport
    if let fake = transport as? FakeRawConvCamera { testCamera = HookedTransport(fake) { _, _ in } }
    else { testCamera = transport }
    let summary = try await batch.run(with: testCamera, allowCamera: true, timing: timing, events: { e in
        if case .finished(let p) = e { seen.withLock { $0.append(p) } }
    })
    return (summary, seen.withLock { $0 })
}

@Suite("Batch development")
struct DevelopBatchTests {
    @Test("Folders and files: RAFs only, hidden files skipped, same file once; same names get -2")
    func inputs() throws {
        let b = try Bench()
        try b.raf("a/DSCF0001.RAF")
        try b.raf("a/DSCF0002.raf")
        try Data("x".utf8).write(to: b.dir.appendingPathComponent("a/._DSCF0001.RAF"))
        try Data("x".utf8).write(to: b.dir.appendingPathComponent("a/DSCF0001.JPG"))
        let other = try b.raf("b/DSCF0001.RAF")
        let looks = [
            DevelopBatch.Look(name: "classic", label: "Classic", settings: .unchanged),
            DevelopBatch.Look(name: "classic", label: "Classic v2", settings: RenderSettings(color: 2)),
        ]
        let batch = try b.batch([b.dir.appendingPathComponent("a"), other, b.dir.appendingPathComponent("a/DSCF0002.raf")],
                                looks: looks)
        #expect(batch.sources.map(\.name) == ["DSCF0001", "DSCF0002", "DSCF0001-2"])
        #expect(batch.looks.map(\.name) == ["classic", "classic-2"])
        let escaping = try b.batch([other], looks: [DevelopBatch.Look(name: "../Up", label: "Up", settings: .unchanged)])
        #expect(escaping.jobs.map(\.file) == ["DSCF0001__up.jpg"])
        #expect(Set(batch.jobs.map(\.file)).count == 6)
        #expect(batch.jobs.first?.file == "DSCF0001__classic.jpg")
    }

    @Test("Defaults: full size (D183 = 1) with the full D185 map; the preview is opt-in")
    func defaults() {
        let o = DevelopBatch.Options()
        #expect(o.start == .one)
        #expect(o.layout == .full)
        #expect(!o.rehearsal)
    }

    @Test("A recipe the camera can't take stops the batch before anything is sent")
    func badRecipe() throws {
        let b = try Bench()
        let raf = try b.raf("DSCF0001.RAF")
        let bad = DevelopBatch.Look(name: "bad", label: "Bad", settings: RenderSettings(color: 9))
        #expect(throws: RawConvError.self) { try b.batch([raf], looks: [bad]) }
    }

    @Test("3 RAFs × 2 recipes: one connection, each RAF uploaded once, six full-size JPEGs named <photo>__<recipe>.jpg")
    func batchRun() async throws {
        let b = try Bench()
        let rafs = try ["DSCF0001", "DSCF0002", "DSCF0003"].map { try b.raf("\($0).RAF") }
        let before = try rafs.map { try Data(contentsOf: $0) }
        let fake = FakeRawConvCamera()
        let (summary, progress) = try await run(try b.batch(rafs), fake)

        #expect(summary == DevelopBatch.Summary(rendered: 6))
        #expect(summary.succeeded)
        let ops = await fake.ops
        #expect(ops.filter { $0 == PTP.Op.getDeviceInfo }.count == 1)
        #expect(ops.filter { $0 == FujiRawConverter.Op.sendObject2 }.count == 3)
        #expect(await fake.startValues == Array(repeating: 1, count: 6))
        #expect(await fake.deletedHandles.count == 6)
        #expect(await fake.closed)
        #expect(try b.files() == [
            "DSCF0001__acros.jpg", "DSCF0001__classic.jpg", "DSCF0002__acros.jpg", "DSCF0002__classic.jpg",
            "DSCF0003__acros.jpg", "DSCF0003__classic.jpg", "develop.json",
        ])
        #expect(progress.map(\.index) == Array(1...6))
        #expect(progress.map(\.remaining) == [5, 4, 3, 2, 1, 0])
        #expect(progress.allSatisfy { $0.total == 6 && $0.ms != nil })
        #expect(progress.map(\.job.look.name) == ["classic", "acros", "classic", "acros", "classic", "acros"])
        #expect(progress.last?.estimatedSecondsLeft == 0)
        // The sources are only read; only D185 and D183 are ever set, so the custom slots stay untouched.
        #expect(try rafs.map { try Data(contentsOf: $0) } == before)
        let sets = await fake.commands.filter { $0.op == PTP.Op.setDevicePropValue }.compactMap(\.params.first)
        #expect(Set(sets) == [UInt32(FujiRawConverter.Prop.profile), UInt32(FujiRawConverter.Prop.startConversion)])
        let reads = await fake.commands.filter { $0.op == PTP.Op.getDevicePropValue }.compactMap(\.params.first)
        #expect(!reads.contains(UInt32(FujiProp.slot)))
    }

    @Test("--preview: D183 = 0")
    func preview() async throws {
        let b = try Bench()
        let fake = FakeRawConvCamera()
        _ = try await run(try b.batch([try b.raf("DSCF0001.RAF")], options: .init(start: .zero)), fake)
        #expect(await fake.startValues == [0, 0])
    }

    @Test("Another camera's RAF and a broken file are skipped with the reason, before any upload; the rest are developed")
    func skips() async throws {
        let b = try Bench()
        let gfx = try b.raf("DSCF0001.RAF", model: "GFX100S")
        let broken = b.dir.appendingPathComponent("DSCF0002.RAF")
        try Data("not a raf".utf8).write(to: broken)
        let good = try b.raf("DSCF0003.RAF")
        let fake = FakeRawConvCamera()
        let (summary, progress) = try await run(try b.batch([gfx, broken, good]), fake)

        #expect(summary.rendered == 2)
        #expect(summary.skipped == 4)
        #expect(summary.failed == 0)
        #expect(await fake.ops.filter { $0 == FujiRawConverter.Op.sendObject2 }.count == 1)
        let reasons = progress.compactMap { p -> String? in if case .skipped(let why) = p.outcome { why } else { nil } }
        #expect(reasons.count == 4)
        #expect(reasons.first?.contains("GFX100S") == true)
        #expect(reasons.last?.contains("not a Fujifilm RAF") == true)
    }

    @Test("A second run skips what is done and uploads nothing")
    func resume() async throws {
        let b = try Bench()
        let rafs = try [b.raf("DSCF0001.RAF"), b.raf("DSCF0002.RAF")]
        _ = try await run(try b.batch(rafs), FakeRawConvCamera())
        let again = FakeRawConvCamera()
        let (summary, _) = try await run(try b.batch(rafs), again)
        #expect(summary == DevelopBatch.Summary(alreadyDone: 4))
        #expect(await again.ops.filter { $0 == FujiRawConverter.Op.sendObject2 }.isEmpty)
    }

    @Test("A file the batch didn't make is left alone and counted as an error")
    func foreignFile() async throws {
        let b = try Bench()
        let raf = try b.raf("DSCF0001.RAF")
        try FileManager.default.createDirectory(at: b.out, withIntermediateDirectories: true)
        let mine = b.out.appendingPathComponent("DSCF0001__classic.jpg")
        try Data("my edit".utf8).write(to: mine)

        let (summary, _) = try await run(try b.batch([raf]), FakeRawConvCamera())
        #expect(summary.rendered == 1)
        #expect(summary.failed == 1)
        #expect(!summary.succeeded)
        #expect(try Data(contentsOf: mine) == Data("my edit".utf8))

    }

    @Test("A changed recipe under the same name isn't taken for done")
    func changedRecipe() async throws {
        let b = try Bench()
        let raf = try b.raf("DSCF0001.RAF")
        let v1 = [DevelopBatch.Look(name: "mine", label: "Mine", settings: RenderSettings(color: 1))]
        let v2 = [DevelopBatch.Look(name: "mine", label: "Mine", settings: RenderSettings(color: 2))]
        _ = try await run(try b.batch([raf], looks: v1), FakeRawConvCamera())
        let batch = try b.batch([raf], looks: v2)
        let job = try #require(batch.jobs.first)
        guard case .conflict(let why) = batch.state(of: job) else { Issue.record("expected a conflict"); return }
        #expect(why.contains("another version of recipe \"Mine\""))
        let original = try b.batch([raf], looks: v1)
        #expect(original.state(of: try #require(original.jobs.first)) == .done)
    }

    @Test("A cut-short write never looks done: no record, a missing file, or a size that doesn't match")
    func interrupted() async throws {
        let b = try Bench()
        let raf = try b.raf("DSCF0001.RAF")
        let batch = try b.batch([raf], looks: [Bench.twoLooks[0]])
        _ = try await run(batch, FakeRawConvCamera())
        let job = try #require(batch.jobs.first)
        let file = b.out.appendingPathComponent(job.file)
        let full = try Data(contentsOf: file)
        #expect(batch.state(of: job) == .done)

        try full.prefix(5).write(to: file)                          // truncated
        guard case .conflict = batch.state(of: job) else { Issue.record("a short file passed as done"); return }

        try FileManager.default.removeItem(at: file)                // recorded, then cut off before the rename
        try full.write(to: b.out.appendingPathComponent(".\(job.file).partial"))
        #expect(batch.state(of: job) == .todo)

        try full.write(to: file)                                     // there, but no record of it
        try FileManager.default.removeItem(at: b.out.appendingPathComponent(DevelopBatch.manifestName))
        guard case .conflict = batch.state(of: job) else { Issue.record("an unrecorded file passed as done"); return }
    }

    @Test("Done means the checksum matches develop.json: a same-size file with other bytes is in the way")
    func checksum() async throws {
        let b = try Bench()
        let batch = try b.batch([try b.raf("DSCF0001.RAF")], looks: [Bench.twoLooks[0]])
        _ = try await run(batch, FakeRawConvCamera())
        let job = try #require(batch.jobs.first)
        let file = b.out.appendingPathComponent(job.file)
        var bytes = try Data(contentsOf: file)
        bytes[bytes.count / 2] ^= 0xFF
        try bytes.write(to: file)
        guard case .conflict(let why) = batch.state(of: job) else { Issue.record("a same-size file passed as done"); return }
        #expect(why.contains("checksum"))
    }

    @Test("Receipt first, exclusive publication last. A crash leaves either pending or a checked JPEG",
          arguments: [DevelopBatch.StoreStep.recorded, .published])
    func cutOff(_ step: DevelopBatch.StoreStep) throws {
        struct Crash: Error {}
        let b = try Bench()
        let batch = try b.batch([b.raf("one.RAF")])
        let job = try #require(batch.jobs.first)
        let folder = try #require(try DevelopBatch.Output(b.out, creating: true))
        var ledger = DevelopBatch.Manifest()
        #expect(throws: Crash.self) {
            try batch.store(FakeRawConvCamera.Config().renderBytes, for: job, in: folder, manifest: &ledger) {
                if $0 == step { throw Crash() }
            }
        }
        #expect(batch.state(of: job) == (step == .published ? .done : .todo))
    }

    @Test("Downloads are durably published and recorded before DeleteObject")
    func persistFirst() async throws {
        let b = try Bench()
        let batch = try b.batch([b.raf("one.RAF")], looks: [Bench.twoLooks[0]])
        let job = try #require(batch.jobs.first)
        let fake = FakeRawConvCamera()
        let hook = HookedTransport(fake) { op, _ in
            if op == FujiRawConverter.Op.deleteObject { #expect(batch.state(of: job) == .done) }
        }
        _ = try await run(batch, hook)
        #expect(await fake.deletedHandles.count == 1)
        let manifest = try String(contentsOf: b.out.appendingPathComponent("develop.json"), encoding: .utf8)
        #expect(!manifest.contains(b.dir.path))
    }

    @Test("No file publication or object cleanup for undecodable JPEG, incomplete or non-JPEG data")
    func invalidRender() async throws {
        for bytes in [FakeRawConvCamera.tinyJPEG(width: 20, height: 20), Data([0xff, 0xd8, 0xff]),
                      Data([0x49, 0x49, 0x2A, 0])] {
            let b = try Bench()
            let fake = FakeRawConvCamera()
            await fake.configure { $0.renderBytes = bytes }
            let (summary, _) = try await run(try b.batch([b.raf("one.RAF")]), fake)
            #expect(!summary.succeeded)
            #expect(await fake.deletedHandles.isEmpty)
            #expect(try b.files().isEmpty)
        }
    }

    @Test("A destination appearing after planning is preserved and prevents camera cleanup")
    func outputRace() async throws {
        let b = try Bench()
        let batch = try b.batch([b.raf("one.RAF")])
        let file = b.out.appendingPathComponent(batch.jobs[0].file)
        let fake = FakeRawConvCamera()
        let hook = HookedTransport(fake) { op, _ in
            if op == FujiRawConverter.Op.getObject { try Data("mine".utf8).write(to: file) }
        }
        let (summary, _) = try await run(batch, hook)
        #expect(summary.stopped != nil)
        #expect(await fake.deletedHandles.isEmpty)
        #expect(try Data(contentsOf: file) == Data("mine".utf8))
    }

    @Test("The same file name and size with different RAF content cannot resume")
    func changedSource() async throws {
        let b = try Bench()
        let raf = try b.raf("one.RAF")
        let batch = try b.batch([raf])
        _ = try await run(batch, FakeRawConvCamera())
        var bytes = try Data(contentsOf: raf)
        bytes[bytes.count - 1] ^= 1
        try bytes.write(to: raf)
        guard case .conflict = batch.state(of: batch.jobs[0]) else { Issue.record("Stale batch resumed"); return }
        let (resumed, _) = try await run(batch, FakeRawConvCamera())
        #expect(resumed.alreadyDone == 0)
        let newer = try b.batch([raf])
        guard case .conflict = newer.state(of: newer.jobs[0]) else { Issue.record("Expected conflict"); return }
    }

    @Test("Unknown mode or model stops before an upload")
    func unknownMode() async throws {
        for model in ["", "X100VI"] {
            let b = try Bench()
            let fake = FakeRawConvCamera()
            await fake.configure {
                $0.model = model
                if !model.isEmpty { $0.refuseOps = [PTP.Op.getDevicePropValue] }
            }
            await #expect(throws: (any Error).self) { try await run(try b.batch([b.raf("one.RAF")]), fake) }
            #expect(await fake.uploadedRAF == nil)
            #expect(await fake.closed)
        }
    }

    @Test("A symlink cannot redirect a job or an existing manifest")
    func links() async throws {
        for name in ["one__classic.jpg", "develop.json"] {
            let b = try Bench()
            let raf = try b.raf("one.RAF")
            let batch = try b.batch([raf], looks: [Bench.twoLooks[0]])
            try FileManager.default.createDirectory(at: b.out, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: b.out.appendingPathComponent(name), withDestinationURL: raf)
            let fake = FakeRawConvCamera()
            if name == "develop.json" {
                await #expect(throws: (any Error).self) { try await run(batch, fake) }
                #expect(await !fake.opened)
            } else {
                let (result, _) = try await run(batch, fake)
                #expect(result.failed == 1)
            }
            #expect(await fake.uploadedRAF == nil)
            #expect(try Data(contentsOf: raf) == FakeRawConvCamera.tinyRAF())
        }
    }

    @Test("One render the camera refuses fails that job only; the batch goes on and leaves no .partial behind")
    func oneRenderFails() async throws {
        let b = try Bench()
        let rafs = try [b.raf("DSCF0001.RAF"), b.raf("DSCF0002.RAF")]
        let profileWrites = Mutex(0)
        var cfg = FakeRawConvCamera.Config()
        cfg.rejectProfile = { _ in profileWrites.withLock { $0 += 1; return $0 == 1 } }
        let (summary, progress) = try await run(try b.batch(rafs), FakeRawConvCamera(config: cfg))
        #expect(summary == DevelopBatch.Summary(rendered: 3, failed: 1))
        guard case .failed(let why) = progress.first?.outcome else { Issue.record("the first job should fail"); return }
        #expect(why.contains("InvalidDevicePropValue"))
        #expect(try b.files() == ["DSCF0001__acros.jpg", "DSCF0002__acros.jpg", "DSCF0002__classic.jpg", "develop.json"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: b.out.path).allSatisfy { !$0.hasSuffix(".partial") })
    }

    @Test("A recipe that can't be fingerprinted is refused up front, never matched against any record")
    func unfingerprintable() throws {
        let b = try Bench()
        let look = DevelopBatch.Look(name: "odd", label: "Odd", settings: RenderSettings(exposure: .nan))
        #expect(throws: RawConvError.self) { try b.batch([try b.raf("DSCF0001.RAF")], looks: [look]) }
    }

    @Test("The camera stops answering: the batch stops with the power-cycle hint, keeps what is done, and a rerun goes on")
    func wedge() async throws {
        let b = try Bench()
        let rafs = try [b.raf("DSCF0001.RAF"), b.raf("DSCF0002.RAF")]
        let fake = FakeRawConvCamera()
        let downloads = Mutex(0)
        let wedging = HookedTransport(fake) { op, _ in
            guard op == FujiRawConverter.Op.getObject else { return }
            if downloads.withLock({ $0 += 1; return $0 }) == 2 { throw CameraError.timeout("PTP 0x1009") }
        }
        let (summary, _) = try await run(try b.batch(rafs), wedging)
        #expect(summary.rendered == 1)
        #expect(summary.notReached == 3)
        guard case .halted(let why) = summary.stopped else { Issue.record("expected a halt"); return }
        #expect(why.contains("switch it OFF"))
        #expect(await fake.closed)
        #expect(try b.files() == ["DSCF0001__classic.jpg", "develop.json"])

        let (again, _) = try await run(try b.batch(rafs), FakeRawConvCamera())
        #expect(again == DevelopBatch.Summary(rendered: 3, alreadyDone: 1))
    }

    @Test("Cancelling mid-render finishes that render (object fetched and deleted) and stops before the next")
    func cancel() async throws {
        let b = try Bench()
        let batch = try b.batch([try b.raf("DSCF0001.RAF"), try b.raf("DSCF0002.RAF")])
        let fake = FakeRawConvCamera()
        let runner = Mutex<Task<DevelopBatch.Summary, any Error>?>(nil)
        let cancelling = HookedTransport(fake) { op, params in
            if op == PTP.Op.setDevicePropValue, params.first == UInt32(FujiRawConverter.Prop.startConversion) {
                runner.withLock { $0?.cancel() }
            }
        }
        let (gate, open) = AsyncStream<Void>.makeStream()
        let task = Task {
            for await _ in gate { break }
            return try await batch.run(with: cancelling, allowCamera: true, timing: timing)
        }
        runner.withLock { $0 = task }
        open.yield()
        open.finish()

        let summary = try await task.value
        #expect(summary.stopped == .cancelled)
        #expect(summary.rendered == 1)
        #expect(summary.notReached == 3)
        #expect(await fake.startValues.count == 1)
        #expect(await fake.deletedHandles.count == 1)
        #expect(await fake.closed)
        #expect(try b.files() == ["DSCF0001__classic.jpg", "develop.json"])
    }

    @Test("Rehearsal files are labelled and kept apart from real ones")
    func rehearsal() throws {
        let b = try Bench()
        let batch = try b.batch([try b.raf("DSCF0001.RAF")], options: .init(rehearsal: true))
        #expect(batch.jobs.map(\.file) == ["DSCF0001__classic.REHEARSAL.jpg", "DSCF0001__acros.REHEARSAL.jpg"])
    }

    @Test("The fake can drop uploaded RAFs from its log, so a long rehearsal doesn't grow in memory")
    func fakeDropsUploads() async throws {
        let b = try Bench()
        var cfg = FakeRawConvCamera.Config()
        cfg.recordsUploads = false
        let fake = FakeRawConvCamera(config: cfg)
        _ = try await run(try b.batch([try b.raf("DSCF0001.RAF", size: 100_000)]), fake)
        let uploads = await fake.commands.filter { $0.op == FujiRawConverter.Op.sendObject2 }
        #expect(uploads.count == 1)
        #expect(uploads.allSatisfy { $0.dataOut == nil })
    }

    @Test("A failed post-trigger poll stops the batch, even when no render has appeared yet")
    func latePoll() async throws {
        let b = try Bench()
        let batch = try b.batch([b.raf("one.RAF")])
        let fake = FakeRawConvCamera()
        let polls = Mutex(0)
        let hook = HookedTransport(fake) { op, _ in
            if op == FujiRawConverter.Op.getObjectHandles,
               polls.withLock({ $0 += 1; return $0 == 2 }) {
                throw RawConvError.refused("to list objects (GetObjectHandles)", code: PTP.Response.generalError, hint: "")
            }
        }
        let (summary, _) = try await run(batch, hook)
        #expect(summary.stopped != nil)
        #expect(await fake.startValues.count == 1)
        #expect(await fake.deletedHandles.isEmpty)
        #expect(try b.files().isEmpty)
    }

    @Test("Unconfirmed cleanup preserves the JPEG and stops before the next render")
    func cleanupUnconfirmed() async throws {
        let b = try Bench()
        let fake = FakeRawConvCamera()
        await fake.configure { $0.refuseOps = [FujiRawConverter.Op.deleteObject] }
        let (summary, _) = try await run(try b.batch([b.raf("one.RAF")]), fake)
        guard case .halted(let why) = summary.stopped else { Issue.record("expected a halt"); return }
        #expect(why.contains("cleanup"))
        #expect(summary.rendered == 1)
        #expect(summary.notReached == 1)
        #expect(await fake.startValues.count == 1)
        #expect(try b.files() == ["develop.json", "one__classic.jpg"])
    }

    @Test("Rehearsal requires the fake and cannot satisfy ordinary jobs, which need explicit consent")
    func separation() async throws {
        let b = try Bench()
        let raf = try b.raf("one.RAF")
        let real = try b.batch([raf])
        let rehearsal = try b.batch([raf], options: .init(rehearsal: true))
        let fake = FakeRawConvCamera()
        let other = HookedTransport(fake) { _, _ in }
        await #expect(throws: CameraError.self) { try await real.run(with: fake, allowCamera: true) }
        await #expect(throws: CameraError.self) { try await real.run(with: other) }
        await #expect(throws: CameraError.self) { try await rehearsal.run(with: other) }
        #expect(await !fake.opened)
        let result = try await rehearsal.run(with: fake, timing: timing)
        #expect(result.rendered == 2)
        #expect(try real.plan().allSatisfy { $0.state == .todo })
    }

    #if os(macOS)
    @MainActor @Test("The CLI plans offline by default, rehearses without user data and refuses conflicting modes")
    func offlineCLI() async throws {
        let b = try Bench()
        let raf = try b.raf("Test.RAF")
        let recipe = b.dir.appendingPathComponent("recipe.json")
        try RecipeExchange.encode(.recipe(Recipe(name: "One", filmSim: .classicChrome))).write(to: recipe)
        let args = ["develop", raf.path, "--recipe", recipe.path, "--recipe", recipe.path, "--out", b.out.path, "--json"]
        let status = try await DevelopCLI.run(args)
        #expect(status == 0)
        #expect(!FileManager.default.fileExists(atPath: b.out.path))
        for bad in [["--camera", "--dry-run"], ["--rehearse", "--camera"], ["--overwrite"], ["--out", b.dir.path]] {
            do { _ = try await DevelopCLI.run(args + bad); Issue.record("accepted conflicting arguments") }
            catch is CameraError {}
        }
        let rehearse = ["develop", "--rehearse", "--out", b.out.path, "--json"]
        for _ in 1...2 {
            let result = try await DevelopCLI.run(rehearse)
            #expect(result == 0)
        }
        #expect(try b.files() == ["Sample__acros.REHEARSAL.jpg", "Sample__classic.REHEARSAL.jpg", "develop.json"])
    }
    #endif
}

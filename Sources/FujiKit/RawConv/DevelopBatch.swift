// Batch development: every RAF in a list (or a folder) through every recipe, rendered by the camera itself, one full-size
// JPEG per pair, `<photo>__<recipe>.jpg`. One connection for the whole batch, each RAF uploaded once for all recipes.
// Only the RAW-conversion profile (D185) changes; C1–C7 are never read or written. The source RAFs are only read.
//
// Adapted from kostanye/fujikit through d16c8a0 (MIT). The current converter requires saving and
// verifying each JPEG before cleanup. Output and resume checks are in DevelopStore.swift.
import Synchronization
import CryptoKit
import Foundation

public struct DevelopBatch: Sendable {
    /// One recipe to develop with.
    public struct Look: Sendable, Equatable {
        /// File-safe and unique within the batch: "classic-chrome", "classic-chrome-2".
        public var name: String
        /// As the recipe file names it.
        public var label: String
        public var settings: RenderSettings

        public init(name: String, label: String, settings: RenderSettings) {
            self.name = name
            self.label = label
            self.settings = settings
        }

        /// A look from a recipe; the name is the recipe's name, slugged (`makeUnique` settles duplicates).
        public init(recipe: Recipe) {
            self.init(name: RenderVariant.slug(recipe.name), label: recipe.name, settings: RenderSettings(recipe: recipe))
        }
    }

    /// One RAF.
    public struct Source: Sendable, Equatable {
        public var url: URL
        /// File stem used in output names, unique within the batch: "DSCF0001", "DSCF0001-2".
        public var name: String
        public var bytes: Int
        public var sha256: String?
        /// The camera model in the RAF header; nil when the file isn't a usable RAF.
        public var model: String?
        /// Why this RAF can't be developed (not a RAF, unreadable, another camera's). Nil = usable.
        public var problem: String?
    }

    public struct Options: Sendable, Equatable {
        /// D183: `.one` = full conversion at the profile's image size (the default), `.zero` = the camera's quick preview.
        public var start: FujiRawConverter.StartValue
        public var layout: D185Layout
        /// Against a fake camera: files are named `….REHEARSAL.jpg` and are never Fuji renders.
        public var rehearsal: Bool

        public init(start: FujiRawConverter.StartValue = .one, layout: D185Layout = .full, rehearsal: Bool = false) {
            self.start = start
            self.layout = layout
            self.rehearsal = rehearsal
        }
    }

    /// One output file.
    public struct Job: Sendable, Equatable {
        public var source: Source
        public var look: Look
        public let file: String
    }

    /// What a job's file looks like before the run.
    public enum FileState: Sendable, Equatable {
        case todo
        case done
        /// There is a file by that name that this RAF and recipe didn't make (or can't be shown to have made).
        case conflict(String)
    }

    public enum Outcome: Sendable, Equatable {
        case rendered(bytes: Int, width: Int?, height: Int?)
        case alreadyDone
        /// The RAF can't be developed (not a RAF, another camera's).
        case skipped(String)
        case failed(String)
    }

    /// Progress, as it happens.
    public enum Event: Sendable {
        case connected(FujiRawConverter.CameraInfo)
        case uploading(Source)
        case uploaded(Source, ms: Double)
        case finished(Progress)
    }

    public struct Progress: Sendable {
        /// 1-based, over every job in the batch.
        public var index: Int
        public var total: Int
        public var job: Job
        public var outcome: Outcome
        /// The render alone (nil when nothing was rendered).
        public var ms: Double?
        /// Jobs still to go after this one.
        public var remaining: Int
        /// Remaining renders × the time per render so far (uploads included); nil before the first render.
        public var estimatedSecondsLeft: Double?
    }

    public enum Stop: Sendable, Equatable {
        /// The task was cancelled; it stopped between renders, so the camera holds nothing half-done.
        case cancelled
        /// The camera stopped answering, or the output can't be written. What is done is kept.
        case halted(String)
    }

    public struct Summary: Sendable, Equatable {
        public var rendered = 0
        public var alreadyDone = 0
        public var skipped = 0
        public var failed = 0
        public var stopped: Stop?
        /// Jobs never reached because the batch stopped.
        public var notReached = 0

        public var succeeded: Bool { failed == 0 && skipped == 0 && stopped == nil && rendered + alreadyDone > 0 }
    }

    public static let manifestName = "develop.json"

    public let sources: [Source]
    public let looks: [Look]
    public let out: URL
    public let options: Options

    /// Validate every look and fingerprint each regular RAF before connecting.
    public init(inputs: [URL], looks: [Look], out: URL, options: Options = Options()) throws {
        guard !looks.isEmpty else { throw RawConvError.invalidSettings("no recipe to develop with") }
        var named = looks.map { l in var l = l; l.name = RenderVariant.slug(l.name); return l }   // never a path
        Self.makeUnique(&named) { $0.name } set: { $0.name = $1 }
        for l in named {
            do { try l.settings.validate() } catch { throw RawConvError.invalidSettings("recipe \(l.label): \(error)") }
            do { _ = try Self.canonicalJSON(l.settings) } catch {
                throw RawConvError.invalidSettings("recipe \(l.label) can't be recorded in \(Self.manifestName): \(error)")
            }
        }
        guard out.isFileURL, inputs.allSatisfy(\.isFileURL) else {
            throw CameraError.invalid("Use local files and folders for batch development.")
        }
        var list = try Self.rafFiles(in: inputs).map(Self.source(at:))
        guard !list.isEmpty else { throw RawConvError.notRAF("no RAF files in the selected inputs") }
        Self.makeUnique(&list) { $0.name } set: { $0.name = $1 }
        self.sources = list
        self.looks = named
        self.out = out
        self.options = options
    }

    /// Every job, RAF by RAF, recipes in the order given.
    public var jobs: [Job] {
        sources.flatMap { s in looks.map { Job(source: s, look: $0, file: fileName(s, $0)) } }
    }

    public func fileName(_ s: Source, _ l: Look) -> String {
        "\(s.name)__\(l.name)" + (options.rehearsal ? ".REHEARSAL" : "") + ".jpg"
    }

    /// Reads only. For many jobs use plan() so the manifest is parsed once.
    public func state(of job: Job) -> FileState {
        do {
            guard let folder = try Output(out, creating: false) else { return .todo }
            var checked = Set<URL>()
            return state(of: job, folder: folder, manifest: try folder.manifest(), checked: &checked)
        } catch { return .conflict(Self.describe(error)) }
    }

    public func plan() throws -> [(job: Job, state: FileState)] {
        let folder = try Output(out, creating: false)
        let manifest = try folder?.manifest() ?? Manifest()
        var checked = Set<URL>()
        return jobs.map { job in
            (job, folder.map { state(of: job, folder: $0, manifest: manifest, checked: &checked) } ?? .todo)
        }
    }

    /// Use source contents, not a host path. Equal-length edits invalidate old renders.
    func fingerprint(_ job: Job) throws -> String {
        struct Key: Encodable {
            var sourceSHA256: String?
            var settings: RenderSettings
            var layout: D185Layout
            var start: Int
            var rehearsal: Bool
        }
        let key = Key(sourceSHA256: job.source.sha256, settings: job.look.settings, layout: options.layout,
                      start: options.start.rawValue, rehearsal: options.rehearsal)
        return Self.hex(SHA256.hash(data: try Self.canonicalJSON(key)))
    }

    static func canonicalJSON(_ value: some Encodable) throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return try e.encode(value)
    }

    static func hex(_ digest: SHA256.Digest) -> String { digest.map { String(format: "%02x", $0) }.joined() }

    // Pass a Sendable reference to each render task. Capturing the noncopyable Mutex
    // directly inside repeated nested closures fails isolation checking on older Swift 6.
    private final class Ledger: Sendable {
        let value: Mutex<Manifest>
        init(_ initial: Manifest) { value = Mutex(initial) }
    }

    // MARK: Run

    /// Give the batch exclusive use of a fresh transport until it returns. A real run
    /// requires explicit consent. Cancelling stops between uploads and renders.
    public func run(with transport: any PTPTransport, allowCamera: Bool = false,
                    connectTimeout: Duration = .seconds(30), timing: FujiRawConverter.Timing = .camera,
                    log: @escaping @Sendable (String) -> Void = { _ in },
                    events: @escaping @Sendable (Event) -> Void = { _ in }) async throws -> Summary {
        try Task.checkCancellation()
        guard options.rehearsal == (transport is FakeRawConvCamera), options.rehearsal != allowCamera else {
            throw CameraError.invalid("Use a simulated camera for rehearsal or explicitly allow a real camera.")
        }
        guard sources.contains(where: { $0.problem == nil }) else { throw RawConvError.notRAF("No usable RAFs.") }
        guard let folder = try Output(out, creating: true) else { throw CameraError.invalid("Cannot open output folder.") }
        let manifest = try folder.manifest()
        let ledger = Ledger(manifest)
        let converter = FujiRawConverter(transport: transport, timing: timing, log: log)
        let info: FujiRawConverter.CameraInfo
        do {
            info = try await converter.connect(timeout: connectTimeout)
            guard info.usbMode == 6, !info.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CameraError.needsUSBMode("Batch development requires a known model and confirmed RAW conversion mode.")
            }
        } catch {
            await converter.disconnect()
            throw error
        }
        events(.connected(info))

        // Every RAF is checked against the camera before the first upload.
        func problem(_ s: Source) -> String? {
            if let p = s.problem { return p }
            if let m = s.model, !info.model.isEmpty, m.uppercased() != info.model.uppercased() {
                return RawConvError.wrongModel(raf: m, camera: info.model).description
            }
            return nil
        }

        let all = jobs
        var summary = Summary()
        var index = 0
        var renderClock: ContinuousClock.Instant?
        var renderedTime: Double = 0
        // Each file is looked at (and, when its record matches, hashed) once per run.
        var states: [String: FileState] = [:]
        var checked = Set<URL>()
        for job in all where problem(job.source) == nil {
            states[job.file] = state(of: job, folder: folder, manifest: manifest, checked: &checked)
        }
        let todoTotal = states.values.filter { $0 != .done }.count
        var todoLeft = todoTotal

        func report(_ job: Job, _ outcome: Outcome, ms: Double? = nil) {
            index += 1
            switch outcome {
            case .rendered: summary.rendered += 1
            case .alreadyDone: summary.alreadyDone += 1
            case .skipped: summary.skipped += 1
            case .failed: summary.failed += 1
            }
            let done = todoTotal - todoLeft
            let eta = done > 0 && renderedTime > 0 ? renderedTime / Double(done) / 1000 * Double(todoLeft) : nil
            events(.finished(Progress(index: index, total: all.count, job: job, outcome: outcome, ms: ms,
                                      remaining: all.count - index, estimatedSecondsLeft: eta)))
        }

        sources: for source in sources {
            let mine = looks.map { Job(source: source, look: $0, file: fileName(source, $0)) }
            if let problem = problem(source) {
                for job in mine { report(job, .skipped(problem)) }
                continue
            }
            var pending: [Job] = []
            for job in mine {
                switch states[job.file] ?? .todo {
                case .done: report(job, .alreadyDone)
                case .conflict(let why):
                    todoLeft -= 1
                    report(job, .failed(why + ". Choose a new output folder."))
                case .todo: pending.append(job)
                }
            }
            if pending.isEmpty { continue }
            if Task.isCancelled { summary.stopped = .cancelled; break }

            // Upload once for all of this RAF's recipes. Shielded from cancellation: a half-sent RAF helps nobody.
            events(.uploading(source))
            let t = ContinuousClock.now
            if renderClock == nil { renderClock = t }
            let load = await Task {
                let bytes = try Self.readSource(source)
                return try await converter.loadRaf(data: bytes)
            }.result
            switch load {
            case .success: events(.uploaded(source, ms: FujiRawConverter.ms(since: t)))
            case .failure(let e as RawConvError) where !e.isWedge:
                for job in pending { todoLeft -= 1; report(job, .failed(e.description)) }
                renderedTime = FujiRawConverter.ms(renderClock!, until: .now)
                continue sources
            case .failure(let e):
                summary.stopped = .halted(Self.describe(e))
                break sources
            }

            for job in pending {
                if Task.isCancelled { summary.stopped = .cancelled; break sources }
                // Shielded: stopping mid-render would leave the render in the camera and the next one would find it.
                let r = await Task { @Sendable [converter, job, folder, ledger, self] in
                    try await converter.render(job.look.settings, layout: options.layout, start: options.start) { data in
                        try ledger.value.withLock { try store(data, for: job, in: folder, manifest: &$0) }
                    }
                }.result
                switch r {
                case .success(let (result, _)):
                    let size = JPEGSize.of(result.data)
                    todoLeft -= 1
                    renderedTime = FujiRawConverter.ms(renderClock!, until: .now)
                    report(job, .rendered(bytes: result.data.count, width: size?.width, height: size?.height), ms: result.totalMs)
                    if result.steps.contains(where: { $0.name == "delete unconfirmed" }) {
                        summary.stopped = .halted("JPEG saved. Camera cleanup was not confirmed. Inspect the camera before continuing.")
                        break sources
                    }
                // Only a definite pre-trigger profile refusal is safe to continue past.
                // After D183 a late JPEG could otherwise be mistaken for the next job.
                case .failure(let e as RawConvError) where Self.rejectedProfile(e):
                    todoLeft -= 1
                    renderedTime = FujiRawConverter.ms(renderClock!, until: .now)
                    report(job, .failed(e.description))
                case .failure(let e):
                    summary.stopped = .halted(Self.describe(e))
                    break sources
                }
            }
        }
        summary.notReached = all.count - index
        await converter.disconnect()
        return summary
    }

    private static func rejectedProfile(_ error: RawConvError) -> Bool {
        if case .refused("the RAW-conversion profile (D185)", _, _) = error { return true }
        return false
    }

    static func describe(_ e: any Error) -> String {
        (e as? RawConvError)?.description ?? (e as? CameraError).map { "\($0)" } ?? "\(e)"
    }

    // MARK: Inputs

    /// Files as given; folders → their `.RAF` files (not recursive, hidden files skipped), sorted. Same file once.
    static func rafFiles(in inputs: [URL]) throws -> [URL] {
        var seen = Set<String>()
        var list: [URL] = []
        for input in inputs {
            guard try input.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                throw RawConvError.notRAF("Select a regular RAF or folder instead of a symbolic link.")
            }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: input.path, isDirectory: &isDir) else {
                throw RawConvError.notRAF("\(input.path) doesn't exist")
            }
            let files = isDir.boolValue
                ? try FileManager.default.contentsOfDirectory(at: input, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
                    .filter { $0.pathExtension.lowercased() == "raf" }
                    .sorted { $0.lastPathComponent < $1.lastPathComponent }
                : [input]
            for f in files where seen.insert(f.standardizedFileURL.path).inserted { list.append(f) }
        }
        return list
    }

    static func source(at url: URL) -> Source {
        let name = String(url.deletingPathExtension().lastPathComponent.unicodeScalars.prefix(80).map {
            $0.isASCII && CharacterSet.alphanumerics.contains($0) ? Character($0) : "-"
        })
        var source = Source(url: url, name: name.isEmpty ? "photo" : name, bytes: 0, model: nil, problem: nil)
        do {
            let handle = try regularFile(url)
            defer { try? handle.close() }
            let head = try handle.read(upToCount: 64) ?? Data()
            guard let model = RAFHeader.model(head), !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                source.problem = "not a Fujifilm RAF with a model in its header"
                return source
            }
            source.model = model
            var hash = SHA256()
            hash.update(data: head)
            source.bytes = head.count
            while let bytes = try handle.read(upToCount: 1 << 20), !bytes.isEmpty {
                source.bytes += bytes.count
                guard source.bytes <= maximumRAFBytes else { throw CameraError.invalid("RAF exceeds the 512 MiB limit.") }
                hash.update(data: bytes)
            }
            source.sha256 = hex(hash.finalize())
        } catch { source.problem = Self.describe(error) }
        return source
    }

    private static let maximumRAFBytes = 512 * 1024 * 1024

    private static func readSource(_ source: Source) throws -> Data {
        let file = try regularFile(source.url)
        defer { try? file.close() }
        let bytes = try file.read(upToCount: source.bytes + 1) ?? Data()
        guard bytes.count == source.bytes, hex(SHA256.hash(data: bytes)) == source.sha256 else {
            throw CameraError.invalid("The RAF changed after planning. Start a fresh plan.")
        }
        return bytes
    }

    /// "a", "a", "A" → "a", "a-2", "a-3" (case-insensitive, so the files don't collide on macOS volumes either).
    static func makeUnique<T>(_ items: inout [T], get: (T) -> String, set: (inout T, String) -> Void) {
        var taken = Set<String>()
        for i in items.indices {
            let base = get(items[i])
            var name = base
            var n = 1
            while !taken.insert(name.lowercased()).inserted {
                n += 1
                name = "\(base)-\(n)"
            }
            set(&items[i], name)
        }
    }

}

// Adapted from kostanye/fujikit through d16c8a0 (MIT). Planning is the default.
// Only an explicit --camera may create an ImageCapture transport.
#if os(macOS)
import FujiKit
import Foundation
import Synchronization

@MainActor
enum DevelopCLI {
    static let commands: Set<String> = ["develop"]
    static let usage = """
        fuji develop <folder or file.RAF …> --recipe LOOK.json [--recipe MORE.json …] --out FOLDER
          --dry-run          default, check inputs and resume state without connecting or writing
          --rehearse         synthetic camera and JPEGs, optional inputs and recipes
          --camera           explicitly upload RAFs using USB RAW CONV./BACKUP RESTORE
          --preview          request D183 = 0 instead of full conversion (D183 = 1)
          --json             one machine-readable plan or run receipt on stdout
          --render-timeout S --timeout S --catalog S   seconds, defaults 30, 30, 15
          --verbose          show transport progress on stderr
        One upload per RAF. No C1–C7 access. No replacement of existing JPEGs.
        Keep develop.json to resume. Ctrl-C stops after the current render.
        Try: fuji develop --rehearse --out ./sample-batch --json
        """

    struct Row: Encodable, Sendable {
        let file, status: String
        var reason: String?
        var width, height, bytes: Int?
    }

    private final class Results: Sendable {
        let rows = Mutex<[Row]>([])
    }

    struct Receipt: Encodable {
        let format = "fujikit.develop-report.v1"
        let mode: String
        let preview: Bool
        let jobs: [Row]
        var stopped: String?
        var notReached = 0

        func emit(json: Bool) throws {
            if json {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                print(String(decoding: try encoder.encode(self), as: UTF8.self))
            } else {
                for row in jobs {
                    let size = row.width.flatMap { w in row.height.map { " (\(w)×\($0))" } } ?? ""
                    print("\(row.status)  \(row.file)" + size + (row.reason.map { " — \($0)" } ?? ""))
                }
                if let stopped { print("Stopped. \(stopped) Jobs not reached: \(notReached)") }
            }
        }
    }

    nonisolated static func log(_ text: String) {
        FileHandle.standardError.write(Data((text + "\n").utf8))
    }

    static func run(_ argv: [String]) async throws -> Int32 {
        let valued: Set<String> = ["--recipe", "--out", "--render-timeout", "--timeout", "--catalog"]
        let switches: Set<String> = ["--preview", "--dry-run", "--rehearse", "--camera", "--verbose", "--json"]
        var inputs: [URL] = [], recipes: [URL] = []
        var values: [String: String] = [:], flags = Set<String>()
        func url(_ path: String) -> URL { URL(fileURLWithPath: (path as NSString).expandingTildeInPath) }
        var it = argv.dropFirst().makeIterator()
        while let arg = it.next() {
            if arg == "--help" || arg == "-h" { print(usage); return 0 }
            if valued.contains(arg) {
                guard let value = it.next(), !value.hasPrefix("-"), !value.isEmpty, values[arg] == nil else {
                    throw CameraError.invalid("develop: \(arg) requires a single value")
                }
                if arg == "--recipe" { recipes.append(url(value)) } else { values[arg] = value }
            } else if switches.contains(arg), flags.insert(arg).inserted {
                continue
            } else if arg.hasPrefix("-") || arg.isEmpty {
                throw CameraError.invalid("develop: unknown or repeated option \(arg)\n\(usage)")
            } else { inputs.append(url(arg)) }
        }
        let rehearsal = flags.contains("--rehearse"), camera = flags.contains("--camera")
        let json = flags.contains("--json"), preview = flags.contains("--preview")
        guard flags.intersection(["--rehearse", "--dry-run", "--camera"]).count <= 1,
              let out = values["--out"], rehearsal || (!inputs.isEmpty && !recipes.isEmpty) else {
            throw CameraError.invalid(usage)
        }
        func seconds(_ key: String, _ fallback: Int) throws -> Duration {
            guard let text = values[key] else { return .seconds(fallback) }
            guard let n = Int(text), (1...3600).contains(n) else {
                throw CameraError.invalid("\(key) requires whole seconds from 1 through 3600.")
            }
            return .seconds(n)
        }
        let renderTimeout = try seconds("--render-timeout", 30)
        let timeout = try seconds("--timeout", 30)
        let catalog = try seconds("--catalog", 15)
        var looks = try recipes.flatMap { path -> [DevelopBatch.Look] in
            let info = try path.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard info.isRegularFile == true, info.isSymbolicLink == false,
                  let size = info.fileSize, size <= RecipeExchange.maximumBytes else {
                throw CameraError.invalid("Choose a regular Recipe Exchange file of at most 1 MiB.")
            }
            let document = try RecipeExchange.decode(Data(contentsOf: path)).document
            return document.recipes.map(DevelopBatch.Look.init(recipe:))
        }
        var sample: URL?
        defer { if let sample { try? FileManager.default.removeItem(at: sample) } }
        if rehearsal && inputs.isEmpty {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            sample = dir
            let raf = dir.appendingPathComponent("Sample.RAF")
            try FakeRawConvCamera.tinyRAF().write(to: raf, options: .withoutOverwriting)
            inputs = [raf]
        }
        if rehearsal && looks.isEmpty {
            looks = [.init(recipe: Recipe(name: "Classic", filmSim: .classicChrome)),
                     .init(recipe: Recipe(name: "Acros", filmSim: .acros))]
        }
        let options = DevelopBatch.Options(start: preview ? .zero : .one, rehearsal: rehearsal)
        let batch = try DevelopBatch(inputs: inputs, looks: looks, out: url(out), options: options)
        if !camera && !rehearsal {
            let rows = try batch.plan().map { job, state -> Row in
                if let why = job.source.problem { return Row(file: job.file, status: "skipped", reason: why) }
                switch state {
                case .todo: return Row(file: job.file, status: "render")
                case .done: return Row(file: job.file, status: "done")
                case .conflict(let why): return Row(file: job.file, status: "conflict", reason: why)
                }
            }
            if !json { print("Dry run. No camera or file changes. Model matching occurs on connection.") }
            try Receipt(mode: "plan", preview: preview, jobs: rows).emit(json: json)
            return rows.contains { $0.status == "skipped" || $0.status == "conflict" } ? 1 : 0
        }
        guard let first = batch.sources.first(where: { $0.problem == nil }), let model = first.model else {
            throw CameraError.invalid("No usable RAF files.")
        }
        let transport: any PTPTransport
        if rehearsal {
            var cfg = FakeRawConvCamera.Config()
            cfg.model = model
            cfg.recordsUploads = false
            if preview { cfg.renderBytes = cfg.thumbBytes }
            transport = FakeRawConvCamera(config: cfg)
            log("REHEARSAL — synthetic grayscale JPEGs. No camera connection or Fujifilm rendering.")
        } else {
            guard camera else { throw CameraError.invalid("Real USB development requires --camera.") }
            let ic = ImageCaptureTransport(catalogTimeout: catalog)
            if flags.contains("--verbose") { ic.trace = { log($0) } }
            transport = ic
        }
        let timing = FujiRawConverter.Timing(pollInterval: rehearsal ? .milliseconds(1) : .milliseconds(100),
                                             renderTimeout: renderTimeout)
        let results = Results()
        let task = Task { @MainActor in
            try await batch.run(with: transport, allowCamera: camera, connectTimeout: timeout, timing: timing,
                                log: { log($0) }) { event in
                guard case .finished(let p) = event else { return }
                let row: Row = switch p.outcome {
                case .rendered(let bytes, let width, let height):
                    Row(file: p.job.file, status: "rendered", width: width, height: height, bytes: bytes)
                case .alreadyDone: Row(file: p.job.file, status: "done")
                case .skipped(let why): Row(file: p.job.file, status: "skipped", reason: why)
                case .failed(let why): Row(file: p.job.file, status: "failed", reason: why)
                }
                results.rows.withLock { $0.append(row) }
                if !json { log("[\(p.index)/\(p.total)] \(row.status) \(row.file)") }
            }
        }
        signal(SIGINT, SIG_IGN)
        let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        interrupt.setEventHandler { log("Stopping after the current operation…"); task.cancel() }
        interrupt.resume()
        defer { interrupt.cancel(); signal(SIGINT, SIG_DFL) }
        let summary = try await task.value
        let stopped: String? = switch summary.stopped {
        case .cancelled: "Cancelled. Repeat the command to resume."
        case .halted(let why): why
        case nil: nil
        }
        try Receipt(mode: rehearsal ? "rehearsal" : "camera", preview: preview, jobs: results.rows.withLock { $0 },
                    stopped: stopped, notReached: summary.notReached).emit(json: json)
        return summary.succeeded ? 0 : 1
    }
}
#endif

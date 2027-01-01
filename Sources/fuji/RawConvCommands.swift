// fuji rawconv: genuine-Fuji alternates of a photo, rendered by the X100VI itself from its own RAF.
// Only the camera's RAW-conversion profile (D185) changes; C1–C7 are never read or written, so nothing is backed up.
// Engine: FujiKit/RawConv (FujiRawConverter, D185Patch).
#if os(macOS)
import CryptoKit
import FujiKit
import Foundation
import Synchronization

@MainActor
enum RawConvCLI {
    static let commands: Set<String> = ["rawconv"]

    static let usage = """
        fuji rawconv <file.RAF> [--unchanged] [--recipe look.json] [--variants variants.json] [--out dir]
            Camera: CONNECTION MODE › USB RAW CONV./BACKUP RESTORE, charged, USB-C data cable. Uploads the RAF once, then
            renders each variant in the camera and writes <photo>__<variant>.jpg + renders.json into --out
            (default ~/Pictures/Dial In/colorlab/<photo>/renders). Never touches C1–C7.
          --unchanged              re-render with the camera's own profile, untouched (fidelity test vs the camera JPEG);
                                   the default when no recipe/variants are given
          --recipe look.json       one recipe or a recipe pack (Recipe JSON: object, array, {"looks":[…]}, or {"plan":{"looks":[…]}})
          --variants v.json        variants JSON file (its "raf" is used when no RAF is given)
          --start 0|1|both         D183 value that starts a render: 0 = preview conversion (the shot's own
                                   size; default), 1 = full conversion (honours image_size, e.g. "M" = 5472 px)
          --thumb                  download only the camera's small preview of each render (GetThumb), falls back to full
          --repeat N               render the list N times (timing / wedge test); only identical repeats share a file unless --keep-repeats
          --exposure-index 4|5     where exposure bias lives in D185 (full map: 5; only needed with --layout filmkit)
          --layout full|filmkit|layout.json   D185 field map: full = the complete 29-field map (not yet tried on the camera),
                                   filmkit = the indices verified on an X100VI (default), or a JSON of indices (keys as in renders.json)
          --photo SOOC.JPG         the camera JPEG to compare against (default: the RAF's sibling .JPG)
          --render-timeout S       give up on a render after S seconds (default 30) — then power-cycle the camera
          --poll-ms N              GetObjectHandles poll interval (default 100)
          --dry-run [--profile base.d185.bin]   no camera: show each variant's patch against a saved profile
          --rehearse               the whole run against a built-in fake camera; its "renders" are the RAF's embedded
                                   camera JPEG and are labelled REHEARSAL (never Fuji re-renders)
          --verbose  --timeout S (wait for the camera, default 30)  --catalog S (default 15)
        """

    struct Args {
        var positional: [String] = []
        var flags: Set<String> = []
        var values: [String: String] = [:]

        static let valued: Set<String> = [
            "--recipe", "--variants", "--out", "--start", "--repeat", "--exposure-index", "--layout", "--photo",
            "--render-timeout", "--poll-ms", "--profile", "--timeout", "--catalog",
        ]

        init(_ argv: [String]) throws {
            guard argv.first == "rawconv" else {
                throw RawConvError.invalidSettings("Put rawconv before its options.")
            }
            var it = argv.dropFirst().makeIterator()   // argv[0] is the command name
            while let a = it.next() {
                if Self.valued.contains(a) {
                    guard let value = it.next(), !value.isEmpty, !value.hasPrefix("--"), value != "-h",
                          values[a] == nil else { throw RawConvError.invalidSettings("Missing or repeated \(a).") }
                    values[a] = value
                } else if a.hasPrefix("-") {
                    flags.insert(a == "-v" ? "--verbose" : a)
                } else {
                    positional.append(a)
                }
            }
        }

        func validate() throws {
            let valid: Set<String> = ["--unchanged", "--keep-repeats", "--thumb", "--rehearse", "--dry-run", "--verbose"]
            guard positional.count <= 1, flags.isSubset(of: valid) else {
                throw RawConvError.invalidSettings("Unexpected argument. See fuji rawconv --help.")
            }
            guard flags.contains("--dry-run") || values["--profile"] == nil else {
                throw RawConvError.invalidSettings("--profile requires --dry-run.")
            }
            guard ["0", "1", "both"].contains(values["--start"] ?? "0"),
                  ["4", "5"].contains(values["--exposure-index"] ?? "5") else {
                throw RawConvError.invalidSettings("Use --start 0|1|both and --exposure-index 4|5.")
            }
            for key in ["--timeout", "--render-timeout", "--poll-ms", "--repeat"] where values[key] != nil {
                guard let n = int(key), n > 0 else { throw RawConvError.invalidSettings("Use a positive integer for \(key).") }
            }
            if values["--catalog"] != nil {
                guard let n = int("--catalog"), n >= 0 else {
                    throw RawConvError.invalidSettings("Use a non-negative integer for --catalog.")
                }
            }
        }

        func int(_ k: String) -> Int? { values[k].flatMap { Int($0) } }
        var verbose: Bool { flags.contains("--verbose") }
    }

    struct Job: Sendable {
        var variant: RenderVariant
        var start: FujiRawConverter.StartValue
        var pass: Int
        var keep: Bool

        func file(_ stem: String, both: Bool, thumbnail: Bool, rehearse: Bool, kind: RenderedImageKind) -> String {
            var file = "\(stem)__\(variant.name)"
            if both { file += ".d183-\(start.rawValue)" }
            if pass > 1 { file += ".p\(pass)" }
            if thumbnail { file += ".thumb" }
            if rehearse { file += ".REHEARSAL" }
            return file + "." + kind.fileExtension
        }
    }

    static func run(_ argv: [String], rehearsalCamera: FakeRawConvCamera? = nil) async throws {
        let a = try Args(argv)
        if a.flags.contains("--help") || a.flags.contains("-h") { print(usage); return }

        try a.validate()

        // Inputs.
        var variantsFile: VariantsFile?
        var variantsDir: URL?
        if let path = a.values["--variants"] {
            let url = URL(fileURLWithPath: path)
            variantsFile = try VariantsFile.decode(Data(contentsOf: url))
            variantsDir = url.deletingLastPathComponent()
        }
        func resolve(_ p: String, from dir: URL?) -> URL {
            p.hasPrefix("/") || p.hasPrefix("~") || dir == nil
                ? URL(fileURLWithPath: (p as NSString).expandingTildeInPath)
                : dir!.appendingPathComponent(p)
        }
        guard let rafPath = a.positional.first.map({ URL(fileURLWithPath: $0) }) ?? variantsFile?.raf.map({ resolve($0, from: variantsDir) }) else {
            throw RawConvError.invalidSettings("rawconv needs a .RAF (or a variants.json with \"raf\")\n\n\(usage)")
        }
        let head = try FileHandle(forReadingFrom: rafPath).read(upToCount: 64) ?? Data()
        guard let rafModel = RAFHeader.model(head) else { throw RawConvError.notRAF("\(rafPath.path) has no FUJIFILMCCD-RAW header") }
        let rafBytes = (try? FileManager.default.attributesOfItem(atPath: rafPath.path)[.size] as? Int) ?? 0
        let name = rafPath.deletingPathExtension().lastPathComponent
        let photo: URL? = a.values["--photo"].map { URL(fileURLWithPath: $0) }
            ?? variantsFile?.photo.map { resolve($0, from: variantsDir) }
            ?? ["JPG", "jpg", "JPEG", "jpeg"].map { rafPath.deletingPathExtension().appendingPathExtension($0) }
                .first { FileManager.default.fileExists(atPath: $0.path) }

        var variants: [RenderVariant] = []
        let wantUnchanged = a.flags.contains("--unchanged")
        if let r = a.values["--recipe"] {
            let recipes = try SlotDiff.parseRecipes(from: CLIRecipeInput.read(r), pathLabel: r)
            for recipe in recipes {
                try recipe.validate()
                variants.append(RenderVariant(name: RenderVariant.slug(recipe.name), label: recipe.name, kind: "recipe",
                                              why: recipe.why.isEmpty ? nil : recipe.why, settings: RenderSettings(recipe: recipe)))
            }
        }
        variants += variantsFile?.variants ?? []
        if wantUnchanged || variants.isEmpty {
            variants.removeAll { $0.settings.isEmpty }
            variants.insert(.unchanged, at: 0)
            if !wantUnchanged { print("no --recipe/--variants: rendering the unchanged profile (fidelity test)") }
        }
        var seen = Set<String>()
        for i in variants.indices {
            let slug = RenderVariant.slug(variants[i].name)
            var n = slug
            var suffix = 2
            while !seen.insert(n).inserted {
                n = "\(slug)-\(suffix)"
                suffix += 1
            }
            variants[i].name = n
            do { try variants[i].settings.validate() } catch { throw RawConvError.invalidSettings("variant \(n): \(error)") }
        }

        // filmkit stays the default until the full map is verified on the camera
        var layout = D185Layout.filmKit
        if let l = a.values["--layout"] {
            layout = try D185Layout.named(l) ?? JSONDecoder().decode(D185Layout.self, from: Data(contentsOf: URL(fileURLWithPath: l)))
        }
        if let e = a.int("--exposure-index") { layout.exposureBias = e }

        let starts: [FujiRawConverter.StartValue] = switch a.values["--start"] ?? "0" {
        case "1": [.one]
        case "both": [.zero, .one]
        default: [.zero]
        }
        let passes = a.int("--repeat") ?? 1
        guard passes <= Int.max / starts.count / variants.count else {
            throw RawConvError.invalidSettings("Too many render passes.")
        }
        let keepRepeats = a.flags.contains("--keep-repeats")
        let thumb = a.flags.contains("--thumb")
        let rehearse = a.flags.contains("--rehearse")
        let dryRun = a.flags.contains("--dry-run")

        let defaultOut = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures/Dial In/colorlab/\(name)/renders")
        let out = a.values["--out"].map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) } ?? defaultOut
        guard let folder = try DevelopBatch.Output(out, creating: true) else {
            throw CameraError.invalid("Cannot open the output directory.")
        }
        try folder.requireUnused("renders.json")
        let profileFile = "\(name).d185.bin"
        if !dryRun { try folder.requireUnused(profileFile) }

        let renderedBy = dryRun ? "DRY RUN: no camera, nothing rendered"
            : rehearse ? "REHEARSAL fake camera: these files are the RAF's embedded camera JPEG, NOT re-renders"
            : "\(rafModel) in-camera RAW conversion"
        var manifest = RenderManifest(
            createdAt: ISO8601DateFormatter().string(from: Date()), renderedBy: renderedBy, rehearsal: rehearse, dryRun: dryRun,
            source: .init(name: name, raf: rafPath.path, rafBytes: rafBytes, photo: photo?.path))
        let manifestURL = out.appendingPathComponent("renders.json")

        print("\(name).RAF · \(rafModel) · \(String(format: "%.1f", Double(rafBytes) / 1_048_576)) MB · \(variants.count) variant(s) × \(starts.count) start value(s) × \(passes) pass(es)")
        if let photo { print("camera JPEG: \(photo.path)") } else { print("camera JPEG: not found") }
        print("out: \(out.path)")

        if dryRun {
            try dryRunPatches(a, variants: variants, layout: layout, manifest: &manifest, out: out)
            try folder.saveNew(manifest.jsonData(), as: "renders.json")
            print("wrote \(manifestURL.path) (dry run, no images)")
            if let failure = manifest.variants.compactMap(\.error).first {
                throw RawConvError.invalidSettings("One or more variants failed the dry run. See renders.json. \(failure)")
            }
            return
        }

        // Camera (or the fake).
        let transport: any PTPTransport
        if rehearse {
            let raf = try Data(contentsOf: rafPath)
            var cfg = FakeRawConvCamera.Config()
            cfg.model = rafModel
            cfg.pollsUntilReady = 3
            if let jpg = RAFHeader.embeddedJPEG(raf) { cfg.renderBytes = jpg; cfg.thumbBytes = jpg }
            transport = rehearsalCamera ?? FakeRawConvCamera(config: cfg)
            print("REHEARSAL: fake camera, nothing leaves this Mac and nothing is rendered")
        } else {
            let ic = ImageCaptureTransport(catalogTimeout: .seconds(a.int("--catalog") ?? 15))
            if a.verbose { ic.trace = { print("  · \($0)") } }
            transport = ic
        }
        let timing = FujiRawConverter.Timing(
            pollInterval: .milliseconds(a.int("--poll-ms") ?? 100), renderTimeout: .seconds(a.int("--render-timeout") ?? 30))
        let conv = FujiRawConverter(transport: transport, timing: timing, log: { print("  \($0)") })

        print("looking for the camera on USB (up to \(a.int("--timeout") ?? 30)s)…")
        let t0 = ContinuousClock.now
        do {
            let info = try await conv.connect(timeout: .seconds(a.int("--timeout") ?? 30))
            manifest.camera = info
            print("\(info.model) fw \(info.firmware) · USB mode \(info.usbMode.map(String.init) ?? "?") · "
                + (info.identity.isEmpty ? "" : info.identity.map { "\($0.key) \($0.value)" }.joined(separator: " · ") + " · ")
                + "connected in \(ms(since: t0))")

            // Upload + base profile.
            print("uploading \(name).RAF…")
            let load = try await conv.loadRaf(url: rafPath)
            manifest.upload = load.steps
            print("  " + load.steps.map(\.line).joined(separator: " · "))
            let base = load.profile
            try folder.saveNew(base.bytes, as: profileFile)
            let section = RenderManifest.profileSection(base, layout: layout, file: profileFile)
            manifest.profile = section
            if rehearse { print("(REHEARSAL: this is the fake camera's SYNTHETIC profile, not your camera's)") }
            printProfile(base, section)

            // Render.
            let perPass = variants.count * starts.count
            let total = perPass * passes
            for i in 0..<total {
                try Task.checkCancellation()
                let pass = 1 + i / perPass
                let job = Job(variant: variants[(i % perPass) / starts.count], start: starts[i % starts.count],
                              pass: pass, keep: pass == 1 || keepRepeats)
                let tag = job.variant.name + (starts.count > 1 ? " d183=\(job.start.rawValue)" : "") + (passes > 1 ? " #\(job.pass)" : "")
                var rec = RenderManifest.Record(variant: job.variant, pass: job.pass, thumbnail: thumb, startValue: job.start.rawValue)
                // Keep the receipt even if the post-save object check or cleanup fails.
                let saved = Mutex<RenderManifest.Record?>(nil)
                let first = job.keep ? nil : manifest.variants[i % perPass]
                do {
                    let patch = try base.applying(job.variant.settings, layout: layout)
                    rec.changes = patch.changes
                    rec.notes = patch.notes
                    let planned = rec
                    let r = try await conv.renderForExport(profile: patch.profile, start: job.start, thumbnail: thumb) { bytes, usedThumb in
                        var record = planned
                        let kind = RenderedImageKind(sniffing: bytes)
                        let file = job.file(name, both: starts.count > 1, thumbnail: usedThumb, rehearse: rehearse, kind: kind)
                        let reusable = first?.thumbnail == usedThumb && first?.imageKind == kind
                        record.file = try folder.saveRender(bytes, as: file, reusing: reusable ? first?.file : nil)
                        record.bytes = bytes.count
                        record.imageKind = kind
                        record.thumbnail = usedThumb
                        record.sha256 = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
                        if let size = JPEGSize.of(bytes) { record.width = size.width; record.height = size.height }
                        saved.withLock { $0 = record }
                    }
                    rec = saved.withLock { $0 } ?? rec
                    rec.steps = r.steps
                    rec.totalMs = r.totalMs
                    if r.cleanupUnconfirmed {
                        throw CameraError.invalid("Render saved. Camera cleanup was not confirmed. Inspect the camera before continuing.")
                    }
                    var line = "[\(i + 1)/\(total)] \(tag): " + r.steps.map(\.line).joined(separator: " · ")
                    line += String(format: " · total %.2fs", r.totalMs / 1000)
                    if let w = rec.width, let h = rec.height { line += " · \(w)×\(h)" }
                    if r.kind != .jpeg { line += " · \(r.kind.rawValue.uppercased())!" }
                    if let f = rec.file { line += " → \(f)" }
                    print(line)
                    if !patch.changes.isEmpty {
                        print("        changed: " + patch.changes.map { "[\($0.index)] \($0.field) \($0.from)→\($0.to)" }.joined(separator: ", "))
                    }
                    for n in patch.notes { print("        note: \(n)") }
                } catch {
                    if rec.file == nil, let durable = saved.withLock({ $0 }) { rec = durable }
                    rec.error = String(describing: error)
                    manifest.variants.append(rec)
                    // Only a definite pre-trigger refusal may advance to the next look.
                    guard await conv.safelyRejectedProfile(error) else { throw error }
                    print("[\(i + 1)/\(total)] \(tag): FAILED: \(error)")
                    continue
                }
                manifest.variants.append(rec)
            }
        } catch {
            await conv.disconnect()
            manifest.aborted = String(describing: error)
            manifest.timing = .from(upload: manifest.upload, records: manifest.variants)
            let reason = String(describing: error)
            do {
                try folder.saveNew(manifest.jsonData(), as: "renders.json")
            } catch {
                throw CameraError.invalid("\(reason) Also could not save renders.json (\(error)). Inspect the output directory.")
            }
            throw error
        }
        await conv.disconnect()

        manifest.timing = .from(upload: manifest.upload, records: manifest.variants)
        try folder.saveNew(manifest.jsonData(), as: "renders.json")
        if let t = manifest.timing {
            print(String(format: "timing: upload %@ · first render %@ · later renders %@ (min %@, max %@) · %d rendered%@",
                         fmt(t.uploadMs), fmt(t.firstRenderMs), fmt(t.laterMeanMs), fmt(t.laterMinMs), fmt(t.laterMaxMs), t.renders,
                         t.deterministic.map { $0 ? " · repeats byte-identical" : " · repeats DIFFER byte-wise" } ?? ""))
        }
        print("wrote \(manifestURL.path)")
        if let failure = manifest.variants.compactMap(\.error).first {
            throw RawConvError.invalidSettings("One or more renders failed. See renders.json. \(failure)")
        }
    }

    // MARK: Pieces

    static func printProfile(_ p: D185Profile, _ s: RenderManifest.Profile) {
        print("profile D185: \(p.bytes.count) bytes · \(p.count) params at offset \(p.paramsOffset) · IOP \"\(p.iopCode)\"")
        for i in 0..<p.count {
            let v = p[i]
            print(String(format: "  [%2d] %11d  0x%08X  ", i, v, UInt32(bitPattern: v)) + s.labels[i])
        }
        print("as shot (FilmKit decode): \(s.asShot.line)")
        print("exposure index \(s.exposureIndex.index) (\(s.exposureIndex.confident ? "confident" : "GUESS")): \(s.exposureIndex.evidence)")
    }

    static func dryRunPatches(_ a: Args, variants: [RenderVariant], layout: D185Layout, manifest: inout RenderManifest, out: URL) throws {
        let base: D185Profile
        if let path = a.values["--profile"] {
            base = try D185Profile(Data(contentsOf: URL(fileURLWithPath: path)))
            print("profile: \(path)")
        } else {
            base = try D185Profile(FakeRawConvCamera.sampleProfile())
            print("profile: the built-in SYNTHETIC sample (pass --profile <photo>.d185.bin from a real run)")
        }
        let section = RenderManifest.profileSection(base, layout: layout, file: a.values["--profile"])
        manifest.profile = section
        printProfile(base, section)
        for v in variants {
            var rec = RenderManifest.Record(variant: v, pass: 1, thumbnail: false, startValue: 0)
            do {
                let patch = try base.applying(v.settings, layout: layout)
                rec.changes = patch.changes
                rec.notes = patch.notes
                print("\(v.name): \(v.settings.summary)")
                for c in patch.changes { print("    [\(c.index)] \(c.field) \(c.from) → \(c.to)") }
                for n in patch.notes { print("    note: \(n)") }
            } catch {
                rec.error = "\(error)"
                print("\(v.name): \(error)")
            }
            manifest.variants.append(rec)
        }
    }

    static func fmt(_ ms: Double?) -> String {
        guard let ms else { return "—" }
        return ms >= 1000 ? String(format: "%.2fs", ms / 1000) : String(format: "%.0fms", ms)
    }

    static func ms(since start: ContinuousClock.Instant) -> String {
        let d = ContinuousClock.now - start
        return "\(d.components.seconds * 1000 + d.components.attoseconds / 1_000_000_000_000_000)ms"
    }
}
#endif

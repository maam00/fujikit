// fuji: bench tool for the X100VI on a Mac, using the same FujiKit library the iPhone app ships.
// USB goes through ImageCaptureCore (ptpcamerad), so there is no `killall ptpcamerad` dance like the libusb tools.
//
//   fuji info                      model, firmware, USB mode, whether slot editing is available
//   fuji show                      print what's in C1–C7, with each slot's stored image quality
//   fuji backup [file]             save C1–C7 (same JSON as `npm run cam backup`) — do this before any write
//   fuji write-test [--slot 7] [--recipe look.json]
//                                        back up C1–C7, then write one harmless test look into C7 and read it back
//   fuji set --slot N key=value …  back up C1–C7, change only those settings of one slot, read back (SetCommands.swift)
//   fuji restore <file> [--slot N] put a slot backup back (all slots in the file, or just N)
//   fuji settings-get [file]       download the whole-camera settings file (FUJIFILMX-BACKUP, ~33 KB)
//   fuji settings-put <file> --i-understand-this-overwrites-every-setting   (--dry-run: show what it would send)
//   fuji rename --slot 7 --name "TEST C7"   change ONLY a slot's name (for checksum experiments)
//   fuji check <expected.json>     read C1–C7 and compare with the props in a slots JSON (e.g. apply-plan --expected)
//   fuji map-codes --slot N [--dry-run]   map unconfirmed settings-file codes through one slot, put it back (MapCodesCommands.swift)
//   fuji ble-scan [--seconds 15]   list Fujifilm bodies advertising over Bluetooth
//   fuji ble-backup [--pair] [--name "Dial In"] [file]
//                                        download the settings file over Bluetooth
//   fuji ble-restore <file> --i-understand-this-is-experimental [--profile p.json] [--no-verify-after]
//                                        EXPERIMENTAL: upload a settings file over Bluetooth (profile from a capture)
//   fuji props --read [--all | --codes D001,…] [--json [file]]   READ-ONLY live-state probe (LiveCommands.swift)
//   fuji look-live <recipe.json> [--only …] [--snapshot f] [--dry-run]   apply a look to the live state, C1–C7 untouched
//   fuji look-restore <snapshot.json> [--dry-run]                         undo look-live
//   fuji settings-patch <in.dat> --out <out.dat> --slot N --name "X"      OFFLINE settings-file edit + checksum
//   fuji settings-probe <file.dat> [more.dat …] [--json]   OFFLINE, read-only: structure of any settings file
//   fuji settings-diff <before.dat> <after.dat> [--json]   OFFLINE, read-only: every changed byte, named from the candidate map
//   fuji settings-map <file.dat> [--json]                  OFFLINE, read-only: C1–C7 decoded through the candidate map
//   fuji settings-check-photos <folder> --settings <file.dat> [--json]   OFFLINE, read-only: what the photos say about the slots
//   fuji settings-session [--round N] [<before.dat> <after.dat>]         OFFLINE: the confirmation session, and its check
//   fuji qualify-usb --qualify-unverified-firmware          the full USB write bar on C7 for new firmware (QualifyCommands.swift)
//   fuji look-counts <folder> [--kept <folder-or-list>] [--json]   OFFLINE, read-only: frames shot (and kept) per film simulation
// Slot writes (write-test, load, set, restore, rename, map-codes) need firmware with verified USB writes
// (CameraCompatibility.usbVerifiedFirmware); other firmware of a known body is read-only until qualified.
// Options: --verbose (log every PTP transaction / BLE step), --timeout <s> (wait for the camera, default 30),
//          --catalog <s> (wait for ImageCaptureCore's catalog, default 15), --backups <dir> (default ./backups)
#if os(macOS)
import CryptoKit
import FujiKit
import Foundation

@MainActor
enum CLI {
    struct Options {
        private(set) var parseError: CameraError?
        var command = "help"
        var positional: [String] = []
        var flags: Set<String> = []
        var values: [String: String] = [:]

        init(_ args: [String]) {
            var it = args.makeIterator()
            var first = true
            let valued: Set<String> = [
                "--slot", "--slots", "--protect", "--seconds", "--name", "--timeout", "--backups", "--recipe", "--catalog", "--profile", "--only", "--out",
                "--record", "--backup", "--kept", "--settings", "--round",
                "--codes", "--snapshot", "--plan", "--review", "--trial", "--variants", "--start", "--repeat",
                "--exposure-index", "--layout", "--photo", "--render-timeout", "--poll-ms", "--since", "--dest",
                "--ssid", "--password", "--interface", "--host", "--port", "--client-state", "--function", "--limit", "--local-ip", "--last",
                "--to", "--model", "--firmware", "--existing", "--base-dr", "--expect-digest",
            ]
            while let a = it.next() {
                // extract emits a recipe. Other commands take a recipe file as input.
                if command == "extract", a == "--recipe" {
                    flags.insert(a)
                } else if valued.contains(a) || a == "--set" {
                    guard let value = it.next(), !value.isEmpty, !value.hasPrefix("--"), value != "-h" else {
                        parseError = .invalid("Missing value for \(a). Nothing was written.")
                        return
                    }
                    if a == "--set" { flags.insert(a); continue } // Repeatable assignments parsed by LiveCLI.
                    guard values[a] == nil else {
                        parseError = .invalid("Duplicate option \(a).")
                        return
                    }
                    values[a] = value
                } else if a.hasPrefix("-") {
                    flags.insert(a == "-v" ? "--verbose" : a)
                } else if first {
                    command = a
                    first = false
                } else {
                    positional.append(a)
                }
            }

            // Even a read can open USB, scan Bluetooth or move the slot cursor.
            // Never silently ignore an offline or redacted-output request.
            if flags.contains("--rehearse"), ![
                "info", "ble-check", "props", "set", "look-live", "look-restore", "map-codes",
                "import-wifi", "qualify-guide", "qualify-usb", "rawconv", "develop", "shoot",
            ].contains(command) {
                parseError = .invalid("This command has no rehearsal. No camera opened.")
            } else if flags.contains(where: { $0.hasPrefix("--rehearse=") || $0.hasPrefix("--report=") }) ||
                      (flags.contains("--report") && command != "info") {
                parseError = .invalid("Use info --report [--rehearse] to preview an identification report.")
            } else if command == "info", !positional.isEmpty || !flags.isSubset(of: ["--json", "--report", "--rehearse", "--verbose"]) ||
                      !Set(values.keys).isSubset(of: ["--timeout", "--catalog", "--backups"]) {
                parseError = .invalid("Use info [--json] or info --report [--rehearse]. No camera opened.")
            }
        }

        var verbose: Bool { flags.contains("--verbose") }
        var timeout: Duration { .seconds(Int(values["--timeout"] ?? "") ?? 30) }
        var backupsDir: String { ((values["--backups"] ?? "backups") as NSString).expandingTildeInPath }
        /// How long to let ImageCaptureCore list the camera after opening the session (default 15 s).
        var catalog: Duration { .seconds(Int(values["--catalog"] ?? "") ?? 15) }
    }

    /// Commands that write to the camera refuse flags they don't know, so a typo or a flag another command takes
    /// (e.g. `load plan.json --dry-run` before load had one) can never turn into a real write.
    static func rejectUnknownFlags(_ o: Options, allowed: Set<String>) throws {
        if let error = o.parseError { throw error }
        let common: Set<String> = ["--verbose", "--timeout", "--catalog", "--backups"]
        let unknown = o.flags.subtracting(allowed).subtracting(common)
            .union(Set(o.values.keys).subtracting(allowed).subtracting(common))
        if !unknown.isEmpty {
            throw CameraError.invalid("\(o.command): unknown option(s) \(unknown.sorted().joined(separator: ", ")); nothing was written")
        }
    }

    /// Distinctive but harmless: DR100 (no ISO floor), clarity 0 (no save pause), plain tones you can check in the
    /// camera's menu. Restore with the backup taken just before.
    static let testLook = Recipe(
        name: "DialIn Test", filmSim: .classicChrome, grain: .weakSmall, colorChrome: .weak, colorChromeFxBlue: .off,
        whiteBalance: .daylight, kelvin: 0, wbShiftR: 2, wbShiftB: -3, dynamicRange: .dr100, highlight: -0.5, shadow: 1,
        color: 1, sharpness: -1, noiseReduction: -2, clarity: 0, why: "fuji write-test")

    static func run(_ args: [String]) async -> Int32 {
        if let help = CLIHelp.resolve(args) {
            print(help.text)
            return help.status
        }
        do {
            if args.first == "recipe-archive" { return RecipeArchiveCommands.run(Array(args.dropFirst())) }
            if args.contains("--lost-reply"), args.first != "shoot" {
                throw CameraError.invalid("Use --lost-reply only with shoot --rehearse.")
            }
            // These parsers own their entire argument list. In particular, --recipe is repeatable
            // for develop. Never interpret a rejected option as a request for hardware.
            if let command = args.first, DevelopCLI.commands.contains(command) {
                return try await DevelopCLI.run(args)
            }
            if let command = args.first, ShootCLI.commands.contains(command) {
                if args.contains("--inspect") {
                    try await TetherInspection.run(args)
                } else {
                    try await ShootCLI.run(args)
                }
                return 0
            }
            let o = Options(args)
            if let error = o.parseError { throw error }
            guard !args.contains("--dry-run") || o.flags.contains("--dry-run") else {
                throw CameraError.invalid("Ambiguous --dry-run. Nothing was written.")
            }
            if o.command == "version" || (o.command == "help" && (o.flags.contains("--version") || o.flags.contains("-V"))) {
                print("fuji \(MCPServer.serverVersion)")
                return 0
            }
            switch o.command {
            case "info": try await info(o)
            case "show", "backup": try await showOrBackup(o)
            case "extract": try extract(o)
            case "diff": return try await diff(o)
            case "recipe-check": return recipeCheck(o)
            case "project": return try project(o)
            case "apply-proposal": return try await applyProposal(o)
            case "mcp":
                guard args == ["mcp"] || args == ["mcp", "--proposal-only"] else {
                    throw CameraError.invalid("Usage: fuji mcp [--proposal-only]")
                }
                return await MCPCLI.run(proposalOnly: o.flags.contains("--proposal-only"))
            case "write-test": try await writeTest(o)
            case "load": try await load(o)
            case "restore": try await restore(o)
            case "settings-get": try await settingsGet(o)
            case "settings-put": try await settingsPut(o)
            case "settings-probe": return try settingsProbe(o)
            case "rename": try await rename(o)
            case _ where SetCLI.commands.contains(o.command): return try await SetCLI.run(args)          // SetCommands.swift
            case "check": return try await check(o) ? 0 : 3
            case "map-codes": try await MapCodesCLI.run(args)                                   // MapCodesCommands.swift
            case "ble-scan": try await bleScan(o)
            case "ble-check": try await bleCheck(o)
            case "ble-backup": try await bleBackup(o)
            case "ble-restore": try await bleRestore(o)
            case _ where ImportCLI.commands.contains(o.command): try await ImportCLI.run(args)   // ImportCommands.swift
            case _ where RawConvCLI.commands.contains(o.command): try await RawConvCLI.run(args) // RawConvCommands.swift
            case _ where LiveCLI.commands.contains(o.command): try await LiveCLI.run(args)       // LiveCommands.swift
            case _ where BLETrialCLI.commands.contains(o.command): return try await BLETrialCLI.run(args) // BLETrialCommands.swift
            case _ where QualifyCLI.commands.contains(o.command): return try await QualifyCLI.run(args)   // QualifyCommands.swift
            case "qualify-guide": return try await QualificationGuide.run(o)
            case _ where LookCountsCLI.commands.contains(o.command): return try LookCountsCLI.run(args)   // LookCountsCommands.swift
            case _ where SettingsMapCLI.commands.contains(o.command): return try SettingsMapCLI.run(args) // SettingsMapCommands.swift
            case "help", "-h", "--help":
                print(usage)
            default:
                print("unknown command \(o.command)\n\n\(usage)")
                return 2
            }
            return 0
        } catch let e as CameraError {
            print("error: \(e.description)")
        } catch let e as FujiBLEError {
            print("error: \(e.description)")
        } catch {
            print("error: \(error)")
        }
        return 1
    }

    static let usage = """
        fuji <command> [options]
          --version, -V              print the fuji version
          info [--json]              model, firmware, USB mode, slot editing yes/no
          info --report [--rehearse]  private preview of an allowlisted USB identification report
          show [backup.json] [--recipes] [--json]
                                     print C1-C7 (live or from a backup JSON), or export clean Recipe[] JSON with --recipes
          extract <photo.jpg|raf> [--name "X"] [--json | --recipe]
                                     OFFLINE, read-only: extract a Fujifilm Recipe from a SOOC JPEG or .RAF MakerNote
          diff [fileA] [fileB] [--json]
                                     diff C1-C7 across banks, live camera vs. JSON, or two JSON files offline
          backup [file]              save C1-C7 as JSON (default backups/slots-<stamp>.json)
          mcp [--proposal-only]       run MCP over stdio, optionally expose only read-only tools
          recipe-archive --help      preserve extended settings, check or convert a recipe offline
          recipe-check <file.json> [--model MODEL [--firmware FW]] [--json]
                                     validate every recipe and plan metadata offline (recipe-check --help)
          project <file> --to slot|rawconv|live|recipe [--strict] [--json]
                                     preview look losses offline (project --help)
          apply-proposal <proposal.json> (--dry-run | --expect-digest SHA256) [--allow-dr-step-down] [--json]
                                     verify offline with --dry-run, otherwise apply reviewed USB writes
          write-test [--slot 7] [--recipe look.json]
                                     back up C1–C7, write a test look into C7, read it back
          load <plan.json> [--slot N | --slots 5,6,7] [--protect 1,2] [--dry-run] [--json]
                                     back up C1–C7, then write looks into C1…CN (or the chosen slots) in one session
          ble-check [--pair] [--name "FujiKit"] [--rehearse] [--json]
                                     read-only Bluetooth GATT fingerprint and backup check (for compatibility reports)
          set --slot N key=value [key=value …] [--dry-run] [--rehearse]
                                     back up C1–C7, change only these settings of C<N> (recipe keys, e.g.
                                     white_balance=Auto), read back, print before → after and the undo (set --help)
          restore <file> [--slot N]  put a slot backup back
          restore <file> --slot N \(USBQualification.flag) [--record old.json]
                                     recover only the tested slot with its private receipt or older native record
          settings-get [file]        download the whole-camera settings file (FUJIFILMX-BACKUP)
          settings-put <file> --i-understand-this-overwrites-every-setting   [--dry-run: show, send nothing]
          rename --slot N --name "X"  change only C<N>'s name (prints the undo command)
          check <expected.json>      compare C1–C7 with a slots JSON (exit 3 on any difference)
          map-codes --slot N [--dry-run] [--only film_sim,white_balance,color,noise_reduction] [--out f.json] [--rehearse]
                                     back up, then map the settings-file codes that aren't confirmed yet through C<N>
                                     (USB slot props), put C<N> back and verify (map-codes --help)
          ble-scan [--seconds 15]    list Fujifilm bodies advertising over Bluetooth
          ble-backup [--pair] [--name "Dial In"] [file]
                                     download the settings file over Bluetooth
          ble-restore <file> --i-understand-this-is-experimental [--profile p.json] [--pair] [--no-verify-after]
                                     (the standard Bluetooth restore unless --profile; docs/FUJIFILM-PROTOCOL.md §3.7)
                                     EXPERIMENTAL Bluetooth restore (profile: python -m fuji_ble.restore_profile)
          import-usb | import-wifi | import-folder | import-photos
                                     copy today's photos to ~/Pictures/Dial In (fuji import-usb --help; IMPORT.md)
          develop <RAFs> --recipe look.json --out dir
                                     plan a batch offline, --rehearse to simulate, --camera for USB (develop --help)
          shoot --rehearse [--lost-reply] | --inspect
                                     simulate one tethered frame or read USB capabilities. Physical shutter disabled.
          rawconv <file.RAF> [--unchanged] [--recipe r.json | --variants v.json] [--out dir]
                                     re-render a RAF in the camera with other looks (D185 only, never C1–C7; rawconv --help)
          props --read [--all | --codes D001,5005] [--json [file]]
                                     READ-ONLY: what the camera advertises and every live prop's value, decoded
          look-live <recipe.json> [--only film_sim,white_balance] [--snapshot f.json] [--dry-run]
                                     apply a look to the CURRENT shooting state (live codes), C1–C7 untouched
          look-restore <snapshot.json> [--dry-run]
                                     undo look-live from its snapshot
          settings-patch <in.dat> --out <out.dat> [--slot N --name "X"] [--set N:key=value] [--allow-hypothesis]
                                     OFFLINE: edit a settings backup, fix its checksum, check the round trip
          settings-patch <in.dat> --out <out.dat> --plan <slot-plan.json> [--allow-inferred] [--allow-hypothesis]
                                     OFFLINE: the same from a whole-slot plan (looks + behaviour fields)
          settings-patch <in.dat> --experimental-xe5 --firmware 1.12 --plan <dial.json> --out <new.dat>
                                     OFFLINE: edit still-photo FS1–FS3 in a separate X-E5 backup
          settings-probe <file.dat> [more.dat …] [--json] [--include-slot-names]
                                     OFFLINE, read-only: header, payload and candidate checksum. X-E5 skips the
                                     X100VI name and checksum-constant checks. Never patches.
          settings-diff <before.dat> <after.dat> [--json] [--include-slot-names]
                                     OFFLINE, read-only: every byte that differs between two settings files, by slot
                                     record or absolute offset, with the candidate label (settings-diff --help)
          settings-map <file.dat> [--json] [--include-slot-names]
                                     OFFLINE, read-only: C1-C7 decoded through the whole candidate map
          settings-map <file.dat> --experimental-xe5 --firmware 1.12 [--slot FS1|FS2|FS3] [--json]
                                     OFFLINE, read-only: X-E5 still-photo film dial positions
          settings-check-photos <folder> --settings <file.dat> [--json]
                                     OFFLINE, read-only: what the photos in a folder record against what the settings
                                     file says each slot holds (settings-check-photos --help)
          settings-session [--round N] [<before.dat> <after.dat>] [--json]
                                     OFFLINE: the confirmation session, seven menu changes per download, and the check
                                     of a round's two downloads
          look-counts <folder> [--kept <folder-or-list>] [--json]
                                     OFFLINE, read-only: frames shot per film simulation in a folder of camera files,
                                     overall and per day, and kept/shot with --kept (look-counts --help)
          qualify-guide              check compatibility without writing. See qualify-guide --help for guided testing.
          qualify-usb \(USBQualification.flag) [--recipe look.json] [--backup f.json] [--out record.json]
          qualify-usb --restart-check --record record.json --backup f.json [\(USBQualification.flag)]
                                     the full USB write bar on C7 for firmware without verified writes (qualify-usb --help)
          ble-trial-prepare | ble-trial-write | ble-trial-check | ble-trial-restore | ble-trial-compare
                                     LAB ONLY: one reviewed Bluetooth single-slot write (ble-trial-write --help);
                                     production Bluetooth writes stay disabled
        options: --verbose  --timeout <s>  --catalog <s>  --backups <dir>
        """

    // MARK: USB

    /// Connect, run `body`, always close the session. `quiet` sends the progress lines to stderr (stdout stays data).
    /// `transport` replaces USB (the `--rehearse` fakes).
    static func withCamera<T: Sendable>(_ o: Options, quiet: Bool = false, requireSlotEditing: Bool = true,
                              transport injected: (any PTPTransport)? = nil,
                              _ body: @MainActor (FujiCamera) async throws -> T) async throws -> T {
        let say: @Sendable (String) -> Void
        if quiet {
            say = { line in FileHandle.standardError.write(Data((line + "\n").utf8)) }
        } else {
            say = { line in print(line) }
        }
        let transport: any PTPTransport
        if let injected {
            transport = injected
            say("REHEARSAL: a pretend X100VI in this process; nothing leaves this Mac")
        } else {
            let usb = ImageCaptureTransport(catalogTimeout: o.catalog)
            if o.verbose { usb.trace = { say("  · \($0)") } }
            transport = usb
            say("looking for the camera on USB (up to \(o.timeout))…")
        }
        let cam = FujiCamera(transport: transport, timing: injected == nil ? .camera : .immediate, log: { say("  \($0)") })
        let t0 = ContinuousClock.now
        do {
            try await cam.connect(timeout: o.timeout, requireSlotEditing: requireSlotEditing)
        } catch {
            await cam.disconnect()
            throw error
        }
        say("\(await cam.model) connected in \(ms(since: t0))")
        do {
            let result = try await body(cam)
            await cam.disconnect()
            return result
        } catch {
            await cam.disconnect()
            throw error
        }
    }

    /// Slot writes need firmware with verified USB writes; other firmware of a known body is refused before any read.
    static func requireVerifiedWrites(_ cam: FujiCamera) async throws {
        try CameraCompatibility.requireUSBWrite(model: await cam.model, firmware: await cam.firmware)
    }

    static func info(_ o: Options) async throws {
        if o.flags.contains("--report") || o.flags.contains("--rehearse") {
            try await identificationReport(o)
            return
        }
        let asJSON = o.flags.contains("--json")
        // Read-only probe: must report bodies without slot editing too (README: older bodies run `fuji info --json`).
        try await withCamera(o, quiet: asJSON, requireSlotEditing: false) { cam in
            let info = await cam.deviceInfo
            let props = Set(info.properties)
            let canEditSlots = await cam.canEditSlots
            let mode = try await cam.usbMode()
            let label = mode.flatMap { [5: "USB TETHER SHOOTING", 6: "USB RAW CONV./BACKUP RESTORE", 8: "webcam"][$0] }
            let block = Array(0xD18C...0xD1A5).map { UInt16($0) }
            let missing = block.filter { !props.contains($0) }

            if asJSON {
                let status: String = switch CameraCompatibility.usbWriteStatus(model: info.model, firmware: info.deviceVersion) {
                case .verified: "verified"
                case .readOnly: "read_only"
                case .unsupported: "unsupported"
                }
                let payload = CameraInfoPayload(
                    manufacturer: info.manufacturer,
                    model: info.model,
                    firmware: info.deviceVersion,
                    serialSuffix: info.serialNumber.isEmpty ? "?" : String(info.serialNumber.suffix(4)),
                    slotEditing: canEditSlots,
                    usbWriteStatus: status,
                    usbModeCode: mode,
                    usbModeLabel: label,
                    propertiesCount: props.count,
                    operationsCount: info.operations.count,
                    slotBlockAdvertised: block.count - missing.count,
                    slotBlockTotal: block.count,
                    missingSlotProps: missing.map { String(format: "%04X", $0) }
                )
                printJSON(payload)
                return
            }

            print("manufacturer \(info.manufacturer) · model \(info.model) · firmware \(info.deviceVersion) · serial \(info.serialNumber.isEmpty ? "?" : "…" + info.serialNumber.suffix(4))")
            print("slot editing: \(canEditSlots ? "yes" : "no") · \(props.count) properties · \(info.operations.count) operations")
            switch CameraCompatibility.usbWriteStatus(model: info.model, firmware: info.deviceVersion) {
            case .verified: print("slot writes: verified on this firmware")
            case .readOnly: print("slot writes: \(CameraCompatibility.readOnlyNotice(firmware: info.deviceVersion)) (qualify-usb --help)")
            case .unsupported: print("slot writes: not supported on this body")
            }
            if let mode {
                print("USB mode (D16E): \(mode) = \(label ?? "unknown")")
            } else {
                print("USB mode (D16E): not readable")
            }
            for id in [FujiProp.tetherCondition, FujiProp.compatibilityCode] {
                if let p = try await cam.readProp(id) {
                    let shown = p.stringValue ?? p.bytes.hexString
                    print("\(String(format: "%04X", id)): \(shown)")
                }
            }
            print("slot block D18C–D1A5 advertised: \(block.count - missing.count)/\(block.count)"
                + (missing.isEmpty ? "" : " (missing: \(missing.map { String(format: "%04X", $0) }.joined(separator: " ")))"))
        }
    }

    static func showOrBackup(_ o: Options) async throws {
        let isShow = o.command == "show"
        let asRecipes = isShow && o.flags.contains("--recipes")
        let asJSON = isShow && o.flags.contains("--json")
        let quiet = asJSON || asRecipes
        let backup: SlotBackup
        if isShow, let file = o.positional.first {
            let url = URL(fileURLWithPath: (file as NSString).expandingTildeInPath)
            backup = try SlotBackup.decode(Data(contentsOf: url))
        } else {
            backup = try await withCamera(o, quiet: quiet) { cam -> SlotBackup in
                let t = ContinuousClock.now
                let b = try await cam.backup()
                if !quiet { print("read \(b.slots.count) slots in \(ms(since: t))") }
                return b
            }
        }
        if asRecipes {
            printJSON(backup.slots.compactMap(\.recipe))
            return
        }
        if asJSON {
            printJSON(CameraShowPayload(backup))
            return
        }
        for s in backup.slots { print(s.showLine) }
        // Image quality and size are stored per slot and never written by fuji: say so when the slots disagree.
        SlotImageQuality.notes(backup.slots).forEach { print($0) }
        if o.command == "backup" {
            let path = try save(backup, to: o.positional.first, o)
            print("saved \(path)")
        }
    }

    /// Offline, read-only: extract a Fujifilm Recipe from a SOOC JPEG or .RAF file's EXIF MakerNote.
    static func extract(_ o: Options) throws {
        guard let file = o.positional.first else {
            throw CameraError.invalid("extract needs a Fujifilm JPEG or .RAF file")
        }
        let url = URL(fileURLWithPath: (file as NSString).expandingTildeInPath)
        let extracted = try ExifReader.extractRecipe(from: url, name: o.values["--name"])
        if o.flags.contains("--json") {
            printJSON(extracted)
            return
        }
        if o.flags.contains("--recipe") {
            guard let recipe = extracted.recipe else {
                throw CameraError.invalid("Could not build a Recipe from \(url.lastPathComponent): " + extracted.warnings.joined(separator: "; "))
            }
            for w in extracted.warnings {
                if let d = "warning: \(w)\n".data(using: .utf8) { FileHandle.standardError.write(d) }
            }
            for u in extracted.unmappedTags {
                if let d = "unmapped: \(u)\n".data(using: .utf8) { FileHandle.standardError.write(d) }
            }
            printJSON(recipe)
            return
        }
        let meta = [extracted.cameraModel, extracted.captured].compactMap { $0 }.joined(separator: " · ")
        if !meta.isEmpty { print("\(url.lastPathComponent) (\(meta))") }
        if let r = extracted.recipe {
            let wb = r.whiteBalance == .kelvin ? "Kelvin \(r.kelvin)K" : r.whiteBalance.rawValue
            print("  \"\(r.slotName)\" — \(r.filmSim.rawValue), \(r.dynamicRange.rawValue), WB \(wb) R\(r.wbShiftR) B\(r.wbShiftB)")
            print("  Grain \(r.grain.rawValue) · CC \(r.colorChrome.rawValue) · CC Blue \(r.colorChromeFxBlue.rawValue) · H\(r.highlight) S\(r.shadow) C\(r.color) Sh\(r.sharpness) NR\(r.noiseReduction) Cl\(r.clarity)")
        } else {
            print("  No complete Recipe could be extracted.")
        }
        if let wc = extracted.monoWarmCool, let mg = extracted.monoMagentaGreen, wc != 0 || mg != 0 {
            print("  Mono tint: WC \(wc), MG \(mg)")
        }
        if let drp = extracted.dRangePriority {
            print("  D-Range Priority: \(drp)")
        }
        for w in extracted.warnings { print("  warning: \(w)") }
        for u in extracted.unmappedTags { print("  unmapped tag: \(u)") }
    }

    /// Diff C1-C7 across banks on camera, compare live camera vs. a JSON file, or diff two JSON files offline.
    static func diff(_ o: Options) async throws -> Int32 {
        let asJSON = o.flags.contains("--json")
        if o.positional.count >= 2 {
            let fileA = o.positional[0]
            let fileB = o.positional[1]
            let a = try CLIRecipeInput.fields(fileA)
            let b = try CLIRecipeInput.fields(fileB)
            let res = SlotDiff.compare(before: a, after: b, sourceA: fileA, sourceB: fileB)
            if asJSON { printJSON(res) } else { print(res.formattedText()) }
            return res.identical ? 0 : 3
        }
        // Reject a mismatched local input before USB discovery or moving the slot cursor.
        let target = try o.positional.first.map(CLIRecipeInput.fields)
        let backup = try await withCamera(o, quiet: asJSON) { cam -> SlotBackup in
            try await cam.backup()
        }
        let liveFields = backup.slots.map(SlotFields.init(snapshot:))
        if let targetFile = o.positional.first, let target {
            let res = SlotDiff.compare(before: liveFields, after: target, sourceA: "\(backup.model) (live)", sourceB: targetFile)
            if asJSON { printJSON(res) } else { print(res.formattedText()) }
            return res.identical ? 0 : 3
        }
        let cross = SlotDiff.acrossSlots(liveFields)
        if asJSON { printJSON(cross) } else { print(cross.formattedText()) }
        return 0
    }

    static func printJSON<T: Encodable>(_ value: T) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if let data = try? enc.encode(value), let str = String(data: data, encoding: .utf8) {
            print(str)
        }
    }

    /// A saved file is only an undo if restore will accept it for every target.
    static func requireUndo(_ backup: SlotBackup, for targets: [Int], recipes: [Int: Recipe] = [:]) throws {
        guard backup.hasCameraIdentity else {
            throw CameraError.invalid("The camera identity is incomplete. Nothing was written.")
        }
        try SlotBackup.validateTargets(backup.slots.map(\.slot), protected: [])
        for target in targets {
            guard let entry = backup.slots.first(where: { $0.slot == target }) else {
                throw CameraError.invalid("Could not back up C\(target) for restore. Nothing was written.")
            }
            let writes = recipes[target].map { SlotEncoder.writes(for: $0, base: entry.rawProps, model: backup.model) }
            try entry.requireLosslessRestore(for: backup.model, covering: writes)
        }
    }

    static func writeTest(_ o: Options) async throws {
        try rejectUnknownFlags(o, allowed: ["--slot", "--recipe", "--name"])
        guard o.positional.isEmpty, let slot = Int(o.values["--slot"] ?? "7"), (1...7).contains(slot) else { throw CameraError.invalid("--slot must be 1–7") }
        var look = testLook
        if let file = o.values["--recipe"] {
            look = try Recipe.single(from: CLIRecipeInput.read(file), pathLabel: file)
        }
        if let name = o.values["--name"] { look.name = name }
        try look.validate()
        print("test look for C\(slot): \"\(look.slotName)\" — \(look.filmSim.rawValue), \(look.dynamicRange.rawValue), WB \(look.whiteBalance.rawValue) R\(look.wbShiftR) B\(look.wbShiftB), H\(look.highlight) S\(look.shadow) C\(look.color)")
        try await withCamera(o) { cam in
            try await requireVerifiedWrites(cam)
            try CameraCompatibility.requireRecipe(look, model: await cam.model)
            // 1. Safety net first: every slot, saved before anything changes.
            let t = ContinuousClock.now
            let backup = try await cam.backup()
            try requireUndo(backup, for: [slot], recipes: [slot: look])
            guard let before = backup.slots.first(where: { $0.slot == slot }) else { throw CameraError.invalid("Missing C\(slot)") }
            let path = try save(backup, to: nil, o)
            print("backed up \(backup.slots.count) slots in \(ms(since: t)) → \(path)")
            print("before: \(before.line)")
            // 2. Write.
            let skip = CameraCompatibility.unwritableSlotProps(model: await cam.model)
            let plan = SlotEncoder.plan(slot: slot, recipe: look, base: before.rawProps).filter { !skip.contains($0.propID) }
            print("plan (\(plan.count) SetDevicePropValue): " + plan.map(\.description).joined(separator: " "))
            let tw = ContinuousClock.now
            let report = try await cam.writeChecked(before, recipe: look)
            print("wrote in \(ms(since: tw)): " + (report.isClean
                ? "CLEAN, every prop read back identical"
                : "WITH NOTES (\(report.rejected.count) refused, \(report.mismatched.count) didn't stick; see the line above)"))
            // 3. Read back what the camera now holds.
            let after = try await cam.readSlot(slot)
            print("after:  \(after.line)")
            print("""

                Next: unplug, press Q / turn to C\(slot), check the name and values in the menu; power-cycle and check again
                (does it stick? does C\(slot) show as modified/unsaved?).
                Undo: fuji restore \(path) --slot \(slot)
                """)
        }
    }

    private static func parseSlotList(_ raw: String, flag: String) throws -> [Int] {
        let parts = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !parts.isEmpty else { throw CameraError.invalid("\(flag) needs one or more slot numbers (1–7)") }
        var out: [Int] = []
        for p in parts {
            guard let n = Int(p), (1...7).contains(n) else {
                throw CameraError.invalid("\(flag): \"\(p)\" is not a valid slot (1–7)")
            }
            out.append(n)
        }
        return out
    }

    private struct LoadJSONPayload: Codable {
        struct SlotOutcome: Codable {
            let slot: Int
            let name: String
            let filmSim: String
            let clean: Bool?
            let notes: [String]?

            enum CodingKeys: String, CodingKey {
                case slot, name, clean, notes
                case filmSim = "film_sim"
            }
        }
        let dryRun: Bool
        let backupPath: String?
        let model: String?
        let protectedSlots: [Int]
        let slots: [SlotOutcome]

        enum CodingKeys: String, CodingKey {
            case model, slots
            case dryRun = "dry_run"
            case backupPath = "backup_path"
            case protectedSlots = "protected_slots"
        }
    }

    /// Write a whole day plan (a single recipe, bare array, {"looks":[…]}, or {"plan":{"looks":[…]}}) into C1…CN
    /// or specific target slots (`--slot` / `--slots`) while refusing to overwrite `--protect` slots.
    static func load(_ o: Options, transport: (any PTPTransport)? = nil) async throws {
        try rejectUnknownFlags(o, allowed: ["--dry-run", "--slot", "--slots", "--protect", "--json"])
        guard o.positional.count == 1, let file = o.positional.first else { throw CameraError.invalid("load needs one plan .json") }
        guard o.values["--slots"] == nil || o.values["--slot"] == nil else {
            throw CameraError.invalid("Choose either --slot or --slots. Nothing was written.")
        }
        let looks = try SlotDiff.parseRecipes(from: CLIRecipeInput.read(file),
                                              pathLabel: file, rejectOverflow: true)
        for look in looks { try look.validate() }

        let targetSlots: [Int]
        if let raw = o.values["--slots"] ?? o.values["--slot"] {
            targetSlots = try parseSlotList(raw, flag: o.values["--slots"] != nil ? "--slots" : "--slot")
            guard targetSlots.count == looks.count else {
                throw CameraError.invalid("got \(targetSlots.count) target slot(s) for \(looks.count) recipe(s); counts must match. Nothing was written.")
            }
        } else {
            targetSlots = Array(1...looks.count)
        }
        let protectedSlots: Set<Int>
        if let rawProtect = o.values["--protect"] {
            protectedSlots = Set(try parseSlotList(rawProtect, flag: "--protect"))
        } else {
            protectedSlots = []
        }
        try SlotBackup.validateTargets(targetSlots, protected: protectedSlots)
        let placements = zip(targetSlots, looks).map { (slot: $0, look: $1) }
        let asJSON = o.flags.contains("--json")

        if o.flags.contains("--dry-run") {
            if asJSON {
                printJSON(LoadJSONPayload(
                    dryRun: true, backupPath: nil, model: nil, protectedSlots: protectedSlots.sorted(),
                    slots: placements.map { .init(slot: $0.slot, name: $0.look.slotName, filmSim: $0.look.filmSim.rawValue, clean: nil, notes: nil) }
                ))
            } else {
                for p in placements {
                    print("C\(p.slot) \"\(p.look.slotName)\" — \(p.look.filmSim.rawValue), \(p.look.dynamicRange.rawValue), WB \(p.look.whiteBalance.rawValue) R\(p.look.wbShiftR) B\(p.look.wbShiftB), H\(p.look.highlight) S\(p.look.shadow) C\(p.look.color)")
                }
                let list = targetSlots.map { "C\($0)" }.joined(separator: ", ")
                print("dry run: would back up all slots, then write \(list). No camera contacted.")
            }
            return
        }
        if !asJSON {
            for p in placements {
                print("C\(p.slot) \"\(p.look.slotName)\" — \(p.look.filmSim.rawValue), \(p.look.dynamicRange.rawValue), WB \(p.look.whiteBalance.rawValue) R\(p.look.wbShiftR) B\(p.look.wbShiftB), H\(p.look.highlight) S\(p.look.shadow) C\(p.look.color)")
            }
        }
        try await withCamera(o, quiet: asJSON, transport: transport) { cam in
            try await requireVerifiedWrites(cam)
            let model = await cam.model
            for look in looks { try look.validate(for: model) }
            let t = ContinuousClock.now
            let backup = try await cam.backup()
            try requireUndo(backup, for: targetSlots, recipes: Dictionary(uniqueKeysWithValues: zip(targetSlots, looks)))
            let path = try save(backup, to: nil, o)
            if !asJSON { print("backed up \(backup.slots.count) slots in \(ms(since: t)) → \(path)") }
            let tw = ContinuousClock.now
            var clean = 0
            var outcomes: [LoadJSONPayload.SlotOutcome] = []
            for p in placements {
                guard let before = backup.slots.first(where: { $0.slot == p.slot }) else { throw CameraError.invalid("Missing backup.") }
                let report = try await cam.writeChecked(before, recipe: p.look)
                if report.isClean { clean += 1 }
                let notes = report.rejected + report.mismatched
                outcomes.append(.init(slot: p.slot, name: p.look.slotName, filmSim: p.look.filmSim.rawValue,
                                      clean: report.isClean, notes: notes.isEmpty ? nil : notes))
                if !asJSON {
                    print("C\(p.slot) \(report.isClean ? "OK" : "NOTES: " + notes.joined(separator: "; "))")
                }
            }
            if asJSON {
                printJSON(LoadJSONPayload(dryRun: false, backupPath: path, model: model, protectedSlots: protectedSlots.sorted(), slots: outcomes))
            } else {
                let list = targetSlots.map { "C\($0)" }.joined(separator: ", ")
                print("wrote \(placements.count) slot(s) in \(ms(since: tw)) · \(clean)/\(placements.count) clean")
                print("\nUnplug, press Q, turn through \(list). Undo everything: fuji restore \(path)")
            }
        }
    }

    static func restore(_ o: Options, transport: (any PTPTransport)? = nil) async throws {
        try rejectUnknownFlags(o, allowed: ["--slot", "--record", USBQualification.flag])
        let only = try o.values["--slot"].map { raw in
            guard let slot = Int(raw), (1...7).contains(slot) else {
                throw CameraError.invalid("Invalid --slot '\(raw)' (expected 1–7). Nothing was written.")
            }
            return slot
        }
        guard o.positional.count == 1, let file = o.positional.first else { throw CameraError.invalid("restore needs one backup file") }
        let path = (file as NSString).expandingTildeInPath
        let bytes = try Data(contentsOf: URL(fileURLWithPath: path))
        let backup = try SlotBackup.decode(bytes)
        let recovery = o.flags.contains(USBQualification.flag)
            && CameraCompatibility.usbWriteStatus(model: backup.model, firmware: backup.firmware) == .readOnly
        if recovery {
            try QualificationRecovery.check(backup, bytes: bytes, path: path, slot: only, recordPath: o.values["--record"])
        } else if o.values["--record"] != nil {
            throw CameraError.invalid("--record is only for interrupted qualification on unverified firmware.")
        }
        try SlotBackup.validateTargets(backup.slots.map(\.slot), protected: [])
        let slots = backup.slots.filter { only == nil || $0.slot == only }
        guard !slots.isEmpty else { throw CameraError.invalid("no matching slots in \(file)") }
        for slot in slots where !slot.isComplete(for: backup.model) {
            throw CameraError.invalid("Incomplete backup for C\(slot.slot). Nothing was written.")
        }
        print("restoring \(slots.map { "C\($0.slot)" }.joined(separator: ", ")) from \(file) (\(backup.model), \(backup.at))")
        try await withCamera(o, transport: transport) { cam in
            let info = await cam.deviceInfo
            try CameraCompatibility.requireUSBWrite(model: info.model, firmware: info.deviceVersion,
                                                    qualifying: recovery)
            try backup.requireSameCamera(as: SlotBackup(model: info.model, serial: info.serialNumber, firmware: info.deviceVersion, slots: []))
            // Save current slots before overwriting so even `fuji restore` is reversible (docs/SAFETY.md).
            let t = ContinuousClock.now
            let before = try await cam.backup()
            try requireUndo(before, for: slots.map(\.slot))
            if recovery {
                try USBQualification.requireRestorableBank(before, target: backup.slots.count)
            }
            let beforePath = try save(before, to: "\(o.backupsDir)/slots-before-restore-\(SlotBackup.fileStamp()).json", o)
            print("backed up \(before.slots.count) current slots in \(ms(since: t)) → \(beforePath)")
            let reports = try await cam.restore(slots, checking: before.slots)
            guard reports.allSatisfy(\.isClean) else { throw CameraError.invalid("Restore incomplete. See above and compare with \(beforePath).") }
            if recovery {
                var expected = before.slots
                expected[expected.count - 1] = slots[0]
                let differences = USBQualification.differences(expected, try await cam.readExistingSlots())
                guard differences.isEmpty else {
                    throw CameraError.invalid("Recovery not verified. Inspect \(differences.joined(separator: ", ")) against \(beforePath).")
                }
            }
            print("restored cleanly")
        }
    }

    static func settingsGet(_ o: Options) async throws {
        // The whole-camera backup (GetObject 0) doesn't use the slot block, so it works on bodies without it (X-T4).
        try await withCamera(o, requireSlotEditing: false) { cam in
            let t = ContinuousClock.now
            let file = try await cam.getSettingsFile()
            let header = SettingsFileHeader(file)
            let path = o.positional.first ?? "\(o.backupsDir)/settings-\(SlotBackup.fileStamp()).dat"
            try savePrivateDurable(file, to: path)
            let magic = String(decoding: file.prefix(16), as: UTF8.self)
            print("\(file.count) bytes in \(ms(since: t)) · magic \"\(magic)\" · model \"\(header.model)\""
                + (header.magicOK ? " · payload 0x\(String(header.payloadStart, radix: 16))+\(header.payloadLength) (\(header.lengthConsistent ? "consistent" : "INCONSISTENT"))" : ""))
            print("saved \(path)")
        }
    }

    static func settingsPut(_ o: Options) async throws {
        try rejectUnknownFlags(o, allowed: ["--dry-run", "--i-understand-this-overwrites-every-setting"])
        guard o.positional.count == 1, let file = o.positional.first else { throw CameraError.invalid("settings-put needs a .dat file") }
        let data = try Data(contentsOf: URL(fileURLWithPath: file))
        let h = try FujiCamera.restoreHeader(data)
        print("\(file): \(data.count) bytes · sha256 \(sha256Hex(data).prefix(16))… · \(h.model) serial …\(h.serial.suffix(4)) · v\(h.version)")
        let names = SettingsFileNames.read(data)
        if !names.isEmpty { print("slot names in the file: " + names.enumerated().map { "C\($0.offset + 1) \"\($0.element)\"" }.joined(separator: " · ")) }
        if o.flags.contains("--dry-run") {
            print("DRY RUN: nothing sent. Power-cycle the camera, USB RAW CONV./BACKUP RESTORE, then re-run without --dry-run as the FIRST thing.")
            return
        }
        guard o.flags.contains("--i-understand-this-overwrites-every-setting") else {
            throw CameraError.invalid("This replaces EVERY camera setting. Power-cycle the camera, then re-run with --i-understand-this-overwrites-every-setting")
        }
        try await withCamera(o) { cam in
            let model = await cam.model
            guard !model.isEmpty, model == h.model else {
                throw CameraError.invalid("this file is from a \(h.model) but the camera is a \(model)")
            }
            let t = ContinuousClock.now
            try await cam.putSettingsFile(data)
            print("camera accepted the file in \(ms(since: t)). Power-cycle it, then: fuji show (and settings-get to diff).")
        }
    }

    /// Change only one slot's name: two settings files that differ in exactly one known field pin the checksum.
    static func rename(_ o: Options) async throws {
        try rejectUnknownFlags(o, allowed: ["--slot", "--name"])
        guard o.positional.isEmpty else { throw CameraError.invalid("rename takes only --slot and --name") }
        guard let slot = o.values["--slot"].flatMap(Int.init), (1...7).contains(slot) else { throw CameraError.invalid("rename needs --slot 1–7") }
        guard let name = o.values["--name"] else { throw CameraError.invalid("rename needs --name \"New name\"") }
        guard !name.isEmpty, name.utf8.count <= 25, name.utf8.allSatisfy({ (32...126).contains($0) }) else {
            throw CameraError.invalid("slot name must be 1–25 plain ASCII characters")
        }
        try await withCamera(o) { cam in
            try await requireVerifiedWrites(cam)
            let backup = try await cam.backup()
            try requireUndo(backup, for: [slot])
            let path = try save(backup, to: nil, o)
            print("undo: fuji restore \(path) --slot \(slot)")
            guard let original = backup.slots.first(where: { $0.slot == slot }) else { throw CameraError.invalid("Missing C\(slot)") }
            let (old, now) = try await cam.renameSlot(slot, to: name, checking: original)
            print(now == name ? "C\(slot): \"\(old)\" → \"\(now)\" (read back OK)" : "C\(slot): wrote \"\(name)\" but it reads back \"\(now)\"")
        }
    }

    /// Compare the camera's C1–C7 with a slots JSON (only the props the JSON lists; grain 1 = 6/7 = Off).
    static func check(_ o: Options) async throws -> Bool {
        guard let file = o.positional.first else { throw CameraError.invalid("check needs an expected slots .json") }
        let expected = try SlotBackup.decode(Data(contentsOf: URL(fileURLWithPath: file)))
        let actual = try await withCamera(o) { cam in try await cam.readAll() }
        var allOK = true
        for want in expected.slots {
            guard let got = actual.first(where: { $0.slot == want.slot }) else {
                print("C\(want.slot) missing on camera")
                allOK = false
                continue
            }
            var diffs: [String] = []
            if !want.name.isEmpty && want.name != got.name { diffs.append("name \"\(got.name)\" (want \"\(want.name)\")") }
            let have = Dictionary(got.props.map { ($0.id, $0.hex) }, uniquingKeysWith: { a, _ in a })
            for p in want.props {
                guard let h = have[p.id] else { diffs.append(String(format: "%04X missing", p.id)); continue }
                let grainOffValues = ["0100", "0600", "0700"]
                let grainOff = p.id == Int(FujiProp.grain) && grainOffValues.contains(p.hex) && grainOffValues.contains(h)
                if h != p.hex && !grainOff { diffs.append(String(format: "%04X ", p.id) + "\(h) (want \(p.hex))") }
            }
            allOK = allOK && diffs.isEmpty
            print("C\(want.slot) \"\(got.name)\": " + (diffs.isEmpty ? "OK (\(want.props.count) props)" : "DIFFERS: " + diffs.joined(separator: ", ")))
        }
        print(allOK ? "every listed prop matches" : "differences above")
        return allOK
    }

    // MARK: BLE

    static func bleScan(_ o: Options) async throws {
        let seconds = Int(o.values["--seconds"] ?? "15") ?? 15
        let link = FujiBluetoothLink(log: { line in if o.verbose { print("  · \(line)") } })
        print("scanning \(seconds) s for Fujifilm bodies (company 0x04D8)…")
        let found = try await link.scan(for: .seconds(seconds))
        if found.isEmpty {
            print("none heard. Camera on, Bluetooth ON (MENU › NETWORK/USB SETTING › Bluetooth settings)? A body connected to FUJIFILM's app on a phone doesn't advertise.")
        }
        for s in found {
            print("\(s.name)  rssi \(s.rssi) dBm  \(s.advert.kind.rawValue)  tag \(s.advert.tag)\(s.advert.token.map { "  token \($0.hexString)" } ?? "")  id \(s.id)")
        }
    }

    static func bleCheck(_ o: Options) async throws {
        let asJSON = o.flags.contains("--json")
        let rehearse = o.flags.contains("--rehearse")
        let pairing = o.flags.contains("--pair")
        let camera: any FujiBLECamera
        if rehearse {
            camera = FakeFujiBLECamera()
        } else {
            camera = FujiBluetoothLink(clientName: o.values["--name"] ?? "FujiKit", log: { msg in
                if !asJSON { print("  · \(msg)") }
            })
        }
        if !asJSON {
            if rehearse {
                print("REHEARSAL: running read-only Camera Check against a simulated BLE body")
            } else if pairing {
                print("On camera: CONNECTION SETTING › Bluetooth SETTINGS › PAIRING REGISTRATION")
            }
        }
        let report = try await CameraCheck.run(
            on: camera,
            pairing: pairing || rehearse,
            timing: rehearse ? .immediate : .real,
            onStep: { step in
                guard !asJSON else { return }
                switch step {
                case .connecting: print("connecting over Bluetooth…")
                case .identity: print("reading model & firmware…")
                case .fingerprint: print("fingerprinting GATT table…")
                case .backingUp(let bytes) where bytes == 0: print("downloading read-only settings backup…")
                case .parsing: print("checking header & checksum…")
                default: break
                }
            }
        )
        if asJSON {
            printJSON(report)
            return
        }
        print("model \(report.model ?? "?") · firmware \(report.firmware ?? "?") · BLE profile \(report.profile.rawValue)")
        print("GATT: \(report.characteristicCount) characteristics · fingerprint \(report.fingerprint.prefix(16))… · backup=\(report.hasBackup) restore=\(report.hasRestore) file=\(report.hasFileService)")
        if let size = report.fileSize {
            print("backup: \(size) bytes · checksum \(report.transferChecksumOK == true ? "OK" : "BAD") · magicOK=\(report.magicOK) · modelOK=\(report.modelOK)")
        }
        if let problem = report.backupProblem { print("backup note: \(problem)") }
        if let problem = report.layoutProblem { print("layout note: \(problem)") }
        if let c1 = report.c1Sentence { print(c1) }
        print(report.readinessText)
        if !report.blockedWrites.isEmpty {
            print("blocked writes: \(report.blockedWrites.joined(separator: ", "))")
        }
    }

    static func bleBackup(_ o: Options) async throws {
        if BLETrialCLI.fujifilmUSBAttached() == true {
            throw CameraError.invalid("a Fujifilm camera is attached over USB; with its cable in, the camera answers Bluetooth backups busy. Unplug the cable from the camera, then run this again")
        }
        let link = FujiBluetoothLink(clientName: o.values["--name"] ?? "Dial In", log: { print("  · \($0)") })
        let pairing = o.flags.contains("--pair")
        if pairing {
            print("pairing: open camera \(FujiBLE.pairingMenu) and leave it open. Firmware 1.30+ shows a six-digit code: confirm the same code on the camera and this Mac; the camera then drops the link once and this tool reconnects. Older firmware registers without a code.")
        }
        let reg = try await link.connect(pairing: pairing)
        let id = await link.identity()
        print("registered (\(reg.mode)) · \(id["device_name"] ?? "?") model \(id["model"] ?? "?") firmware \(id["firmware"] ?? "?") · \(reg.subscribed.count) notifications")
        let t = ContinuousClock.now
        let result = try await link.backupSettings { bytes in
            if bytes % 4096 < 120 { print("  \(bytes) bytes…") }
        }
        let path = o.positional.first ?? "\(o.backupsDir)/ble-settings-\(SlotBackup.fileStamp()).dat"
        try savePrivateDurable(result.data, to: path)
        if result.compressed {
            try savePrivateDurable(result.wireData, to: path + ".wire.zlib")
            print("preserved compressed wire file: \(path).wire.zlib (\(result.wireData.count) bytes; transport checksum applies to these bytes)")
        }
        let h = result.header
        print("""
            \(result.name): \(result.data.count) bytes (camera said \(result.reportedSize.map(String.init) ?? "?")) in \(ms(since: t))
              transfer checksum \(result.checksumOK == true ? "OK" : result.checksumOK == false ? "BAD" : "not sent"), \(result.chunks) chunks (\(result.seqReport))
              header: \(h.magicOK ? "FUJIFILMX-BACKUP v\(h.version) model \(h.model) payload 0x\(String(h.payloadStart, radix: 16))+\(h.payloadLength) (\(h.lengthConsistent ? "consistent" : "INCONSISTENT"))" : "no FUJIFILMX-BACKUP magic (first bytes \(result.data.prefix(16).hexString))")
            saved \(path)
            Compare with the USB copy: cmp \(path) <settings-get file>
            """)
    }

    static func bleRestore(_ o: Options) async throws {
        try rejectUnknownFlags(o, allowed: ["--i-understand-this-is-experimental", "--profile", "--pair", "--name", "--no-verify-after"])
        guard o.positional.count == 1, let file = o.positional.first else { throw CameraError.invalid("ble-restore needs a settings .dat file") }
        guard o.flags.contains("--i-understand-this-is-experimental") else {
            throw CameraError.invalid("Bluetooth restore is EXPERIMENTAL and replaces every setting. Re-run with --i-understand-this-is-experimental")
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: file))
        var profile: FujiBLEFlows.RestoreProfile?
        if let profilePath = o.values["--profile"] {
            let p = try FujiBLEFlows.RestoreProfile.decode(Data(contentsOf: URL(fileURLWithPath: profilePath)))
            print("profile: \(p.source)\(p.captured ? " [CAPTURED]" : " [INFERRED]")")
            print("file: \(data.count) bytes, sha256 \(sha256Hex(data).prefix(16))…, \(p.frames(data).count) frames of \(p.chunkSize) bytes")
            profile = p
        } else {
            print("protocol: standard Bluetooth restore (RESTORE_REQUEST f1897eb9, 128-byte frames, each acknowledged)")
            print("file: \(data.count) bytes, sha256 \(sha256Hex(data).prefix(16))…, \(FujiBLE.restoreFrames(data).count) frames")
        }
        let link = FujiBluetoothLink(clientName: o.values["--name"] ?? "Dial In", log: { print("  · \($0)") })
        if o.flags.contains("--pair") { try await link.connect(pairing: true) }
        let dir = o.backupsDir
        let t = ContinuousClock.now
        let result = try await link.restoreSettings(
            data, profile: profile, experimental: true, verifyAfter: !o.flags.contains("--no-verify-after"),
            onSafetyBackup: { safety in
                let path = "\(dir)/ble-safety-\(SlotBackup.fileStamp()).dat"
                try savePrivateDurable(safety, to: path)
                print("safety backup saved: \(path) (\(safety.count) bytes)")
            },
            progress: { done, total in if done % 50 == 0 || done == total { print("  \(done)/\(total) frames") } })
        print("sent \(result.framesSent) frames in \(ms(since: t)); final state \(result.finalState?.hexString ?? "none (assume NOT applied)")"
            + (result.verifiedIdentical.map { $0 ? "; the camera now serves exactly this file" : "; the camera's file differs (see log)" } ?? ""))
        print("Prove it: power-cycle the camera; check C1–C7; over USB: fuji settings-get, then correlate diff.")
    }

    /// Read-only structure of settings files Dial In may not have mapped: never decodes slots as looks, never patches.
    static func settingsProbe(_ o: Options) throws -> Int32 {
        guard !o.positional.isEmpty else { throw CameraError.invalid("settings-probe needs one or more settings .dat files") }
        let names = o.flags.contains("--include-slot-names")
        let probes = try o.positional.map { FujiSettingsFile.probe(try Data(contentsOf: URL(fileURLWithPath: $0)), includeNames: names) }
        if o.flags.contains("--json") {
            let e = JSONEncoder()
            e.outputFormatting = [.prettyPrinted, .sortedKeys]
            print(String(decoding: try e.encode(probes), as: UTF8.self))
            return 0
        }
        for (file, p) in zip(o.positional, probes) {
            print("\(file): \(p.size) bytes · " + (p.magicOK ? "FUJIFILMX-BACKUP v\(p.version) model \(p.model.isEmpty ? "?" : p.model)" : "no FUJIFILMX-BACKUP magic")
                + " · payload 0x\(String(p.payloadStart, radix: 16, uppercase: true))+\(p.payloadLength) (\(p.lengthConsistent ? "consistent" : "INCONSISTENT"))")
            if p.model == "X-E5" {
                print("  C1–C7 layout unavailable")
            } else {
                print("  layout: \(p.layout ?? "not mapped yet")")
            }
            if let offset = p.checksumOffset, let stored = p.checksumStored {
                var line = String(format: "  checksum @0x%X: stored 0x%04X", offset, stored)
                if let k = p.checksumConstant, let high = p.checksumHighHalf, let sum = p.payloadSum16 {
                    line += String(format: " (high half 0x%04X), payload sum 0x%04X, K = 0x%04X", high, sum, k)
                }
                print(line)
            }
            for r in p.records {
                print(String(format: "  record %d @0x%X: name @0x%X ", r.slot, r.anchor, r.nameOffset)
                    + (r.zeroPaddedASCII ? "zero-padded ASCII, \(r.nameLength) chars" : "NOT a zero-padded ASCII name")
                    + (r.name.map { " \"\($0)\"" } ?? ""))
            }
            for n in p.notes { print("  note: \(n)") }
        }
        if let agreement = FujiSettingsFile.probeChecksumAgreement(probes) { print(agreement) }
        print("Read-only probe: nothing was decoded as a look, patched or sent. A probe never authorizes a write.")
        return 0
    }

    // MARK: Helpers

    nonisolated static func makeParentSync(_ path: String) throws {
        try FileManager.default.createDirectory(at: URL(fileURLWithPath: path).deletingLastPathComponent(), withIntermediateDirectories: true)
    }

    static func sha256Hex(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }

    static func save(_ backup: SlotBackup, to file: String?, _ o: Options) throws -> String {
        let path = file ?? "\(o.backupsDir)/slots-\(SlotBackup.fileStamp()).json"
        try savePrivateDurable(backup.jsonData(), to: path)
        return path
    }

    static func makeParent(_ path: String) throws {
        let dir = URL(fileURLWithPath: path).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    static func ms(since start: ContinuousClock.Instant) -> String {
        let d = ContinuousClock.now - start
        return "\(d.components.seconds * 1000 + d.components.attoseconds / 1_000_000_000_000_000)ms"
    }
}

// ImageCaptureCore delivers its callbacks through the main run loop, so keep it spinning and run the async CLI on
// the main actor (whose jobs the run loop also drains).
Task { @MainActor in
    let code = await CLI.run(Array(CommandLine.arguments.dropFirst()))
    exit(code)
}
CFRunLoopRun()
#else
print("fuji runs on macOS only")
#endif

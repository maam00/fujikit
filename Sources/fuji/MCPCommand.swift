// MCPCommand: `fuji mcp` stdio Model Context Protocol server for Claude Code, Codex, Claude Desktop, and Cursor.
#if os(macOS)
import Darwin
import Foundation
import FujiKit

enum MCPCLI {
    static func run(proposalOnly: Bool) async -> Int32 {
        let tools = proposalOnly ? MCPServer.proposalOnlyTools : MCPServer.defaultTools
        let server = MCPServer(tools: tools, executor: LiveMCPExecutor())
        // Line-oriented JSON-RPC 2.0 over stdin/stdout; all diagnostics go to stderr.
        while let line = readLine(strippingNewline: true) {
            if let response = await server.handleLine(line) {
                let out = response + "\n"
                if let data = out.data(using: .utf8) {
                    FileHandle.standardOutput.write(data)
                }
            }
        }
        return 0
    }
}

/// Structured info payload shared by `fuji info --json` and MCP `fuji_info`.
struct CameraInfoPayload: Codable, Sendable {
    let manufacturer: String
    let model: String
    let firmware: String
    let serialSuffix: String
    let slotEditing: Bool
    let usbWriteStatus: String
    let usbModeCode: Int?
    let usbModeLabel: String?
    let propertiesCount: Int
    let operationsCount: Int
    let slotBlockAdvertised: Int
    let slotBlockTotal: Int
    let missingSlotProps: [String]

    enum CodingKeys: String, CodingKey {
        case manufacturer, model, firmware
        case serialSuffix = "serial_suffix"
        case slotEditing = "slot_editing"
        case usbWriteStatus = "usb_write_status"
        case usbModeCode = "usb_mode_code"
        case usbModeLabel = "usb_mode_label"
        case propertiesCount = "properties_count"
        case operationsCount = "operations_count"
        case slotBlockAdvertised = "slot_block_advertised"
        case slotBlockTotal = "slot_block_total"
        case missingSlotProps = "missing_slot_props"
    }
}

struct CameraShowPayload: Codable, Sendable {
    let model: String
    let firmware: String?
    let at: String
    let slots: [SlotFields]
    /// Plain lines about the slots as a set (image quality or size not the same in every slot). Left out when empty.
    let notes: [String]?

    init(_ backup: SlotBackup) {
        model = backup.model
        firmware = backup.firmware
        at = backup.at
        slots = backup.slots.map(SlotFields.init(snapshot:))
        let found = SlotImageQuality.notes(backup.slots)
        notes = found.isEmpty ? nil : found
    }
}

struct LiveMCPExecutor: MCPToolExecutor {
    func call(name: String, arguments: [String: JSONValue]) async throws -> MCPToolResult {
        switch name {
        case "fuji_info":
            let timeout = Duration.seconds(arguments["timeout_seconds"]?.intValue ?? 15)
            let payload = try await fetchInfo(timeout: timeout)
            return try MCPToolResult.json(payload)

        case "fuji_show":
            let timeout = Duration.seconds(arguments["timeout_seconds"]?.intValue ?? 15)
            let backup = try await fetchBackup(timeout: timeout)
            return try MCPToolResult.json(CameraShowPayload(backup))

        case "fuji_diff":
            let fileA = arguments["file_a"]?.stringValue
            let fileB = arguments["file_b"]?.stringValue
            let inlineRecipes = arguments["recipes"]
            if let fileA, let fileB {
                let a = try SlotDiff.loadSlotFields(from: Data(contentsOf: URL(fileURLWithPath: fileA)), pathLabel: fileA)
                let b = try SlotDiff.loadSlotFields(from: Data(contentsOf: URL(fileURLWithPath: fileB)), pathLabel: fileB)
                let diff = SlotDiff.compare(before: a, after: b, sourceA: fileA, sourceB: fileB)
                return try MCPToolResult.json(diff)
            }
            if let fileA, let inlineRecipes {
                let a = try SlotDiff.loadSlotFields(from: Data(contentsOf: URL(fileURLWithPath: fileA)), pathLabel: fileA)
                let b = try SlotDiff.loadSlotFields(from: try JSONEncoder().encode(inlineRecipes), pathLabel: "inline recipes")
                let diff = SlotDiff.compare(before: a, after: b, sourceA: fileA, sourceB: "inline recipes")
                return try MCPToolResult.json(diff)
            }
            let timeout = Duration.seconds(arguments["timeout_seconds"]?.intValue ?? 15)
            let backup = try await fetchBackup(timeout: timeout)
            let liveFields = backup.slots.map(SlotFields.init(snapshot:))
            if let inlineRecipes {
                let target = try SlotDiff.loadSlotFields(from: try JSONEncoder().encode(inlineRecipes), pathLabel: "inline recipes")
                let diff = SlotDiff.compare(before: liveFields, after: target, sourceA: "\(backup.model) (live)", sourceB: "inline recipes")
                return try MCPToolResult.json(diff)
            }
            if let fileA {
                let target = try SlotDiff.loadSlotFields(from: Data(contentsOf: URL(fileURLWithPath: fileA)), pathLabel: fileA)
                let diff = SlotDiff.compare(before: liveFields, after: target, sourceA: "\(backup.model) (live)", sourceB: fileA)
                return try MCPToolResult.json(diff)
            }
            let cross = SlotDiff.acrossSlots(liveFields)
            return try MCPToolResult.json(cross)

        case "fuji_backup":
            let timeout = Duration.seconds(arguments["timeout_seconds"]?.intValue ?? 15)
            let path = try Self.backupPath(arguments["out_path"])
            let backup = try await fetchBackup(timeout: timeout)
            try savePrivateDurable(backup.jsonData(), to: path)
            let summary: [String: JSONValue] = [
                "path": .string(path),
                "model": .string(backup.model),
                "firmware": .string(backup.firmware ?? ""),
                "slot_count": .int(backup.slots.count),
            ]
            return try MCPToolResult.json(summary)

        case "fuji_settings_probe":
            guard let path = arguments["path"]?.stringValue, !path.isEmpty else {
                throw CameraError.invalid("fuji_settings_probe requires a 'path' argument")
            }
            let includeNames = arguments["include_slot_names"]?.boolValue ?? false
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            let probe = FujiSettingsFile.probe(data, includeNames: includeNames)
            return try MCPToolResult.json(probe)

        case "fuji_extract":
            guard let path = arguments["path"]?.stringValue, !path.isEmpty else {
                throw CameraError.invalid("fuji_extract requires a 'path' argument")
            }
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            let extracted = try ExifReader.extractRecipe(from: url, name: arguments["name"]?.stringValue)
            return try MCPToolResult.json(extracted)

        case "fuji_look_counts":
            guard let folder = arguments["folder"]?.stringValue, !folder.isEmpty else {
                throw CameraError.invalid("fuji_look_counts requires a 'folder' argument")
            }
            let kept = try arguments["kept"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }.map { try LookCounts.keptSet(at: $0) }
            let counts = try LookCounts.scan(folder: folder, kept: kept)
            return try MCPToolResult.json(counts)

        case "fuji_project":
            let input = try arguments.decoded(ProjectArguments.self)
            return try .json(ProjectInput.compile(path: input.source_path, inline: input.recipe, target: input.target,
                model: input.model, firmware: input.firmware, existingPath: input.existing_backup_path,
                slot: input.slot ?? 1, baseDR: input.base_dr ?? 100))

        case "fuji_propose_load", "fuji_propose_set":
            return try await propose(name, arguments)

        case "fuji_load":
            var tempFile: URL?
            defer { if let tempFile { try? FileManager.default.removeItem(at: tempFile) } }
            let path: String
            if let p = arguments["recipes_path"]?.stringValue, !p.isEmpty {
                path = p
            } else if let inline = arguments["recipes"] {
                let tmp = try writeTempJSON(inline, prefix: "fuji-load")
                tempFile = tmp
                path = tmp.path
            } else {
                throw CameraError.invalid("fuji_load requires either 'recipes_path' or inline 'recipes'")
            }
            var args = ["load", path, "--json"]
            if let slotArr = arguments["slots"]?.arrayValue {
                let nums = slotArr.compactMap(\.intValue)
                guard nums.count == slotArr.count, !nums.isEmpty else {
                    throw CameraError.invalid("fuji_load 'slots' must be an array of integers (1-7)")
                }
                args.append(contentsOf: ["--slots", nums.map(String.init).joined(separator: ",")])
            }
            if let protArr = arguments["protected_slots"]?.arrayValue {
                let nums = protArr.compactMap(\.intValue)
                guard nums.count == protArr.count else {
                    throw CameraError.invalid("fuji_load 'protected_slots' must be an array of integers (1-7)")
                }
                if !nums.isEmpty {
                    args.append(contentsOf: ["--protect", nums.map(String.init).joined(separator: ",")])
                }
            }
            if arguments["dry_run"]?.boolValue == true { args.append("--dry-run") }
            if let backupsDir = arguments["backups_dir"]?.stringValue, !backupsDir.isEmpty {
                args.append(contentsOf: ["--backups", backupsDir])
            }
            if let timeout = arguments["timeout_seconds"]?.intValue {
                args.append(contentsOf: ["--timeout", String(timeout)])
            }
            return try runSelfCLI(args)

        case "fuji_set":
            guard let slot = arguments["slot"]?.intValue, (1...7).contains(slot) else {
                throw CameraError.invalid("fuji_set requires 'slot' (integer 1-7)")
            }
            let pairs = try assignments(arguments)
            guard !pairs.contains(where: { $0.hasPrefix("-") || $0.contains("\0") }) else {
                throw CameraError.invalid("Expected key=value assignments, without flags.")
            }
            _ = try SlotEdit.parse(pairs)
            var args = ["set", "--slot", String(slot)] + pairs
            if arguments["dry_run"]?.boolValue == true { args.append("--dry-run") }
            if let backupsDir = arguments["backups_dir"]?.stringValue, !backupsDir.isEmpty {
                args.append(contentsOf: ["--backups", backupsDir])
            }
            if let timeout = arguments["timeout_seconds"]?.intValue {
                args.append(contentsOf: ["--timeout", String(timeout)])
            }
            return try runSelfCLI(args)

        case "fuji_restore":
            guard let path = arguments["backup_path"]?.stringValue, !path.isEmpty else {
                throw CameraError.invalid("fuji_restore requires a 'backup_path' argument")
            }
            var args = ["restore", path]
            if let value = arguments["slot"], value != .null {
                guard case .int(let slot) = value, (1...7).contains(slot) else {
                    throw CameraError.invalid("fuji_restore slot must be an integer from 1 to 7.")
                }
                args.append(contentsOf: ["--slot", String(slot)])
            }
            if let timeout = arguments["timeout_seconds"]?.intValue {
                args.append(contentsOf: ["--timeout", String(timeout)])
            }
            return try runSelfCLI(args)

        case "fuji_look_live":
            var tempFile: URL?
            defer { if let tempFile { try? FileManager.default.removeItem(at: tempFile) } }
            let path: String
            if let p = arguments["recipe_path"]?.stringValue, !p.isEmpty {
                path = p
            } else if let inline = arguments["recipe"] {
                let tmp = try writeTempJSON(inline, prefix: "fuji-look-live")
                tempFile = tmp
                path = tmp.path
            } else {
                throw CameraError.invalid("fuji_look_live requires either 'recipe_path' or inline 'recipe'")
            }
            var args = ["look-live", path]
            if let snap = arguments["snapshot_path"]?.stringValue, !snap.isEmpty {
                args.append(contentsOf: ["--snapshot", snap])
            }
            if arguments["dry_run"]?.boolValue == true { args.append("--dry-run") }
            return try runSelfCLI(args)

        case "fuji_look_restore":
            guard let path = arguments["snapshot_path"]?.stringValue, !path.isEmpty else {
                throw CameraError.invalid("fuji_look_restore requires a 'snapshot_path' argument")
            }
            var args = ["look-restore", path]
            if arguments["dry_run"]?.boolValue == true { args.append("--dry-run") }
            return try runSelfCLI(args)

        case "fuji_import_wifi":
            var args = ["import-wifi"]
            if let last = arguments["last"]?.intValue {
                args.append(contentsOf: ["--last", String(last)])
            }
            if let dest = arguments["dest"]?.stringValue, !dest.isEmpty {
                args.append(contentsOf: ["--dest", dest])
            }
            if arguments["dry_run"]?.boolValue == true { args.append("--dry-run") }
            return try runSelfCLI(args)

        case "fuji_rawconv":
            guard let raf = arguments["raf_path"]?.stringValue, !raf.isEmpty else {
                throw CameraError.invalid("fuji_rawconv requires a 'raf_path' argument")
            }
            var tempFile: URL?
            defer { if let tempFile { try? FileManager.default.removeItem(at: tempFile) } }
            var args = ["rawconv", raf]
            if let recipe = arguments["recipe_path"]?.stringValue, !recipe.isEmpty {
                args.append(contentsOf: ["--recipe", recipe])
            } else if let inline = arguments["recipes"] ?? arguments["recipe"] {
                let tmp = try writeTempJSON(inline, prefix: "fuji-rawconv")
                tempFile = tmp
                args.append(contentsOf: ["--recipe", tmp.path])
            } else {
                args.append("--unchanged")
            }
            if let outDir = arguments["out_dir"]?.stringValue, !outDir.isEmpty {
                args.append(contentsOf: ["--out", outDir])
            }
            return try runSelfCLI(args)

        default:
            throw CameraError.invalid("Unknown MCP tool: \(name)")
        }
    }

    static func backupPath(_ value: JSONValue?) throws -> String {
        guard let value else { return "backups/slots-\(SlotBackup.fileStamp()).json" }
        guard case .string(let path) = value else { throw CameraError.invalid("Expected a backup filename.") }
        let name = path.hasPrefix("backups/") ? String(path.dropFirst("backups/".count)) : path
        guard !name.utf8.contains(47), !name.utf8.contains(0), !name.hasPrefix("."), name.lowercased().hasSuffix(".json") else {
            throw CameraError.invalid("Choose a new JSON filename inside backups/.")
        }
        return "backups/" + name
    }

    private struct ProjectArguments: Decodable {
        var source_path: String?
        var recipe: JSONValue?
        var target: String
        var model: String?
        var firmware: String?
        var existing_backup_path: String?
        var slot: Int?
        var base_dr: Int?
    }

    private struct ProposalArguments: Decodable {
        var backup_path: String?
        var protected_slots: [Int]?
        var timeout_seconds: Int?
        var recipes_path: String?
        var recipes: JSONValue?
        var slots: [Int]?
        var slot: Int?
    }

    private struct Review: Encodable {
        let proposal: LookProposal.Proposal
        let summary: String
    }

    private func assignments(_ arguments: [String: JSONValue]) throws -> [String] {
        var pairs: [String] = []
        if let changes = arguments["changes"]?.objectValue {
            for key in changes.keys.sorted() {
                let val = changes[key]!
                let text: String
                switch val {
                case .string(let s): text = s
                case .int(let i): text = String(i)
                case .double(let d): text = Int(exactly: d).map(String.init) ?? String(d)
                case .bool(let b): text = b ? "true" : "false"
                default: throw CameraError.invalid("fuji_set change '\(key)' must be a string or number")
                }
                pairs.append("\(key)=\(text)")
            }
        }
        if let list = arguments["assignments"]?.arrayValue {
            for item in list {
                guard let s = item.stringValue, !s.isEmpty else {
                    throw CameraError.invalid("fuji_set 'assignments' must contain key=value strings")
                }
                pairs.append(s)
            }
        }
        guard !pairs.isEmpty else {
            throw CameraError.invalid("fuji_set requires 'changes' or 'assignments'")
        }
        return pairs
    }

    private func propose(_ name: String, _ arguments: [String: JSONValue]) async throws -> MCPToolResult {
        let load = name == "fuji_propose_load"
        let common: Set<String> = ["backup_path", "protected_slots", "timeout_seconds"]
        let allowed = common.union(load ? ["recipes_path", "recipes", "slots"] : ["slot", "changes", "assignments"])
        guard Set(arguments.keys).isSubset(of: allowed), !arguments.values.contains(.null) else {
            throw CameraError.invalid("Unknown or null proposal argument.")
        }
        let input = try arguments.decoded(ProposalArguments.self)
        let protected = Set(input.protected_slots ?? [])
        guard protected.isSubset(of: Set(1...7)) else { throw CameraError.invalid("Invalid protected slot.") }
        func snapshot() async throws -> SlotBackup {
            if let path = input.backup_path { return try ProjectInput.backup(path) }
            return try await fetchBackup(timeout: .seconds(input.timeout_seconds ?? 15))
        }
        let proposal: LookProposal.Proposal
        if load {
            let data: Data
            if let path = input.recipes_path, input.recipes == nil {
                data = try Data(contentsOf: URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
            } else if let recipes = input.recipes, input.recipes_path == nil {
                data = try JSONEncoder().encode(recipes)
            } else { throw CameraError.invalid("Supply exactly one recipes_path or recipes.") }
            let recipes = try SlotDiff.parseRecipes(from: data, pathLabel: input.recipes_path ?? "recipes", rejectOverflow: true)
            let slots = input.slots ?? Array(1...recipes.count)
            guard slots.count == recipes.count else { throw CameraError.invalid("Provide one target slot per recipe.") }
            try SlotBackup.validateTargets(slots, protected: protected)
            let placements = zip(slots, recipes).map { FujiSettingsFile.LookPlacement(slot: $0, recipe: $1) }
            proposal = try await LookProposal.proposeLoad(placements: placements, protectedSlots: protected, against: snapshot())
        } else {
            guard let slot = input.slot else { throw CameraError.invalid("Supply a slot for the proposed edit.") }
            try SlotBackup.validateTargets([slot], protected: protected)
            let changes = try SlotEdit.parse(assignments(arguments))
            proposal = try await LookProposal.proposeSet(slot: slot, changes: changes, against: snapshot(), protectedSlots: protected)
        }
        return try .json(Review(proposal: proposal, summary: proposal.review))
    }

    private func fetchInfo(timeout: Duration) async throws -> CameraInfoPayload {
        let transport = await MainActor.run { ImageCaptureTransport(catalogTimeout: .seconds(15)) }
        let cam = FujiCamera(transport: transport, timing: .camera)
        do {
            try await cam.connect(timeout: timeout, requireSlotEditing: false)
            let info = await cam.deviceInfo
            let props = Set(info.properties)
            let canEditSlots = await cam.canEditSlots
            let mode = try await cam.usbMode()
            let label = mode.flatMap { [5: "USB TETHER SHOOTING", 6: "USB RAW CONV./BACKUP RESTORE", 8: "webcam"][$0] }
            let status: String = switch CameraCompatibility.usbWriteStatus(model: info.model, firmware: info.deviceVersion) {
            case .verified: "verified"
            case .readOnly: "read_only"
            case .unsupported: "unsupported"
            }
            let block = Array(0xD18C...0xD1A5).map { UInt16($0) }
            let missing = block.filter { !props.contains($0) }.map { String(format: "%04X", $0) }
            await cam.disconnect()
            return CameraInfoPayload(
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
                missingSlotProps: missing
            )
        } catch {
            await cam.disconnect()
            throw error
        }
    }

    private func fetchBackup(timeout: Duration) async throws -> SlotBackup {
        let transport = await MainActor.run { ImageCaptureTransport(catalogTimeout: .seconds(15)) }
        let cam = FujiCamera(transport: transport, timing: .camera)
        do {
            try await cam.connect(timeout: timeout)
            let backup = try await cam.backup()
            await cam.disconnect()
            return backup
        } catch {
            await cam.disconnect()
            throw error
        }
    }

    private func writeTempJSON(_ value: JSONValue, prefix: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString).json")
        let data = try JSONEncoder().encode(value)
        try data.write(to: url, options: .atomic)
        return url
    }

    static func resolvedExecutableURL() -> URL {
        var size: UInt32 = 0
        _ = _NSGetExecutablePath(nil, &size)
        if size > 0 {
            var buf = [CChar](repeating: 0, count: Int(size))
            if _NSGetExecutablePath(&buf, &size) == 0 {
                let nul = buf.firstIndex(of: 0) ?? buf.count
                let path = String(decoding: buf[..<nul].map { UInt8(bitPattern: $0) }, as: UTF8.self)
                return URL(fileURLWithPath: path).resolvingSymlinksInPath()
            }
        }
        if let url = Bundle.main.executableURL {
            return url.resolvingSymlinksInPath()
        }
        return URL(fileURLWithPath: ProcessInfo.processInfo.arguments[0])
    }

    private func runSelfCLI(_ args: [String]) throws -> MCPToolResult {
        let proc = Process()
        proc.executableURL = Self.resolvedExecutableURL()
        proc.arguments = args
        // One pipe for stdout and stderr, drained BEFORE waiting: a child that prints more than the pipe buffer
        // (a long import log) would otherwise block forever on write while we block on waitUntilExit.
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        // The child must never read our stdin: that stream is the client's JSON-RPC channel.
        proc.standardInput = FileHandle.nullDevice
        try proc.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        let combined = String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return MCPToolResult(text: combined.isEmpty ? "(no output)" : combined, isError: proc.terminationStatus != 0)
    }
}
private extension Dictionary where Key == String, Value == JSONValue {
    func decoded<T: Decodable>(_ type: T.Type) throws -> T {
        try JSONDecoder().decode(type, from: JSONEncoder().encode(self))
    }
}
#endif

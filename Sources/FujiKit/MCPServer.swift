// MCPServer: zero-dependency Swift 6 Model Context Protocol (JSON-RPC 2.0 over stdio) server for FujiKit.
// Lets Claude Code, Codex, Claude Desktop, and Cursor inspect and safely drive Fujifilm cameras.
import Foundation

/// Sendable JSON value representation for MCP request arguments and responses.
public enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let i = try? c.decode(Int.self) { self = .int(i) }
        else if let d = try? c.decode(Double.self) { self = .double(d) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else if let o = try? c.decode([String: JSONValue].self) { self = .object(o) }
        else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "Unsupported JSON value") }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .int(let i): try c.encode(i)
        case .double(let d): try c.encode(d)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    public var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    public var intValue: Int? {
        switch self {
        case .int(let i): return i
        case .double(let d): return Int(exactly: d)
        default: return nil
        }
    }

    public var boolValue: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    public var objectValue: [String: JSONValue]? {
        if case .object(let o) = self { return o }
        return nil
    }

    public var arrayValue: [JSONValue]? {
        if case .array(let a) = self { return a }
        return nil
    }
}

public struct MCPToolDefinition: Sendable, Equatable {
    public let name: String
    public let description: String
    public let readOnly: Bool
    public let destructive: Bool
    public let inputSchema: JSONValue

    public init(name: String, description: String, readOnly: Bool, destructive: Bool = false, inputSchema: JSONValue) {
        self.name = name
        self.description = description
        self.readOnly = readOnly
        self.destructive = destructive
        self.inputSchema = inputSchema
    }

    public var asJSON: JSONValue {
        .object([
            "name": .string(name),
            "description": .string(description),
            "inputSchema": inputSchema,
            "annotations": .object([
                "readOnlyHint": .bool(readOnly),
                "destructiveHint": .bool(destructive),
                "idempotentHint": .bool(readOnly),
                "openWorldHint": .bool(false),
            ]),
        ])
    }
}

public struct MCPToolResult: Sendable, Equatable {
    public let text: String
    public let isError: Bool

    public init(text: String, isError: Bool = false) {
        self.text = text
        self.isError = isError
    }

    public static func json<T: Encodable>(_ value: T) throws -> MCPToolResult {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try enc.encode(value)
        return MCPToolResult(text: String(decoding: data, as: UTF8.self), isError: false)
    }
}

/// Executor backing MCP tool invocations (injectable for offline tests vs. live macOS hardware).
public protocol MCPToolExecutor: Sendable {
    func call(name: String, arguments: [String: JSONValue]) async throws -> MCPToolResult
}

/// Pure Swift JSON-RPC 2.0 MCP server handling initialize, ping, tools/list, and tools/call.
public struct MCPServer: Sendable {
    public static let serverName = "fujikit"
    public static let serverVersion = "0.11.0"
    public static let supportedProtocolVersions: Set<String> = ["2024-11-05", "2025-03-26", "2025-06-18"]
    public static let defaultProtocolVersion = "2024-11-05"

    public let tools: [MCPToolDefinition]
    public let executor: any MCPToolExecutor

    public init(tools: [MCPToolDefinition] = MCPServer.defaultTools, executor: any MCPToolExecutor) {
        self.tools = tools
        self.executor = executor
    }

    /// Dispatch and discovery share this allowlist. No camera mutation tool is callable here.
    public static let proposalOnlyTools = defaultTools.filter { $0.readOnly }

    private static func proposalTool(_ name: String, _ description: String, _ fields: [String: JSONValue],
                                     required: [String] = []) -> MCPToolDefinition {
        let integer: JSONValue = .object(["type": .string("integer")])
        let common: [String: JSONValue] = [
            "backup_path": .object(["type": .string("string"), "description": .string("Offline backup. Omit to read USB slots.")]),
            "protected_slots": .object(["type": .string("array"), "items": integer]),
            "timeout_seconds": integer,
        ]
        return MCPToolDefinition(name: name, description: description, readOnly: true, destructive: false, inputSchema: .object([
            "type": .string("object"), "required": .array(required.map(JSONValue.string)),
            "additionalProperties": .bool(false),
            "properties": .object(common.merging(fields) { _, new in new }),
        ]))
    }

    /// Standard Fujifilm camera tool catalog exposed to MCP clients.
    public static let defaultTools: [MCPToolDefinition] = [
        MCPToolDefinition(
            name: "fuji_info",
            description: "Read-only: inspect connected Fujifilm camera model, firmware, USB mode, advertised slot properties, and whether slot writes are verified.",
            readOnly: true,
            inputSchema: .object([
                "type": .string("object"), "additionalProperties": .bool(false),
                "properties": .object([
                    "timeout_seconds": .object(["type": .string("integer"), "description": .string("Seconds to wait for USB camera (default 15).")]),
                ]),
            ])
        ),
        MCPToolDefinition(
            name: "fuji_show",
            description: "Read-only: read all custom slots (C1-C7) from the connected Fujifilm camera and return decoded film simulation, WB, tone, grain, and clarity values as JSON, plus the image quality each slot stores (image_quality, image_quality_code; never written) and a notes line when the slots do not all store the same one.",
            readOnly: true,
            inputSchema: .object([
                "type": .string("object"), "additionalProperties": .bool(false),
                "properties": .object([
                    "timeout_seconds": .object(["type": .string("integer"), "description": .string("Seconds to wait for USB camera (default 15).")]),
                ]),
            ])
        ),
        MCPToolDefinition(
            name: "fuji_diff",
            description: "Read-only: diff C1-C7 slots against each other to spot setting drift, compare live camera slots against a backup/recipe JSON file or inline recipes, or diff two JSON files offline.",
            readOnly: true,
            inputSchema: .object([
                "type": .string("object"), "additionalProperties": .bool(false),
                "properties": .object([
                    "file_a": .object(["type": .string("string"), "description": .string("Optional backup or recipe JSON file. If provided alone, compares live camera against file_a. If file_b is also set, diffs file_a vs. file_b offline.")]),
                    "file_b": .object(["type": .string("string"), "description": .string("Optional second backup or recipe JSON file for offline diff against file_a.")]),
                    "recipes": .object(["description": .string("Optional inline recipe object or array of 1-7 recipes to diff against the live camera (or against file_a offline) without writing a temp file.")]),
                    "timeout_seconds": .object(["type": .string("integer"), "description": .string("Seconds to wait for USB camera when reading live slots (default 15).")]),
                ]),
            ])
        ),
        MCPToolDefinition(
            name: "fuji_backup",
            description: "Read slots from the connected Fujifilm camera and save a full timestamped JSON backup of custom slots C1-C7 to disk (camera is read-only; writes backup file locally).",
            readOnly: false,
            destructive: false,
            inputSchema: .object([
                "type": .string("object"), "additionalProperties": .bool(false),
                "properties": .object([
                    "out_path": .object(["type": .string("string"), "description": .string("New JSON filename under backups/ (defaults to slots-<timestamp>.json).")]),
                    "timeout_seconds": .object(["type": .string("integer"), "description": .string("Seconds to wait for USB camera (default 15).")]),
                ]),
            ])
        ),
        MCPToolDefinition(
            name: "fuji_settings_probe",
            description: "Offline, read-only: inspect a FUJIFILMX-BACKUP .dat file structure (magic, model, size, payload, checksum constant, and slot name layout).",
            readOnly: true,
            inputSchema: .object([
                "type": .string("object"), "additionalProperties": .bool(false),
                "required": .array([.string("path")]),
                "properties": .object([
                    "path": .object(["type": .string("string"), "description": .string("Absolute or relative path to a FUJIFILMX-BACKUP .dat file.")]),
                    "include_slot_names": .object(["type": .string("boolean"), "description": .string("Include decoded slot names in output (default false).")]),
                ]),
            ])
        ),
        MCPToolDefinition(
            name: "fuji_extract",
            description: "Offline, read-only: extract a Fujifilm Recipe JSON (with honest caveats for DR Auto, D-Range Priority, mono tint, or missing tags) from an unedited SOOC JPEG or .RAF file's EXIF MakerNote.",
            readOnly: true,
            inputSchema: .object([
                "type": .string("object"), "additionalProperties": .bool(false),
                "required": .array([.string("path")]),
                "properties": .object([
                    "path": .object(["type": .string("string"), "description": .string("Path to an unedited Fujifilm JPEG or .RAF file.")]),
                    "name": .object(["type": .string("string"), "description": .string("Optional recipe name (defaults to the file's stem).")]),
                ]),
            ])
        ),
        MCPToolDefinition(
            name: "fuji_look_counts",
            description: "Offline, read-only: count how many frames in a photo folder were shot with each Fujifilm film simulation (overall and per shooting day), and optionally how many were kept.",
            readOnly: true,
            inputSchema: .object([
                "type": .string("object"), "additionalProperties": .bool(false),
                "required": .array([.string("folder")]),
                "properties": .object([
                    "folder": .object(["type": .string("string"), "description": .string("Path to a folder of Fujifilm JPEG and/or .RAF files.")]),
                    "kept": .object(["type": .string("string"), "description": .string("Optional folder of kept files or path to a text/JSON list of kept file names.")]),
                ]),
            ])
        ),
        MCPToolDefinition(
            name: "fuji_project",
            description: "Offline look projection from source_path (JPEG, RAF, backup or recipes) or one inline recipe. Reports fidelity and write authorization separately.",
            readOnly: true, destructive: false,
            inputSchema: .object([
                "type": .string("object"), "additionalProperties": .bool(false), "required": .array([.string("target")]),
                "properties": .object([
                    "source_path": .object(["type": .string("string")]), "recipe": .object(["type": .string("object")]),
                    "target": .object(["enum": .array(["slot", "rawconv", "live", "recipe"].map(JSONValue.string))]),
                    "model": .object(["type": .string("string")]), "firmware": .object(["type": .string("string")]),
                    "existing_backup_path": .object(["type": .string("string")]), "slot": .object(["type": .string("integer")]),
                    "base_dr": .object(["enum": .array([.int(100), .int(200), .int(400)])]),
                ]),
            ])
        ),
        proposalTool("fuji_propose_load", "Prepare a strict USB load for independent approval from recipes_path or inline recipes. Never applies it.", [
            "recipes_path": .object(["type": .string("string")]),
            "recipes": .object(["description": .string("Recipe object, array or plan with 1–7 looks.")]),
            "slots": .object(["type": .string("array"), "items": .object(["type": .string("integer")])]),
        ]),
        proposalTool("fuji_propose_set", "Prepare a strict one-slot edit from changes or key=value assignments. Never applies it.", [
            "slot": .object(["type": .string("integer")]), "changes": .object(["type": .string("object")]),
            "assignments": .object(["type": .string("array"), "items": .object(["type": .string("string")])]),
        ], required: ["slot"]),
        MCPToolDefinition(
            name: "fuji_load",
            description: "Write 1-7 recipes into custom slots over USB (defaults to C1-CN, or target specific slots with `slots` while guarding others with `protected_slots`). Accepts either `recipes_path` or inline `recipes` JSON. Always backs up all slots first, enforces the verified-firmware allowlist, and verifies every written property on readback. Undo with `fuji_restore`. Use dry_run=true first.",
            readOnly: false,
            destructive: true,
            inputSchema: .object([
                "type": .string("object"), "additionalProperties": .bool(false),
                "properties": .object([
                    "recipes_path": .object(["type": .string("string"), "description": .string("Path to a JSON file containing a single recipe, an array of 1-7 recipes, or a plan object with looks.")]),
                    "recipes": .object(["description": .string("Inline recipe object, array of 1-7 recipe objects, or plan object (use instead of recipes_path when no filesystem access is available).")]),
                    "slots": .object(["type": .string("array"), "items": .object(["type": .string("integer")]), "description": .string("Optional 1-based target slot numbers matching the recipes count (e.g. [7] to write only C7, or [5, 6]).")]),
                    "protected_slots": .object(["type": .string("array"), "items": .object(["type": .string("integer")]), "description": .string("Optional 1-based slot numbers that must never be overwritten (e.g. [1, 2]).")]),
                    "dry_run": .object(["type": .string("boolean"), "description": .string("If true, validate recipes and preview slot assignments without contacting the camera.")]),
                    "backups_dir": .object(["type": .string("string"), "description": .string("Directory for the mandatory pre-write backup (default ./backups).")]),
                    "timeout_seconds": .object(["type": .string("integer"), "description": .string("Seconds to wait for USB camera (default 15).")]),
                ]),
            ])
        ),
        MCPToolDefinition(
            name: "fuji_set",
            description: "Change one or a few settings of a single custom slot (C1-C7) over USB while leaving the rest of that slot intact. Always backs up all slots first, enforces the verified-firmware allowlist, and verifies readback. Undo with `fuji_restore`. Use dry_run=true to validate keys and values offline.",
            readOnly: false,
            destructive: true,
            inputSchema: .object([
                "type": .string("object"), "additionalProperties": .bool(false),
                "required": .array([.string("slot")]),
                "properties": .object([
                    "slot": .object(["type": .string("integer"), "description": .string("Target custom slot number (1-7).")]),
                    "changes": .object(["type": .string("object"), "description": .string("Map of recipe keys to values, e.g. {\"white_balance\": \"Auto\", \"wb_shift_r\": 2}.")]),
                    "assignments": .object(["type": .string("array"), "items": .object(["type": .string("string")]), "description": .string("Alternative list of key=value strings, e.g. [\"white_balance=Auto\", \"wb_shift_r=2\"].")]),
                    "dry_run": .object(["type": .string("boolean"), "description": .string("Validate keys and values without contacting the camera.")]),
                    "backups_dir": .object(["type": .string("string"), "description": .string("Directory for the mandatory pre-write backup (default ./backups).")]),
                    "timeout_seconds": .object(["type": .string("integer"), "description": .string("Seconds to wait for USB camera (default 15).")]),
                ]),
            ])
        ),
        MCPToolDefinition(
            name: "fuji_restore",
            description: "Restore custom slots (all slots in the backup, or one slot) over USB from a slot backup JSON previously saved by `fuji_backup`, `fuji_load`, or `fuji_set`.",
            readOnly: false,
            destructive: true,
            inputSchema: .object([
                "type": .string("object"), "additionalProperties": .bool(false),
                "required": .array([.string("backup_path")]),
                "properties": .object([
                    "backup_path": .object(["type": .string("string"), "description": .string("Path to the slot backup JSON file.")]),
                    "slot": .object(["type": .string("integer"), "description": .string("Optional single slot number (1-7) to restore instead of all slots in the backup.")]),
                    "timeout_seconds": .object(["type": .string("integer"), "description": .string("Seconds to wait for USB camera (default 15).")]),
                ]),
            ])
        ),
        MCPToolDefinition(
            name: "fuji_look_live",
            description: "EXPERIMENTAL: apply one recipe JSON (via `recipe_path` or inline `recipe`) to the camera's current shooting state using live property codes, not C1-C7 slot codes. On the X100VI only the film simulation write has been run on real hardware, and whether the camera folds live changes into the selected C slot is unknown. Saves a snapshot before writing; undo with `fuji_look_restore`. Use dry_run=true first.",
            readOnly: false,
            destructive: true,
            inputSchema: .object([
                "type": .string("object"), "additionalProperties": .bool(false),
                "properties": .object([
                    "recipe_path": .object(["type": .string("string"), "description": .string("Path to a single-recipe JSON file.")]),
                    "recipe": .object(["type": .string("object"), "description": .string("Inline recipe JSON object (use instead of recipe_path when no filesystem access is available).")]),
                    "snapshot_path": .object(["type": .string("string"), "description": .string("Optional path to save the pre-change live state (default backups/live-before-<timestamp>.json). Undo with `fuji_look_restore`.")]),
                    "dry_run": .object(["type": .string("boolean"), "description": .string("Preview live writes without sending to camera.")]),
                ]),
            ])
        ),
        MCPToolDefinition(
            name: "fuji_look_restore",
            description: "Restore the camera's live shooting state (C0) from a snapshot JSON saved by `fuji_look_live`.",
            readOnly: false,
            destructive: true,
            inputSchema: .object([
                "type": .string("object"), "additionalProperties": .bool(false),
                "required": .array([.string("snapshot_path")]),
                "properties": .object([
                    "snapshot_path": .object(["type": .string("string"), "description": .string("Path to the live snapshot JSON file saved by `fuji_look_live`.")]),
                    "dry_run": .object(["type": .string("boolean"), "description": .string("Preview restore writes without contacting the camera.")]),
                ]),
            ])
        ),
        MCPToolDefinition(
            name: "fuji_import_wifi",
            description: "Photo import over the camera's own Wi-Fi. Read-only on the camera (delete/format opcodes are blocked in code), but NOT side-effect free on this Mac: it wakes the camera over Bluetooth LE, moves the Mac's Wi-Fi onto the camera's network for the duration (this Mac is offline until it hands Wi-Fi back), and writes photo files to dest. The USB cable must be unplugged.",
            readOnly: false,
            destructive: false,
            inputSchema: .object([
                "type": .string("object"), "additionalProperties": .bool(false),
                "properties": .object([
                    "require_original": .object(["type": .string("boolean"), "description": .string("Require the original byte count, even when a resized copy is on disk.")]),
                    "last": .object(["type": .string("integer"), "description": .string("Download the newest N photos (recommended, e.g. 10).")]),
                    "dest": .object(["type": .string("string"), "description": .string("Destination folder (default ~/Pictures/Dial In).")]),
                    "dry_run": .object(["type": .string("boolean"), "description": .string("List photos without downloading.")]),
                ]),
            ])
        ),
        MCPToolDefinition(
            name: "fuji_rawconv",
            description: "Render a .RAF file through the connected Fujifilm camera's own X-Processor over USB using a recipe JSON file or inline recipe/recipes (never modifies C1-C7).",
            readOnly: false,
            destructive: false,
            inputSchema: .object([
                "type": .string("object"), "additionalProperties": .bool(false),
                "required": .array([.string("raf_path")]),
                "properties": .object([
                    "raf_path": .object(["type": .string("string"), "description": .string("Path to the .RAF file.")]),
                    "recipe_path": .object(["type": .string("string"), "description": .string("Optional single-recipe or multi-recipe pack JSON path; omit to render unchanged.")]),
                    "recipe": .object(["type": .string("object"), "description": .string("Optional inline recipe JSON object.")]),
                    "recipes": .object(["description": .string("Optional inline recipe array or pack object.")]),
                    "out_dir": .object(["type": .string("string"), "description": .string("Output directory for rendered JPEGs.")]),
                ]),
            ])
        ),
    ]

    /// Only FujiKit's built-in tool schemas are interpreted here. A caller supplying its
    /// own tool definitions remains responsible for its own validation.
    package static func validateArguments(_ args: [String: JSONValue], for name: String) throws {
        guard let tool = defaultTools.first(where: { $0.name == name }),
              let schema = tool.inputSchema.objectValue, let fields = schema["properties"]?.objectValue else {
            throw CameraError.invalid("Unknown tool: \(name)")
        }
        func invalid(_ key: String) -> CameraError { .invalid("Invalid or missing \(name) argument: \(key).") }
        for key in schema["required"]?.arrayValue?.compactMap(\.stringValue) ?? [] where args[key] == nil {
            throw invalid(key)
        }
        for (key, value) in args {
            guard let rule = fields[key]?.objectValue, value != .null else { throw invalid(key) }
            if let allowed = rule["enum"]?.arrayValue {
                guard allowed.contains(value) else { throw invalid(key) }
                continue
            }
            switch rule["type"]?.stringValue {
            case "boolean":
                guard value.boolValue != nil else { throw invalid(key) }
            case "integer":
                guard case .int(let n) = value, n > 0,
                      key != "slot" || n <= 7, key != "timeout_seconds" || n <= 86_400 else { throw invalid(key) }
            case "string":
                guard let s = value.stringValue, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      !s.utf8.contains(0), !(s.hasPrefix("-") && (key.hasSuffix("_path") || key.hasSuffix("_dir") || key == "dest"))
                else { throw invalid(key) }
            case "object":
                guard let object = value.objectValue, !object.isEmpty else { throw invalid(key) }
            case "array":
                guard let items = value.arrayValue else { throw invalid(key) }
                if key == "assignments" {
                    guard !items.isEmpty, items.allSatisfy({ $0.stringValue != nil }) else { throw invalid(key) }
                } else {
                    let numbers = items.compactMap { if case .int(let n) = $0 { return n }; return nil }
                    guard numbers.count == items.count, Set(numbers).count == items.count,
                          key == "protected_slots" || !items.isEmpty, numbers.allSatisfy({ (1...7).contains($0) })
                    else { throw invalid(key) }
                }
            default:
                guard key == "recipes" else { throw invalid(key) }
            }
        }
        func oneOf(_ keys: [String], optional: Bool = false) throws {
            let count = keys.filter { args[$0] != nil }.count
            guard count == 1 || (optional && count == 0) else { throw invalid(keys.joined(separator: " or ")) }
        }
        switch name {
        case "fuji_load", "fuji_propose_load": try oneOf(["recipes_path", "recipes"])
        case "fuji_set", "fuji_propose_set":
            try oneOf(["changes", "assignments"])
            _ = try SlotEdit.parse(editAssignments(args))
        case "fuji_project": try oneOf(["source_path", "recipe"])
        case "fuji_look_live": try oneOf(["recipe_path", "recipe"])
        case "fuji_rawconv": try oneOf(["recipe_path", "recipe", "recipes"], optional: true)
        case "fuji_diff":
            if args["file_b"] != nil && (args["file_a"] == nil || args["recipes"] != nil) { throw invalid("file_b") }
        default: break
        }

        let protected = Set(args["protected_slots"]?.arrayValue?.compactMap(\.intValue) ?? [])
        var slots = args["slots"]?.arrayValue?.compactMap(\.intValue) ?? args["slot"]?.intValue.map { [$0] }
        if let inline = args["recipes"] ?? args["recipe"] {
            guard inline.objectValue != nil || inline.arrayValue != nil else { throw invalid("recipes") }
            let data = try JSONEncoder().encode(inline)
            let recipes: [Recipe]
            if args["recipe"] != nil {
                recipes = [try JSONDecoder().decode(Recipe.self, from: data)]
            } else {
                recipes = try SlotDiff.parseRecipes(from: data, pathLabel: "recipes", rejectOverflow: true)
            }
            for recipe in recipes { try recipe.validate() }
            if name == "fuji_load" || name == "fuji_propose_load" {
                if let slots, slots.count != recipes.count { throw invalid("slots") }
                slots = slots ?? Array(1...recipes.count)
            }
        }
        if let slots { try SlotBackup.validateTargets(slots, protected: protected) }
    }

    package static func editAssignments(_ arguments: [String: JSONValue]) throws -> [String] {
        var pairs: [String] = []
        if let changes = arguments["changes"]?.objectValue {
            for key in changes.keys.sorted() {
                guard !key.contains("=") else { throw CameraError.invalid("Expected a setting name.") }
                let text: String
                switch changes[key] {
                case .string(let s): text = s
                case .int(let i): text = String(i)
                case .double(let d) where d.isFinite: text = Int(exactly: d).map(String.init) ?? String(d)
                default: throw CameraError.invalid("A setting must be a string or number.")
                }
                pairs.append("\(key)=\(text)")
            }
        } else if let list = arguments["assignments"]?.arrayValue {
            pairs = try list.map {
                guard let s = $0.stringValue else { throw CameraError.invalid("Expected key=value strings.") }
                return s
            }
        }
        guard !pairs.isEmpty, !pairs.contains(where: { $0.hasPrefix("-") || $0.utf8.contains(0) }) else {
            throw CameraError.invalid("Expected key=value assignments, without flags.")
        }
        return pairs
    }

    /// Handle a single JSON-RPC 2.0 message line. Returns `nil` for JSON-RPC notifications (no id).
    public func handleLine(_ line: String) async -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let data = trimmed.data(using: .utf8),
              let parsed = try? JSONDecoder().decode(JSONValue.self, from: data),
              let msg = parsed.objectValue else {
            return encodeJSON(errorResponse(id: .null, code: -32700, message: "Parse error"))
        }

        let id = msg["id"]
        guard let method = msg["method"]?.stringValue else {
            if let id { return encodeJSON(errorResponse(id: id, code: -32600, message: "Invalid Request: missing method")) }
            return nil
        }

        // Notifications have no id and must not produce a JSON-RPC response.
        if id == nil {
            return nil
        }
        let reqID = id!
        let params = msg["params"]?.objectValue ?? [:]

        switch method {
        case "initialize":
            let requested = params["protocolVersion"]?.stringValue ?? Self.defaultProtocolVersion
            let negotiated = Self.supportedProtocolVersions.contains(requested) ? requested : Self.defaultProtocolVersion
            let result: JSONValue = .object([
                "protocolVersion": .string(negotiated),
                "capabilities": .object([
                    "tools": .object(["listChanged": .bool(false)]),
                ]),
                "serverInfo": .object([
                    "name": .string(Self.serverName),
                    "version": .string(Self.serverVersion),
                ]),
            ])
            return encodeJSON(okResponse(id: reqID, result: result))

        case "ping":
            return encodeJSON(okResponse(id: reqID, result: .object([:])))

        case "tools/list":
            let list = tools.map(\.asJSON)
            return encodeJSON(okResponse(id: reqID, result: .object(["tools": .array(list)])))

        case "tools/call":
            guard let toolName = params["name"]?.stringValue else {
                return encodeJSON(errorResponse(id: reqID, code: -32602, message: "Missing tool name"))
            }
            guard let tool = tools.first(where: { $0.name == toolName }) else {
                return encodeJSON(errorResponse(id: reqID, code: -32602, message: "Unknown tool: \(toolName)"))
            }
            guard params["arguments"] == nil || params["arguments"]?.objectValue != nil else {
                return encodeJSON(errorResponse(id: reqID, code: -32602, message: "Expected an arguments object"))
            }
            let args = params["arguments"]?.objectValue ?? [:]
            if Self.defaultTools.contains(tool) {
                // JSON-RPC has no top-level tool arguments. Reject the entire
                // request before a misplaced preview flag can turn into a live call.
                switch reqID {
                case .string, .int, .double: break
                default: return encodeJSON(errorResponse(id: .null, code: -32600, message: "Invalid request ID"))
                }
                guard msg["jsonrpc"] == .string("2.0"),
                      Set(msg.keys).isSubset(of: ["jsonrpc", "id", "method", "params"]) else {
                    return encodeJSON(errorResponse(id: reqID, code: -32600, message: "Expected a JSON-RPC 2.0 tool request"))
                }
                // A misplaced dry_run, slot or arguments typo must not fall through to
                // the default live operation. MCP request metadata stays outside arguments.
                guard Set(params.keys).isSubset(of: ["name", "arguments", "_meta"]),
                      params["_meta"] == nil || params["_meta"]?.objectValue != nil else {
                    return encodeJSON(errorResponse(id: reqID, code: -32602, message: "Put tool inputs inside arguments"))
                }
                do { try Self.validateArguments(args, for: toolName) }
                catch { return encodeJSON(errorResponse(id: reqID, code: -32602, message: String(describing: error))) }
            }
            do {
                let res = try await executor.call(name: toolName, arguments: args)
                let payload: JSONValue = .object([
                    "content": .array([
                        .object([
                            "type": .string("text"),
                            "text": .string(res.text),
                        ]),
                    ]),
                    "isError": .bool(res.isError),
                ])
                return encodeJSON(okResponse(id: reqID, result: payload))
            } catch {
                let message = String(describing: error)
                let payload: JSONValue = .object([
                    "content": .array([
                        .object([
                            "type": .string("text"),
                            "text": .string("Error: \(message)"),
                        ]),
                    ]),
                    "isError": .bool(true),
                ])
                return encodeJSON(okResponse(id: reqID, result: payload))
            }

        default:
            return encodeJSON(errorResponse(id: reqID, code: -32601, message: "Method not found: \(method)"))
        }
    }

    private func okResponse(id: JSONValue, result: JSONValue) -> JSONValue {
        .object([
            "jsonrpc": .string("2.0"),
            "id": id,
            "result": result,
        ])
    }

    private func errorResponse(id: JSONValue, code: Int, message: String) -> JSONValue {
        .object([
            "jsonrpc": .string("2.0"),
            "id": id,
            "error": .object([
                "code": .int(code),
                "message": .string(message),
            ]),
        ])
    }

    private func encodeJSON(_ value: JSONValue) -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? enc.encode(value) else { return "{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32603,\"message\":\"Encoding failure\"}}" }
        return String(decoding: data, as: UTF8.self)
    }
}

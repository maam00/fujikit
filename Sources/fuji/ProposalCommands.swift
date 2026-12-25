#if os(macOS)
import Foundation
import FujiKit

/// Shared offline input path for the command line and MCP.
enum ProjectInput {
    static func backup(_ path: String) throws -> SlotBackup {
        try SlotBackup.decode(Data(contentsOf: URL(fileURLWithPath: (path as NSString).expandingTildeInPath)))
    }

    static func compile(path: String?, inline: JSONValue?, target: String, model: String?, firmware: String?,
                        existingPath: String?, slot: Int, baseDR: Int) throws -> LookProjection.Result {
        guard (1...7).contains(slot), let dr = DynamicRange(rawValue: "DR\(baseDR)") else {
            throw CameraError.invalid("Expected slot 1–7 and base DR 100, 200 or 400.")
        }
        func snapshot(_ backup: SlotBackup) throws -> SlotSnapshot {
            guard let s = backup.slots.first(where: { $0.slot == slot }) else {
                throw CameraError.invalid("Missing C\(slot) in backup.")
            }
            return s
        }
        let source: LookProjection.Source
        if let path, inline == nil {
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            if ["jpg", "jpeg", "raf"].contains(url.pathExtension.lowercased()) {
                source = .extracted(try ExifReader.extractRecipe(from: url))
            } else {
                let data = try Data(contentsOf: url)
                if let slots = try? SlotBackup.decode(data) {
                    source = .slot(try snapshot(slots))
                } else if let recipe = try SlotDiff.parseRecipes(from: data, pathLabel: path).first {
                    source = .recipe(recipe)
                } else { throw CameraError.invalid("No recipes in \(path).") }
            }
        } else if let inline, path == nil {
            guard inline.objectValue != nil else { throw CameraError.invalid("Expected a recipe object.") }
            source = .recipe(try Recipe.single(from: JSONEncoder().encode(inline), pathLabel: "recipe"))
        } else {
            throw CameraError.invalid("Supply exactly one source_path or inline recipe.")
        }
        let destination: LookProjection.Target
        switch target {
        case "slot":
            let existing = try existingPath.map(backup)
            let targetModel = model ?? existing?.model ?? "X100VI"
            if let existing, CameraCompatibility.modelKey(existing.model) != CameraCompatibility.modelKey(targetModel) {
                throw CameraError.invalid("Existing slot backup is for a different model.")
            }
            destination = .slot(model: targetModel, firmware: firmware ?? existing?.firmware, existing: try existing.map(snapshot))
        case "recipe": destination = .recipe
        case "rawconv": destination = .rawConvBase(dynamicRange: dr)
        case "live": destination = .live(model: model ?? "X100VI")
        default: throw CameraError.invalid("Expected target slot, rawconv, live or recipe.")
        }
        return LookProjection.compile(source: source, target: destination)
    }
}

extension LookProposal.Proposal {
    var review: String {
        let lines = placements.map { p in
            "C\(p.slot) \(String(reflecting: p.nameBefore ?? "")) → \(String(reflecting: p.nameAfter))  \(PresetValues(recipe: p.recipe).summary)\n  \(p.expectedWrites.joined(separator: " "))"
        }
        return """
        \(kind.rawValue) on \(String(reflecting: camera.model)) \(String(reflecting: camera.firmware)) (\(writeAuthorization.rawValue))
        \(lines.joined(separator: "\n"))
        Protected slots \(protectedSlots). Strict projection \(policy.requireStrictProjection), DR step-down \(policy.allowDRStepDown), backup required \(policy.requireBackup).
        Expires \(expiresAt). SHA-256 \(proposalDigest)
        """
    }
}

extension CLI {
    static func project(_ o: Options) throws -> Int32 {
        let usage = """
        fuji project <file> --to <slot|rawconv|live|recipe> [--model MODEL] [--firmware FW]
          [--existing backup.json] [--slot 1-7] [--base-dr 100|200|400] [--strict] [--json]
        Offline. Reads JPEG, RAF, slot backup (default C1) or first recipe in JSON.
        Defaults to X100VI and a synthetic DR100 RAW base. Strict exits 2 for unresolved fields.
        """
        if o.flags.contains("--help") || o.flags.contains("-h") { print(usage); return 0 }
        try rejectUnknownFlags(o, allowed: ["--to", "--model", "--firmware", "--existing", "--slot", "--base-dr", "--strict", "--json"])
        guard o.positional.count == 1, let target = o.values["--to"],
              let slot = Int(o.values["--slot"] ?? "1"), let dr = Int(o.values["--base-dr"] ?? "100") else {
            throw CameraError.invalid(usage)
        }
        let result = try ProjectInput.compile(path: o.positional[0], inline: nil, target: target,
            model: o.values["--model"], firmware: o.values["--firmware"], existingPath: o.values["--existing"], slot: slot, baseDR: dr)
        if o.flags.contains("--json") { printJSON(result) }
        else {
            print(result.summary)
            for d in result.decisions {
                print("  \(d.field) \(d.outcome.rawValue)  \(d.sourceValue ?? "–") → \(d.targetValue ?? "–")  \(d.reason)")
            }
        }
        return o.flags.contains("--strict") && !result.isStrictSafe ? 2 : 0
    }

    static func applyProposal(_ o: Options) async throws -> Int32 {
        let usage = "fuji apply-proposal <proposal.json> (--dry-run | --expect-digest SHA256) [--allow-dr-step-down] [--json]"
        if o.flags.contains("--help") || o.flags.contains("-h") { print(usage); return 0 }
        try rejectUnknownFlags(o, allowed: ["--expect-digest", "--dry-run", "--json", "--allow-dr-step-down"])
        guard o.positional.count == 1 else { throw CameraError.invalid(usage) }
        guard o.flags.contains("--dry-run") || o.values["--expect-digest"] != nil else {
            throw LookProposalError.invalid("Live application requires --expect-digest SHA256 from independent review.")
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: (o.positional[0] as NSString).expandingTildeInPath))
        let proposal = try JSONDecoder().decode(LookProposal.Proposal.self, from: data)
        try LookProposal.verifyOffline(proposal)
        if let expected = o.values["--expect-digest"], expected != proposal.proposalDigest {
            throw LookProposalError.invalid("File does not match the independently approved digest.")
        }
        let json = o.flags.contains("--json")
        if !json { print(proposal.review) }
        if o.flags.contains("--dry-run") {
            if json { printJSON(proposal) }
            else { print("Digest and expiry checked offline. Camera identity and state remain unchecked.") }
            return 0
        }
        let path = "\(o.backupsDir)/slots-before-proposal-\(SlotBackup.fileStamp()).json"
        var result = try await withCamera(o, quiet: json) { camera in
            try await LookProposal.execute(proposal, on: camera, allowDRStepDown: o.flags.contains("--allow-dr-step-down")) { backup in
                try savePrivateDurable(backup.jsonData(), to: path)
                FileHandle.standardError.write(Data("Saved undo backup to \(path)\n".utf8))
            }
        }
        result.backupPath = path
        if json { printJSON(result) }
        else {
            print("Confirmed slots \(result.appliedSlots). Backup \(path).")
            for note in result.notes { print(note) }
            if let warning = result.partialStateWarning { print(warning) }
        }
        return result.clean ? 0 : 1
    }
}
#endif

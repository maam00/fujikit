#if os(macOS)
import Foundation
import Testing
import FujiKit
@testable import fuji

@Suite("Offline CLI and MCP safety")
struct CommandSafetyTests {
    private func temporaryDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func snapshot() async throws -> SlotBackup {
        let camera = FujiCamera(transport: FaultInjectingPTPTransport(), timing: .immediate)
        try await camera.connect()
        return try await camera.backup()
    }

    @Test @MainActor func neverConsumeFlagsAsValues() async {
        for flag in ["--timeout", "--slot", "--protect", "--expect-digest", "--model", "--backups", "--base-dr", "--snapshot"] {
            for suffix in [[], ["-h"], ["--dry-run"], ["--verbose"]] {
                let args = ["load", "unused", flag] + suffix
                #expect(CLI.Options(args).parseError == .invalid("Missing value for \(flag). Nothing was written."))
            }
        }
        #expect(await CLI.run(["load", "unused", "--timeout", "--dry-run"]) == 1)
        #expect(CLI.Options(["set", "--slot", "1", "--slot", "2"]).parseError == .invalid("Duplicate option --slot."))
        #expect(CLI.Options(["project", "--base-dr", "-0.5"]).values["--base-dr"] == "-0.5")
    }

    @Test @MainActor func restoreRefusesBadTargetsAndForeignBackups() async throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("input.json")
        let t = FaultInjectingPTPTransport()
        for raw in ["abc", "0", "8", "1.1"] {
            let o = CLI.Options(["restore", file.path, "--slot", raw])
            do {
                try await CLI.restore(o, transport: t)
                Issue.record("Malformed target accepted")
            } catch let error as CameraError {
                #expect(error == .invalid("Invalid --slot '\(raw)' (expected 1–7). Nothing was written."))
            }
        }
        let backup = try await snapshot()
        let o = CLI.Options(["restore", file.path, "--backups", dir.path])
        for change in ["empty", "badHex", "duplicate", "serial", "firmware"] {
            var bad = backup
            switch change {
            case "empty": bad.slots[0].props = []
            case "badHex": bad.slots[0].props[0].hex = "zz"
            case "duplicate": bad.slots.append(bad.slots[0])
            case "serial": bad.serial = "another"
            default: bad.firmware = "1.31"
            }
            try bad.jsonData().write(to: file)
            await #expect(throws: CameraError.self) { try await CLI.restore(o, transport: t) }
        }
        #expect(await t.openCount == 2)
        #expect(await t.writes.isEmpty)
        try backup.jsonData().write(to: file)
        await t.configure { $0.rejectProps = [FujiProp.highlight] }
        let single = CLI.Options(["restore", file.path, "--slot", "3", "--backups", dir.path])
        await #expect(throws: CameraError.self) { try await CLI.restore(single, transport: t) }
        #expect(await t.writes.filter { $0.propID == FujiProp.name }.count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).contains { $0.hasPrefix("slots-before-restore-") })
    }

    @Test @MainActor func digestRequiredOnlyForLiveApplication() async throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("review.json")
        let proposal = try await LookProposal.proposeSet(slot: 1, changes: SlotEdit.parse(["color=1"]), against: snapshot())
        try JSONEncoder().encode(proposal).write(to: file)
        let args = ["apply-proposal", file.path, "--backups", dir.path, "--timeout", "1", "--verbose"]
        for extra in [[], ["--expect-digest", "bad"], ["--expect-digest", "bad", "--dry-run"]] {
            await #expect(throws: LookProposalError.self) { try await CLI.applyProposal(CLI.Options(args + extra)) }
        }
        #expect(try await CLI.applyProposal(CLI.Options(args + ["--dry-run", "--allow-dr-step-down"])) == 0)
        try JSONEncoder().encode(proposal.placements[0].recipe).write(to: file)
        #expect(try CLI.project(CLI.Options(["project", file.path,
                                              "--to", "recipe", "--backups", dir.path, "--timeout", "1", "--verbose"])) == 0)
    }

    @Test func privateBackupsAreExclusive() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let parent = dir.appendingPathComponent("private")
        let file = parent.appendingPathComponent("undo.json")
        let data = Data(repeating: 42, count: 128 * 1024)
        try savePrivateDurable(data, to: file.path)
        let fm = FileManager.default
        #expect(try fm.attributesOfItem(atPath: parent.path)[.posixPermissions] as? Int == 0o700)
        #expect(try fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
        #expect(throws: CameraError.self) { try savePrivateDurable(Data(), to: file.path) }
        let link = dir.appendingPathComponent("link")
        try fm.createSymbolicLink(at: link, withDestinationURL: parent)
        #expect(throws: CameraError.self) { try savePrivateDurable(data, to: link.appendingPathComponent("new").path) }
        let dangling = parent.appendingPathComponent("alias")
        let target = parent.appendingPathComponent("new")
        try fm.createSymbolicLink(at: dangling, withDestinationURL: target)
        #expect(throws: CameraError.self) { try savePrivateDurable(data, to: dangling.path) }
        #expect(!fm.fileExists(atPath: target.path))
        #expect(try Data(contentsOf: file) == data)
        for path in ["../undo.json", "/tmp/other.json", "backups/../other.json", "link/foo.json"] {
            #expect(throws: CameraError.self) { try LiveMCPExecutor.backupPath(.string(path)) }
        }
        #expect(try LiveMCPExecutor.backupPath(.string("safe.json")) == "backups/safe.json")
    }

    @Test func mcpRejectsInjectedOrMalformedArguments() async throws {
        let executor = LiveMCPExecutor()
        for value in [JSONValue.string("abc"), .string("1"), .bool(true), .double(2.5), .int(0), .int(8)] {
            await #expect(throws: CameraError.self) {
                try await executor.call(name: "fuji_restore", arguments: ["backup_path": .string("unused"), "slot": value])
            }
        }
        for text in ["--rehearse", "--slot=7", "color=13", "unknown=1"] {
            await #expect(throws: CameraError.self) {
                try await executor.call(name: "fuji_set", arguments: ["slot": .int(2), "assignments": .array([.string(text)])])
            }
        }
        #expect(throws: CameraError.self) {
            try ProjectInput.compile(path: nil, inline: .array([.int(1)]), target: "recipe", model: nil,
                                     firmware: nil, existingPath: nil, slot: 1, baseDR: 100)
        }
    }

    @Test func proposalsReturnOnlyInlineReviews() async throws {
        struct Review: Decodable { let proposal: LookProposal.Proposal; let summary: String }
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("input.json")
        let bank = try await snapshot()
        try bank.jsonData().write(to: file)
        let executor = LiveMCPExecutor()
        for name in ["fuji_propose_load", "fuji_propose_set"] {
            let tool = try #require(MCPServer.proposalOnlyTools.first { $0.name == name })
            #expect(tool.readOnly && !tool.destructive)
            #expect(tool.inputSchema.objectValue?["properties"]?.objectValue?["out_path"] == nil)
            #expect(tool.asJSON.objectValue?["annotations"]?.objectValue?["idempotentHint"] == .bool(true))
            var args: [String: JSONValue] = ["backup_path": .string(file.path)]
            if name == "fuji_propose_load" {
                let look = Recipe(name: "Test", filmSim: .classicChrome)
                args["recipes"] = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode([look]))
            } else {
                args["slot"] = .int(2)
                args["assignments"] = .array([.string("shadow=1")])
            }
            let result = try await executor.call(name: name, arguments: args)
            let review = try JSONDecoder().decode(Review.self, from: Data(result.text.utf8))
            try LookProposal.verify(review.proposal, against: bank)
            #expect(review.summary.contains(review.proposal.proposalDigest))
            args["out_path"] = .string(dir.appendingPathComponent("blocked.json").path)
            await #expect(throws: CameraError.self) { try await executor.call(name: name, arguments: args) }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["input.json"])
    }
}
#endif

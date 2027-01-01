#if os(macOS)
import Foundation
import Testing
import FujiKit
@testable import fuji

@Suite("Offline CLI and MCP safety")
struct CommandSafetyTests {
    @Test func releaseVersionMatchesBundle() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let bytes = try Data(contentsOf: root.appendingPathComponent("Sources/fuji/Info.plist"))
        let plist = try PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Any]
        #expect(plist?["CFBundleShortVersionString"] as? String == MCPServer.serverVersion)
    }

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

    @Test @MainActor func refuseUnsupportedRehearsalAndReportBeforeDispatch() {
        // Parse only. A regression must never open a physical device in the test suite.
        for command in ["backup", "show", "ble-scan", "ble-backup", "settings-get", "import-usb", "diff"] {
            for flag in ["--rehearse", "--rehearse=true", "--report"] {
                #expect(CLI.Options([command, flag]).parseError != nil)
            }
        }
        for command in ["ble-check", "props", "set", "look-live", "look-restore", "map-codes", "import-wifi",
                        "qualify-guide", "qualify-usb", "rawconv", "develop", "shoot"] {
            #expect(CLI.Options([command, "--rehearse"]).parseError == nil)
        }
        #expect(CLI.Options(["info", "--report", "--rehearse"]).parseError == nil)
        #expect(CLI.Options(["info", "--repotr"]).parseError != nil)
        #expect(CLI.Options(["info", "--json", "--timeout", "3"]).parseError == nil)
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

    @Test @MainActor func loadRefusesDRAutoInC7BeforeWritingC1() async throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("plan.json")
        try JSONEncoder().encode([USBQualification.testLook, USBQualification.testLook]).write(to: file)
        let fake = FakePTPCamera(firmware: "1.32")
        await fake.configure {
            $0.slots[7]?[FujiProp.dynamicRange] = PTPPack.u16(0xffff)
            $0.slots[7]?[FujiProp.dRangePriority] = PTPPack.u16(0)
        }
        let original = await fake.slots
        let options = CLI.Options(["load", file.path, "--slots", "1,7", "--backups", dir.path])
        let error = CameraError.invalid("C7 contains dynamic range (DR Auto) which cannot be losslessly restored. Nothing was written.")
        await #expect(throws: error) { try await CLI.load(options, transport: fake) }
        #expect(await fake.writes.allSatisfy { $0.propID == FujiProp.slot })
        #expect(await fake.slots == original)
    }

    @Test @MainActor func loadChecksHiddenKelvinBeforeWritingAnySlot() async throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("plan.json")
        let kelvin = Recipe(name: "Warm", filmSim: .provia, whiteBalance: .kelvin, kelvin: 5800)
        try JSONEncoder().encode([USBQualification.testLook, kelvin]).write(to: file)
        let fake = FakePTPCamera(firmware: "1.32")
        let options = CLI.Options(["load", file.path, "--slots", "1,7", "--backups", dir.path])
        let error = CameraError.invalid("C7 lacks a backup of Kelvin (0xd19c). Nothing was written.")
        await #expect(throws: error) { try await CLI.load(options, transport: fake) }
        #expect(await fake.writes.allSatisfy { $0.propID == FujiProp.slot })
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["plan.json"])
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

    @Test @MainActor func rejectAmbiguousHardwareCommands() async throws {
        // Invalid commands must fail in option handling, before reading any file or opening a transport.
        for args in [
            ["write-test", "--slot", "seven"], ["load", "one", "two"], ["load", "one", "--slots", "1", "--slot", "2"],
            ["rename", "--slot", "3", "--name", "Sky", "--dry-run"],
            ["settings-put", "unused", "--dry-rnu", "--i-understand-this-overwrites-every-setting"],
            ["ble-restore", "unused", "--dry-run", "--i-understand-this-is-experimental"],
            ["look-live", "unused", "--reherse"], ["look-restore", "unused", "--dryrun"]
        ] {
            #expect(await CLI.run(args) == 1)
        }
        for args in [["--start", "2"], ["--reherse"], ["--profile", "unused"], ["--poll-ms", "0"], ["--repeat", "a"]] {
            #expect(throws: RawConvError.self) { try RawConvCLI.Args(["rawconv", "one.raf"] + args).validate() }
        }
        #expect(throws: RawConvError.self) { try RawConvCLI.Args(["--dry-run", "rawconv", "one.raf"]) }
        let valid = try await snapshot()
        try CLI.requireUndo(valid, for: [1, 7])
        var bad = valid
        bad.serial = nil
        #expect(throws: CameraError.self) { try CLI.requireUndo(bad, for: [1]) }
        bad = valid
        bad.slots[6].props = []
        #expect(throws: CameraError.self) { try CLI.requireUndo(bad, for: [1, 7]) }
        bad.slots.removeLast()
        #expect(throws: CameraError.self) { try CLI.requireUndo(bad, for: [7]) }
    }

    @Test @MainActor func rawRehearsalPreservesCollidingNamesAndRefusesOverwrites() async throws {
        let dir = try temporaryDirectory()
        let fm = FileManager.default
        defer { try? fm.removeItem(at: dir) }
        let raf = dir.appendingPathComponent("frame.RAF")
        let list = dir.appendingPathComponent("variants.json")
        let out = dir.appendingPathComponent("out")
        try FakeRawConvCamera.tinyRAF().write(to: raf)
        let looks = ["Sky", "Sky", "Sky 2"].map { RenderVariant(name: $0, settings: .unchanged) }
        try JSONEncoder().encode(looks).write(to: list)
        let args = ["rawconv", raf.path, "--variants", list.path, "--out", out.path, "--rehearse", "--poll-ms", "1"]
        try await RawConvCLI.run(args)
        let manifest = out.appendingPathComponent("renders.json")
        let data = try Data(contentsOf: manifest)
        let obj = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let records = try #require(obj["variants"] as? [[String: Any]])
        let names = ["sky", "sky-2", "sky-2-2"].map { "frame__\($0).REHEARSAL.jpg" }
        #expect(records.compactMap { $0["file"] as? String } == names)
        for name in names {
            let file = out.appendingPathComponent(name)
            #expect(try fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
            #expect(try Data(contentsOf: file) == FakeRawConvCamera.Config().renderBytes)
        }
        await #expect(throws: (any Error).self) { try await RawConvCLI.run(args) }
        #expect(try Data(contentsOf: manifest) == data)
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

    @Test @MainActor func loadRefusesToTruncateOversizedPlans() async throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("looks.json")
        let look = Recipe(name: "Test", filmSim: .classicChrome)
        for count in [7, 8] {
            let data = try JSONEncoder().encode(["looks": Array(repeating: look, count: count)])
            try data.write(to: path)
            let status = await CLI.run(["load", path.path, "--dry-run"])
            #expect(status == (count == 7 ? 0 : 1))
        }
    }

    @Test func proposalRejectsInvalidRecipeBeforeReadingBackup() async throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("look.json")
        let look = Recipe(name: "Invalid", filmSim: .classicChrome, color: 17)
        try JSONEncoder().encode(look).write(to: path)
        let executor = LiveMCPExecutor()
        let args: [String: JSONValue] = ["recipes_path": .string(path.path),
                                        "backup_path": .string(dir.appendingPathComponent("missing.json").path)]
        await #expect(throws: CameraError.self) {
            try await executor.call(name: "fuji_propose_load", arguments: args)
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

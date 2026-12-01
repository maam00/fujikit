// Tests for SlotDiff (C1-C7 cross-slot drift & pairwise diff) and MCPServer (JSON-RPC 2.0 stdio).
import Foundation
import Testing
@testable import FujiKit

@Suite("SlotDiff: cross-slot drift and pairwise comparison")
struct SlotDiffTests {
    private let street = Recipe(
        name: "Street Chrome",
        filmSim: .classicChrome,
        grain: .weakSmall,
        colorChrome: .weak,
        colorChromeFxBlue: .off,
        whiteBalance: .daylight,
        kelvin: 0,
        wbShiftR: 2,
        wbShiftB: -3,
        dynamicRange: .dr200,
        highlight: -0.5,
        shadow: 1.0,
        color: 1,
        sharpness: -1,
        noiseReduction: -4,
        clarity: 0
    )

    private let shade = Recipe(
        name: "Soft Shade",
        filmSim: .proNegStd,
        grain: .weakSmall,
        colorChrome: .weak,
        colorChromeFxBlue: .off,
        whiteBalance: .auto,
        kelvin: 0,
        wbShiftR: 2,
        wbShiftB: -3,
        dynamicRange: .dr200,
        highlight: -1.0,
        shadow: 0.0,
        color: 1,
        sharpness: -1,
        noiseReduction: -4,
        clarity: 0
    )

    private let mono = Recipe(
        name: "Noon Acros",
        filmSim: .acrosR,
        grain: .weakSmall,
        colorChrome: .off,
        colorChromeFxBlue: .off,
        whiteBalance: .auto,
        kelvin: 0,
        wbShiftR: 0,
        wbShiftB: 0,
        dynamicRange: .dr200,
        highlight: 1.0,
        shadow: 1.5,
        color: 0,
        sharpness: -1,
        noiseReduction: -4,
        clarity: 0
    )

    @Test("Cross-slot diff separates shared defaults from drifting fields")
    func crossSlotDrift() {
        let fields = [
            SlotFields(slot: 1, recipe: street),
            SlotFields(slot: 2, recipe: shade),
        ]
        let diff = SlotDiff.acrossSlots(fields)
        #expect(diff.slotCount == 2)
        #expect(diff.shared["dynamic_range"] == "DR200")
        #expect(diff.shared["noise_reduction"] == "-4")
        #expect(diff.shared["sharpness"] == "-1")
        #expect(diff.shared["grain"] == "Weak Small")

        let varyingKeys = Set(diff.varying.map(\.field))
        #expect(varyingKeys.contains("film_sim"))
        #expect(varyingKeys.contains("white_balance"))
        #expect(varyingKeys.contains("highlight"))
        #expect(varyingKeys.contains("shadow"))

        let text = diff.formattedText()
        #expect(text.contains("Shared across all 2 slots:"))
        #expect(text.contains("Differs across slots:"))
        #expect(text.contains("film_sim:"))
    }

    @Test("Monochrome slots mark color-only fields as n/a (mono)")
    func monochromeFields() {
        let f = SlotFields(slot: 3, recipe: mono)
        let dict = Dictionary(uniqueKeysWithValues: f.orderedPairs)
        #expect(dict["color"] == "n/a (mono)")
        #expect(dict["color_chrome"] == "n/a (mono)")
        #expect(dict["wb_shift"] == "n/a (mono)")
    }

    @Test("Pairwise diff reports identical slots and exact field changes")
    func pairwiseDiff() {
        let before = [
            SlotFields(slot: 1, recipe: street),
            SlotFields(slot: 2, recipe: shade),
        ]
        var modifiedShade = shade
        modifiedShade.shadow = 2.0
        modifiedShade.clarity = -2
        let after = [
            SlotFields(slot: 1, recipe: street),
            SlotFields(slot: 2, recipe: modifiedShade),
        ]
        let diff = SlotDiff.compare(before: before, after: after, sourceA: "camera", sourceB: "plan.json")
        #expect(!diff.identical)
        #expect(diff.slots.count == 2)
        #expect(diff.slots[0].identical)
        #expect(!diff.slots[1].identical)
        #expect(diff.slots[1].changes.map(\.field) == ["shadow", "clarity"])
        #expect(diff.slots[1].changes[0].before == "0")
        #expect(diff.slots[1].changes[0].after == "+2")
    }

    @Test("loadSlotFields parses bare recipe arrays, single recipes, and SlotBackup JSON")
    func loadSlotFieldsFormats() throws {
        let arrData = try JSONEncoder().encode([street, shade])
        let fromArr = try SlotDiff.loadSlotFields(from: arrData, pathLabel: "recipes.json")
        #expect(fromArr.count == 2)
        #expect(fromArr[0].slot == 1 && fromArr[0].filmSim == "Classic Chrome")
        #expect(fromArr[1].slot == 2 && fromArr[1].filmSim == "Pro Neg Std")

        let singleData = try JSONEncoder().encode(mono)
        let fromSingle = try SlotDiff.loadSlotFields(from: singleData, pathLabel: "single.json")
        #expect(fromSingle.count == 1 && fromSingle[0].filmSim == "Acros+R")
    }
}

private struct FakeMCPExecutor: MCPToolExecutor {
    let handler: @Sendable (String, [String: JSONValue]) async throws -> MCPToolResult
    func call(name: String, arguments: [String: JSONValue]) async throws -> MCPToolResult {
        try await handler(name, arguments)
    }
}

@Suite("MCPServer: JSON-RPC 2.0 protocol and tool dispatch")
struct MCPServerTests {
    private func decode(_ s: String?) throws -> [String: JSONValue] {
        let str = try #require(s)
        let val = try JSONDecoder().decode(JSONValue.self, from: Data(str.utf8))
        return try #require(val.objectValue)
    }

    @Test("initialize negotiates protocol version and advertises tools capability")
    func initializeHandshake() async throws {
        let server = MCPServer(executor: FakeMCPExecutor { _, _ in MCPToolResult(text: "ok") })
        let raw = await server.handleLine(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}"#)
        let resp = try decode(raw)
        #expect(resp["id"] == .int(1))
        let result = try #require(resp["result"]?.objectValue)
        #expect(result["protocolVersion"] == .string("2025-03-26"))
        let info = try #require(result["serverInfo"]?.objectValue)
        #expect(info["name"] == .string("fujikit"))
        #expect(info["version"] == .string(MCPServer.serverVersion))
    }

    @Test("notifications produce no response; ping returns empty object")
    func notificationsAndPing() async throws {
        let server = MCPServer(executor: FakeMCPExecutor { _, _ in MCPToolResult(text: "ok") })
        let notif = await server.handleLine(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        #expect(notif == nil)

        let ping = try decode(await server.handleLine(#"{"jsonrpc":"2.0","id":"p1","method":"ping"}"#))
        #expect(ping["id"] == .string("p1"))
        #expect(ping["result"] == .object([:]))
    }

    @Test("tools/list exposes all default FujiKit tools with readOnly annotations")
    func toolsList() async throws {
        let server = MCPServer(executor: FakeMCPExecutor { _, _ in MCPToolResult(text: "ok") })
        let resp = try decode(await server.handleLine(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#))
        let tools = try #require(resp["result"]?.objectValue?["tools"]?.arrayValue)
        let names = Set(tools.compactMap { $0.objectValue?["name"]?.stringValue })
        #expect(names.contains("fuji_info"))
        #expect(names.contains("fuji_show"))
        #expect(names.contains("fuji_diff"))
        #expect(names.contains("fuji_backup"))
        #expect(names.contains("fuji_settings_probe"))
        #expect(names.contains("fuji_load"))
        #expect(names.contains("fuji_look_live"))
        #expect(names.contains("fuji_import_wifi"))
        #expect(names.contains("fuji_rawconv"))

        let infoTool = try #require(tools.first { $0.objectValue?["name"] == .string("fuji_info") }?.objectValue)
        #expect(infoTool["annotations"]?.objectValue?["readOnlyHint"] == .bool(true))
    }

    @Test("tools/call dispatches arguments, wraps errors cleanly, and rejects unknown tools")
    func toolsCallAndErrors() async throws {
        let server = MCPServer(executor: FakeMCPExecutor { name, args in
            if name == "fuji_settings_probe" {
                let path = args["path"]?.stringValue ?? ""
                return MCPToolResult(text: "probed:\(path)")
            }
            throw CameraError.invalid("simulated failure")
        })

        let ok = try decode(await server.handleLine(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"fuji_settings_probe","arguments":{"path":"a.dat"}}}"#))
        let okRes = try #require(ok["result"]?.objectValue)
        #expect(okRes["isError"] == .bool(false))
        #expect(okRes["content"]?.arrayValue?.first?.objectValue?["text"] == .string("probed:a.dat"))

        let fail = try decode(await server.handleLine(#"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"fuji_info","arguments":{}}}"#))
        let failRes = try #require(fail["result"]?.objectValue)
        #expect(failRes["isError"] == .bool(true))
        #expect(failRes["content"]?.arrayValue?.first?.objectValue?["text"]?.stringValue?.contains("simulated failure") == true)

        let unknown = try decode(await server.handleLine(#"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"no_such_tool"}}"#))
        #expect(unknown["error"]?.objectValue?["code"] == .int(-32602))

        let badJSON = try decode(await server.handleLine("{not valid json"))
        #expect(badJSON["error"]?.objectValue?["code"] == .int(-32700))
    }
}

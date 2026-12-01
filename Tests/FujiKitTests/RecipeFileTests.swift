import Foundation
import Testing
@testable import FujiKit

@Suite("Recipe.single(from:pathLabel:)")
struct RecipeFileTests {
    private static let one = """
        {"name":"Street Chrome","film_sim":"Classic Chrome","grain":"Weak Small","color_chrome":"Weak",
         "color_chrome_fx_blue":"Off","white_balance":"Daylight","kelvin":0,"wb_shift_r":2,"wb_shift_b":-3,
         "dynamic_range":"DR200","highlight":-0.5,"shadow":1.0,"color":1,"sharpness":-1,"noise_reduction":-4,
         "clarity":0}
        """

    @Test("a recipe object decodes")
    func object() throws {
        let r = try Recipe.single(from: Data(Self.one.utf8), pathLabel: "one.json")
        #expect(r.name == "Street Chrome")
        #expect(r.filmSim == .classicChrome)
    }

    @Test("an array holding one recipe decodes")
    func arrayOfOne() throws {
        let r = try Recipe.single(from: Data("[\(Self.one)]".utf8), pathLabel: "one.json")
        #expect(r.name == "Street Chrome")
    }

    @Test("a file with several recipes is refused with a plain message, not a DecodingError")
    func arrayOfMany() {
        let data = Data("[\(Self.one),\(Self.one),\(Self.one)]".utf8)
        #expect {
            try Recipe.single(from: data, pathLabel: "day.json")
        } throws: { error in
            guard case CameraError.invalid(let message) = error else { return false }
            return message.contains("day.json holds 3 recipes") && message.contains("fuji load")
        }
    }

    @Test("an empty array is refused")
    func emptyArray() {
        #expect(throws: CameraError.self) {
            try Recipe.single(from: Data("[]".utf8), pathLabel: "empty.json")
        }
    }

    @Test("the shipped single-recipe example decodes")
    func shippedExample() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("examples/recipes/street-chrome.json")
        let r = try Recipe.single(from: Data(contentsOf: url), pathLabel: url.lastPathComponent)
        #expect(r.name == "Street Chrome")
    }

    @Test("import-wifi is not advertised as read-only: it moves this Mac's Wi-Fi and writes files")
    func importWifiAnnotation() {
        let tool = MCPServer.defaultTools.first { $0.name == "fuji_import_wifi" }
        #expect(tool?.readOnly == false)
        #expect(tool?.description.contains("offline") == true)
    }

    @Test("look-live is labelled experimental and names an undo that exists")
    func lookLiveDescription() {
        let tool = MCPServer.defaultTools.first { $0.name == "fuji_look_live" }
        #expect(tool?.description.hasPrefix("EXPERIMENTAL") == true)
        let names = Set(MCPServer.defaultTools.map(\.name))
        #expect(!names.contains("fuji_look_restore"))
        #expect(tool?.description.contains("fuji_look_restore") == false)
    }
}

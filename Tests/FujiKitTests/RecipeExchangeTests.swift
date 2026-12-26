import Foundation
import Testing
import FujiKit
#if os(macOS)
@testable import fuji
#endif

@Suite("Recipe Exchange v1")
struct RecipeExchangeTests {
    private typealias Object = [String: Any]
    private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    private func load(_ path: String) throws -> Object {
        let data = try Data(contentsOf: root.appendingPathComponent("conformance/recipe-v1/\(path).json"))
        return try #require(try JSONSerialization.jsonObject(with: data) as? Object)
    }

    @Test func languageNeutralVectors() throws {
        let suite = try load("vectors")
        #expect(suite["version"] as? Int == RecipeExchange.version)
        let vectors = try #require(suite["vectors"] as? [Object])
        #expect(vectors.count >= 24)
        for vector in vectors {
            let id = try #require(vector["id"] as? String)
            let data: Data
            if let raw = vector["raw"] as? String { data = Data(raw.utf8) }
            else { data = try JSONSerialization.data(withJSONObject: #require(vector["document"])) }
            let valid = try #require(vector["valid"] as? Bool)
            if !valid {
                #expect(throws: (any Error).self, "\(id)") { try RecipeExchange.decode(data) }
                continue
            }
            let result = try RecipeExchange.decode(data)
            #expect(result.document.kind.rawValue == vector["kind"] as? String, "\(id)")
            let output = try result.encoded()
            // Swift 6.3.3 crashes lowering a dynamic AnyObject.isEqual call inside #expect.
            // Compare concrete Foundation objects before invoking the test macro.
            let after = try #require(try JSONSerialization.jsonObject(with: output) as? NSObject)
            let sameDocument = after.isEqual(vector["document"])
            #expect(sameDocument, "\(id)")
            #expect(try RecipeExchange.decode(output) == result, "\(id)")
            if let model = vector["model"] as? String {
                let fw = try #require(vector["firmware"] as? String)
                let compatible = try #require(vector["compatible"] as? Bool)
                let checked = try? RecipeExchange.decode(data, model: model, firmware: fw)
                #expect((checked != nil) == compatible, "\(id)")
            }
        }
    }

    @Test func schemaTracksSwiftVocabulary() throws {
        let schema = try load("schema")
        let defs = try #require(schema["$defs"] as? Object)
        let fields = try #require(defs["fields"] as? Object)
        let properties = try #require(fields["properties"] as? [String: Object])
        let data = try RecipeExchange.encode(.recipe(Recipe(name: "", filmSim: .provia)))
        let encoded = try #require(try JSONSerialization.jsonObject(with: data) as? Object)
        #expect(Set(properties.keys) == Set(encoded.keys))
        #expect(Set(fields["required"] as? [String] ?? []) == Set(encoded.keys).subtracting(["why"]))
        #expect(properties["film_sim"]?["enum"] as? [String] == FilmSimulation.allCases.map(\.rawValue))
        #expect(properties["grain"]?["enum"] as? [String] == Grain.allCases.map(\.rawValue))
        #expect(properties["white_balance"]?["enum"] as? [String] == WhiteBalance.allCases.map(\.rawValue))
        #expect(properties["dynamic_range"]?["enum"] as? [String] == DynamicRange.allCases.map(\.rawValue))
        #expect((defs["effect"] as? Object)?["enum"] as? [String] == Effect.allCases.map(\.rawValue))
    }

    @Test func migrationDoesNotWeakenExistingInputs() throws {
        let original = Recipe(name: "Test", filmSim: .astia)
        var object = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? Object)
        object.removeValue(forKey: "kelvin")
        object.removeValue(forKey: "why")
        let data = try JSONSerialization.data(withJSONObject: object)
        #expect(try JSONDecoder().decode(Recipe.self, from: data) == original)
        #expect(throws: CameraError.self) { try RecipeExchange.decode(data) }
        let exported = try RecipeExchange.encode(.recipe(original), omittingWhy: [0])
        let decoded = try RecipeExchange.decode(exported)
        #expect(decoded.document == .recipe(original))
        #expect(decoded.omittedWhy == [0])
        #expect(try decoded.encoded() == exported)
        let legacy = try Fixture.data("day-plan-sample.json")
        #expect(try RecipeExchange.decode(legacy).document.recipes.count == 7)
    }

    @Test func sizeLimitsAndInvalidExport() throws {
        let valid = Recipe(name: "Test", filmSim: .classicChrome, why: "Keep me")
        let data = try RecipeExchange.encode(.recipe(valid))
        #expect(throws: CameraError.self) { try RecipeExchange.encode(.recipe(valid), omittingWhy: [0]) }
        #expect(throws: CameraError.self) { try RecipeExchange.decode(data, firmware: "1.32") }
        #expect(throws: CameraError.self) { try RecipeExchange.decode(data, model: "Unknown") }
        #expect(throws: CameraError.self) { try RecipeExchange.encode(.list(Array(repeating: valid, count: 8))) }
        let overflow = try JSONEncoder().encode(Array(repeating: valid, count: 8))
        #expect(throws: CameraError.self) { try RecipeExchange.decode(overflow) }
        let oversized = data + Data(repeating: 32, count: RecipeExchange.maximumBytes)
        #expect(throws: CameraError.self) { try RecipeExchange.decode(oversized) }
        let trailing = data.dropLast() + Data(",  }".utf8)
        #expect(throws: CameraError.self) { try RecipeExchange.decode(trailing) }
        var changed = valid
        changed.highlight = 0.25
        #expect(throws: CameraError.self) { try RecipeExchange.encode(.recipe(changed)) }
    }

    #if os(macOS)
    @MainActor @Test func offlineCLI() async {
        let single = root.appendingPathComponent("examples/recipes/street-chrome.json").path
        let pack = root.appendingPathComponent("examples/recipes/classic-chrome-day.json").path
        #expect(await CLI.run(["recipe-check", pack, "--json"]) == 0)
        #expect(await CLI.run(["recipe-check", single, "--model", "X100VI", "--firmware", "1.32"]) == 0)
        #expect(await CLI.run(["recipe-check", single, "--model", "X100V", "--json"]) == 1)
        #expect(await CLI.run(["recipe-check", single, "--firmware", "1.32"]) == 1)
        #expect(await CLI.run(["recipe-check", single, "--slot", "1"]) == 1)
    }
    #endif
}

import Foundation

/// Portable, lossless recipe documents. Versioning lives outside the JSON so existing
/// consumers can still read the original four shapes. See docs/RECIPE-EXCHANGE.md.
public enum RecipeExchange {
    public static let version = 1
    public static let maximumBytes = 1_048_576

    public enum Kind: String, Codable, Sendable {
        case recipe, list, dayPlan = "day_plan", momentPlan = "moment_plan"
    }

    public enum Document: Sendable, Equatable {
        case recipe(Recipe)
        case list([Recipe])
        case dayPlan(DayPlan)
        case momentPlan(MomentPlan)

        public var kind: Kind {
            switch self {
            case .recipe: .recipe
            case .list: .list
            case .dayPlan: .dayPlan
            case .momentPlan: .momentPlan
            }
        }

        public var recipes: [Recipe] {
            switch self {
            case .recipe(let r): [r]
            case .list(let looks): looks
            case .dayPlan(let plan): plan.recipes
            case .momentPlan(let plan): plan.looks
            }
        }

        fileprivate func json() throws -> Data {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            switch self {
            case .recipe(let r): return try encoder.encode(r)
            case .list(let looks): return try encoder.encode(looks)
            case .dayPlan(let plan): return try encoder.encode(plan)
            case .momentPlan(let plan): return try encoder.encode(plan)
            }
        }
    }

    /// The typed Recipe defaults an absent why to "". Keep its presence separately on round trips.
    public struct Decoded: Sendable, Equatable {
        public let document: Document
        /// Zero-based indices in document.recipes.
        public let omittedWhy: Set<Int>

        public func encoded() throws -> Data {
            try RecipeExchange.encode(document, omittingWhy: omittedWhy)
        }
    }

    /// A model checks known slot constraints. Firmware additionally checks the USB allowlist.
    /// Neither check authorizes a write or predicts a full slot projection.
    public static func decode(_ data: Data, model: String? = nil, firmware: String? = nil) throws -> Decoded {
        let members = try checkSyntax(data)
        let root = try JSONSerialization.jsonObject(with: data)
        let decoder = JSONDecoder()
        let document: Document
        if root is [Any] {
            document = .list(try decoder.decode([Recipe].self, from: data))
        } else if let object = root as? Object, object["summary"] != nil {
            document = .dayPlan(try decoder.decode(DayPlan.self, from: data))
        } else if let object = root as? Object, object["scene"] != nil {
            document = .momentPlan(try decoder.decode(MomentPlan.self, from: data))
        } else {
            document = .recipe(try decoder.decode(Recipe.self, from: data))
        }
        try validate(document, model: model, firmware: firmware)

        // Codable normally discards unknown fields and maps optional nulls to defaults.
        // Compare every object (including exposure) with the typed document's actual wire shape.
        let looks = try objects(in: root, kind: document.kind)
        let omitted = Set(looks.indices.filter { looks[$0]["why"] == nil })
        let output = try encode(document, omittingWhy: omitted)
        let encoded = try JSONSerialization.jsonObject(with: output)
        guard try compare(root, encoded, at: "$") == members else {
            throw CameraError.invalid("Duplicate JSON member in recipe document.")
        }
        return Decoded(document: document, omittedWhy: omitted)
    }

    /// Export a typed document. An absent why may only represent an empty note.
    public static func encode(_ document: Document, omittingWhy omitted: Set<Int> = []) throws -> Data {
        try validate(document, model: nil, firmware: nil)
        var data = try document.json()
        if !omitted.isEmpty {
            let root = try JSONSerialization.jsonObject(with: data)
            var looks = try objects(in: root, kind: document.kind)
            for index in omitted {
                guard looks.indices.contains(index), document.recipes[index].why.isEmpty else {
                    throw CameraError.invalid("Cannot omit a missing look or a nonempty why.")
                }
                looks[index].removeValue(forKey: "why")
            }
            let value: Any
            switch document.kind {
            case .recipe: value = looks[0]
            case .list: value = looks
            case .dayPlan, .momentPlan:
                guard var plan = root as? Object else { throw CameraError.invalid("Expected a plan.") }
                plan["looks"] = looks
                value = plan
            }
            data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])
        }
        guard data.count <= maximumBytes else { throw CameraError.invalid("Encoded recipe exceeds 1 MiB.") }
        return data
    }

    private static func validate(_ document: Document, model: String?, firmware: String?) throws {
        guard (1...7).contains(document.recipes.count) else {
            throw CameraError.invalid("Exchange v1 requires one to seven looks. Split larger lists explicitly.")
        }
        if let model {
            try CameraCompatibility.requireRecipeModel(model)
            if let firmware { try CameraCompatibility.requireUSBWrite(model: model, firmware: firmware) }
        } else if firmware != nil {
            throw CameraError.invalid("A firmware check requires a model.")
        }
        for recipe in document.recipes { try recipe.validate(for: model) }
    }

    private typealias Object = [String: Any]

    private static func objects(in root: Any, kind: Kind) throws -> [Object] {
        if kind == .recipe, let object = root as? Object { return [object] }
        if kind == .list, let looks = root as? [Object] { return looks }
        if let looks = (root as? Object)?["looks"] as? [Object] { return looks }
        throw CameraError.invalid("Expected recipe objects.")
    }

    /// Count members at every depth while checking semantic round-trip equality.
    private static func compare(_ input: Any, _ output: Any, at path: String) throws -> Int {
        if let a = input as? Object, let b = output as? Object {
            let other = Set(a.keys).symmetricDifference(b.keys)
            if let key = other.sorted().first {
                throw CameraError.invalid("\(path): \(a[key] == nil ? "missing" : "unknown") field \(String(reflecting: key)).")
            }
            var count = a.count
            for (key, value) in b {
                if let source = a[key] { count += try compare(source, value, at: "\(path).\(key)") }
            }
            return count
        }
        if let a = input as? [Any], let b = output as? [Any], a.count == b.count {
            var count = 0
            for i in a.indices { count += try compare(a[i], b[i], at: "\(path)[\(i)]") }
            return count
        }
        guard (input as AnyObject).isEqual(output) else {
            throw CameraError.invalid("\(path): value would change on export.")
        }
        return 0
    }

    /// Foundation can collapse duplicate keys (including escaped spellings) before decoding.
    /// Each unquoted colon in well-formed JSON must survive as exactly one object member.
    /// Also reject trailing commas that some Foundation versions accept.
    private static func checkSyntax(_ data: Data) throws -> Int {
        guard data.count <= maximumBytes, !data.contains(0), String(data: data, encoding: .utf8) != nil,
              !data.starts(with: [0xef, 0xbb, 0xbf]) else {
            throw CameraError.invalid("Expected UTF-8 JSON without BOM, at most 1 MiB.")
        }
        var quoted = false, escaped = false, comma = false
        // Every v1 number is an integer or an exact half step. Check the original digits
        // before a Double decoder can silently round e.g. 1.00000000000000001 to 1.
        var decimalPlaces: Int?
        var precedingDigit = false
        var members = 0, depth = 0
        for byte in data {
            if quoted {
                if escaped { escaped = false }
                else if byte == 92 { escaped = true }
                else if byte == 34 { quoted = false }
                continue
            }
            if (48...57).contains(byte) {
                if let position = decimalPlaces {
                    guard byte == 48 || (position == 0 && byte == 53) else {
                        throw CameraError.invalid("Use exact half steps for tone settings and whole numbers elsewhere.")
                    }
                    decimalPlaces = position + 1
                }
                precedingDigit = true
                comma = false
                continue
            }
            if precedingDigit && (byte == 69 || byte == 101) {
                throw CameraError.invalid("Use plain decimal notation for recipe numbers.")
            }
            precedingDigit = false
            decimalPlaces = byte == 46 ? 0 : nil
            switch byte {
            case 9, 10, 13, 32: continue
            case 34: quoted = true
            case 58: members += 1
            case 91, 123:
                depth += 1
                guard depth <= 4 else { throw CameraError.invalid("Recipe document nesting exceeds v1.") }
            case 93, 125:
                guard !comma else { throw CameraError.invalid("Trailing comma in recipe document.") }
                depth -= 1
            default: break
            }
            comma = byte == 44
        }
        return members
    }
}

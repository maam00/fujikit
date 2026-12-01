// RecipeFile: read exactly one recipe from a JSON file, for the commands that take a single look
// (`fuji look-live`, `fuji rawconv --recipe`). `fuji load` takes several and has its own reader.
import Foundation

extension Recipe {
    /// Decode one recipe from a file's bytes: a recipe object, or an array holding exactly one.
    /// A file with several recipes (what `fuji load` takes) is refused with a message that says what to do,
    /// instead of surfacing a raw `DecodingError`.
    public static func single(from data: Data, pathLabel: String) throws -> Recipe {
        let json = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        guard let list = json as? [Any] else {
            return try JSONDecoder().decode(Recipe.self, from: data)
        }
        guard list.count == 1 else {
            throw CameraError.invalid(
                "\(pathLabel) holds \(list.count) recipes; this command takes one. "
                    + "Put a single recipe object in its own file (see examples/recipes/street-chrome.json). "
                    + "Files with several recipes are for `fuji load`."
            )
        }
        return try JSONDecoder().decode(Recipe.self, from: JSONSerialization.data(withJSONObject: list[0]))
    }
}

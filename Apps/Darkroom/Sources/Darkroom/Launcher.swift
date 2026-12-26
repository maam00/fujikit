import Foundation

@main
enum Launcher {
    @MainActor
    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        guard args.first == "--edition" else { Darkroom.main(); return }
        do {
            let result = try await edition(Array(args.dropFirst()))
            FileHandle.standardOutput.write(result + Data([10]))
        } catch {
            FileHandle.standardError.write(Data("Darkroom: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    /// Offline entry point for Dial In. This path cannot open a USB session or change camera settings.
    static func edition(_ args: [String]) async throws -> Data {
        let usage = Failure("Usage: Darkroom --edition --input FOLDER --out NEW_FOLDER [--title TEXT] [--count 1…20]")
        var options = [String: String]()
        guard args.count.isMultiple(of: 2) else { throw usage }
        for i in stride(from: 0, to: args.count, by: 2) {
            let flag = args[i]
            guard ["--input", "--out", "--count", "--title"].contains(flag), options[flag] == nil else { throw usage }
            options[flag] = args[i+1]
        }
        guard let path = options["--input"], !path.isEmpty, let dest = options["--out"], !dest.isEmpty,
              let count = Int(options["--count"] ?? "12"), (1...20).contains(count) else { throw usage }
        let fm = FileManager.default
        let input = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
        let out = URL(fileURLWithPath: dest, isDirectory: true).standardizedFileURL
        let parent = out.deletingLastPathComponent().resolvingSymlinksInPath()
        let target = parent.appendingPathComponent(out.lastPathComponent, isDirectory: true)
        guard try input.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true,
              !target.pathComponents.starts(with: input.pathComponents),
              !fm.fileExists(atPath: target.path) else {
            throw Failure("Choose a new output folder outside the photo folder.")
        }
        try fm.createDirectory(at: target, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let output = try await Trip.run(source: input, raw: false, looks: [], limit: count,
                                         title: options["--title"] ?? "", into: target) { message in
            FileHandle.standardError.write(Data((message + "\n").utf8))
        }
        return try JSONSerialization.data(withJSONObject: [
            "schema_version": "dialin.edition.v1", "output": output.folder.path,
            "count": output.picks.count, "magazine": "Edition/Magazine.pdf", "stories": "Edition/Stories",
            "carousel": "Edition/Carousel", "picks": "Picks", "camera_operations": 0, "provider_calls": 0
        ], options: [.sortedKeys, .withoutEscapingSlashes])
    }
}

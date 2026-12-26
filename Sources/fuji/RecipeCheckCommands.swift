#if os(macOS)
import Foundation
import FujiKit

extension CLI {
    private struct RecipeCheck: Encodable {
        let version: Int
        let kind: RecipeExchange.Kind
        let count: Int
        let model: String?
        let firmware: String?
        let notices: [String]
    }

    static func recipeCheck(_ o: Options) -> Int32 {
        let usage = """
        fuji recipe-check <file.json> [--model MODEL [--firmware FW]] [--json]
        Offline validation of every look and all plan metadata. Model checks slot restrictions.
        Firmware also checks USB write qualification. No camera access or writes.
        """
        if o.flags.contains("--help") || o.flags.contains("-h") { print(usage); return 0 }
        do {
            try rejectUnknownFlags(o, allowed: ["--json", "--model", "--firmware"])
            guard o.positional.count == 1 else { throw CameraError.invalid(usage) }
            let model = o.values["--model"], firmware = o.values["--firmware"]
            let path = (o.positional[0] as NSString).expandingTildeInPath
            let file = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
            defer { try? file.close() }
            var data = Data()
            while data.count <= RecipeExchange.maximumBytes,
                  let chunk = try file.read(upToCount: RecipeExchange.maximumBytes + 1 - data.count), !chunk.isEmpty {
                data.append(chunk)
            }
            let checked = try RecipeExchange.decode(data, model: model, firmware: firmware)
            var notices: [String] = []
            for (index, r) in checked.document.recipes.enumerated() {
                let label = "Look \(index + 1)"
                if r.name != r.slotName {
                    notices.append("\(label): slot name becomes \(String(reflecting: r.slotName)).")
                }
                if r.whiteBalance != .kelvin && r.kelvin != 0 {
                    notices.append("\(label): kelvin is preserved but inactive.")
                }
                if r.filmSim.isMonochrome && (r.color != 0 || r.colorChrome != .off ||
                    r.colorChromeFxBlue != .off || r.wbShiftR != 0 || r.wbShiftB != 0) {
                    notices.append("\(label): monochrome ignores color-only settings on slot writes.")
                }
            }
            let report = RecipeCheck(version: RecipeExchange.version, kind: checked.document.kind,
                                     count: checked.document.recipes.count, model: model, firmware: firmware, notices: notices)
            if o.flags.contains("--json") { printJSON(report) }
            else {
                print("Valid recipe exchange v\(report.version) \(report.kind.rawValue), \(report.count) look(s). Offline only.")
                for notice in notices { print(notice) }
            }
            return 0
        } catch {
            if o.flags.contains("--json") { printJSON(["error": String(describing: error)]) }
            else { print("error: \(error)") }
            return 1
        }
    }
}
#endif

import Foundation
import Testing
@testable import Darkroom

@Suite("Opt-in release checks")
struct UpdateTests {
    private func release(_ version: String, stable: Bool = true, complete: Bool = true) throws -> Data {
        let file = "FujiKit-Darkroom-\(version)-macos-arm64.dmg"
        return try JSONSerialization.data(withJSONObject: [
            "tag_name": version, "draft": false, "prerelease": !stable,
            "assets": (complete ? [file, file + ".sha256"] : [file]).map { ["name": $0, "state": "uploaded"] }
        ] as [String: Any])
    }

    @Test func stableOnly() throws {
        #expect(try Releases.newer(release("v0.10.0"), than: "0.9.9") == "0.10.0")
        #expect(try Releases.newer(release("v0.6.0", complete: false), than: "0.7.0") == nil)
        #expect(try Releases.newer(release("v1.0.0"), than: "1.0.0") == nil)
        for tag in ["v1.0.0-beta", "1.0.0", "v1.-2.3", "v.2.0", "v01.0.1", "v1.0.1/path"] {
            #expect(throws: Failure.self) { try Releases.newer(release(tag), than: "0.6.0") }
        }
        #expect(throws: Failure.self) { try Releases.newer(release("v1.0.0", stable: false), than: "0.7.0") }
        #expect(throws: Failure.self) { try Releases.newer(release("v1.0.0", complete: false), than: "0.7.0") }
        #expect(throws: Failure.self) { try Releases.newer(Data(count: Releases.limit + 1), than: "0.7.0") }
    }

    @Test func throttled() {
        let time = Date(timeIntervalSince1970: 200000)
        #expect(Releases.due(now: time, last: 0))
        #expect(Releases.due(now: time, last: 113600))
        #expect(!Releases.due(now: time, last: 113601))
    }
}

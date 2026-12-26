import Foundation
import SwiftUI

/// A release notification can only open the project's release page in a browser.
/// No executable code is fetched, installed or run by this checker.
enum Releases {
    static let page = URL(string: "https://github.com/maam00/fujikit/releases/latest")!
    static let endpoint = URL(string: "https://api.github.com/repos/maam00/fujikit/releases/latest")!
    static let setting = "darkroom.automaticUpdateChecks"
    static let checked = "darkroom.lastUpdateAttempt"
    static let limit = 256 * 1024
    static var current: String? { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String }

    static func due(now: Date, last: Double) -> Bool {
        last <= 0 || now.timeIntervalSince1970 - last >= 86400
    }

    private static func components(_ version: String) throws -> [Int] {
        let fields = version.split(separator: ".", omittingEmptySubsequences: false)
        guard fields.count == 3, version.utf8.count <= 32 else { throw Failure("Unknown release version.") }
        return try fields.map {
            guard let n = Int($0), n >= 0, String(n) == $0 else { throw Failure("Invalid version.") }
            return n
        }
    }

    static func newer(_ data: Data, than installed: String) throws -> String? {
        struct Release: Decodable {
            let tag_name: String, draft: Bool, prerelease: Bool, assets: [Asset]
            struct Asset: Decodable { let name: String, state: String }
        }
        guard data.count <= limit else { throw Failure("Release information is too large.") }
        let info = try JSONDecoder().decode(Release.self, from: data)
        guard !info.draft, !info.prerelease, info.tag_name.hasPrefix("v") else {
            throw Failure("No stable release found.")
        }
        let candidate = String(info.tag_name.dropFirst())
        guard try components(installed).lexicographicallyPrecedes(components(candidate)) else { return nil }
        let file = "FujiKit-Darkroom-\(info.tag_name)-macos-arm64.dmg"
        guard [file, file + ".sha256"].allSatisfy({ name in
            info.assets.contains { $0.name == name && $0.state == "uploaded" }
        }) else { throw Failure("The new Mac package is not ready yet.") }
        return candidate
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    static func check() async throws -> String? {
        guard let current else { throw Failure("Version checks require the packaged app.") }
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 15
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: endpoint)
        request.setValue("FujiKit-Darkroom", forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == endpoint,
              http.expectedContentLength <= limit else { throw Failure("GitHub release information is unavailable.") }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw Failure("Release information is too large.") }
            data.append(byte)
        }
        return try newer(data, than: current)
    }
}

struct UpdateSettings: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(Releases.setting) private var automatic = false
    @AppStorage(Releases.checked) private var last: Double = 0
    @Binding var available: String?
    @State private var message = ""
    @State private var checking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Darkroom \(Releases.current ?? "development build")").font(.title.bold())
            Toggle("Check on launch, at most once a day", isOn: $automatic)
            Text("Checks contact GitHub for public release details. GitHub sees your IP address. No photographs, camera details or preferences are sent. You decide when to download and install.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let available { Text("Darkroom \(available) is available.").font(.headline) }
            if !message.isEmpty { Text(message).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button(checking ? "Checking…" : "Check now") {
                    checking = true
                    last = Date.now.timeIntervalSince1970
                    message = ""
                    Task {
                        defer { checking = false }
                        do {
                            available = try await Releases.check()
                            if available == nil { message = "You’re up to date." }
                        } catch { message = error.localizedDescription }
                    }
                }.disabled(checking)
                Link("View releases ↗", destination: Releases.page)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(26).frame(width: 455)
    }
}

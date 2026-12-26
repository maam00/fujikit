import AppKit
import SwiftUI
import FujiKit

@MainActor
struct CameraGuide: View {
    @Environment(\.dismiss) private var dismiss
    @State private var model = "X100VI"
    @State private var firmware = ""
    @State private var observation: CameraMatch?
    @State private var review: CameraMatch?
    @State private var inspection: Task<Void, Never>?
    @State private var problem: String?
    @State private var copied = false

    private let amber = Color(red: 0.97, green: 0.69, blue: 0.35)
    private var match: CameraMatch? { observation ?? CameraMatch.lookup(model: model, firmware: firmware) }
    private var verified: [String] { CameraCompatibility.verifiedFirmware(model: model).sorted() }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "camera.aperture").foregroundStyle(amber)
                Text(review == nil ? "Camera compatibility" : "Review your report").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(20)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let review {
                        preview(review)
                    } else {
                        selection
                        Divider()
                        capabilities
                        if let match, match.writeStatus != .verified {
                            Divider()
                            contribution(match)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(22)
            }
            Divider()
            HStack(spacing: 14) {
                if let review {
                    Button("Back", systemImage: "chevron.left") { self.review = nil }
                    Spacer()
                    Button(copied ? "Copied" : "Copy report", systemImage: copied ? "checkmark" : "doc.on.doc") {
                        NSPasteboard.general.clearContents()
                        copied = NSPasteboard.general.setString(review.report, forType: .string)
                    }.disabled(review.report.isEmpty)
                    Link("Open GitHub issue form", destination: CameraMatch.issue)
                        .buttonStyle(.borderedProminent)
                } else {
                    Link("Full guide on GitHub", destination: CameraMatch.guide)
                    Spacer()
                    Button("Review report…", systemImage: "doc.text.magnifyingglass") {
                        copied = false
                        review = match
                    }.buttonStyle(.borderedProminent).disabled(inspection != nil || match == nil)
                }
            }.padding(18)
        }
        .frame(width: 645, height: 560)
        .tint(amber)
        .onDisappear { inspection?.cancel() }
    }

    private var selection: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Look up your camera offline").font(.headline)
            HStack(spacing: 12) {
                Picker("Model", selection: Binding(get: { model }, set: { select($0, "") })) {
                    ForEach(CameraMatch.models, id: \.self) { Text($0).tag($0) }
                }.frame(width: 175)
                Text("Firmware")
                TextField("e.g. 1.32", text: Binding(get: { firmware }, set: { select(model, $0) }))
                    .frame(width: 85)
                    .accessibilityLabel("Firmware version")
                Spacer()
                if inspection != nil {
                    ProgressView().controlSize(.small)
                    Text("Reading USB…")
                } else {
                    Button("Read from USB", systemImage: "cable.connector", action: inspect)
                }
            }.disabled(inspection != nil)
            if let problem {
                Text(problem).foregroundStyle(amber)
            } else if let count = observation?.advertisedSlotPropertyCount {
                Text("Read via USB. The camera lists \(count) of 26 slot properties. No slot was tested.")
                    .foregroundStyle(.secondary)
            } else {
                Text("For the optional USB check, connect one camera in USB RAW CONV./BACKUP RESTORE. This reads device information only.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if !firmware.isEmpty && match == nil {
                Text("Enter the exact version with two digits after the point, such as 1.32.").foregroundStyle(amber)
            }
        }
    }

    private var capabilities: some View {
        VStack(alignment: .leading, spacing: 14) {
            row("Recipe slots", icon: "slider.horizontal.3") {
                if let match {
                    switch match.writeStatus {
                    case .verified:
                        Text("USB slot writes verified for \(model) \(match.firmware) in FujiKit.").bold()
                    case .readOnly:
                        Text("Read-only for \(model) \(match.firmware). USB slot writes await verification.").foregroundStyle(amber)
                    case .unsupported:
                        Text("USB slot writes and the supervised slot test are unavailable for this model.")
                    }
                    if let url = match.record {
                        Link(match.isCommunityXT5 ? "Community record · third-party port" : "View hardware record", destination: url)
                    }
                } else {
                    Text("Enter your firmware to check this exact combination.").foregroundStyle(.secondary)
                }
                if !verified.isEmpty {
                    Text("Verified versions for \(model)  ·  \(verified.joined(separator: "  ·  "))")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            row("Camera looks", icon: "camera.filters") {
                if model == "X100VI" {
                    Text("Darkroom offers in-camera RAW development for X100VI RAFs. This preview uses a separate RAW profile and leaves recipe slots alone.")
                } else {
                    Text("Darkroom’s in-camera RAW development is limited to the X100VI. Use Existing JPEGs with this camera.")
                }
            }
            row("Photo import", icon: "photo.on.rectangle") {
                Text("Open JPEGs and PNGs from a folder. USB CARD READER needs a complete card listing. This check skips transfers.")
            }
        }
    }

    private func row(_ label: String, icon: String, @ViewBuilder content: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Label(label, systemImage: icon).font(.headline).frame(width: 138, alignment: .leading)
            VStack(alignment: .leading, spacing: 5, content: content).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func contribution(_ match: CameraMatch) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            if match.isCommunityXT5 {
                Text("Help verify X-T5 firmware 4.32").font(.headline)
                Text("A browser-based test passed. FujiKit still needs a Mac retest after the Grain Off restore fix.")
                Link("Follow the X-T5 retest in issue #31", destination: CameraMatch.xt5Issue)
            } else {
                Text("Help add your camera").font(.headline)
                Text("Review a short report and share it on GitHub without using Terminal.")
            }
            if match.writeStatus == .readOnly {
                DisclosureGroup("Optional supervised test in Terminal") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("With the latest fuji installed, start with the read-only check.")
                        Text("fuji qualify-guide").font(.body.monospaced()).textSelection(.enabled)
                        Text("The separate full test temporarily replaces the last custom slot. Read the full guide first. Only share a reviewed final record.json.")
                    }.padding(.vertical, 6)
                }
            }
        }
    }

    private func preview(_ match: CameraMatch) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(match.advertisedSlotPropertyCount == nil ? "Manual lookup" : "USB identification only").font(.headline)
            Text("This is the entire report. It contains no serial number, photos or saved recipes. It cannot unlock slot writes.")
            Text(verbatim: match.report).font(.callout.monospaced()).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding(13)
                .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 10))
            Text("To share, copy the report, open the GitHub form and paste it into the redacted output field. Leave the write-test boxes unchecked. Check your post before submitting.")
            Text("GitHub issues are public. Never attach your backup, logs or session folder.")
                .foregroundStyle(amber)
        }
    }

    private func select(_ name: String, _ version: String) {
        observation = nil
        problem = nil
        model = name
        firmware = version
    }

    private func inspect() {
        guard inspection == nil else { return }
        select(model, "")
        inspection = Task {
            defer { inspection = nil }
            do {
                let found = try await CameraMatch.inspect(via: ImageCaptureTransport(catalogTimeout: .seconds(6)))
                try Task.checkCancellation()
                model = found.model
                firmware = found.firmware
                observation = found
            } catch {
                // Do not show raw USB errors or transport metadata in a shareable screen.
                problem = "Could not identify a listed Fujifilm camera. Check USB mode and cable, or enter the model and version above."
            }
        }
    }
}

import SwiftUI
import UniformTypeIdentifiers
import FujiKit

@main
struct Darkroom: App {
    var body: some Scene {
        Window("FujiKit Darkroom", id: "darkroom") {
            Workspace()
                .frame(minWidth: 880, minHeight: 580)
                .preferredColorScheme(.dark)
                .onAppear { NSApp.setActivationPolicy(.regular); NSApp.activate(ignoringOtherApps: true) }
        }
        .defaultSize(width: 1180, height: 790)
        .windowStyle(.hiddenTitleBar)
    }
}

private struct Proof: View {
    let url: URL
    @State private var photo: CGImage?
    @State private var invalid = false

    var body: some View {
        Group {
            if let photo {
                Image(decorative: photo, scale: 1).resizable().aspectRatio(contentMode: .fit)
            } else if invalid {
                Label("Unreadable image", systemImage: "exclamationmark.triangle")
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task(id: url) {
            photo = nil
            invalid = false
            let file = url
            let decoded = await Task.detached(priority: .userInitiated) {
                try? PrintStyle.thumbnail(file, pixels: 1700)
            }.value
            guard !Task.isCancelled else { return }
            photo = decoded
            invalid = decoded == nil
        }
    }
}

@MainActor
private struct Workspace: View {
    @State private var frames: [Frame] = []
    @State private var picks: [URL] = []
    @State private var focus: URL?
    @State private var style: PrintStyle = .matte
    @State private var blind = false
    @State private var busy = ""
    @State private var problem: String?
    @State private var source: URL?
    @State private var variants = Session.defaults
    @State private var approval = false
    @State private var saved: URL?
    @State private var enabled = Set(Session.defaults.map(\.name))
    private let accent = Color(red: 0.97, green: 0.69, blue: 0.35)
    private var selected: [RenderVariant] { variants.filter { enabled.contains($0.name) } }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: "camera.aperture").font(.title2).foregroundStyle(accent)
                Text("FujiKit").font(.title2.bold()) + Text("  Darkroom").font(.title2.weight(.light))
                Spacer()
                if !frames.isEmpty {
                    Toggle("Hide names", isOn: $blind).toggleStyle(.checkbox)
                        .onChange(of: blind) { _, on in if on { frames.shuffle() } }
                    Button { focus = nil } label: { Label("Compare", systemImage: "square.grid.2x2") }
                        .disabled(focus == nil)
                }
                Button("Add photos…", systemImage: "photo.stack", action: addPhotos)
                    .keyboardShortcut("o", modifiers: .command)
                Button("Open RAF…", systemImage: "camera", action: chooseRAF)
            }.padding(.horizontal, 22).frame(height: 65)
            Divider()
            if frames.isEmpty {
                welcome
            } else {
                grid
            }
            Divider()
            HStack(spacing: 12) {
                if !busy.isEmpty {
                    ProgressView().controlSize(.small)
                    Text(busy)
                } else {
                    if !frames.isEmpty {
                        Button("Clear session") { frames = []; picks = []; focus = nil; saved = nil; blind = false }
                            .help("Remove photos from this window. All files stay on disk.")
                    }
                    if let saved {
                        Button("Show folder", systemImage: "folder") { NSWorkspace.shared.open(saved) }
                    }
                }
                Spacer()
                Text("\(picks.count) picked").foregroundStyle(.secondary).monospacedDigit()
                Picker("Format", selection: $style) {
                    ForEach(PrintStyle.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().fixedSize()
                Button("Export picks…", action: export).buttonStyle(.borderedProminent)
                    .disabled(picks.isEmpty)
            }.padding(.horizontal, 21).frame(height: 63)
        }
        .background(Color(white: 0.075))
        .tint(accent)
        .disabled(!busy.isEmpty)
        .sheet(isPresented: $approval) { settings }
        .alert("FujiKit Darkroom", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") { problem = nil }
        } message: { Text(problem ?? "") }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("X100VI   /   USB RAW CONVERSION").font(.caption.monospaced().bold())
                .tracking(2).foregroundStyle(accent)
            Text("One frame.\nFour camera looks.").font(.system(size: 52, weight: .medium, design: .serif))
            Text("Send a RAW file to your X100VI over USB. The camera makes the JPEGs. Compare them here, then pick a sequence for a story or a magazine spread.")
                .font(.title3).foregroundStyle(.secondary).lineSpacing(4).frame(maxWidth: 520, alignment: .leading)
            HStack(spacing: 14) {
                Button("Open RAF…", action: chooseRAF).buttonStyle(.borderedProminent)
                Button("Review existing photos…", action: addPhotos)
            }.controlSize(.large)
            Text("JPEG and PNG review works without a camera.").foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var grid: some View {
        GeometryReader { geo in
            ScrollView {
                let single = focus != nil || frames.count == 1
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16), count: single ? 1 : 2), spacing: 18) {
                    ForEach(frames) { frame in
                        if focus == nil || focus == frame.url {
                            VStack(spacing: 8) {
                                Button {
                                    focus = focus == nil ? frame.url : nil
                                } label: {
                                    Proof(url: frame.url)
                                        .frame(maxWidth: .infinity)
                                        .frame(height: single ? max(280, geo.size.height - 82) : max(165, geo.size.height/2 - 67))
                                        .background(Color.black.opacity(0.68))
                                        .contentShape(Rectangle())
                                }.buttonStyle(.plain).help("Click to toggle a larger view")
                                HStack {
                                    Text(blind ? "Frame \((frames.firstIndex { $0.id == frame.id } ?? 0) + 1)" : frame.label)
                                        .font(.headline).lineLimit(1)
                                    if !blind {
                                        Button { problem = frame.note } label: { Image(systemName: "info.circle") }
                                            .buttonStyle(.plain).help(frame.note)
                                        Button { NSWorkspace.shared.activateFileViewerSelecting([frame.url]) } label: {
                                            Image(systemName: "folder")
                                        }.buttonStyle(.plain).help("Reveal original in Finder")
                                    }
                                    Spacer()
                                    if let i = picks.firstIndex(of: frame.url) {
                                        Button("Pick \(i+1)", systemImage: "checkmark.circle.fill") { picks.removeAll { $0 == frame.url } }
                                            .foregroundStyle(accent)
                                    } else {
                                        Button("Pick", systemImage: "circle") { picks.append(frame.url) }
                                    }
                                }
                            }
                        }
                    }
                }.padding(18)
            }
        }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("Render in camera").font(.title.bold())
            Text(source?.lastPathComponent ?? "").font(.body.monospaced())
            Text("Connect only the matching X100VI. Set Connection Mode to USB RAW CONV./BACKUP RESTORE and close other camera apps.")
            Divider()
            HStack {
                Button("Use recipe JSON…") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.json]
                    guard panel.runModal() == .OK, let file = panel.url else { return }
                    do {
                        variants = try Session.recipes(from: file)
                        enabled = Set(variants.map(\.name))
                    } catch {
                        let alert = NSAlert()
                        alert.messageText = "Cannot import this recipe"
                        alert.informativeText = String(describing: error)
                        alert.runModal()
                    }
                }
                Button("Built-in looks") {
                    variants = Session.defaults
                    enabled = Set(variants.map(\.name))
                }
            }
            ForEach(variants, id: \.name) { v in
                Toggle(v.label ?? v.name, isOn: Binding(
                    get: { enabled.contains(v.name) },
                    set: { if $0 { enabled.insert(v.name) } else { enabled.remove(v.name) } }))
                    .lineLimit(1).help(v.settings.summary)
            }
            Divider()
            Text("Some settings depend on the exposure. Review each frame’s info for adjustments or skipped settings.").font(.callout)
            Text("The camera receives the RAF once. Each look temporarily changes the RAW conversion profile. FujiKit retrieves the JPEG and requests removal of the temporary camera output. C1–C7 stay untouched.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("Cancel", role: .cancel) { approval = false }
                Spacer()
                Button("Choose folder and render \(selected.count)…") { render() }
                    .buttonStyle(.borderedProminent).disabled(selected.isEmpty)
            }
        }.frame(width: 430).padding(26)
    }

    private func folder() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Use this folder"
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func addPhotos() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.jpeg, .png]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        focus = nil
        for url in panel.urls where !frames.contains(where: { $0.url == url }) {
            frames.append(Frame(url: url, label: url.lastPathComponent, note: "Imported photo. Camera rendering history unknown."))
        }
        if blind { frames.shuffle() }
    }

    private func chooseRAF() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "raf") ?? .rawImage]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Session.checkRAF(url)
            source = url
            approval = true
        } catch { problem = error.localizedDescription }
    }

    private func render() {
        guard let source, let parent = folder() else { return }
        approval = false
        busy = "Preparing…"
        let looks = selected
        Task {
            defer { busy = "" }
            do {
                let output = try Session.newFolder(in: parent, prefix: "Renders")
                saved = output
                let transport = ImageCaptureTransport()
                let result = try await Session.render(source, variants: looks, into: output, via: transport) { msg in
                    await MainActor.run { busy = msg }
                }
                frames += result
                if blind { frames.shuffle() }
                focus = nil
            } catch { problem = String(describing: error) }
        }
    }

    private func export() {
        guard let parent = folder() else { return }
        let list = picks, layout = style
        busy = "Exporting…"
        Task {
            defer { busy = "" }
            do {
                let url = try await Task.detached { try layout.export(list, parent: parent) }.value
                saved = url
                NSWorkspace.shared.open(url)
            } catch { problem = error.localizedDescription }
        }
    }
}

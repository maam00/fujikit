import SwiftUI
import UniformTypeIdentifiers
import FujiKit

struct Darkroom: App {
    var body: some Scene {
        Window("FujiKit Darkroom", id: "darkroom") {
            Workspace()
                .frame(minWidth: 940, minHeight: 630)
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
        }.onDisappear { photo = nil }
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
    @State private var tripTitle = ""
    @State private var tripSource: URL?
    @State private var destination: URL?
    @State private var tripCount = 12
    @State private var cameraLooks = true
    @State private var edition: URL?
    @State private var editionRoot: URL?
    @State private var showPalette = false
    @State private var showGuide = false
    @State private var preferences = false
    @State private var updates = false
    @State private var available: String?
    @State private var initial = Set<URL>()
    @AppStorage(Releases.setting) private var automatic = false
    @AppStorage(Releases.checked) private var last: Double = 0
    @State private var job: Task<Void, Never>?
    @State private var stopping = false
    @State private var enabled = Set(Session.defaults.map(\.name))
    private let accent = Color(red: 0.97, green: 0.69, blue: 0.35)
    private var selected: [RenderVariant] { variants.filter { enabled.contains($0.name) } }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: "camera.aperture").font(.title2).foregroundStyle(accent)
                Text("FujiKit").font(.title2.bold()) + Text("  Darkroom").font(.title2.weight(.light))
                Spacer()
                if let edition {
                    Button("Magazine", systemImage: "book") { NSWorkspace.shared.open(edition) }
                    Button("Remake", action: redo).disabled(picks.isEmpty || picks.count > 20)
                        .help("Make a new magazine, carousel and Stories from your current picks.")
                }
                if !frames.isEmpty {
                    Toggle("Hide names", isOn: $blind).toggleStyle(.checkbox)
                        .onChange(of: blind) { _, on in if on { frames.shuffle() } }
                    Button { focus = nil } label: { Label("Compare", systemImage: "square.grid.2x2") }
                        .disabled(focus == nil)
                }
                Button("Add photos…", systemImage: "photo.stack", action: addPhotos)
                    .keyboardShortcut("o", modifiers: .command)
                Button("Open RAF…", systemImage: "camera", action: chooseRAF)
                Menu {
                    Button("Camera guide…") { showGuide = true }
                    Button("Personal selection…") { preferences = true }
                    Button(available == nil ? "Check for updates…" : "Update available…") { updates = true }
                } label: {
                    Image(systemName: available == nil ? "gearshape" : "arrow.down.circle.fill")
                }.menuStyle(.borderlessButton).fixedSize()
                    .accessibilityLabel("Camera guide, personal selection and updates")
                    .help("Camera guide, personal selection and updates")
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
                        Button("New shoot") { initial = []; frames = []; picks = []; focus = nil; saved = nil; edition = nil; blind = false; tripTitle = "" }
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
        .overlay {
            if job != nil {
                ZStack {
                    Color.black.opacity(0.72)
                    VStack(spacing: 18) {
                        ProgressView().controlSize(.large)
                        Text(stopping ? "Finishing the current operation safely…" : busy)
                            .multilineTextAlignment(.center).lineSpacing(3).font(.title3).frame(maxWidth: 460)
                        Button("Stop after this step") { stopping = true; job?.cancel() }.disabled(stopping)
                    }.padding(34).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
                }
            }
        }
        .sheet(isPresented: $showGuide) { CameraGuide() }
        .sheet(isPresented: $preferences) {
            let selection = Set(picks)
            PhotoPreferences(favorites: picks, passed: frames.map(\.url).filter { !selection.contains($0) },
                             changed: initial != selection)
        }
        .sheet(isPresented: $updates) { UpdateSettings(available: $available) }
        .task {
            guard automatic, Releases.due(now: .now, last: last) else { return }
            last = Date.now.timeIntervalSince1970
            available = try? await Releases.check()
        }
        .sheet(isPresented: $showPalette) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Camera looks").font(.title.bold())
                Text("Import a Dial In plan or Recipe Exchange file. Only development settings are applied.")
                palette
                Button("Done") { showPalette = false }.buttonStyle(.borderedProminent)
            }.padding(24).frame(width: 450)
        }
        .sheet(isPresented: $approval) { settings }
        .alert("FujiKit Darkroom", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") { problem = nil }
        } message: { Text(problem ?? "") }
    }

    private var welcome: some View {
        ScrollView {
            HStack(alignment: .center, spacing: 44) {
                VStack(alignment: .leading, spacing: 20) {
                    Text("DIAL IN    /    TRIP EDIT").font(.caption.monospaced().bold()).tracking(2).foregroundStyle(accent)
                    Text("One shoot.\nOne edition.").font(.system(size: 49, weight: .medium, design: .serif))
                    Text("Find the moments that stand apart. Put them in order and turn them into a magazine, a carousel and a set of Stories.")
                        .font(.title3).lineSpacing(4).foregroundStyle(.secondary)
                    Divider()
                    Text(cameraLooks ? "The X100VI develops every chosen frame. Get a complete edition for each look, plus a mix of the local editor’s favorites." :
                        "Use existing JPEGs and PNGs. Choose a Dial In finish folder to keep your reviewed sequence exactly as you picked it.")
                        .lineSpacing(3)
                    Text("On this Mac  ·  No account or uploads").font(.callout).foregroundStyle(.secondary)
                    HStack {
                        Button("Camera guide…") { showGuide = true }
                        Button("Personal selection…") { preferences = true }
                    }.buttonStyle(.link)
                    if let available {
                        Button("Darkroom " + available + " is available") { updates = true }.buttonStyle(.link)
                    }
                }.frame(maxWidth: 375, alignment: .leading)
                VStack(alignment: .leading, spacing: 14) {
                    Text("Shoot").font(.headline)
                    HStack {
                        Button { tripSource = nil } label: {
                            Label("USB camera", systemImage: tripSource == nil ? "checkmark.circle.fill" : "camera")
                        }
                        Button {
                            if let url = folder() { tripSource = url }
                        } label: {
                            Label(tripSource?.lastPathComponent ?? "Photo folder…",
                                  systemImage: tripSource == nil ? "folder" : "checkmark.circle.fill")
                                .lineLimit(1).truncationMode(.middle)
                        }.help(tripSource?.path ?? "Choose a local shoot, a card in a reader or a Dial In finish folder.")
                    }
                    Picker("Process", selection: $cameraLooks) {
                        Text("Existing JPEGs").tag(false)
                        Text("Camera looks").tag(true)
                    }.labelsHidden().pickerStyle(.segmented)
                    Text(instructions).font(.callout).lineSpacing(2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if cameraLooks {
                        HStack {
                            Button("Looks · \(selected.count)…") { showPalette = true }
                            Text(selected.map { $0.label ?? $0.name }.joined(separator: "  /  ")).font(.caption)
                                .lineLimit(2).foregroundStyle(.secondary)
                        }
                    }
                    Divider()
                    HStack {
                        TextField("Edition title (optional)", text: $tripTitle)
                        Stepper("Up to \(tripCount)", value: $tripCount, in: 1...20).fixedSize()
                    }
                    Button { if let path = folder() { destination = path } } label: {
                        Label(destination?.lastPathComponent ?? "Pictures / FujiKit Darkroom", systemImage: "folder")
                            .font(.callout).lineLimit(1)
                    }.buttonStyle(.link).help("Change save location. Use a private folder outside cloud sync.")
                    Button(action: { startTrip() }) {
                        Label(cameraLooks ? "Develop my shoot" : "Make my edition", systemImage: "book.pages")
                            .frame(maxWidth: .infinity)
                    }.controlSize(.large).buttonStyle(.borderedProminent)
                        .disabled(cameraLooks && selected.isEmpty)
                    if cameraLooks {
                        Text("Uses the RAW profile and removes verified temporary renders from the camera. Leaves C1–C7 and card originals alone.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    if Bundle.main.url(forResource: "Sample", withExtension: nil) != nil {
                        Divider()
                        Button("Try a sample shoot", systemImage: "play.circle") { startTrip(sample: true) }
                            .buttonStyle(.link)
                        Text("Eight NASA JPEGs → five picks. No camera needed.").font(.caption).foregroundStyle(.secondary)
                    }
                }.padding(24).frame(width: 390, alignment: .leading)
                    .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 17))
            }.padding(.horizontal, 28).padding(.vertical, 22).frame(maxWidth: .infinity)
        }.defaultScrollAnchor(.center, for: .alignment)
    }

    private var instructions: String {
        if tripSource != nil {
            return cameraLooks
                ? "Use a folder of X100VI RAFs. Connect one charged X100VI in USB RAW CONV./BACKUP RESTORE."
                : "Include subfolders, up to 2,000 photos. A reviewed Dial In Sequence keeps its own order and length (up to 20)."
        }
        return cameraLooks
            ? "Connect one charged X100VI in USB CARD READER. Copy up to 100 newest RAFs from the last shoot day. When prompted, switch to USB RAW CONV./BACKUP RESTORE and reconnect."
            : "Connect one Fujifilm in USB CARD READER. Copy up to 100 newest JPEGs from the last shoot day. Leave the camera connected until copying finishes."
    }

    private func startTrip(sample: Bool = false) {
        let location: URL?
        if sample {
            guard let folder = Bundle.main.url(forResource: "Sample", withExtension: nil) else {
                problem = "Sample shoot is missing from this copy of Darkroom."
                return
            }
            location = folder
        } else { location = tripSource }
        let raw = !sample && cameraLooks, looks = selected, limit = sample ? 5 : tripCount
        let title = sample ? "Earth from orbit" : tripTitle
        let chosen = destination
        busy = "Preparing the edit…"
        saved = nil
        edition = nil
        stopping = false
        job = Task {
            defer { busy = ""; job = nil; stopping = false }
            do {
                let parent: URL
                if let chosen { parent = chosen }
                else {
                    parent = try FileManager.default.url(for: .picturesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                        .appendingPathComponent("FujiKit Darkroom")
                    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true,
                                                           attributes: [.posixPermissions: 0o700])
                }
                let root = try Session.newFolder(in: parent, prefix: "Shoot " + ImportDay.today())
                saved = root
                if sample, let location {
                    try FileManager.default.copyItem(at: location.appendingPathComponent("CREDITS.txt"),
                                                     to: root.appendingPathComponent("CREDITS.txt"))
                }
                let result = try await Trip.run(source: location, raw: raw, looks: looks, limit: limit, title: title,
                                                into: root, useTaste: !sample) { message in
                    await MainActor.run { busy = message }
                }
                frames = result.frames
                initial = Set(result.picks)
                tripTitle = result.title
                picks = result.picks
                focus = nil
                blind = false
                editionRoot = root
                edition = root.appendingPathComponent("Edition/Magazine.pdf")
                if let edition { NSWorkspace.shared.open(edition) }
            } catch {
                let message = Task.isCancelled ? "Stopped. Completed files are still on disk." : error.localizedDescription
                problem = message + (saved == nil ? "" : "\nUse Show folder to inspect any saved files.")
            }
        }
    }

    private func redo() {
        guard let saved = editionRoot else { return }
        let urls = picks, title = tripTitle
        busy = "Rebuilding your edition…"
        Task {
            defer { busy = "" }
            do {
                let out = try Session.newFolder(in: saved, prefix: "Revision")
                try await Edition.export(urls, title: title, into: out) { message in await MainActor.run { busy = message } }
                edition = out.appendingPathComponent("Magazine.pdf")
                if let edition { NSWorkspace.shared.open(edition) }
            } catch { problem = error.localizedDescription }
        }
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

    @ViewBuilder private var palette: some View {
            HStack {
                Button("Use plan or recipe JSON…") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.json]
                    guard panel.runModal() == .OK, let file = panel.url else { return }
                    do {
                        variants = try Trip.palette(file)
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
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("Render in camera").font(.title.bold())
            Text(source?.lastPathComponent ?? "").font(.body.monospaced())
            Text("Connect only the matching X100VI. Set Connection Mode to USB RAW CONV./BACKUP RESTORE and close other camera apps.")
            Divider()
            palette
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

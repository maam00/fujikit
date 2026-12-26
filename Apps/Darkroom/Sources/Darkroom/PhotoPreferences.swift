import SwiftUI

struct PhotoPreferences: View {
    let favorites: [URL]
    let passed: [URL]
    let changed: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var state = Taste.Status(enabled: false, count: 0)
    @State private var working = false
    @State private var message = ""
    @State private var reset = false
    @State private var first: URL?
    @State private var second: URL?
    @State private var task: Task<Void, Never>?
    @State private var used = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Personal selection").font(.title.bold())
            Text("Teach Darkroom which photos you prefer. Future automatic edits can favor similar light, color and composition. Your reviewed Dial In sequence always keeps its order.")
                .fixedSize(horizontal: false, vertical: true)
            Toggle("Use my preferences for automatic edits", isOn: Binding(
                get: { state.enabled }, set: { value in run { try await Taste.shared.setEnabled(value) } }))
                .disabled(working)
            Text("\(state.count) favorite examples learned on this Mac").foregroundStyle(.secondary)
            Divider()
            VStack(alignment: .leading, spacing: 9) {
                Text("From the grid").font(.headline)
                Text("Pick the frames you want and leave the alternatives unpicked. Only teach from a set you’ve reviewed.").fixedSize(horizontal: false, vertical: true)
                Button("Learn from \(favorites.count) picks and \(passed.count) alternatives") {
                    run {
                        try await Taste.shared.train(preferred: favorites, others: passed)
                        used = true
                        message = "Updated from the grid."
                    }
                }.disabled(!changed || favorites.isEmpty || passed.isEmpty || used)
                Divider()
                Text("From a previous shoot").font(.headline)
                Text("Use two separate folders of JPEGs or PNGs. Include only pictures you compared.").fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Favorites…") { first = folder("Favorites") }
                    Text(first?.lastPathComponent ?? "Choose your picks").lineLimit(1).foregroundStyle(.secondary)
                }
                HStack {
                    Button("Passed over…") { second = folder("Alternatives") }
                    Text(second?.lastPathComponent ?? "Choose the alternatives").lineLimit(1).foregroundStyle(.secondary)
                }
                Button("Learn from these folders") {
                    guard let first, let second else { return }
                    run {
                        let a = first.resolvingSymlinksInPath().pathComponents
                        let b = second.resolvingSymlinksInPath().pathComponents
                        guard !a.starts(with: b), !b.starts(with: a) else {
                            throw Failure("Choose separate folders outside each other.")
                        }
                        try await Taste.shared.train(favoritesFolder: first, othersFolder: second)
                        self.first = nil
                        self.second = nil
                        message = "Updated from your folders."
                    }
                }.disabled(first == nil || second == nil)
            }.disabled(working || !state.enabled)
            if working {
                HStack { ProgressView().controlSize(.small); Text("Working locally…"); Button("Stop") { task?.cancel() } }
            } else if !message.isEmpty { Text(message).fixedSize(horizontal: false, vertical: true) }
            Text("Experimental. Learning is manual. Only averages and counters are saved. Repeating a lesson gives it extra weight. Turning this off pauses use and keeps your profile.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Forget preferences…", role: .destructive) { reset = true }.disabled(!state.enabled && state.count == 0)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }.disabled(working)
        }
        .padding(24).frame(width: 495)
        .interactiveDismissDisabled(working)
        .task { state = await Taste.shared.status() }
        .confirmationDialog("Erase learned preferences and disable personalization?", isPresented: $reset, titleVisibility: .visible) {
            Button("Forget preferences", role: .destructive) {
                run { try await Taste.shared.reset(); used = false; message = "Preferences erased." }
            }
        }
    }

    private func folder(_ prompt: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = prompt
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        working = true
        message = ""
        task = Task {
            do { try await action() }
            catch is CancellationError { message = "Canceled." }
            catch { message = error.localizedDescription }
            state = await Taste.shared.status()
            working = false
            task = nil
        }
    }
}

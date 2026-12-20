import SwiftUI

/// The iPhone's local library. Files are copied to the watch before playing, so they also
/// work away from the phone.
struct PhoneFilesView: View {
    let path: String
    private let library = PhoneLibrary.shared
    private let link = PhoneLink.shared
    @State private var entries: [PhoneFileEntry] = []
    @State private var isLoading = false
    @State private var errorMessage: String?

    var body: some View {
        List {
            if path.isEmpty, !library.items.isEmpty {
                Section(NSLocalizedString("En el reloj", comment: "watch: files already copied")) {
                    ForEach(library.items) { item in
                        NavigationLink(value: Route.play(.phoneFile(path: item.path), title: item.name)) {
                            IconRow(item.name, systemImage: "waveform", detail: item.duration.map(formatHMSCompact))
                        }
                    }
                    .onDelete { offsets in
                        offsets.map { library.items[$0] }.forEach(library.remove)
                    }
                }
            }
            Section(path.isEmpty ? NSLocalizedString("En el iPhone", comment: "watch: files on the phone") : "") {
                if let errorMessage { Text(errorMessage) }
                if isLoading, entries.isEmpty {
                    ProgressView()
                } else if !link.isReachable, entries.isEmpty {
                    Text(NSLocalizedString("El iPhone no está disponible", comment: "watch: phone out of reach"))
                        .foregroundStyle(.secondary)
                } else if entries.isEmpty, errorMessage == nil {
                    Text(NSLocalizedString("Sin resultados", comment: "no results")).foregroundStyle(.secondary)
                }
                ForEach(entries) { row(for: $0) }
            }
        }
        .navigationTitle(path.isEmpty ? "iPhone" : (path as NSString).lastPathComponent)
        .tutorialTip(.watchPhoneFiles)
        .task(id: link.isReachable) { await load() }
    }

    @ViewBuilder
    private func row(for entry: PhoneFileEntry) -> some View {
        if entry.isDirectory {
            NavigationLink(value: Route.phone(path: entry.path)) {
                IconRow(entry.name, systemImage: "folder", detail: NSLocalizedString("Carpeta", comment: "folder"))
            }
        } else if library.item(at: entry.path) != nil {
            NavigationLink(value: Route.play(.phoneFile(path: entry.path), title: entry.name)) {
                IconRow(entry.name, systemImage: "waveform", detail: NSLocalizedString("En el reloj", comment: "watch: files already copied"))
            }
        } else if let fraction = library.transfers[entry.path] {
            IconRow(entry.name, systemImage: "arrow.down.circle", detail: String(
                format: NSLocalizedString("Copiando, %d %%", comment: "watch: copy progress"), Int(fraction * 100)))
                .accessibilityElement(children: .combine)
        } else {
            Button {
                Task { await copy(entry) }
            } label: {
                IconRow(entry.name, systemImage: "iphone", detail: entry.size.map {
                    ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)
                })
            }
            .accessibilityHint(Text(NSLocalizedString("Copiar al reloj", comment: "watch: copy a phone file")))
        }
    }

    private func load() async {
        guard link.isReachable else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            entries = try await library.list(path)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func copy(_ entry: PhoneFileEntry) async {
        do {
            try await library.copy(entry)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

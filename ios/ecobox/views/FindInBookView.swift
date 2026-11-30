import SwiftUI

/// "Find in book" — searches the in-memory chunk list (accent/case-insensitive) and
/// jumps the reader to a matched sentence. Port of the web app's `FindInBook`.
///
/// Uses an explicit `@FocusState`-driven field (instead of `.searchable`) so the keyboard
/// opens automatically when the sheet appears — no extra tap needed.
struct FindInBookView: View {
    let vm: BookReaderViewModel
    @Environment(\.dismiss) private var dismiss
    @FocusState private var searchFocused: Bool
    @State private var query = ""
    @State private var results: [Chunk] = []
    @State private var total = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                searchField
                List {
                    if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                        Section(header: Text(String(format: NSLocalizedString("%d resultados", comment: "search result count"), total))) {
                            ForEach(results) { chunk in
                                resultRow(chunk)
                            }
                        }
                    }
                }
                .listStyle(.plain)
            }
            .navigationTitle(NSLocalizedString("Buscar en el libro", comment: "find in book"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(NSLocalizedString("Hecho", comment: "done")) { dismiss() }
                }
            }
            .task {
                // Focus after the sheet's present animation so the keyboard reliably opens.
                try? await Task.sleep(nanoseconds: 350_000_000)
                searchFocused = true
            }
        }
    }

    private var searchField: some View {
        HStack {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(NSLocalizedString("Buscar en el libro", comment: "find in book"), text: $query)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .onChange(of: query) { _, newValue in
                    let r = vm.find(newValue)
                    results = r.results
                    total = r.total
                }
            if !query.isEmpty {
                Button {
                    query = ""
                    searchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(NSLocalizedString("Limpiar búsqueda", comment: "clear search"))
            }
        }
        .padding(8)
        .background(Color(.systemGray6))
        .cornerRadius(10)
        .padding()
    }

    private func resultRow(_ chunk: Chunk) -> some View {
        Button {
            vm.seekToChunk(chunk.i)
            dismiss()
        } label: {
            Text(chunk.text)
                .lineLimit(3)
                .font(chunk.type == .heading ? .headline : .body)
        }
    }
}

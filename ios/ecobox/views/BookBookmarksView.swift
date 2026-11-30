import SwiftUI

/// Lists a book's chunk-indexed bookmarks. Tap to jump to that sentence; swipe to delete.
/// The TTS counterpart of the audio player's bookmarks sheet.
struct BookBookmarksView: View {
    let vm: BookReaderViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if vm.bookmarks.isEmpty {
                    ContentUnavailableView(
                        NSLocalizedString("Sin marcadores", comment: "no bookmarks"),
                        systemImage: "bookmark",
                        description: Text(NSLocalizedString("Añade un marcador desde el lector", comment: "no bookmarks hint"))
                    )
                } else {
                    List {
                        ForEach(vm.bookmarks) { bookmark in
                            bookmarkRow(bookmark)
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle(NSLocalizedString("Marcadores", comment: "bookmarks"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(NSLocalizedString("Hecho", comment: "done")) { dismiss() }
                }
            }
        }
    }

    private func bookmarkRow(_ bookmark: BookBookmark) -> some View {
        Button {
            vm.seekToChunk(bookmark.chunkIndex)
            dismiss()
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "bookmark.fill")
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(vm.previewText(for: bookmark))
                        .lineLimit(2)
                    Text(String(format: NSLocalizedString("Frase %d", comment: "sentence number"), bookmark.chunkIndex + 1))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(role: .destructive) {
                vm.removeBookmark(bookmark)
            } label: {
                Label(NSLocalizedString("Eliminar marcador", comment: "delete bookmark"), systemImage: "trash")
            }
        }
    }
}

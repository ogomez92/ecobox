import SwiftUI

/// VoiceOver scroll granularity for the reader's seek gestures (up/down cycles, left/right moves).
private enum BookNavUnit: CaseIterable {
    case sentence, paragraph, chapter
    var label: String {
        switch self {
        case .sentence: return NSLocalizedString("Frase", comment: "sentence nav unit")
        case .paragraph: return NSLocalizedString("Párrafo", comment: "paragraph nav unit")
        case .chapter: return NSLocalizedString("Capítulo", comment: "chapter nav unit")
        }
    }
}

/// Reads a converted book aloud with iOS voices and full lock-screen control. The TTS
/// counterpart of `FilePlaybackView`; the web app's `ReaderView`. Works identically for
/// local books (SwiftData-backed) and remote books (server-backed) via the injected
/// `BookReadingProvider`.
///
/// The current sentence is rendered for sighted readers to follow along; it is the body
/// that `AVSpeechSynthesizer` voices, so it is deliberately not placed in an
/// auto-announcing accessibility container (mirrors the web's aria-live caveat).
struct BookReaderView: View {
    @State private var vm: BookReaderViewModel
    @State private var showFind = false
    @State private var showBookmarks = false
    @State private var navUnit: BookNavUnit = .sentence

    init(provider: BookReadingProvider) {
        _vm = State(initialValue: BookReaderViewModel(provider: provider))
    }

    var body: some View {
        Group {
            if vm.isLoading {
                ProgressView(NSLocalizedString("Cargando…", comment: "loading"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = vm.errorMessage {
                ContentUnavailableView(error, systemImage: "exclamationmark.triangle")
            } else {
                content
            }
        }
        .navigationTitle(vm.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    vm.toggleBookmarkAtCurrent()
                } label: {
                    Image(systemName: vm.isCurrentChunkBookmarked ? "bookmark.fill" : "bookmark")
                        .accessibilityHidden(true)
                }
                .accessibilityLabel(vm.isCurrentChunkBookmarked
                    ? NSLocalizedString("Quitar marcador", comment: "remove bookmark")
                    : NSLocalizedString("Añadir marcador", comment: "add bookmark"))
                .disabled(vm.chunks.isEmpty)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showBookmarks = true
                } label: {
                    Image(systemName: "list.bullet").accessibilityHidden(true)
                }
                .accessibilityLabel(NSLocalizedString("Marcadores", comment: "bookmarks"))
                .disabled(vm.bookmarks.isEmpty)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showFind = true
                } label: {
                    Image(systemName: "magnifyingglass").accessibilityHidden(true)
                }
                .accessibilityLabel(NSLocalizedString("Buscar en el libro", comment: "find in book"))
                .disabled(vm.chunks.isEmpty)
            }
        }
        .sheet(isPresented: $showFind) { FindInBookView(vm: vm) }
        .sheet(isPresented: $showBookmarks) { BookBookmarksView(vm: vm) }
        .task { await vm.load() }
        .onDisappear { vm.teardown() }
    }

    private var content: some View {
        VStack(spacing: 0) {
            header
            Divider()
            sentence
            Divider()
            BookReaderControlsView(vm: vm)
                .padding(.vertical)
        }
        // VoiceOver seek gestures, mirroring FilePlaybackView: up/down cycles the nav unit
        // (sentence → paragraph → chapter), left/right moves by the selected unit.
        .accessibilityScrollAction { direction in
            switch direction {
            case .top, .bottom:
                let all = BookNavUnit.allCases
                let i = all.firstIndex(of: navUnit) ?? 0
                navUnit = direction == .top ? all[(i - 1 + all.count) % all.count] : all[(i + 1) % all.count]
                AccessibilityNotification.Announcement(navUnit.label).post()
            case .leading, .trailing:
                Haptics.shared.twist()
                move(forward: direction == .trailing)
            @unknown default:
                break
            }
        }
    }

    private func move(forward: Bool) {
        switch navUnit {
        case .sentence: forward ? vm.next() : vm.prev()
        case .paragraph: forward ? vm.nextParagraph() : vm.prevParagraph()
        case .chapter: forward ? vm.nextHeading() : vm.prevHeading()
        }
    }

    private var header: some View {
        VStack(spacing: 6) {
            if !vm.currentHeading.isEmpty {
                Text(vm.currentHeading)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
            ProgressView(value: vm.progress)
                .accessibilityLabel(NSLocalizedString("Progreso", comment: "progress"))
        }
        .padding()
    }

    private var sentence: some View {
        ScrollView {
            Text(vm.currentChunk?.text ?? "")
                .font(vm.currentChunk?.type == .heading ? .title2.bold() : .title3)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
    }
}

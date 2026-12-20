import SwiftUI
import WatchKit

struct PlayerView: View {
    private let player = WatchPlayer.shared
    private let opening: (source: WatchPlayer.Source, title: String)?
    @FocusState private var skipHasCrown: Bool

    /// Show whatever is already playing.
    init() { opening = nil }

    init(opening source: WatchPlayer.Source, title: String) {
        opening = (source, title)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                if let reader = player.reader {
                    BookControls(reader: reader)
                } else {
                    AudioControls(player: player, skipHasCrown: $skipHasCrown)
                }
            }
        }
        .onAppear(perform: open)
        // Once it plays, so a tip never lands on top of the system's output picker.
        .tutorialTip(.watchPlayback, when: player.reader == nil && player.isPlaying, onDismiss: { $skipHasCrown.take() })
        .tutorialTip(.watchBook, when: player.reader?.isPlaying ?? false)
    }

    private func open() {
        guard let opening else { return }
        // Not `.task`: leaving the screen must not cancel the loading.
        Task { await player.open(opening.source, title: opening.title) }
    }
}

// MARK: - Audio

private struct AudioControls: View {
    let player: WatchPlayer
    let skipHasCrown: FocusState<Bool>.Binding

    var body: some View {
        Text(player.title)
            .font(.headline)
            .multilineTextAlignment(.center)
            .accessibilityAddTraits(.isHeader)
        if let chapter = player.currentChapter {
            Text(chapter.title).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        if let message = player.errorMessage {
            Text(message).font(.footnote).multilineTextAlignment(.center)
        }
        if player.isLoading || player.isBuffering {
            ProgressView().accessibilityLabel(Text(NSLocalizedString("Cargando…", comment: "loading")))
        }

        time
        HStack {
            ControlButton(skipLabel(NSLocalizedString("Retroceder", comment: "skip back")), systemImage: "gobackward") {
                player.skip(-player.skipInterval)
            }
            PlayPauseButton(isPlaying: player.isPlaying) { player.togglePlayPause() }
            ControlButton(skipLabel(NSLocalizedString("Avanzar", comment: "skip forward")), systemImage: "goforward") {
                player.skip(player.skipInterval)
            }
        }
        SkipIntervalControl(player: player, hasCrown: skipHasCrown)
        if player.chapters.count > 1 {
            HStack {
                ControlButton(NSLocalizedString("Capítulo anterior", comment: "previous chapter"), systemImage: "backward.end.fill") {
                    player.previousChapter()
                }
                ControlButton(NSLocalizedString("Capítulo siguiente", comment: "next chapter"), systemImage: "forward.end.fill") {
                    player.nextChapter()
                }
            }
            NavigationLink(NSLocalizedString("Capítulos", comment: "chapters title")) { ChaptersView(player: player) }
        }
        VolumeControl().frame(height: 40)
        if player.canBookmark {
            Button(NSLocalizedString("Añadir marcador", comment: "add bookmark")) { player.addBookmark() }
            if !player.marks.isEmpty {
                NavigationLink(NSLocalizedString("Marcadores", comment: "bookmarks title")) { MarksView(player: player) }
            }
        }
        SpeedPicker(speed: player.speed) { player.setSpeed($0) }
    }

    /// "Rewind, 30 seconds": the amount matters, and it tells the button apart from the
    /// system's Back button, which has the same name in Spanish.
    private func skipLabel(_ name: String) -> String {
        "\(name), \(SkipIntervalControl.name(player.skipInterval))"
    }

    /// Position over length. For VoiceOver it is an adjustable element: swipe up or down
    /// to skip without hunting for the buttons.
    private var time: some View {
        VStack(spacing: 4) {
            ProgressView(value: player.duration > 0 ? min(1, player.position / player.duration) : 0)
            Text("\(formatHMSVisual(player.position)) / \(formatHMSVisual(player.duration))")
                .font(.footnote.monospacedDigit())
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(NSLocalizedString("Posición", comment: "playback position")))
        .accessibilityValue(Text("\(formatHMS(player.position)) / \(formatHMS(player.duration))"))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: player.skip(player.skipInterval)
            case .decrement: player.skip(-player.skipInterval)
            @unknown default: break
            }
        }
    }
}

private extension FocusState<Bool>.Binding {
    /// Point the Digital Crown here. An alert or the volume control takes it without
    /// clearing the focus state, and setting `true` over `true` would do nothing.
    func take() {
        wrappedValue = false
        wrappedValue = true
    }
}

/// How far the skip buttons jump. It has the Digital Crown from the start, until something
/// else (the volume) is tapped; with VoiceOver, swiping up or down on it works too.
private struct SkipIntervalControl: View {
    let player: WatchPlayer
    let hasCrown: FocusState<Bool>.Binding
    /// Where the crown is between intervals, so that slow turns add up.
    @State private var crown = 0.0

    /// "30 seconds", "5 minutes", in the app's language.
    static func name(_ interval: TimeInterval) -> String {
        Duration.seconds(interval).formatted(.units(allowed: [.minutes, .seconds], width: .wide))
    }

    private var index: Int { WatchPlayer.skipIntervals.firstIndex(of: player.skipInterval) ?? 0 }

    var body: some View {
        VStack(spacing: 2) {
            Text(NSLocalizedString("Intervalo de salto", comment: "seek interval label"))
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(Self.name(player.skipInterval))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .background(.quaternary, in: .rect(cornerRadius: 12))
        .contentShape(.rect)
        .focusable()
        .focused(hasCrown)
        .digitalCrownRotation($crown, from: 0, through: Double(WatchPlayer.skipIntervals.count - 1), by: 1,
                              sensitivity: .medium, isContinuous: false, isHapticFeedbackEnabled: true)
        .onChange(of: crown) { _, value in
            // Announced, because VoiceOver may be on any other control.
            if select(Int(value.rounded())) {
                AccessibilityNotification.Announcement(Self.name(player.skipInterval)).post()
            }
        }
        .onAppear {
            crown = Double(index)
            hasCrown.take()
        }
        .onTapGesture { hasCrown.take() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(NSLocalizedString("Intervalo de salto", comment: "seek interval label")))
        .accessibilityValue(Text(Self.name(player.skipInterval)))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: select(index + 1)
            case .decrement: select(index - 1)
            @unknown default: break
            }
            crown = Double(index)
        }
    }

    /// Returns whether the interval changed.
    @discardableResult
    private func select(_ new: Int) -> Bool {
        guard new != index, WatchPlayer.skipIntervals.indices.contains(new) else { return false }
        player.skipInterval = WatchPlayer.skipIntervals[new]
        return true
    }
}

private struct ChaptersView: View {
    let player: WatchPlayer
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollViewReader { proxy in
            List(player.chapters) { chapter in
                Button {
                    player.go(to: chapter)
                    dismiss()
                } label: {
                    Text(chapter.title)
                }
                .accessibilityAddTraits(chapter == player.currentChapter ? .isSelected : [])
                .id(chapter.id)
            }
            .onAppear {
                if let current = player.currentChapter { proxy.scrollTo(current.id, anchor: .center) }
            }
        }
        .navigationTitle(NSLocalizedString("Capítulos", comment: "chapters title"))
    }
}

private struct MarksView: View {
    let player: WatchPlayer
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            ForEach(player.marks) { mark in
                Button {
                    player.go(to: mark)
                    dismiss()
                } label: {
                    VStack(alignment: .leading) {
                        if let chapter = chapter(of: mark) { Text(chapter.title).lineLimit(2) }
                        Text(formatHMSVisual(mark.time)).font(.footnote)
                            .accessibilityLabel(Text(formatHMS(mark.time)))
                    }
                }
            }
            .onDelete { offsets in
                offsets.map { player.marks[$0] }.forEach(player.delete)
            }
        }
        .navigationTitle(NSLocalizedString("Marcadores", comment: "bookmarks title"))
    }

    private func chapter(of mark: WatchPlayer.Mark) -> WatchPlayer.Chapter? {
        player.chapters.last { $0.track == mark.track && $0.start <= mark.time + 0.5 }
    }
}

// MARK: - Text books

private struct BookControls: View {
    let reader: BookReaderViewModel

    var body: some View {
        Text(reader.title)
            .font(.headline)
            .multilineTextAlignment(.center)
            .accessibilityAddTraits(.isHeader)
        if !reader.currentHeading.isEmpty {
            Text(reader.currentHeading).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        Text(reader.currentChunk?.text ?? "").font(.footnote)

        HStack {
            ControlButton(NSLocalizedString("Frase anterior", comment: "previous sentence"), systemImage: "backward.fill") { reader.prev() }
            PlayPauseButton(isPlaying: reader.isPlaying) { reader.togglePlayPause() }
            ControlButton(NSLocalizedString("Frase siguiente", comment: "next sentence"), systemImage: "forward.fill") { reader.next() }
        }
        HStack {
            ControlButton(NSLocalizedString("Capítulo anterior", comment: "previous chapter"), systemImage: "backward.end.fill") { reader.prevHeading() }
            ControlButton(NSLocalizedString("Capítulo siguiente", comment: "next chapter"), systemImage: "forward.end.fill") { reader.nextHeading() }
        }
        VolumeControl().frame(height: 40)
        Button(reader.isCurrentChunkBookmarked
               ? NSLocalizedString("Quitar marcador", comment: "remove bookmark")
               : NSLocalizedString("Añadir marcador", comment: "add bookmark")) { reader.toggleBookmarkAtCurrent() }
        SpeedPicker(speed: reader.rate) { reader.setRate($0) }
    }
}

// MARK: - Shared pieces

private struct ControlButton: View {
    let label: String
    let systemImage: String
    let action: () -> Void

    init(_ label: String, systemImage: String, action: @escaping () -> Void) {
        self.label = label
        self.systemImage = systemImage
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage).frame(maxWidth: .infinity)
        }
        .accessibilityLabel(Text(label))
    }
}

/// Also answers the watch's Double Tap gesture.
private struct PlayPauseButton: View {
    let isPlaying: Bool
    let action: () -> Void

    var body: some View {
        ControlButton(isPlaying ? NSLocalizedString("Pausar", comment: "pause") : NSLocalizedString("Reproducir", comment: "play"),
                      systemImage: isPlaying ? "pause.fill" : "play.fill", action: action)
            .handGestureShortcut(.primaryAction)
    }
}

private struct SpeedPicker: View {
    let speed: Float
    let onChange: @MainActor (Float) -> Void

    var body: some View {
        Picker(NSLocalizedString("Velocidad", comment: "playback speed"), selection: Binding(get: { speed }, set: onChange)) {
            ForEach(WatchPlayer.speeds, id: \.self) { value in
                Text("\(value.formatted())×").tag(value)
            }
        }
        .pickerStyle(.navigationLink)
    }
}

/// The system volume control; turns with the Digital Crown while focused.
private struct VolumeControl: WKInterfaceObjectRepresentable {
    func makeWKInterfaceObject(context: Context) -> WKInterfaceVolumeControl {
        WKInterfaceVolumeControl(origin: .local)
    }

    func updateWKInterfaceObject(_ control: WKInterfaceVolumeControl, context: Context) {}
}

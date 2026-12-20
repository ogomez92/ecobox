import Foundation

/// What a recently-opened path *is*, which decides both its icon and where it opens.
///
/// The raw values are the server's `RecentKind` strings (`src/lib/types/index.ts` in
/// the web app), so the same enum decodes `GET /api/recent` for the remote library
/// and is what `POST /api/recent` is fed when the iOS player records a remote play.
nonisolated enum RecentKind: String, Codable, Sendable, Hashable {
    case file
    case radio
    case chaptered
    case daisy
    case book
    case rawbook
    case folder

    /// Whether the kind opens in the audio player (as opposed to the reader or the browser).
    var opensInPlayer: Bool {
        switch self {
        case .file, .radio, .chaptered, .daisy: return true
        case .book, .rawbook, .folder: return false
        }
    }

    var systemImage: String {
        switch self {
        case .file: return "waveform"
        case .radio: return "dot.radiowaves.left.and.right"
        case .chaptered, .daisy: return "books.vertical"
        case .book: return "book.fill"
        case .rawbook: return "book.closed"
        case .folder: return "folder"
        }
    }

    /// Short type label for the row's accessibility text.
    var localizedLabel: String {
        switch self {
        case .file: return NSLocalizedString("Archivo de audio", comment: "recent kind: audio file")
        case .radio: return NSLocalizedString("Radio por Internet", comment: "internet radio label")
        case .chaptered: return NSLocalizedString("Libro por capítulos", comment: "chaptered book")
        case .daisy: return NSLocalizedString("Libro DAISY", comment: "recent kind: DAISY book")
        case .book: return NSLocalizedString("Libro", comment: "book")
        case .rawbook: return NSLocalizedString("Libro sin convertir", comment: "unconverted book")
        case .folder: return NSLocalizedString("Carpeta", comment: "folder")
        }
    }
}

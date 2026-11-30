import Foundation
import SwiftUI

/// Drives on-device book conversion for the local library: auto-converts raw book files
/// (`.epub` / `.docx` / `.txt`) when they appear — only when the user opted in via
/// `autoConvertBooksKey` (Settings → Libros, off by default) — and backs the manual
/// "Convertir a libro" action. After each conversion it posts `.ecoboxLibraryDidChange` so the
/// explorer refreshes (the raw file becomes a 📕 book folder).
///
/// Auto-conversion is attempted at most once per file per session (`attempted`) so a
/// persistently-failing file doesn't loop; the manual action bypasses that guard.
@MainActor
@Observable
final class BookConversionCoordinator {
    static let shared = BookConversionCoordinator()

    /// UserDefaults key for the opt-in "convert books automatically" setting. Off by default:
    /// auto-conversion deletes the original file, so users must enable it in Settings.
    static let autoConvertBooksKey = "autoConvertBooks"

    private let service = BookImportService()
    /// Standardized paths of files currently converting (drives per-row spinners).
    private(set) var inProgress: Set<String> = []
    /// Paths auto-conversion has already tried this session.
    private var attempted: Set<String> = []

    private init() {}

    /// Returns true while the given raw-book file is converting (for row UI).
    func isConverting(_ url: URL) -> Bool {
        inProgress.contains(url.standardizedFileURL.path)
    }

    /// Auto-convert a raw book if it isn't already a book folder and hasn't been tried.
    /// PDFs are excluded: their language can't be read from metadata and OCR may be
    /// involved, so they wait for an explicit, language-picked conversion instead.
    /// Returns true when a conversion was actually started (so callers can show one-time notices).
    @discardableResult
    func autoConvertIfNeeded(url: URL) -> Bool {
        guard UserDefaults.standard.bool(forKey: Self.autoConvertBooksKey) else { return false }
        guard BookChunker.isBookExtension(url.lastPathComponent) else { return false }
        if url.pathExtension.lowercased() == "pdf" { return false }
        // A sibling book folder of the same basename already exists → nothing to do.
        if BookFolder.isBookFolder(url.deletingPathExtension()) { return false }
        let path = url.standardizedFileURL.path
        if attempted.contains(path) || inProgress.contains(path) { return false }
        attempted.insert(path)
        convert(url)
        return true
    }

    /// Convert a raw book file now (manual action or auto). `language` (a 2-letter code)
    /// overrides the detected/metadata language; nil means detect automatically.
    /// Best-effort; announces the outcome to VoiceOver and refreshes the library.
    func convert(_ url: URL, language: String? = nil) {
        let path = url.standardizedFileURL.path
        guard !inProgress.contains(path) else { return }
        inProgress.insert(path)
        let iso = ISO8601DateFormatter().string(from: Date())
        Task {
            let result = await service.convert(fileAt: url, nowISO8601: iso, languageOverride: language)
            inProgress.remove(path)
            announce(result, source: url)
            NotificationCenter.default.post(name: .ecoboxLibraryDidChange, object: nil)
        }
    }

    private func announce(_ result: BookImportService.ConvertResult, source: URL) {
        let name = source.deletingPathExtension().lastPathComponent
        let message: String
        switch result.status {
        case .verified, .unverified:
            message = String(format: NSLocalizedString("Libro listo: %@", comment: "book ready announcement"), name)
        case .failed:
            message = String(format: NSLocalizedString("No se pudo convertir %@", comment: "book convert failed announcement"), name)
        }
        AccessibilityNotification.Announcement(message).post()
    }
}

import SwiftUI
import UIKit

/// Thin wrapper around `UIActivityViewController` so a file can be handed to the
/// system share sheet (Save to Files, AirDrop, Mail, etc.) from SwiftUI.
///
/// Presented via `.sheet(item:)` with an `ExportRequest`, which carries the file
/// URL and a stable identity so the sheet rebuilds correctly per selection.
struct ExportRequest: Identifiable {
    let id = UUID()
    let url: URL
}

struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

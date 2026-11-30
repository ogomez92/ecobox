import SwiftUI

struct FileOpenPlaceholderView: View {
    let fileURL: URL

    var body: some View {
        VStack(spacing: 16) {
            Text(fileURL.lastPathComponent)
                .font(.headline)
                .lineLimit(2)
                .multilineTextAlignment(.center)

            Text("Vista previa próximamente")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            Text(fileURL.path)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)

            Spacer()
        }
        .padding()
        .accessibilityElement(children: .combine)
        .accessibilityLabel(String(format: NSLocalizedString("Marcador de archivo para %@", comment: "open file placeholder"), fileURL.lastPathComponent))
    }

    private var icon: String {
        switch fileURL.pathExtension.lowercased() {
        case "mp3", "m4a", "wav", "aac", "flac": return "waveform"
        case "mp4", "mov", "m4v": return "film"
        case "png", "jpg", "jpeg", "heic", "gif": return "photo"
        case "pdf": return "doc.richtext"
        case "txt", "md", "rtf": return "doc.text"
        default: return "doc"
        }
    }
}

#Preview {
    FileOpenPlaceholderView(fileURL: URL(fileURLWithPath: "/tmp/example.txt"))
}

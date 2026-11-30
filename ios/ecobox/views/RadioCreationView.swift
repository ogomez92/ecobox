import SwiftUI

struct RadioCreationView: View {
    var parentDirectory: URL?
    var onCreated: ((URL) -> Void)?

    @State private var radioURLString: String = ""
    @State private var username: String = ""
    @State private var password: String = ""
    @State private var fileName: String = ""
    @State private var statusMessage: String?
    @FocusState private var focusedField: Field?
    @Environment(\.dismiss) private var dismiss

    private let fileManager: FileManager = .default
    private var defaultDirectory: URL {
        fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    private enum Field { case url, name }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(NSLocalizedString("Añadir radio", comment: "add radio title"))
                .font(.headline)

            VStack(alignment: .leading, spacing: 8) {
                TextField(NSLocalizedString("URL de la radio", comment: "radio url placeholder"), text: $radioURLString, prompt: Text("https://radio.gomsen.com/stream.mp3"))
                    .textFieldStyle(.roundedBorder)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .disableAutocorrection(true)
                    .focused($focusedField, equals: .url)
                    .accessibilityLabel(Text(NSLocalizedString("URL de la radio", comment: "radio url a11y")))

                HStack(spacing: 8) {
                    TextField(NSLocalizedString("Usuario", comment: "username field"), text: $username, prompt: Text(NSLocalizedString("Usuario", comment: "username placeholder")))
                        .textFieldStyle(.roundedBorder)
                        .textInputAutocapitalization(.none)
                        .disableAutocorrection(true)
                        .accessibilityLabel(Text(NSLocalizedString("Usuario", comment: "username a11y")))
                    SecureField(NSLocalizedString("Contraseña", comment: "password field"), text: $password, prompt: Text(NSLocalizedString("Contraseña", comment: "password placeholder")))
                        .textFieldStyle(.roundedBorder)
                        .textInputAutocapitalization(.none)
                        .disableAutocorrection(true)
                        .accessibilityLabel(Text(NSLocalizedString("Contraseña", comment: "password a11y")))
                }
                HStack(spacing: 8) {
                    TextField(NSLocalizedString("Nombre del archivo", comment: "radio filename placeholder"), text: $fileName)
                        .textFieldStyle(.roundedBorder)
                        .textInputAutocapitalization(.none)
                        .disableAutocorrection(true)
                        .focused($focusedField, equals: .name)
                        .accessibilityLabel(Text(NSLocalizedString("Nombre del archivo", comment: "radio filename a11y")))
                    Button {
                        createRadioFile()
                    } label: {
                        Label(NSLocalizedString("Crear", comment: "create"), systemImage: "plus.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canCreate)
                }
            }

            if let statusMessage {
                Text(statusMessage)
                    .font(.footnote)
                    .foregroundStyle(statusMessage.hasPrefix("Error") ? .red : .secondary)
            }

            Text(NSLocalizedString("Introduce la URL del stream y un nombre de archivo. Opcionalmente, añade Usuario y Contraseña para autenticación HTTP básica. Se creará un archivo .radio que podrás abrir para reproducir la emisora.", comment: "radio help text"))
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding()
        .onAppear { focusedField = .url }
    }

    private var canCreate: Bool {
        let urlOK = (URL(string: radioURLString.trimmingCharacters(in: .whitespacesAndNewlines)) != nil)
        let nameOK = !fileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return urlOK && nameOK
    }

    private func sanitizeFileName(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: " .-_+")
        let filtered = String(trimmed.unicodeScalars.map { allowed.contains($0) ? Character(UnicodeScalar($0)) : nil }.compactMap { $0 })
        let collapsed = filtered.replacingOccurrences(of: "  ", with: " ")
        return collapsed.isEmpty ? "stream" : collapsed
    }

    private func createRadioFile() {
        let base = parentDirectory ?? defaultDirectory
        guard var name = Optional(sanitizeFileName(fileName)), !name.isEmpty else {
            let message = NSLocalizedString("Error: Nombre inválido", comment: "invalid name error")
            statusMessage = message
            AccessibilityNotification.Announcement(message).post()
            return
        }
        if !name.lowercased().hasSuffix(".radio") { name += ".radio" }
        let baseURLText = radioURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard URL(string: baseURLText) != nil else {
            let message = NSLocalizedString("Error: Introduce una URL válida", comment: "invalid url error")
            statusMessage = message
            AccessibilityNotification.Announcement(message).post()
            return
        }
        // If username/password provided, embed them into the URL (userinfo)
        let finalURLText: String = {
            guard var comps = URLComponents(string: baseURLText) else { return baseURLText }
            let u = username.trimmingCharacters(in: .whitespacesAndNewlines)
            let p = password
            if !u.isEmpty {
                comps.user = u
                comps.password = p
            }
            return comps.string ?? baseURLText
        }()
        let dest = base.appendingPathComponent(name, isDirectory: false)
        if fileManager.fileExists(atPath: dest.path) {
            let message = NSLocalizedString("Error: Ya existe un archivo con ese nombre", comment: "file exists error")
            statusMessage = message
            AccessibilityNotification.Announcement(message).post()
            return
        }
        do {
            try finalURLText.write(to: dest, atomically: true, encoding: .utf8)
            statusMessage = String(format: NSLocalizedString("Creado: %@", comment: "created status"), dest.lastPathComponent)
            AccessibilityNotification.Announcement(NSLocalizedString("Radio creada", comment: "radio created announcement")).post()
            onCreated?(dest)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                dismiss()
            }
        } catch {
            statusMessage = String(format: NSLocalizedString("Error: %@", comment: "error status"), error.localizedDescription)
            AccessibilityNotification.Announcement(NSLocalizedString("No se pudo crear el archivo", comment: "file create failed")).post()
        }
    }
}

#Preview {
    RadioCreationView()
}

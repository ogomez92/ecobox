import SwiftUI

struct RemoteLoginView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var serverText: String = ""
    @State private var password: String = ""
    @State private var statusText: String?
    @State private var isError: Bool = false
    @State private var isWorking: Bool = false
    @State private var didTestSuccessfully: Bool = false
    @FocusState private var focusedField: Field?

    private enum Field { case server, password }

    /// Called after a successful "Conectar". The parent should pop this view and
    /// push `RemoteLibraryView`. If nil, the view falls back to `dismiss()`.
    var onConnected: (() -> Void)?

    init(onConnected: (() -> Void)? = nil) {
        self.onConnected = onConnected
    }

    var body: some View {
        Form {
            if !RemoteServerStore.shared.savedSessions.isEmpty {
                Section(header: Text(NSLocalizedString("Servidores anteriores", comment: "previous servers section"))) {
                    ForEach(RemoteServerStore.shared.savedSessions) { session in
                        Button {
                            Task { await connectSaved(session) }
                        } label: {
                            HStack {
                                Image(systemName: "server.rack")
                                    .accessibilityHidden(true)
                                Text(displayName(for: session))
                            }
                        }
                        .disabled(isWorking)
                        .accessibilityHint(Text(NSLocalizedString("Conecta con la contraseña guardada", comment: "connects with saved password hint")))
                    }
                    .onDelete { offsets in
                        let sessions = RemoteServerStore.shared.savedSessions
                        for index in offsets {
                            RemoteServerStore.shared.forget(sessions[index])
                        }
                    }
                }
            }

            Section(header: Text(NSLocalizedString("Conectar al servidor", comment: "connect to server section"))) {
                TextField(NSLocalizedString("URL del servidor", comment: "server url placeholder"), text: $serverText)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .autocorrectionDisabled(true)
                    .focused($focusedField, equals: .server)
                    .submitLabel(.next)
                    .onSubmit { focusedField = .password }
                    .onChange(of: serverText) { _, _ in didTestSuccessfully = false }
                    .accessibilityLabel(Text(NSLocalizedString("URL del servidor", comment: "server url label")))
                SecureField(NSLocalizedString("Contraseña (opcional)", comment: "password placeholder"), text: $password)
                    .textContentType(.password)
                    .focused($focusedField, equals: .password)
                    .submitLabel(.go)
                    .onSubmit { Task { await runTest() } }
                    .onChange(of: password) { _, _ in didTestSuccessfully = false }
            }

            Section {
                Button {
                    Task { await runTest() }
                } label: {
                    HStack {
                        if isWorking { ProgressView() }
                        Text(NSLocalizedString("Probar conexión", comment: "test connection button"))
                    }
                }
                .disabled(isWorking || RemoteServerStore.normalizeBaseURL(serverText) == nil)

                Button {
                    Task { await connectAndPersist() }
                } label: {
                    Text(NSLocalizedString("Conectar", comment: "connect button"))
                        .fontWeight(.semibold)
                }
                .disabled(isWorking || RemoteServerStore.normalizeBaseURL(serverText) == nil)
            }

            if let statusText {
                Section {
                    Text(statusText)
                        .foregroundStyle(isError ? Color.red : Color.green)
                        .accessibilityLabel(Text(statusText))
                }
            }

            Section {
                Link(destination: URL(string: "https://github.com/ogomez92/ecobox-web")!) {
                    Label(NSLocalizedString("Crea tu propio servidor en github.com/ogomez92/ecobox-web", comment: "link to ecobox-web repo"), systemImage: "link")
                }
                .accessibilityHint(Text(NSLocalizedString("Abre el repositorio en el navegador", comment: "opens repo in browser")))
            }
        }
        .navigationTitle(NSLocalizedString("Conectar al servidor", comment: "connect to server title"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(NSLocalizedString("Cerrar", comment: "close")) { dismiss() }
            }
        }
        .onAppear {
            if let cfg = RemoteServerStore.shared.config {
                serverText = cfg.baseURL.absoluteString
            } else {
                let last = RemoteServerStore.shared.lastKnownDefaults
                if serverText.isEmpty, let url = last.baseURL {
                    serverText = url.absoluteString
                }
            }
            // Auto-focus so the keyboard appears immediately: jump straight to the
            // password field when the server URL is already known (the common
            // returning-user case), otherwise start at the URL field.
            DispatchQueue.main.async {
                focusedField = serverText.isEmpty ? .server : .password
            }
        }
    }

    /// Host-only rendering for the saved-servers list — the scheme is noise there.
    private func displayName(for session: SavedRemoteSession) -> String {
        session.baseURL
            .replacingOccurrences(of: "https://", with: "")
            .replacingOccurrences(of: "http://", with: "")
    }

    /// Reconnect to a remembered server using its Keychain password: fills the
    /// form fields (so any failure leaves them ready to correct) and runs the
    /// normal test-then-persist flow.
    private func connectSaved(_ session: SavedRemoteSession) async {
        serverText = session.baseURL
        password = RemoteServerStore.shared.password(for: session) ?? ""
        await connectAndPersist(username: session.username)
    }

    private func runTest() async {
        guard let url = RemoteServerStore.normalizeBaseURL(serverText) else {
            isError = true
            statusText = NSLocalizedString("URL inválida", comment: "invalid url")
            return
        }
        isWorking = true
        defer { isWorking = false }
        statusText = nil
        let probeConfig = RemoteServerConfig(baseURL: url, username: nil)
        let probe = RemoteAPIClient(config: probeConfig, password: password.isEmpty ? nil : password)
        do {
            _ = try await probe.ping()
            isError = false
            didTestSuccessfully = true
            statusText = NSLocalizedString("Conexión correcta", comment: "connection ok")
        } catch let err as RemoteAPIError {
            isError = true
            didTestSuccessfully = false
            switch err {
            case .unauthorized:
                statusText = NSLocalizedString("Credenciales incorrectas", comment: "401")
            case .network(let underlying):
                // DIAGNOSTIC (temporary): walk the whole error chain so a -1200 reveals
                // its underlying SecureTransport/CFNetwork reason (cipher/TLS-version/QUIC).
                var lines: [String] = []
                var err: NSError? = underlying as NSError
                while let e = err {
                    lines.append("\(e.domain) \(e.code)")
                    // CFNetwork stashes the raw SSL/stream code under these keys.
                    if let c = e.userInfo["_kCFStreamErrorCodeKey"] {
                        lines.append("  stream code: \(c) domain: \(e.userInfo["_kCFStreamErrorDomainKey"] ?? "?")")
                    }
                    err = e.userInfo[NSUnderlyingErrorKey] as? NSError
                }
                lines.append((underlying as NSError).localizedDescription)
                statusText = "⚠️ " + lines.joined(separator: "\n")
            default:
                statusText = err.errorDescription
            }
        } catch {
            isError = true
            didTestSuccessfully = false
            statusText = NSLocalizedString("No se puede conectar al servidor", comment: "network err")
        }
    }

    private func connectAndPersist(username: String = "") async {
        guard let url = RemoteServerStore.normalizeBaseURL(serverText) else { return }
        // Verify the connection first, so a bad URL/password never gets persisted.
        await runTest()
        guard didTestSuccessfully else { return }
        do {
            try RemoteServerStore.shared.save(baseURL: url, username: username, password: password)
            onConnected?()
            if onConnected == nil { dismiss() }
        } catch {
            isError = true
            statusText = error.localizedDescription
        }
    }
}

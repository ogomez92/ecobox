import SwiftUI

struct WebServerView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var webServerManager = WebServerManager()
    @State private var showCopiedMessage = false
    @State private var copiedURL: String?

    var body: some View {
        NavigationStack {
            Form {
                if webServerManager.isRunning {
                    let ipAddresses = webServerManager.getIPAddresses()

                    if !ipAddresses.isEmpty {
                        Section {
                            VStack(alignment: .leading, spacing: 12) {
                                Text(NSLocalizedString("Servidor disponible en:", comment: "server available at"))
                                    .font(.headline)

                                ForEach(ipAddresses, id: \.self) { ip in
                                    VStack(alignment: .leading, spacing: 4) {
                                        Button {
                                            copyToClipboard("http://\(ip):80")
                                        } label: {
                                            HStack {
                                                VStack(alignment: .leading, spacing: 2) {
                                                    Text("http://\(ip):80")
                                                        .font(.system(.body, design: .monospaced))
                                                        .foregroundStyle(.primary)
                                                    if ip.hasPrefix("100.") {
                                                        Text("Tailscale")
                                                            .font(.caption)
                                                            .foregroundStyle(.blue)
                                                    } else if ip.hasPrefix("192.168.") || ip.hasPrefix("10.") || ip.hasPrefix("172.") {
                                                        Text(NSLocalizedString("Red local", comment: "local network"))
                                                            .font(.caption)
                                                            .foregroundStyle(Color.secondary)
                                                    }
                                                }
                                                Spacer()
                                                Image(systemName: "doc.on.doc")
                                                    .foregroundStyle(Color.secondary)
                                                    .accessibilityHidden(true)
                                            }
                                        }
                                        .accessibilityLabel("http://\(ip):80. \(NSLocalizedString("Toca para copiar la URL", comment: "tap to copy"))")

                                        if showCopiedMessage && copiedURL == "http://\(ip):80" {
                                            Text(NSLocalizedString("URL copiada al portapapeles", comment: "url copied"))
                                                .font(.caption)
                                                .foregroundStyle(.green)
                                        }
                                    }
                                    .padding(.vertical, 4)
                                }
                            }
                            .padding(.vertical, 8)
                        } header: {
                            Text(NSLocalizedString("Direcciones disponibles", comment: "available addresses"))
                        }
                    }

                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(NSLocalizedString("Abre esta URL en tu navegador para subir y descargar archivos multimedia.", comment: "instruction"))
                                .font(.body)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.vertical, 4)
                    }

                    Section {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(spacing: 12) {
                                Image(systemName: "network")
                                    .font(.title2)
                                    .foregroundStyle(.blue)
                                    .frame(width: 32)
                                    .accessibilityHidden(true)

                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Tailscale")
                                        .font(.headline)
                                    Text(NSLocalizedString("Accede de forma segura desde cualquier lugar", comment: "access securely from anywhere"))
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }

                            if !ipAddresses.contains(where: { $0.hasPrefix("100.") }) {
                                Text(NSLocalizedString("Instala Tailscale para acceder a tu servidor desde cualquier dispositivo de forma segura, sin necesidad de estar en la misma red.", comment: "tailscale recommendation"))
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)

                                Link(destination: URL(string: "https://tailscale.com/download")!) {
                                    HStack {
                                        Text(NSLocalizedString("Descargar Tailscale", comment: "download tailscale"))
                                            .font(.footnote)
                                        Image(systemName: "arrow.up.right.square")
                                            .font(.caption)
                                            .accessibilityHidden(true)
                                    }
                                }
                            } else {
                                HStack {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(.green)
                                        .accessibilityHidden(true)
                                    Text(NSLocalizedString("Tailscale activo", comment: "tailscale active"))
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    } header: {
                        Text(NSLocalizedString("Acceso remoto", comment: "remote access"))
                    }

                    Section {
                        Text(NSLocalizedString("El servidor se detendrá automáticamente cuando cierres esta pantalla.", comment: "auto stop message"))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Section {
                        Button(role: .destructive) {
                            webServerManager.stopServer()
                            dismiss()
                        } label: {
                            HStack {
                                Spacer()
                                Text(NSLocalizedString("Detener Servidor Web", comment: "stop web server"))
                                Spacer()
                            }
                        }
                    }
                } else {
                    // Server not running - show description, Tailscale recommendation, and start button
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(NSLocalizedString("Inicia el servidor web para subir y descargar archivos multimedia desde tu navegador.", comment: "start server instruction"))
                                .font(.body)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.vertical, 4)
                    }

                    Section {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(spacing: 12) {
                                Image(systemName: "network")
                                    .font(.title2)
                                    .foregroundStyle(.blue)
                                    .frame(width: 32)
                                    .accessibilityHidden(true)

                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Tailscale")
                                        .font(.headline)
                                    Text(NSLocalizedString("Accede de forma segura desde cualquier lugar", comment: "access securely from anywhere"))
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }

                            Text(NSLocalizedString("Instala Tailscale para acceder a tu servidor desde cualquier dispositivo de forma segura, sin necesidad de estar en la misma red.", comment: "tailscale recommendation"))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)

                            Link(destination: URL(string: "https://tailscale.com/download")!) {
                                HStack {
                                    Text(NSLocalizedString("Descargar Tailscale", comment: "download tailscale"))
                                        .font(.footnote)
                                    Image(systemName: "arrow.up.right.square")
                                        .font(.caption)
                                        .accessibilityHidden(true)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    } header: {
                        Text(NSLocalizedString("Acceso remoto", comment: "remote access"))
                    }

                    Section {
                        Button {
                            webServerManager.startServer()
                        } label: {
                            HStack {
                                Spacer()
                                Text(NSLocalizedString("Iniciar Servidor Web", comment: "start web server"))
                                Spacer()
                            }
                        }
                    }
                }
            }
            .navigationTitle(NSLocalizedString("Servidor Web", comment: "web server"))
            .navigationBarTitleDisplayMode(.inline)
            .tutorialTip(.webServer)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(NSLocalizedString("Cerrar", comment: "close")) {
                        dismiss()
                    }
                }
            }
        }
        .onAppear {
            webServerManager.startServer()
        }
        .onDisappear {
            webServerManager.stopServer()
        }
    }

    private func copyToClipboard(_ text: String) {
        UIPasteboard.general.string = text
        copiedURL = text
        showCopiedMessage = true

        // Hide the message after 2 seconds
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            showCopiedMessage = false
            copiedURL = nil
        }
    }
}

#Preview {
    WebServerView()
}

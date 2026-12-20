import SwiftUI

/// Where a row on the watch leads.
enum Route: Hashable {
    case folder(path: String)
    case recents
    case phone(path: String)
    case play(WatchPlayer.Source, title: String)
    case nowPlaying
}

struct HomeView: View {
    private let link = PhoneLink.shared
    private let player = WatchPlayer.shared

    var body: some View {
        NavigationStack {
            List {
                if player.source != nil {
                    NavigationLink(value: Route.nowPlaying) {
                        VStack(alignment: .leading) {
                            Text(NSLocalizedString("Reproduciendo", comment: "watch: row leading to the player"))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            Text(player.title).lineLimit(2)
                        }
                    }
                }

                if link.client != nil {
                    NavigationLink(value: Route.folder(path: "")) {
                        IconRow(NSLocalizedString("Servidor remoto", comment: "remote root title"), systemImage: "server.rack")
                    }
                    NavigationLink(value: Route.recents) {
                        IconRow(NSLocalizedString("Recientes", comment: "recents title"), systemImage: "clock")
                    }
                } else {
                    Section {
                        Text(NSLocalizedString("Abre Ecobox en el iPhone y conéctate a tu servidor. El reloj usará la misma conexión.", comment: "watch: no server yet"))
                            .font(.footnote)
                        Button(NSLocalizedString("Reintentar", comment: "retry")) {
                            Task { await link.refreshServer() }
                        }
                        .disabled(!link.isReachable || link.isRefreshing)
                    }
                }

                NavigationLink(value: Route.phone(path: "")) {
                    IconRow(NSLocalizedString("Archivos del iPhone", comment: "watch: the phone's local library"), systemImage: "iphone")
                }
            }
            .navigationTitle("Ecobox")
            .navigationDestination(for: Route.self) { route in
                switch route {
                case .folder(let path):
                    if let client = link.client { FolderView(client: client, path: path) }
                case .recents:
                    if let client = link.client { RecentsView(client: client) }
                case .phone(let path): PhoneFilesView(path: path)
                case .play(let source, let title): PlayerView(opening: source, title: title)
                case .nowPlaying: PlayerView()
                }
            }
        }
    }
}

/// A list row with a decorative symbol: VoiceOver reads only the text.
struct IconRow: View {
    let title: String
    let systemImage: String
    var detail: String?

    init(_ title: String, systemImage: String, detail: String? = nil) {
        self.title = title
        self.systemImage = systemImage
        self.detail = detail
    }

    var body: some View {
        HStack {
            Image(systemName: systemImage)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading) {
                Text(title).lineLimit(3)
                if let detail {
                    Text(detail).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }
}

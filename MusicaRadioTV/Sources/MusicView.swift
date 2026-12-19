import SwiftUI
import AVFoundation
import AVKit
import UIKit

struct AlbumTracksView: View {
    let album: PlexItem
    @EnvironmentObject var plex: Plex
    @EnvironmentObject var player: Player
    @State var tracks: [PlexItem] = []
    @State var loading = true
    var body: some View {
        List {
            Section {
                if loading { Text("Cargando canciones…") }
                if !tracks.isEmpty {
                    Button("▶ Reproducir todo") { play(from: 0) }
                }
                ForEach(Array(tracks.enumerated()), id: \.element.id) { i, track in
                    Button { play(from: i) } label: {
                        HStack(spacing: 20) {
                            Text("\(i + 1).").foregroundStyle(.secondary)
                                .frame(width: 60, alignment: .trailing)
                            VStack(alignment: .leading) {
                                Text(track.title)
                                if !track.subtitle.isEmpty {
                                    Text(track.subtitle).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if track.durationMs > 0 {
                                Text(durationLabel(track.durationMs)).foregroundStyle(.secondary)
                            }
                            if player.currentRatingKey == track.id && player.isPlaying {
                                Text("▶").foregroundStyle(.secondary)
                            }
                        }
                    }
                    .listRowBackground(Color.primary.opacity(0.07))
                }
                if tracks.isEmpty && !loading {
                    Text("Este álbum no tiene canciones o no se pudo cargar.")
                        .foregroundStyle(.secondary)
                }
            } header: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(album.title)
                    if !album.subtitle.isEmpty { Text(album.subtitle) }
                }
            }
        }
        .navigationTitle(album.title)
        .task {
            tracks = album.type == "playlist"
                ? await plex.get("/playlists/\(album.id)/items")
                : await plex.get("/library/metadata/\(album.id)/children")
            loading = false
        }
    }
    func durationLabel(_ ms: Int) -> String {
        let sec = ms / 1000
        return "\(sec / 60):\(String(format: "%02d", sec % 60))"
    }
    func play(from index: Int) {
        let queue = tracks.compactMap { plex.queueItem($0, fallbackSubtitle: album.title) }
        guard queue.indices.contains(index) else { return }
        player.playQueue(queue, start: index)
    }
}

struct PlexView: View {
    @AppStorage("focusMode") var focusMode = false
    @EnvironmentObject var plex: Plex
    @EnvironmentObject var player: Player
    @State var items: [PlexItem] = []
    @State var recent: [PlexItem] = []
    @State var pathTitle = "Artistas"
    @State var query = ""
    var body: some View {
        NavigationStack {
            Group {
                if !plex.connected {
                    VStack(spacing: 24) {
                        Text("Enlaza tu Plex").font(.title)
                        if plex.pinCode.isEmpty {
                            Button("Pedir código para plex.tv/link") { Task { await plex.startPIN() } }
                        } else {
                            Text("Ve a plex.tv/link y escribe:").font(.headline)
                            Text(plex.pinCode).font(.system(size: 72, weight: .bold))
                        }
                        Text(plex.status).foregroundStyle(.secondary)
                        Text("El código es corto: mételo en plex.tv/link desde el móvil y el servidor se encuentra solo.").foregroundStyle(.secondary)
                    }
                } else {
                    // Fondo liso oscuro, sin carátula de fondo: legible desde el sofá.
                    List {
                        if !focusMode {
                            Section("Buscar") {
                                TextField("Artista, álbum o canción", text: $query)
                                    .onSubmit { Task { await doSearch() } }
                            }
                        }
                        if !recent.isEmpty {
                            Section("Añadidos recientemente") {
                                ForEach(recent) { row($0) }
                            }
                        }
                        Section(pathTitle) {
                            ForEach(items) { row($0) }
                        }
                    }
                    .scrollContentBackgroundHiddenIfAvailable()
                }
            }
            .navigationTitle("Música Plex")
            .task { await loadHome() }
            .toolbar {
                Button("Artistas") { Task { await loadHome() } }
                Button("Álbumes") { Task { await loadAlbums() } }
                Button("Listas") { Task { items = await plex.get("/playlists?playlistType=audio"); pathTitle = "Listas" } }
                Button("🔀 Aleatorio") { Task { await shuffle() } }
            }
        }
    }
    @ViewBuilder func row(_ item: PlexItem) -> some View {
        if item.type == "album" || item.type == "playlist" {
            NavigationLink { AlbumTracksView(album: item) } label: { rowLabel(item) }
                .listRowBackground(Color.primary.opacity(0.07))
        } else {
        Button {
            Task { await open(item) }
        } label: { rowLabel(item) }
        .listRowBackground(Color.primary.opacity(0.07))
        }
    }
    @ViewBuilder func rowLabel(_ item: PlexItem) -> some View {
            HStack {
                if let u = plex.thumbURL(item) {
                    CachedAsyncImage(url: u) { $0.resizable() } placeholder: { Color.gray }
                        .frame(width: 80, height: 80).cornerRadius(8)
                }
                VStack(alignment: .leading) {
                    Text(item.title)
                    if !item.subtitle.isEmpty {
                        Text(item.subtitle).foregroundStyle(.secondary)
                    }
                }
            }
        .listRowBackground(Color.primary.opacity(0.07))
    }
    func doSearch() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        items = await plex.search(q)
        pathTitle = "Resultados: \(q)"
    }
    func loadHome() async {
        guard plex.connected else { return }
        pathTitle = "Artistas"
        if let s = await plex.sections().first {
            items = await plex.get("/library/sections/\(s.id)/all?type=8")
            recent = await plex.get("/library/sections/\(s.id)/recentlyAdded?type=9")
        }
    }
    func loadAlbums() async {
        pathTitle = "Álbumes"
        if let s = await plex.sections().first {
            items = await plex.get("/library/sections/\(s.id)/all?type=9")
        }
    }
    func shuffle() async {
        guard let s = await plex.sections().first else { return }
        let tracks = await plex.get("/library/sections/\(s.id)/all?type=10&sort=random&limit=100")
        let queue = tracks.compactMap { plex.queueItem($0, fallbackSubtitle: "Aleatorio") }
        if !queue.isEmpty {
            player.playQueue(queue)
            items = tracks; pathTitle = "Mezcla aleatoria"
        }
    }
    func open(_ item: PlexItem) async {
        switch item.type {
        case "artist":
            pathTitle = item.title
            items = await plex.get("/library/metadata/\(item.id)/children")
        case "album", "playlist":
            break // se abre la lista de canciones con NavigationLink
        case "track":
            if let q = plex.queueItem(item, fallbackSubtitle: item.subtitle) {
                player.playQueue([q])
            }
        default: break
        }
    }
}

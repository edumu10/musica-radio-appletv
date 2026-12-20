import SwiftUI
import AVFoundation
import AVKit
import UIKit

// Música (Plex), v0.6: cuadrícula de carátulas grandes tipo Plex/Plexamp.
// - Cabecera propia fija arriba (no flota sobre la lista).
// - Filtros Recientes / Álbumes / Artistas / Listas como botones grandes.
// - Álbum: carátula grande a la izquierda y canciones a la derecha.
// - Mantener pulsado una canción o álbum: «a continuación» / «a la cola».

// Fila enfocable con contraste alto: fondo blanco y texto negro con foco
// (antes el texto secundario quedaba gris claro sobre blanco).
struct FocusRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        FocusRow(configuration: configuration)
    }
    private struct FocusRow: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isFocused) var focused
        var body: some View {
            configuration.label
                .foregroundStyle(focused ? Color.black : Color.primary)
                .padding(.horizontal, 24).padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 14)
                    .fill(focused ? Color.white : Color.primary.opacity(0.06)))
                .scaleEffect(focused ? 1.02 : (configuration.isPressed ? 0.98 : 1))
                .shadow(color: .black.opacity(focused ? 0.35 : 0), radius: 14, y: 8)
                .animation(.easeOut(duration: 0.15), value: focused)
        }
    }
}

// Tarjeta de carátula: imagen grande con efecto de foco nativo de tvOS
// (.card) y el texto debajo, fuera del botón, siempre legible.
struct ArtworkCard: View {
    let url: URL?
    let title: String
    let subtitle: String
    var size: CGFloat = 250
    var round = false
    var placeholderIcon = "music.note"
    let action: () -> Void
    var body: some View {
        VStack(alignment: round ? .center : .leading, spacing: 10) {
            Button(action: action) {
                CachedAsyncImage(url: url) { $0.resizable().scaledToFill() } placeholder: {
                    ZStack {
                        Color.secondary.opacity(0.25)
                        Image(systemName: placeholderIcon)
                            .font(.system(size: size / 4))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: round ? size / 2 : 12))
            }
            .buttonStyle(.card)
            .clipShape(RoundedRectangle(cornerRadius: round ? size / 2 : 12))
            Text(title).font(.callout.weight(.semibold)).lineLimit(1)
            if !subtitle.isEmpty {
                Text(subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(width: size)
    }
}

// Navegación de la pestaña Música por valores (atrás con Menu).
enum MusicRoute: Hashable {
    case artist(PlexItem)
    case album(PlexItem)
}

struct PlexView: View {
    enum Filter: String, CaseIterable {
        case recent = "Recientes", albums = "Álbumes", artists = "Artistas", playlists = "Listas"
    }
    @AppStorage("focusMode") var focusMode = false
    @AppStorage("musicFilter") var filterRaw = Filter.recent.rawValue
    @EnvironmentObject var plex: Plex
    @EnvironmentObject var player: Player
    @State var items: [PlexItem] = []
    @State var loading = false
    @State var query = ""
    @State var searchTitle = ""
    @State var navPath = NavigationPath()
    @State var sectionID: String?
    var filter: Filter { Filter(rawValue: filterRaw) ?? .recent }
    let columns = [GridItem(.adaptive(minimum: 250, maximum: 260), spacing: 48)]

    var body: some View {
        NavigationStack(path: $navPath) {
            Group {
                if !plex.connected { linkView } else { library }
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: MusicRoute.self) { route in
                switch route {
                case .artist(let a): ArtistView(artist: a)
                case .album(let a): AlbumTracksView(album: a)
                }
            }
        }
        .task(id: plex.connected) { await load() }
    }

    var linkView: some View {
        VStack(spacing: 24) {
            Text("Enlaza tu Plex").font(.title)
            if plex.pinCode.isEmpty {
                Button("Pedir código para plex.tv/link") { Task { await plex.startPIN() } }
            } else {
                Text("Ve a plex.tv/link y escribe:").font(.headline)
                Text(plex.pinCode).font(.system(size: 72, weight: .bold))
            }
            Text(plex.status).foregroundStyle(.secondary)
            Text("El código es corto: mételo en plex.tv/link desde el móvil y el servidor se encuentra solo.")
                .foregroundStyle(.secondary)
        }
    }

    var library: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                header
                if loading && items.isEmpty {
                    HStack(spacing: 16) { ProgressView(); Text("Cargando…") }
                        .foregroundStyle(.secondary)
                } else if items.isEmpty {
                    Text(searchTitle.isEmpty ? "No hay nada aquí todavía." : "Sin resultados.")
                        .foregroundStyle(.secondary)
                }
                LazyVGrid(columns: columns, alignment: .leading, spacing: 50) {
                    ForEach(items) { item in card(item) }
                }
                .focusSection()
            }
            .padding(.horizontal, 80)
            .padding(.top, 40)
            .padding(.bottom, 60)
        }
    }

    var header: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(alignment: .firstTextBaseline) {
                Text(searchTitle.isEmpty ? "Música" : searchTitle).font(.title2.bold())
                Spacer()
                Button { Task { await shuffleAll() } } label: {
                    Label("Aleatorio", systemImage: "shuffle")
                }
            }
            HStack(spacing: 20) {
                ForEach(Filter.allCases, id: \.self) { f in
                    Button {
                        filterRaw = f.rawValue; searchTitle = ""; query = ""
                        Task { await load() }
                    } label: {
                        Text(f.rawValue)
                            .fontWeight(f == filter && searchTitle.isEmpty ? .bold : .regular)
                    }
                    .opacity(f == filter && searchTitle.isEmpty ? 1 : 0.7)
                }
                if !focusMode {
                    TextField("Buscar artista, álbum o canción", text: $query)
                        .frame(maxWidth: 560)
                        .onSubmit { Task { await doSearch() } }
                }
            }
            .focusSection()
        }
    }

    @ViewBuilder func card(_ item: PlexItem) -> some View {
        let url = plex.thumbURL(item, size: 400)
        switch item.type {
        case "artist":
            ArtworkCard(url: url, title: item.title, subtitle: "", round: true,
                        placeholderIcon: "person.fill") {
                navPath.append(MusicRoute.artist(item))
            }
        case "album", "playlist":
            ArtworkCard(url: url, title: item.title,
                        subtitle: item.type == "playlist" ? "Lista"
                            : (item.year > 0 ? "\(item.subtitle) · \(item.year)" : item.subtitle),
                        placeholderIcon: item.type == "playlist" ? "music.note.list" : "opticaldisc") {
                navPath.append(MusicRoute.album(item))
            }
            .contextMenu {
                Button("▶ Reproducir") { Task { await playContainer(item, shuffle: false, mode: .now) } }
                Button("🔀 Aleatorio") { Task { await playContainer(item, shuffle: true, mode: .now) } }
                Button("Reproducir a continuación") { Task { await playContainer(item, shuffle: false, mode: .next) } }
                Button("Añadir a la cola") { Task { await playContainer(item, shuffle: false, mode: .end) } }
            }
        default:
            ArtworkCard(url: url, title: item.title, subtitle: item.artist.isEmpty ? item.subtitle : item.artist) {
                if let q = plex.queueItem(item, fallbackSubtitle: item.subtitle) {
                    player.playQueue([q])
                }
            }
            .contextMenu {
                Button("Reproducir a continuación") {
                    if let q = plex.queueItem(item, fallbackSubtitle: item.subtitle) {
                        player.enqueue([q], next: true)
                    }
                }
                Button("Añadir a la cola") {
                    if let q = plex.queueItem(item, fallbackSubtitle: item.subtitle) {
                        player.enqueue([q], next: false)
                    }
                }
            }
        }
    }

    enum PlayMode { case now, next, end }
    func playContainer(_ item: PlexItem, shuffle: Bool, mode: PlayMode) async {
        let path = item.type == "playlist" ? "/playlists/\(item.id)/items"
                                           : "/library/metadata/\(item.id)/children"
        var tracks = await plex.get(path).filter { $0.partKey != nil }
        if shuffle { tracks.shuffle() }
        let queue = tracks.compactMap { plex.queueItem($0, fallbackSubtitle: item.title) }
        switch mode {
        case .now: player.playQueue(queue)
        case .next: player.enqueue(queue, next: true)
        case .end: player.enqueue(queue, next: false)
        }
    }

    func section() async -> String? {
        if let sectionID { return sectionID }
        let id = await plex.sections().first?.id
        sectionID = id
        return id
    }

    func load() async {
        guard plex.connected else { return }
        loading = true
        defer { loading = false }
        guard let s = await section() else { items = []; return }
        switch filter {
        case .recent:
            items = await plex.get("/library/sections/\(s)/recentlyAdded?type=9"
                + "&X-Plex-Container-Start=0&X-Plex-Container-Size=60")
        case .albums:
            items = await plex.get("/library/sections/\(s)/all?type=9&sort=titleSort")
        case .artists:
            items = await plex.get("/library/sections/\(s)/all?type=8&sort=titleSort")
        case .playlists:
            items = await plex.get("/playlists?playlistType=audio")
        }
    }

    func doSearch() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        loading = true
        defer { loading = false }
        let found = await plex.search(q)
        // Primero artistas, luego álbumes y listas, luego canciones.
        let order = ["artist": 0, "album": 1, "playlist": 2, "track": 3]
        items = found.sorted { (order[$0.type] ?? 9) < (order[$1.type] ?? 9) }
        searchTitle = "Resultados: \(q)"
    }

    // Mezcla aleatoria de toda la biblioteca: el servidor elige 100 al azar
    // (Container-Size; «limit» lo ignora Plex en /all y bajaba todo).
    func shuffleAll() async {
        guard let s = await section() else { return }
        let tracks = await plex.get("/library/sections/\(s)/all?type=10&sort=random"
            + "&X-Plex-Container-Start=0&X-Plex-Container-Size=100")
        let queue = tracks.compactMap { plex.queueItem($0, fallbackSubtitle: "Aleatorio") }
        if !queue.isEmpty { player.playQueue(queue) }
    }
}

// Artista: foto, botones Reproducir/Aleatorio y sus álbumes en cuadrícula.
struct ArtistView: View {
    let artist: PlexItem
    @EnvironmentObject var plex: Plex
    @EnvironmentObject var player: Player
    @State var albums: [PlexItem] = []
    @State var loading = true
    let columns = [GridItem(.adaptive(minimum: 250, maximum: 260), spacing: 48)]
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 36) {
                HStack(alignment: .center, spacing: 40) {
                    CachedAsyncImage(url: plex.thumbURL(artist, size: 500)) {
                        $0.resizable().scaledToFill()
                    } placeholder: {
                        ZStack {
                            Color.secondary.opacity(0.25)
                            Image(systemName: "person.fill").font(.system(size: 80))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 260, height: 260)
                    .clipShape(Circle())
                    VStack(alignment: .leading, spacing: 18) {
                        Text(artist.title).font(.largeTitle.bold()).lineLimit(2)
                        if !albums.isEmpty {
                            Text("\(albums.count) álbumes").foregroundStyle(.secondary)
                        }
                        HStack(spacing: 20) {
                            Button { Task { await playAll(shuffle: false) } } label: {
                                Label("Reproducir", systemImage: "play.fill")
                            }
                            Button { Task { await playAll(shuffle: true) } } label: {
                                Label("Aleatorio", systemImage: "shuffle")
                            }
                        }
                    }
                }
                .focusSection()
                if loading {
                    HStack(spacing: 16) { ProgressView(); Text("Cargando álbumes…") }
                        .foregroundStyle(.secondary)
                }
                LazyVGrid(columns: columns, alignment: .leading, spacing: 50) {
                    ForEach(albums) { album in
                        VStack(alignment: .leading, spacing: 10) {
                            NavigationLink(value: MusicRoute.album(album)) {
                                CachedAsyncImage(url: plex.thumbURL(album, size: 400)) {
                                    $0.resizable().scaledToFill()
                                } placeholder: {
                                    ZStack {
                                        Color.secondary.opacity(0.25)
                                        Image(systemName: "opticaldisc").font(.system(size: 60))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .frame(width: 250, height: 250)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                            }
                            .buttonStyle(.card)
                            Text(album.title).font(.callout.weight(.semibold)).lineLimit(1)
                            if album.year > 0 {
                                Text(String(album.year)).font(.callout).foregroundStyle(.secondary)
                            }
                        }
                        .frame(width: 250)
                    }
                }
                .focusSection()
            }
            .padding(.horizontal, 80).padding(.vertical, 50)
        }
        .toolbar(.hidden, for: .navigationBar)
        .task {
            albums = await plex.get("/library/metadata/\(artist.id)/children")
                .sorted { $0.year > $1.year }
            loading = false
        }
    }
    func playAll(shuffle: Bool) async {
        var tracks = await plex.get("/library/metadata/\(artist.id)/allLeaves")
            .filter { $0.partKey != nil }
        if shuffle { tracks.shuffle() }
        let queue = tracks.compactMap { plex.queueItem($0, fallbackSubtitle: artist.title) }
        if !queue.isEmpty { player.playQueue(queue) }
    }
}

// Álbum o lista: carátula grande a la izquierda, canciones a la derecha.
struct AlbumTracksView: View {
    let album: PlexItem
    @EnvironmentObject var plex: Plex
    @EnvironmentObject var player: Player
    @State var tracks: [PlexItem] = []
    @State var loading = true
    @FocusState var firstFocused: Bool
    var body: some View {
        HStack(alignment: .top, spacing: 60) {
            VStack(alignment: .leading, spacing: 20) {
                CachedAsyncImage(url: plex.thumbURL(album, size: 600)) {
                    $0.resizable().scaledToFill()
                } placeholder: {
                    ZStack {
                        Color.secondary.opacity(0.25)
                        Image(systemName: album.type == "playlist" ? "music.note.list" : "opticaldisc")
                            .font(.system(size: 100)).foregroundStyle(.secondary)
                    }
                }
                .frame(width: 440, height: 440)
                .clipShape(RoundedRectangle(cornerRadius: 18))
                .shadow(radius: 20)
                Text(album.title).font(.title2.bold()).lineLimit(2)
                if !album.subtitle.isEmpty || album.year > 0 {
                    Text([album.subtitle, album.year > 0 ? String(album.year) : ""]
                            .filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.headline).foregroundStyle(.secondary).lineLimit(1)
                }
                if !tracks.isEmpty {
                    Text("\(tracks.count) canciones · \(totalLabel)")
                        .font(.callout).foregroundStyle(.secondary)
                }
                HStack(spacing: 18) {
                    Button { play(from: 0, shuffle: false) } label: {
                        Label("Reproducir", systemImage: "play.fill")
                    }
                    .focused($firstFocused)
                    Button { play(from: 0, shuffle: true) } label: {
                        Label("Aleatorio", systemImage: "shuffle")
                    }
                }
                .disabled(tracks.isEmpty)
            }
            .frame(width: 440)
            .focusSection()

            ScrollView {
                LazyVStack(spacing: 10) {
                    if loading {
                        HStack(spacing: 16) { ProgressView(); Text("Cargando canciones…") }
                            .foregroundStyle(.secondary)
                    }
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { i, track in
                        Button { play(from: i, shuffle: false) } label: { trackRow(i, track) }
                            .buttonStyle(FocusRowStyle())
                            .contextMenu {
                                Button("Reproducir a continuación") { enqueue(track, next: true) }
                                Button("Añadir a la cola") { enqueue(track, next: false) }
                            }
                    }
                    if tracks.isEmpty && !loading {
                        Text("Este álbum no tiene canciones o no se pudo cargar.")
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 20)
                .padding(.horizontal, 10)
            }
            .focusSection()
        }
        .padding(.horizontal, 80)
        .padding(.top, 50)
        .toolbar(.hidden, for: .navigationBar)
        .task {
            tracks = album.type == "playlist"
                ? await plex.get("/playlists/\(album.id)/items")
                : await plex.get("/library/metadata/\(album.id)/children")
            loading = false
            firstFocused = true
        }
    }
    @ViewBuilder func trackRow(_ i: Int, _ track: PlexItem) -> some View {
        let isCurrent = player.currentRatingKey == track.id
        HStack(spacing: 22) {
            Group {
                if isCurrent && player.isPlaying {
                    EqualizerView(playing: true).frame(width: 52)
                } else {
                    Text("\(track.index > 0 && album.type != "playlist" ? track.index : i + 1)")
                        .monospacedDigit()
                }
            }
            .frame(width: 56, alignment: .trailing)
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title).fontWeight(isCurrent ? .bold : .regular).lineLimit(1)
                if album.type == "playlist" || (!track.artist.isEmpty && track.artist != album.subtitle) {
                    Text(album.type == "playlist" ? "\(track.artist) · \(track.album)" : track.artist)
                        .font(.callout).opacity(0.7).lineLimit(1)
                }
            }
            Spacer()
            if track.durationMs > 0 {
                Text(PureLogic.clock(Double(track.durationMs) / 1000))
                    .monospacedDigit().opacity(0.7)
            }
        }
    }
    var totalLabel: String {
        let total = tracks.reduce(0) { $0 + $1.durationMs } / 1000
        return total >= 3600 ? "\(total / 3600) h \((total % 3600) / 60) min" : "\(total / 60) min"
    }
    func play(from index: Int, shuffle: Bool) {
        // Pistas sin archivo (partKey) se omiten sin descolocar el índice.
        let chosenID = tracks.indices.contains(index) ? tracks[index].id : nil
        var list = tracks.filter { $0.partKey != nil }
        if shuffle { list.shuffle() }
        let queue = list.compactMap { plex.queueItem($0, fallbackSubtitle: album.title) }
        let start = shuffle ? 0 : (list.firstIndex { $0.id == chosenID } ?? 0)
        guard queue.indices.contains(start) else { return }
        player.playQueue(queue, start: start)
    }
    func enqueue(_ track: PlexItem, next: Bool) {
        if let q = plex.queueItem(track, fallbackSubtitle: album.title) {
            player.enqueue([q], next: next)
        }
    }
}

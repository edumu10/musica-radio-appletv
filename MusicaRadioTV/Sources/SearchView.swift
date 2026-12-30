import SwiftUI
import AVFoundation
import AVKit
import UIKit

// Buscador global estilo Spotify (§5.1): una consulta busca en Plex,
// vídeos del disco, radio (directorio público), podcasts (iTunes) y YouTube
// (vía servicio). Resultados agrupados por tipo, cada uno accionable
// como en su pestaña. Cada grupo sale en cuanto contesta; si una fuente
// falla (p. ej. con el Mint apagado), su grupo lo dice y el resto sigue. La pestaña se oculta con el modo sin distracciones.
struct GlobalSearchView: View {
    @AppStorage("focusMode") var focusMode = false
    @EnvironmentObject var plex: Plex
    @EnvironmentObject var player: Player
    @AppStorage("pinnedTabs") var pinnedTabs = ""
    @AppStorage("hiddenTabs") var hiddenTabs = ""
    var youtubeHidden: Bool {
        PureLogic.tabMode("YouTube", pinned: pinnedTabs, hidden: hiddenTabs) == .hidden
    }
    @State var query = ""
    @State var searching = false
    @State var searched = ""
    @State var plexResults: [PlexItem] = []
    @State var videoResults: [DavEntry] = []
    @State var radioResults: [Station] = []
    @State var podcastResults: [PodcastSub] = []
    @State var ytResults: [YTResult] = []
    @State var plexStatus = ""
    @State var videoStatus = ""
    @State var radioStatus = ""
    @State var podcastStatus = ""
    @State var ytStatus = ""
    @State var allVideos: [DavEntry] = []
    @State var playing: DavEntry?
    @State var siblings: [DavEntry] = []
    @State var ytPlaying: YTResult?
    @State var ytPlayingURL: URL?
    @State var actionStatus = ""
    @State var ytJobStatus: [String: String] = [:]
    @ObservedObject var podLib = PodcastLibrary.shared

    var body: some View {
        NavigationStack {
            List {
                if focusMode {
                    Text("Buscador oculto por el modo sin distracciones. "
                         + "Se quita en Ajustes.")
                        .foregroundStyle(.secondary)
                } else {
                    Section("Buscar en todo") {
                        TextField(youtubeHidden ? "Música, vídeo, radio o podcast"
                                  : "Música, vídeo, radio, podcast o YouTube", text: $query)
                            .onSubmit { Task { await search() } }
                        Text("🎤 Por voz: entra en el campo y mantén pulsado el micrófono del mando para dictar.")
                            .font(.callout).foregroundStyle(.secondary)
                        Button(searching ? "Buscando…" : "🔍 Buscar") {
                            Task { await search() }
                        }
                        if searching {
                            WaitingView(label: youtubeHidden
                                        ? "Buscando en Plex, vídeos, radio y podcasts…"
                                        : "Buscando en Plex, vídeos, radio, podcasts y YouTube…")
                                .foregroundStyle(.secondary)
                        }
                        if !actionStatus.isEmpty {
                            Text(actionStatus).foregroundStyle(.secondary)
                        }
                    }
                    if !searched.isEmpty {
                        Section("Música (Plex)") {
                            statusText(plexStatus, empty: plexResults.isEmpty)
                            ForEach(plexResults) { plexRow($0) }
                        }
                        Section("Vídeos del disco") {
                            statusText(videoStatus, empty: videoResults.isEmpty)
                            ForEach(videoResults) { videoRow($0) }
                        }
                        Section("Radio") {
                            statusText(radioStatus, empty: radioResults.isEmpty)
                            ForEach(radioResults) { stationRow($0) }
                        }
                        Section("Podcasts") {
                            statusText(podcastStatus, empty: podcastResults.isEmpty)
                            ForEach(podcastResults) { podcastRow($0) }
                        }
                        if !youtubeHidden {
                            Section("YouTube") {
                                statusText(ytStatus, empty: ytResults.isEmpty)
                                ForEach(ytResults) { ytRow($0) }
                            }
                        }
                    }
                }
            }
            .tabHeader("Buscar")
            .fullScreenCover(item: $playing) { video in
                VideoPlayerView(entry: video, siblings: siblings) { next in
                    playing = next
                }
                .id(video.id)
            }
            .fullScreenCover(isPresented: Binding(
                get: { ytPlayingURL != nil },
                set: { if !$0 { ytPlayingURL = nil; ytPlaying = nil } })) {
                if let u = ytPlayingURL, let r = ytPlaying {
                    YTPlayerView(url: u, videoId: r.id, base: CleanupAPI.base,
                                 title: PureLogic.cleanVideoTitle(name: r.title, channel: r.channel), channel: r.channel)
                        .ignoresSafeArea()
                }
            }
        }
    }

    @ViewBuilder func statusText(_ status: String, empty: Bool) -> some View {
        if !status.isEmpty {
            Text(status).foregroundStyle(.secondary)
        } else if empty {
            Text("Sin resultados.").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder func plexRow(_ item: PlexItem) -> some View {
        if item.type == "album" || item.type == "playlist" {
            NavigationLink { AlbumTracksView(album: item) } label: { plexLabel(item) }
                .listRowBackground(Color.primary.opacity(0.07))
        } else if item.type == "artist" {
            NavigationLink { PlexChildrenView(item: item) } label: { plexLabel(item) }
                .listRowBackground(Color.primary.opacity(0.07))
        } else {
            Button {
                if let q = plex.queueItem(item, fallbackSubtitle: item.subtitle) {
                    player.playQueue([q])
                }
            } label: { plexLabel(item) }
            .listRowBackground(Color.primary.opacity(0.07))
        }
    }
    @ViewBuilder func plexLabel(_ item: PlexItem) -> some View {
        HStack(spacing: 16) {
            if let u = plex.thumbURL(item) {
                CachedAsyncImage(url: u) { $0.resizable() } placeholder: { Color.gray }
                    .frame(width: 80, height: 80).cornerRadius(8)
            }
            VStack(alignment: .leading) {
                Text(item.title)
                Text(item.subtitle.isEmpty ? item.type : item.subtitle)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder func videoRow(_ e: DavEntry) -> some View {
        Button {
            let sameChannel = allVideos.filter { $0.channel == e.channel }
            siblings = sameChannel.contains(e) ? sameChannel : [e]
            playing = e
        } label: {
            HStack(spacing: 16) {
                if let u = e.thumbnailURL {
                    CachedAsyncImage(url: u) { $0.resizable() } placeholder: { Color.gray }
                        .frame(width: 160, height: 90).cornerRadius(8)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(PureLogic.cleanVideoTitle(name: e.name, channel: e.channel))
                        .font(.title3.bold()).lineLimit(2)
                    if !e.channel.isEmpty {
                        Text(e.channel).foregroundStyle(.secondary)
                    }
                    if e.isWatched {
                        Text("✓ visto").foregroundStyle(.secondary)
                    } else if let fraction = e.progressFraction {
                        ProgressView(value: fraction).frame(width: 220)
                    }
                }
            }
        }
        .listRowBackground(Color.primary.opacity(0.07))
    }

    @ViewBuilder func stationRow(_ s: Station) -> some View {
        HStack {
            Button("📻 \(s.name)") { player.playRadio(s) }
            Spacer()
            Button("Guardar") {
                var stations = RadioView.load()
                if !stations.contains(where: { $0.url == s.url }) {
                    stations.append(s)
                    UserDefaults.standard.set(try? JSONEncoder().encode(stations),
                                              forKey: "stations")
                    SharedStore.writeTopShelf()
                    actionStatus = PureLogic.actionConfirmation("favorita")
                } else {
                    actionStatus = "Esa emisora ya está en Radio."
                }
            }
        }
        .listRowBackground(Color.primary.opacity(0.07))
    }

    @ViewBuilder func podcastRow(_ sub: PodcastSub) -> some View {
        HStack(spacing: 16) {
            NavigationLink { GlobalPodcastDetailView(sub: sub) } label: {
                HStack(spacing: 16) {
                    if let u = URL(string: sub.artwork), !sub.artwork.isEmpty {
                        CachedAsyncImage(url: u) { $0.resizable() } placeholder: { Color.gray }
                            .frame(width: 80, height: 80).cornerRadius(8)
                    } else {
                        Text("🎙").font(.largeTitle).frame(width: 80, height: 80)
                    }
                    VStack(alignment: .leading) {
                        Text(sub.name).font(.headline)
                        if !sub.author.isEmpty {
                            Text(sub.author).foregroundStyle(.secondary)
                        }
                        Text("Ver episodios ›").foregroundStyle(.secondary)
                    }
                }
            }
            Spacer()
            if podLib.isSubscribed(sub) {
                Text("Suscrito ✓").foregroundStyle(.secondary)
            } else {
                Button("Suscribirse") {
                    podLib.subscribe(sub)
                    actionStatus = PureLogic.actionConfirmation("suscribir") + ": \(sub.name)"
                }
            }
        }
        .listRowBackground(Color.primary.opacity(0.07))
    }

    // Tarjeta única por resultado: miniatura, título y botones juntos,
    // con el estado de la acción visible en la propia tarjeta.
    @ViewBuilder func ytRow(_ r: YTResult) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 16) {
                CachedAsyncImage(url: URL(string: r.thumbnail)) { $0.resizable() }
                    placeholder: { Color.gray }
                    .frame(width: 240, height: 135).cornerRadius(8)
                VStack(alignment: .leading, spacing: 6) {
                    Text(PureLogic.cleanVideoTitle(name: r.title, channel: r.channel)).font(.title3.bold()).lineLimit(2)
                    Text("\(r.channel) · \(r.duration / 60):\(String(format: "%02d", r.duration % 60))")
                        .foregroundStyle(.secondary)
                    if let st = ytJobStatus[r.id], !st.isEmpty {
                        Text(PureLogic.plainMessage(st)).font(.headline)
                            .foregroundStyle(st.hasPrefix("✓") ? Color.green : Color.secondary)
                    }
                }
            }
            HStack(spacing: 24) {
                Button("▶ Ver") { Task { await playYT(r) } }
                Button("⬇ Descargar") { ytJobStatus[r.id] = PureLogic.actionConfirmation("descargar"); Task { await downloadYT(r) } }
                Button("🕐 Después") {
                    var later = YouTubeView.loadLater()
                    if !later.contains(where: { $0.id == r.id }) {
                        later.append(r)
                        UserDefaults.standard.set(try? JSONEncoder().encode(later),
                                                  forKey: "ytWatchLater")
                        ytJobStatus[r.id] = PureLogic.actionConfirmation("despues")
                    } else {
                        ytJobStatus[r.id] = "Ya está en Ver después."
                    }
                }
            }
            .focusSection()
        }
        .padding(.vertical, 8)
        .listRowBackground(Color.primary.opacity(0.07))
    }

    func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty, !(searching && searched == q) else { return }
        searching = true
        searched = q
        actionStatus = ""
        let waiting = "Buscando…"
        plexResults = []; plexStatus = waiting
        videoResults = []; videoStatus = waiting
        radioResults = []; radioStatus = waiting
        podcastResults = []; podcastStatus = waiting
        ytResults = []; ytStatus = waiting
        async let plexPart: Void = showPlex(q)
        async let videoPart: Void = showVideos(q)
        async let radioPart: Void = showRadio(q)
        async let podcastPart: Void = showPodcasts(q)
        async let ytPart: Void = showYouTube(q)
        _ = await (plexPart, videoPart, radioPart, podcastPart, ytPart)
        if searched == q { searching = false }
    }

    // Lo que llega de una búsqueda anterior no pisa la actual.
    @MainActor func showPlex(_ q: String) async {
        let r = await searchPlex(q)
        if searched == q { plexResults = r.0; plexStatus = r.1 }
    }
    @MainActor func showVideos(_ q: String) async {
        let r = await searchVideos(q)
        if searched == q { videoResults = r.0; videoStatus = r.1; allVideos = r.2 }
    }
    @MainActor func showRadio(_ q: String) async {
        let r = await searchRadio(q)
        if searched == q { radioResults = r.0; radioStatus = r.1 }
    }
    @MainActor func showPodcasts(_ q: String) async {
        let r = await searchPodcasts(q)
        if searched == q { podcastResults = r.0; podcastStatus = r.1 }
    }
    @MainActor func showYouTube(_ q: String) async {
        // Oculta: ni se pregunta. El texto es por si se vuelve a mostrar.
        if youtubeHidden { ytStatus = "Vuelve a buscar para ver YouTube."; return }
        let r = await searchYouTube(q)
        guard searched == q else { return }
        ytResults = r.0; ytStatus = r.1
        // Precarga solo el arranque del primer resultado de YouTube.
        if let first = r.0.first {
            VideoPlayback.preloadFirst(id: first.id, base: CleanupAPI.base)
        }
    }

    func searchPlex(_ q: String) async -> ([PlexItem], String) {
        guard plex.connected else { return ([], "Plex sin enlazar (pestaña Música).") }
        do {
            let items = try await plex.search(q)
            return (Array(items.prefix(20)), items.isEmpty ? "Sin resultados en Plex." : "")
        } catch {
            return ([], ((error as? PlexFailure) ?? .unreachable).message)
        }
    }

    func searchVideos(_ q: String) async -> ([DavEntry], String, [DavEntry]) {
        var videos = await WebDAV.serviceVideos()
        if videos.isEmpty { videos = await WebDAV.allVideos() }
        guard !videos.isEmpty else {
            ClientLog.report(tab: "Buscar", category: "busqueda",
                             message: "Sin acceso a los vídeos al buscar: el descargador no responde")
            return ([], "Sin acceso a los vídeos. Revisa el ordenador de casa.", [])
        }
        let folded = VideosView.fold(q)
        let hits = videos.filter {
            VideosView.fold($0.name).contains(folded)
                || VideosView.fold($0.channel).contains(folded)
        }
        return (Array(hits.prefix(20)),
                hits.isEmpty ? "Sin resultados en el disco." : "", videos)
    }

    func searchRadio(_ q: String) async -> ([Station], String) {
        guard let stations = await RadioDirectory.search(q) else {
            return ([], "La radio no respondió. Inténtalo otra vez.")
        }
        return (Array(stations.prefix(20)),
                stations.isEmpty ? "Sin emisoras con ese nombre." : "")
    }

    func searchPodcasts(_ q: String) async -> ([PodcastSub], String) {
        let (results, ok) = await Podcasts.searchWithStatus(q)
        if !ok { return ([], "iTunes no respondió.") }
        return (Array(results.prefix(20)),
                results.isEmpty ? "Sin podcasts con ese nombre." : "")
    }

    func searchYouTube(_ q: String) async -> ([YTResult], String) {
        guard var comps = URLComponents(string: CleanupAPI.base + "/api/search")
        else { return ([], "Dirección del descargador no válida.") }
        comps.queryItems = [URLQueryItem(name: "q", value: q)]
        guard let url = comps.url else { return ([], "Dirección no válida.") }
        var req = URLRequest(url: url); req.timeoutInterval = 30
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else {
            return ([], "YouTube no respondió. Inténtalo otra vez.")
        }
        let results = arr.compactMap { r -> YTResult? in
            guard let id = r["id"] as? String else { return nil }
            return YTResult(id: id, title: r["title"] as? String ?? "?",
                            channel: r["channel"] as? String ?? "",
                            duration: r["duration"] as? Int ?? 0,
                            thumbnail: r["thumbnail"] as? String ?? "",
                            channelId: r["channel_id"] as? String ?? "")
        }
        return (Array(results.prefix(20)),
                results.isEmpty ? "Sin resultados en YouTube." : "")
    }

    func playYT(_ r: YTResult) async {
        // Vía única de reproducción (VideoPlayback), como en YouTube.
        let outcome = await VideoPlayback.waitReady(
            id: r.id, base: CleanupAPI.base, tab: "Buscar") { ytJobStatus[r.id] = $0 }
        switch outcome {
        case .ready(let url):
            ytPlaying = r; ytPlayingURL = url; ytJobStatus[r.id] = ""
        case .failed(let message):
            ytJobStatus[r.id] = message
        }
    }

    func downloadYT(_ r: YTResult) async {
        let quality = UserDefaults.standard.string(forKey: "ytQuality") ?? "1080"
        var req = URLRequest(url: URL(string: CleanupAPI.base + "/api/download")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["id": r.id, "title": r.title,
                                   "quality": quality, "audio": false]
        if (ytJobStatus[r.id] ?? "").hasPrefix("Ya está en el disco") { body["force"] = true }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        var obj: [String: Any]? = nil
        if let (data, _) = try? await URLSession.shared.data(for: req) {
            obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }
        if obj?["duplicate"] as? Bool == true {
            ytJobStatus[r.id] = "Ya está en el disco: \(obj?["existing"] as? String ?? ""). "
                + "Pulsa Descargar otra vez para bajarlo igualmente."
        } else if obj?["id"] as? String != nil {
            ytJobStatus[r.id] = PureLogic.actionConfirmation("descargar")
        } else {
            ytJobStatus[r.id] = "El ordenador de casa no responde. Inténtalo otra vez."
        }
    }
}

// Álbumes de un artista desde el buscador global.
struct PlexChildrenView: View {
    let item: PlexItem
    @EnvironmentObject var plex: Plex
    @EnvironmentObject var player: Player
    @State var children: [PlexItem] = []
    @State var loading = true
    @State var failure: PlexFailure?
    var body: some View {
        List {
            if loading { WaitingView(label: "Cargando…") }
            ForEach(children) { child in
                if child.type == "album" || child.type == "playlist" {
                    NavigationLink { AlbumTracksView(album: child) } label: { label(child) }
                        .listRowBackground(Color.primary.opacity(0.07))
                } else if child.type == "artist" {
                    NavigationLink { PlexChildrenView(item: child) } label: { label(child) }
                        .listRowBackground(Color.primary.opacity(0.07))
                } else {
                    Button {
                        if let q = plex.queueItem(child, fallbackSubtitle: item.title) {
                            player.playQueue([q])
                        }
                    } label: { label(child) }
                    .listRowBackground(Color.primary.opacity(0.07))
                }
            }
            if let failure {
                PlexFailureView(failure: failure) { Task { await load() } }
            } else if children.isEmpty && !loading {
                Text("No hay nada aquí todavía.").foregroundStyle(.secondary)
            }
        }
        .navigationTitle(item.title)
        .task { await load() }
    }
    func load() async {
        loading = true; failure = nil
        defer { loading = false }
        do {
            children = try await plex.fetch("/library/metadata/\(item.id)/children")
        } catch { failure = error as? PlexFailure }
    }
    @ViewBuilder func label(_ child: PlexItem) -> some View {
        HStack(spacing: 16) {
            if let u = plex.thumbURL(child) {
                CachedAsyncImage(url: u) { $0.resizable() } placeholder: { Color.gray }
                    .frame(width: 80, height: 80).cornerRadius(8)
            }
            VStack(alignment: .leading) {
                Text(child.title)
                if !child.subtitle.isEmpty {
                    Text(child.subtitle).foregroundStyle(.secondary)
                }
            }
        }
    }
}

// Ficha de un podcast (Podcasts y Buscar): suscribirse arriba y cada
// episodio una fila; mantener pulsado para descargar o marcar.
struct GlobalPodcastDetailView: View {
    let sub: PodcastSub
    // Desde Descargas: casilla en cada episodio y OK marca/desmarca.
    // Desde Podcasts/Buscar: OK reproduce (mantener pulsado = más).
    var downloadMode = false
    @EnvironmentObject var player: Player
    @ObservedObject var lib = PodcastLibrary.shared
    @State var episodes: [PodcastEpisode] = []
    @State var loading = true
    @State var status = ""
    @State var jobStatus: [String: String] = [:]
    @State var refresh = 0
    @State var selected: Set<String> = []
    var base: String {
        PureLogic.serviceBase(raw: UserDefaults.standard.string(forKey: "ytdlBase"),
                              fallback: PureLogic.defaultServiceBase)
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                HStack(alignment: .top, spacing: 40) {
                    CachedAsyncImage(url: URL(string: sub.artwork)) {
                        $0.resizable().scaledToFill()
                    } placeholder: { Color.secondary.opacity(0.25) }
                        .frame(width: 300, height: 300)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                    VStack(alignment: .leading, spacing: 16) {
                        Text(sub.name).font(.title2.bold()).lineLimit(2)
                        if !sub.author.isEmpty {
                            Text(sub.author).foregroundStyle(.secondary)
                        }
                        HStack(spacing: 24) {
                            Button {
                                lib.toggle(sub)
                            } label: {
                                Label(lib.isSubscribed(sub) ? "Suscrito ✓" : "Suscribirse",
                                      systemImage: lib.isSubscribed(sub) ? "checkmark" : "plus")
                            }
                            if let first = episodes.first {
                                Button { play(first) } label: {
                                    Label("Último episodio", systemImage: "play.fill")
                                }
                            }
                            if !loading && episodes.isEmpty {
                                Button("Reintentar") { Task { await load() } }
                            }
                        }
                        if loading { WaitingView(label: "Cargando episodios…").foregroundStyle(.secondary) }
                        if !status.isEmpty { Text(status).foregroundStyle(.secondary) }
                    }
                }
                .focusSection()
                if !episodes.isEmpty {
                    let ids = episodes.map(\.id)
                    let all = ids.allSatisfy { selected.contains($0) }
                    HStack(spacing: 24) {
                        Button(all ? "Quitar toda la selección" : "Seleccionar todo (\(ids.count))") {
                            if all { selected.removeAll() } else { selected = Set(ids) }
                        }
                        Button("⬇ Descargar seleccionados (\(selected.count))") {
                            for ep in episodes where selected.contains(ep.id) {
                                Task { await download(ep) }
                            }
                            selected.removeAll()
                        }
                        .disabled(selected.isEmpty)
                    }
                    .focusSection()
                    Text(selecting
                         ? "OK marca o desmarca cada episodio · mantén pulsado para escucharlo"
                         : "OK escucha · mantén pulsado para descargar o marcar")
                        .font(.callout).foregroundStyle(.secondary)
                }
                LazyVStack(spacing: 12) {
                    ForEach(episodes) { ep in row(ep) }
                }
                .focusSection()
                .id(refresh)
            }
            .padding(.horizontal, 80)
            .padding(.vertical, 40)
        }
        .toolbar(.hidden, for: .navigationBar)
        // Ficha a pantalla completa: sin la barra de pestañas a medias.
        .toolbar(.hidden, for: .tabBar)
        .task { await load() }
    }

    var selecting: Bool { downloadMode || !selected.isEmpty }
    func row(_ ep: PodcastEpisode) -> some View {
        let heard = UserDefaults.standard.bool(forKey: "podheard:" + ep.id)
        let pos = UserDefaults.standard.double(forKey: "podpos:" + ep.id)
        return Button {
            if !selecting { play(ep) }
            else if selected.contains(ep.id) { selected.remove(ep.id) }
            else { selected.insert(ep.id) }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 12) {
                    if selecting {
                        Image(systemName: selected.contains(ep.id) ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                    }
                    Text(ep.title).font(.headline).lineLimit(1)
                }
                HStack(spacing: 14) {
                    if let d = ep.date { Text(d, style: .date) }
                    if !ep.duration.isEmpty { Text(ep.duration) }
                    if heard { Text("✓ escuchado") }
                    else if pos > 5 { Text("▶ seguir en \(Int(pos) / 60) min") }
                    if let s = jobStatus[ep.id] { Text(s) }
                }
                .font(.callout).opacity(0.85)
                if !ep.summary.isEmpty {
                    Text(ep.summary).font(.callout).opacity(0.85).lineLimit(2)
                }
            }
        }
        .buttonStyle(FocusRowStyle())
        .contextMenu {
            if selecting { Button("▶ Escuchar") { play(ep) } }
            Button("Descargar al disco") { Task { await download(ep) } }
            Button(selected.contains(ep.id) ? "Desmarcar" : "Seleccionar") {
                if selected.contains(ep.id) { selected.remove(ep.id) } else { selected.insert(ep.id) }
            }
            Button(heard ? "Marcar no escuchado" : "Marcar escuchado") {
                UserDefaults.standard.set(!heard, forKey: "podheard:" + ep.id)
                refresh += 1
            }
        }
    }
    func play(_ ep: PodcastEpisode) {
        guard let u = URL(string: ep.audio) else { return }
        let heard = UserDefaults.standard.bool(forKey: "podheard:" + ep.id)
        let pos = heard ? 0 : UserDefaults.standard.double(forKey: "podpos:" + ep.id)
        player.playQueue([QueueItem(title: ep.title, subtitle: sub.name, url: u,
                                     podcastKey: ep.id, startAt: pos,
                                     artworkURL: URL(string: sub.artwork))])
    }
    func load() async {
        loading = true; status = ""
        if let (_, _, eps) = await Podcasts.fetchFeed(sub.feed) {
            episodes = eps
            status = eps.isEmpty
                ? "Este podcast no trae episodios con audio en su feed."
                : "\(eps.count) episodios "
            PodcastStore.markKnown(eps.prefix(5).map { $0.id })
        } else {
            status = "No se pudo cargar el feed de este podcast."
        }
        loading = false
    }
    func download(_ ep: PodcastEpisode) async {
        guard let url = URL(string: base + "/api/podcast/download") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: [
            "url": ep.audio, "title": ep.title, "podcast": sub.name,
            "artwork": sub.artwork])
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let jobId = obj["id"] as? String else {
            jobStatus[ep.id] = "El descargador no responde"
            return
        }
        jobStatus[ep.id] = "En cola…"
        for _ in 0..<600 {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard let u = URL(string: base + "/api/jobs"),
                  let (d, _) = try? await URLSession.shared.data(from: u),
                  let jobs = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]],
                  let j = jobs.first(where: { ($0["id"] as? String) == jobId })
            else { continue }
            let st = j["status"] as? String ?? ""
            let pr = j["progress"] as? Int ?? 0
            jobStatus[ep.id] = st == "error"
                ? "Error: \(j["error"] as? String ?? "")" : "\(st) \(pr)%"
            if ["hecho", "error", "ya existe"].contains(st) { break }
        }
    }
}

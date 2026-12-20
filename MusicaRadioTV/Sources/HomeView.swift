import SwiftUI
import AVFoundation
import AVKit
import UIKit

// Inicio con filas horizontales estilo YouTube/Plex (§5.1): Continuar
// viendo arriba con progreso sobre la miniatura, Novedades, Añadidos
// recientemente, una fila por canal, radios favoritas y últimos álbumes.
// Tarjetas .buttonStyle(.card): el foco del mando agranda la miniatura.
// Fondo liso según tema, sin carátula de fondo. Secciones vacías fuera.
struct HomeView: View {
    @EnvironmentObject var plex: Plex
    @EnvironmentObject var player: Player
    @State var continueItems: [ContinueItem] = []
    @State var history: [HistoryItem] = []
    @State var favorites: [Station] = []
    @State var albums: [PlexItem] = []
    @State var allVideos: [DavEntry] = []
    @State var latestVideos: [DavEntry] = []
    @State var newVideos: [DavEntry] = []
    @State var ytNew: [YTResult] = []
    @State var podNew: [(PodcastSub, PodcastEpisode)] = []
    @State var playing: DavEntry?
    @State var siblings: [DavEntry] = []
    @State var ytPlaying: YTResult?
    @State var ytPlayingURL: URL?
    @State var ytStatus = ""
    @State var signingExpiresAt: Date?
    @State var loaded = false
    @State var cacheNote = ""

    var channelRows: [(channel: String, videos: [DavEntry])] {
        let grouped = Dictionary(grouping: allVideos, by: { $0.channel })
        return grouped
            .map { (channel: $0.key,
                    videos: Array($0.value.sorted { $0.modified > $1.modified }.prefix(12))) }
            .sorted { ($0.videos.first?.modified ?? "") > ($1.videos.first?.modified ?? "") }
            .prefix(12)
            .map { $0 }
    }
    var isEmpty: Bool {
        continueItems.isEmpty && history.isEmpty && favorites.isEmpty
            && albums.isEmpty && latestVideos.isEmpty && newVideos.isEmpty
            && ytNew.isEmpty && podNew.isEmpty
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 40) {
                    if let warning = HealthAPI.signingWarning(expiresAt: signingExpiresAt) {
                        Text(warning)
                            .font(.headline)
                            .padding(20)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.orange.opacity(0.25))
                            .cornerRadius(12)
                    }
                    if !ytStatus.isEmpty {
                        Text(ytStatus).foregroundStyle(.secondary)
                    }
                    if !cacheNote.isEmpty {
                        Text(cacheNote).foregroundStyle(.secondary)
                    }
                    if !continueItems.isEmpty {
                        row("Continuar viendo") {
                            ForEach(continueItems) { item in
                                let entry = entry(for: item)
                                videoCard(entry,
                                          progress: item.duration > 0
                                              ? min(item.position / item.duration, 1) : nil,
                                          subtitle: "▶ seguir en \(Int(item.position) / 60) min")
                            }
                        }
                    }
                    if !newVideos.isEmpty {
                        row("🆕 Novedades (\(newVideos.count) vídeos nuevos)") {
                            ForEach(newVideos.prefix(15)) { e in
                                videoCard(e, progress: e.progressFraction,
                                          subtitle: e.channel, badge: "Nuevo")
                            }
                        }
                    }
                    if !ytNew.isEmpty {
                        row("🆕 Nuevos de tus canales de YouTube (\(ytNew.count))") {
                            ForEach(ytNew.prefix(15)) { r in
                                Button { Task { await playYT(r) } } label: {
                                    cardLabel(imageURL: URL(string: r.thumbnail),
                                              title: r.title, subtitle: r.channel,
                                              badge: "Nuevo", icon: "play.tv")
                                }
                                .buttonStyle(.card)
                            }
                        }
                    }
                    if !podNew.isEmpty {
                        row("🆕 Episodios nuevos de podcasts (\(podNew.count))") {
                            ForEach(Array(podNew.enumerated()), id: \.offset) { _, pair in
                                Button { playPodcast(pair.1, sub: pair.0) } label: {
                                    cardLabel(imageURL: URL(string: pair.0.artwork),
                                              title: pair.1.title, subtitle: pair.0.name,
                                              badge: "Nuevo", icon: "mic", square: true)
                                }
                                .buttonStyle(.card)
                            }
                        }
                    }
                    if !latestVideos.isEmpty {
                        row("Añadidos recientemente") {
                            ForEach(latestVideos) { e in
                                videoCard(e, progress: e.progressFraction,
                                          subtitle: e.channel)
                            }
                        }
                    }
                    ForEach(channelRows, id: \.channel) { channelRow in
                        row(channelRow.channel) {
                            ForEach(channelRow.videos) { e in
                                videoCard(e, progress: e.progressFraction, subtitle: nil)
                            }
                        }
                    }
                    if !favorites.isEmpty {
                        row("Radios favoritas") {
                            ForEach(favorites) { s in
                                Button { player.playRadio(s) } label: {
                                    VStack(alignment: .leading, spacing: 10) {
                                        Text("📻").font(.system(size: 54))
                                        Text("★ \(s.name)").font(.headline)
                                            .lineLimit(2)
                                    }
                                    .frame(width: 280, height: 170, alignment: .topLeading)
                                }
                                .buttonStyle(.card)
                            }
                        }
                    }
                    if !albums.isEmpty {
                        row("Últimos álbumes") {
                            ForEach(albums) { album in
                                NavigationLink { AlbumTracksView(album: album) } label: {
                                    cardLabel(imageURL: plex.thumbURL(album),
                                              title: album.title,
                                              subtitle: album.subtitle.isEmpty
                                                  ? nil : album.subtitle,
                                              badge: nil, icon: "music.note",
                                              square: true)
                                }
                                .buttonStyle(.card)
                            }
                        }
                    }
                    if !history.isEmpty {
                        row("Reciente") {
                            ForEach(history.prefix(12)) { h in
                                Button {
                                    if h.kind == "radio" {
                                        player.playRadio(Station(name: h.title, url: h.url))
                                    } else if let u = URL(string: h.url) {
                                        player.playQueue([QueueItem(
                                            title: h.title, subtitle: h.subtitle,
                                            url: u, ratingKey: h.id)])
                                    }
                                } label: {
                                    VStack(alignment: .leading, spacing: 10) {
                                        Text(h.kind == "radio" ? "📻" : "🎵")
                                            .font(.system(size: 54))
                                        Text(h.title).font(.headline).lineLimit(2)
                                        if !h.subtitle.isEmpty {
                                            Text(h.subtitle)
                                                .foregroundStyle(.secondary).lineLimit(1)
                                        }
                                    }
                                    .frame(width: 280, height: 190, alignment: .topLeading)
                                }
                                .buttonStyle(.card)
                            }
                        }
                    }
                    if loaded && isEmpty {
                        Text("Aquí verás continuar viendo, tus favoritas y lo último de Plex y vídeos.")
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 60)
                .padding(.vertical, 40)
            }
            .tabHeader("Inicio") { Task { await load() } }
            .task { await load() }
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
                                 title: r.title, channel: r.channel)
                        .ignoresSafeArea()
                }
            }
        }
    }

    // Fila horizontal con título; focusSection para que arriba/abajo
    // entre y salga de la fila sin perder el foco.
    @ViewBuilder func row<Content: View>(_ title: String,
                                         @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.title2.bold())
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 32) { content() }
                    .padding(.vertical, 16)
                    .padding(.horizontal, 8)
            }
            .focusSection()
        }
    }

    @ViewBuilder func videoCard(_ e: DavEntry, progress: Double?,
                                subtitle: String?, badge: String? = nil) -> some View {
        Button {
            let sameChannel = allVideos.filter { $0.channel == e.channel }
            siblings = sameChannel.contains(e) ? sameChannel : [e]
            playing = e
        } label: {
            cardLabel(imageURL: e.thumbnailURL, title: e.name,
                      subtitle: subtitle, badge: badge, icon: "play.rectangle",
                      progress: progress, watched: e.isWatched)
        }
        .buttonStyle(.card)
    }

    // Miniatura grande con progreso y marca de visto encima; título debajo.
    @ViewBuilder func cardLabel(imageURL: URL?, title: String, subtitle: String?,
                                badge: String?, icon: String, square: Bool = false,
                                progress: Double? = nil, watched: Bool = false) -> some View {
        let width: CGFloat = square ? 260 : 340
        let height: CGFloat = square ? 260 : 191
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .bottomLeading) {
                if let imageURL {
                    CachedAsyncImage(url: imageURL) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFill()
                        } else {
                            placeholder(icon: icon)
                        }
                    }
                    .frame(width: width, height: height)
                    .clipped()
                } else {
                    placeholder(icon: icon).frame(width: width, height: height)
                }
                if let progress {
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.35))
                            .frame(width: width, height: 8)
                        Capsule().fill(Color.accentColor)
                            .frame(width: max(8, width * progress), height: 8)
                    }
                }
                VStack {
                    HStack {
                        if let badge {
                            Text(badge).font(.caption.bold()).foregroundStyle(.white)
                                .padding(.horizontal, 10).padding(.vertical, 4)
                                .background(Color.accentColor).cornerRadius(6)
                        }
                        Spacer()
                        if watched {
                            Text("✓ Visto").font(.caption.bold()).foregroundStyle(.white)
                                .padding(.horizontal, 10).padding(.vertical, 4)
                                .background(Color.black.opacity(0.65)).cornerRadius(6)
                        }
                    }
                    Spacer()
                }
                .padding(10)
                .frame(width: width, height: height)
            }
            .frame(width: width, height: height)
            .cornerRadius(12)
            Text(title).font(.headline).lineLimit(2)
                .frame(width: width, alignment: .leading)
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle).foregroundStyle(.secondary).lineLimit(1)
                    .frame(width: width, alignment: .leading)
            }
        }
        .frame(width: width, alignment: .topLeading)
    }

    @ViewBuilder func placeholder(icon: String) -> some View {
        ZStack {
            Color.secondary.opacity(0.25)
            Image(systemName: icon).font(.system(size: 64))
                .foregroundStyle(.secondary)
        }
    }

    func entry(for item: ContinueItem) -> DavEntry {
        if let found = allVideos.first(where: { $0.id == item.id }) { return found }
        return DavEntry(id: item.id, name: item.name, isDir: false,
                        relPath: item.id.hasPrefix("http") || item.id.hasPrefix("/")
                            ? "" : item.id)
    }

    func playPodcast(_ ep: PodcastEpisode, sub: PodcastSub) {
        guard let u = URL(string: ep.audio) else { return }
        let heard = UserDefaults.standard.bool(forKey: "podheard:" + ep.id)
        let pos = heard ? 0 : UserDefaults.standard.double(forKey: "podpos:" + ep.id)
        player.playQueue([QueueItem(title: ep.title, subtitle: sub.name, url: u,
                                     podcastKey: ep.id, startAt: pos,
                                     artworkURL: URL(string: sub.artwork))])
    }

    // Igual que en la pestaña YouTube: preparar y consultar el estado,
    // sin descargar el vídeo entero para sondear si ya está listo.
    func playYT(_ r: YTResult) async {
        ytStatus = "Preparando vídeo…"
        var req = URLRequest(url: URL(string: CleanupAPI.base + "/api/play/prepare")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["ids": [r.id]])
        _ = try? await URLSession.shared.data(for: req)
        let started = Date()
        for _ in 0..<170 {
            do {
                var sreq = URLRequest(url: URL(string: CleanupAPI.base + "/api/play/" + r.id + "/status")!)
                sreq.timeoutInterval = 10
                let (data, _) = try await URLSession.shared.data(for: sreq)
                if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    let st = obj["status"] as? String ?? ""
                    if st == "ready" {
                        ytPlaying = r
                        ytPlayingURL = URL(string: CleanupAPI.base + "/api/play/" + r.id)
                        ytStatus = ""
                        return
                    }
                    if st == "error" {
                        ytStatus = "No se pudo preparar: \(obj["error"] as? String ?? "")"
                        return
                    }
                    let pr = obj["progress"] as? Int ?? 0
                    let secs = Int(Date().timeIntervalSince(started))
                    ytStatus = pr > 0 ? "Preparando vídeo… \(pr)% (\(secs) s)"
                                      : "Preparando vídeo… (\(secs) s)"
                }
            } catch {
                ytStatus = "El descargador no responde en \(CleanupAPI.base)"
                ClientLog.report(tab: "Inicio", category: "red",
                                 message: "El descargador no responde al preparar vídeo de YouTube")
                return
            }
            try? await Task.sleep(nanoseconds: 700_000_000)
        }
        ytStatus = "Tarda demasiado en preparar el vídeo"
        ClientLog.report(tab: "Inicio", category: "reproduccion",
                         message: "Tarda demasiado en preparar el vídeo de YouTube")
    }

    func load() async {
        continueItems = SharedStore.continueItems()
        history = History.load()
        favorites = RadioView.load().filter { $0.favorite }
        // Caché primero: Inicio instantáneo; el refresco va detrás.
        var cacheSavedAt: Double?
        if allVideos.isEmpty,
           let cached = AppCache.load([DavEntry].self, key: "homeVideos"),
           !cached.value.isEmpty {
            allVideos = cached.value
            latestVideos = Array(allVideos.sorted { $0.modified > $1.modified }.prefix(15))
            cacheSavedAt = cached.savedAt
            loaded = true
        }
        if albums.isEmpty,
           let cached = AppCache.load([PlexItem].self, key: "homeAlbums") {
            albums = cached.value
        }
        if ytNew.isEmpty,
           let cached = AppCache.load([YTResult].self, key: "homeYTNew") {
            ytNew = cached.value
        }
        // Salud/firma en paralelo: no retrasa el resto de Inicio.
        Task {
            let report = await HealthAPI.fetch(plex: plex)
            signingExpiresAt = report.signingExpiresAt
        }
        if plex.connected, let sec = await plex.sections().first {
            let fresh = Array(await plex.get(
                "/library/sections/\(sec.id)/recentlyAdded?type=9").prefix(12))
            if !fresh.isEmpty {
                albums = fresh
                AppCache.save(fresh, key: "homeAlbums")
            }
        } else if !plex.connected {
            albums = []
        }
        newVideos = await WebDAV.checkNews()
        if let u = URL(string: CleanupAPI.base + "/api/channels"),
           let (data, _) = try? await URLSession.shared.data(from: u),
           let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            ytNew = arr.flatMap { c -> [YTResult] in
                ((c["new"] as? [[String: Any]]) ?? []).compactMap { r in
                    guard let id = r["id"] as? String else { return nil }
                    return YTResult(id: id, title: r["title"] as? String ?? "?",
                                    channel: r["channel"] as? String ?? "",
                                    duration: r["duration"] as? Int ?? 0,
                                    thumbnail: r["thumbnail"] as? String ?? "",
                                    channelId: r["channel_id"] as? String ?? "")
                }
            }
            AppCache.save(ytNew, key: "homeYTNew")
        }
        podNew = await Podcasts.newEpisodes()
        var videos = await WebDAV.serviceVideos()
        if videos.isEmpty { videos = await WebDAV.allVideos() }
        if videos.isEmpty {
            // Sin respuesta: se queda la caché y se avisa de su fecha.
            if let cacheSavedAt {
                cacheNote = AppCache.staleNote(savedAt: cacheSavedAt)
                ClientLog.report(tab: "Inicio", category: "red",
                                 message: "Sin vídeos del servicio; mostrando caché de Inicio")
            }
        } else {
            cacheNote = ""
            // Por WebDAV directo no viene canal: se saca de la ruta …/Youtube/<canal>/…
            allVideos = videos.map { e in
                guard e.channel.isEmpty else { return e }
                var copy = e
                let parts = (e.id.removingPercentEncoding ?? e.id)
                    .split(separator: "/").map(String.init)
                if let i = parts.firstIndex(of: "Youtube"), i + 1 < parts.count {
                    copy.channel = parts[i + 1]
                } else {
                    copy.channel = "Vídeos"
                }
                return copy
            }
            latestVideos = Array(allVideos.sorted { $0.modified > $1.modified }.prefix(15))
            AppCache.save(allVideos, key: "homeVideos")
        }
        loaded = true
    }
}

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
    @State var signingAutoRenew: Bool?
    @State var usage = UsageStats()
    @AppStorage("homeOrderByUsage") var homeOrderByUsage = true
    @State var loaded = false
    @FocusState var focusedCard: String?
    @State var lastFocusedCard = ""
    @State var didAutoFocusContinue = false
    @State var cacheNote = ""

    var channelRows: [(channel: String, videos: [DavEntry])] {
        let grouped = Dictionary(grouping: allVideos, by: { $0.channel })
        return grouped
            .map { (channel: $0.key,
                    videos: Array($0.value.sorted { $0.modified > $1.modified }.prefix(12))) }
            .sorted {
                if homeOrderByUsage {
                    let a = usage.channelCounts[$0.channel] ?? 0
                    let b = usage.channelCounts[$1.channel] ?? 0
                    if a != b { return a > b }
                }
                return ($0.videos.first?.modified ?? "") > ($1.videos.first?.modified ?? "")
            }
            .prefix(12)
            .map { $0 }
    }
    // Dentro de cada fila también aprende: lo más usado primero y lo
    // que no se toca baja, salvo con el orden fijo de Ajustes.
    func learned<T>(_ items: [T], name: (T) -> String) -> [T] {
        guard homeOrderByUsage else { return items }
        return items.enumerated().sorted {
            let a = usage.channelCounts[name($0.element)] ?? 0
            let b = usage.channelCounts[name($1.element)] ?? 0
            return a == b ? $0.offset < $1.offset : a > b
        }.map { $0.element }
    }
    var learnedFavorites: [Station] { learned(favorites) { $0.name } }
    var learnedHistory: [HistoryItem] { learned(history) { $0.title } }
    var learnedYTNew: [YTResult] { learned(ytNew) { $0.channel } }
    var learnedPodNew: [(PodcastSub, PodcastEpisode)] {
        learned(podNew) { $0.0.name }
    }
    var isEmpty: Bool {
        continueItems.isEmpty && history.isEmpty && favorites.isEmpty
            && albums.isEmpty && latestVideos.isEmpty && newVideos.isEmpty
            && ytNew.isEmpty && podNew.isEmpty
    }

    var homeSectionScores: [String: Int] {
        let tabs = usage.tabCounts
        return [
            "continue": tabs["Vídeos"] ?? 0,
            "newVideos": tabs["Vídeos"] ?? 0,
            "ytNew": tabs["YouTube"] ?? 0,
            "podNew": tabs["Podcasts"] ?? 0,
            "latest": tabs["Vídeos"] ?? 0,
            "channels": usage.channels.first?.count ?? 0,
            "favorites": tabs["Radio"] ?? 0,
            "albums": tabs["Música"] ?? 0,
            "history": max(tabs["Música"] ?? 0, tabs["Radio"] ?? 0),
        ]
    }
    var orderedHomeSections: [String] {
        var fixed: [String] = []
        if !continueItems.isEmpty { fixed.append("continue") }
        if !newVideos.isEmpty { fixed.append("newVideos") }
        if !ytNew.isEmpty { fixed.append("ytNew") }
        if !podNew.isEmpty { fixed.append("podNew") }
        if !latestVideos.isEmpty { fixed.append("latest") }
        if !channelRows.isEmpty { fixed.append("channels") }
        if !favorites.isEmpty { fixed.append("favorites") }
        if !albums.isEmpty { fixed.append("albums") }
        if !history.isEmpty { fixed.append("history") }
        return PureLogic.orderedHomeSections(
            fixed, scores: homeSectionScores, byUsage: homeOrderByUsage)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 40) {
                    if let warning = HealthAPI.signingWarning(expiresAt: signingExpiresAt, autoRenew: signingAutoRenew) {
                        Text(warning)
                            .font(.headline)
                            .padding(20)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.orange.opacity(0.25))
                            .cornerRadius(12)
                    }
                    if !ytStatus.isEmpty {
                        Text(PureLogic.plainMessage(ytStatus)).font(.headline).foregroundStyle(.secondary)
                    }
                    if !cacheNote.isEmpty {
                        Text(PureLogic.plainMessage(cacheNote)).font(.headline).foregroundStyle(.secondary)
                    }
                    quickRow
                    ForEach(orderedHomeSections, id: \.self) { section in
                        homeSection(section)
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
            .task {
                await load()
                // Seguir viendo sin fricción: al abrir, el último vídeo
                // a medias queda enfocado y OK lo continúa.
                if !didAutoFocusContinue, !continueItems.isEmpty,
                   quickVideo != nil {
                    didAutoFocusContinue = true
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    focusedCard = "quick-video"
                }
            }
            .onChange(of: playing) { _, new in
                // Al volver del vídeo, el foco vuelve a la tarjeta de
                // la que saliste, no al principio de Inicio.
                if new == nil, !lastFocusedCard.isEmpty {
                    focusedCard = lastFocusedCard
                }
            }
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

    // Lo de siempre a un toque, arriba del todo: última radio (o la
    // favorita) y último vídeo (continuar o el más reciente).
    var quickRadio: Station? {
        if let h = history.first(where: { $0.kind == "radio" }) {
            return Station(name: h.title, url: h.url)
        }
        return favorites.first
    }
    var quickVideo: DavEntry? {
        if let item = continueItems.first { return entry(for: item) }
        return latestVideos.first
    }
    @ViewBuilder var quickRow: some View {
        if quickRadio != nil || quickVideo != nil {
            VStack(alignment: .leading, spacing: 14) {
                Text("Lo de siempre").font(.title2.bold())
                HStack(spacing: 32) {
                    if let s = quickRadio {
                        Button { player.playRadio(s) } label: {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("📻").font(.system(size: 54))
                                Text(s.name).font(.title3.bold()).lineLimit(2)
                                Text("▶ Poner la radio").font(.headline)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(width: 340, height: 190, alignment: .topLeading)
                        }
                        .buttonStyle(.card)
                        .focused($focusedCard, equals: "quick-radio")
                    }
                    if let e = quickVideo {
                        Button {
                            lastFocusedCard = "quick-video"
                            let same = allVideos.filter { $0.channel == e.channel }
                            siblings = same.contains(e) ? same : [e]
                            playing = e
                        } label: {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("▶").font(.system(size: 54))
                                Text(PureLogic.cleanVideoTitle(name: e.name, channel: e.channel)).font(.title3.bold()).lineLimit(2)
                                Text(continueItems.isEmpty
                                     ? "Último vídeo" : "Seguir viendo")
                                    .font(.headline).foregroundStyle(.secondary)
                            }
                            .frame(width: 520, height: 190, alignment: .topLeading)
                        }
                        .buttonStyle(.card)
                        .focused($focusedCard, equals: "quick-video")
                    }
                }
            }
            .focusSection()
        }
    }

    @ViewBuilder func homeSection(_ section: String) -> some View {
        switch section {
        case "continue":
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
        case "newVideos":
                    if !newVideos.isEmpty {
                        row("🆕 Novedades (\(newVideos.count) vídeos nuevos)") {
                            ForEach(newVideos.prefix(15)) { e in
                                videoCard(e, progress: e.progressFraction,
                                          subtitle: e.channel, badge: "Nuevo")
                            }
                        }
                    }
        case "ytNew":
                    if !ytNew.isEmpty {
                        row("🆕 Nuevos de tus canales de YouTube (\(ytNew.count))") {
                            ForEach(learnedYTNew.prefix(15)) { r in
                                Button { Task { await playYT(r) } } label: {
                                    cardLabel(imageURL: URL(string: r.thumbnail),
                                              title: PureLogic.cleanVideoTitle(name: r.title, channel: r.channel), subtitle: r.channel,
                                              badge: "Nuevo", icon: "play.tv")
                                }
                                .buttonStyle(.card)
                            }
                        }
                    }
        case "podNew":
                    if !podNew.isEmpty {
                        row("🆕 Episodios nuevos de podcasts (\(podNew.count))") {
                            ForEach(Array(learnedPodNew.enumerated()), id: \.offset) { _, pair in
                                Button { playPodcast(pair.1, sub: pair.0) } label: {
                                    cardLabel(imageURL: URL(string: pair.0.artwork),
                                              title: pair.1.title, subtitle: pair.0.name,
                                              badge: "Nuevo", icon: "mic", square: true)
                                }
                                .buttonStyle(.card)
                            }
                        }
                    }
        case "latest":
                    if !latestVideos.isEmpty {
                        row("Añadidos recientemente") {
                            ForEach(latestVideos) { e in
                                videoCard(e, progress: e.progressFraction,
                                          subtitle: e.channel)
                            }
                        }
                    }
        case "channels":
                    ForEach(channelRows, id: \.channel) { channelRow in
                        row(channelRow.channel) {
                            ForEach(channelRow.videos) { e in
                                videoCard(e, progress: e.progressFraction, subtitle: nil)
                            }
                        }
                    }
        case "favorites":
                    if !favorites.isEmpty {
                        row("Radios favoritas") {
                            ForEach(learnedFavorites) { s in
                                Button { player.playRadio(s) } label: {
                                    VStack(alignment: .leading, spacing: 10) {
                                        Text("📻").font(.system(size: 54))
                                        Text("★ \(s.name)").font(.title3.bold())
                                            .lineLimit(2)
                                    }
                                    .frame(width: 280, height: 170, alignment: .topLeading)
                                }
                                .buttonStyle(.card)
                            }
                        }
                    }
        case "albums":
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
        case "history":
                    if !history.isEmpty {
                        row("Reciente") {
                            ForEach(learnedHistory.prefix(12)) { h in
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
                                        Text(h.title).font(.title3.bold()).lineLimit(2)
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
        default:
            EmptyView()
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
            lastFocusedCard = e.id
            UsageReporter.record(tab: "Vídeos", channel: e.channel)
            let sameChannel = allVideos.filter { $0.channel == e.channel }
            siblings = sameChannel.contains(e) ? sameChannel : [e]
            playing = e
        } label: {
            cardLabel(imageURL: e.thumbnailURL,
                      title: PureLogic.cleanVideoTitle(name: e.name, channel: e.channel),
                      subtitle: subtitle, badge: badge, icon: "play.rectangle",
                      progress: progress, watched: e.isWatched)
        }
        .buttonStyle(.card)
        .focused($focusedCard, equals: e.id)
        // Mantener pulsado OK: acciones rápidas sin abrir el vídeo.
        .contextMenu {
            Button(e.isWatched ? "Marcar no visto" : "✓ Marcar visto") {
                let was = UserDefaults.standard.bool(forKey: "watched:" + e.id)
                UserDefaults.standard.set(!e.isWatched, forKey: "watched:" + e.id)
                UndoCenter.shared.show(
                    PureLogic.undoMessage("marca de visto: " + PureLogic.cleanVideoTitle(name: e.name, channel: e.channel))) {
                    UserDefaults.standard.set(was, forKey: "watched:" + e.id)
                }
            }
            if continueItems.contains(where: { $0.id == e.id }) {
                Button("Quitar de Continuar viendo") {
                    let saved = continueItems.first { $0.id == e.id }
                    SharedStore.removeContinue(id: e.id)
                    continueItems = SharedStore.continueItems()
                    if let saved {
                        UndoCenter.shared.show(PureLogic.undoMessage(PureLogic.cleanVideoTitle(name: e.name, channel: e.channel))) {
                            SharedStore.recordContinue(saved)
                            continueItems = SharedStore.continueItems()
                        }
                    }
                }
            }
        }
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
                            Text(badge).font(.callout.bold()).foregroundStyle(.white)
                                .padding(.horizontal, 10).padding(.vertical, 4)
                                .background(Color.accentColor).cornerRadius(6)
                        }
                        Spacer()
                        if watched {
                            Text("✓ Visto").font(.callout.bold()).foregroundStyle(.white)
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
            Text(title).font(.title3.bold()).lineLimit(2)
                .frame(width: width, alignment: .leading)
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle).font(.headline).foregroundStyle(.secondary).lineLimit(1)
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
        UsageReporter.record(tab: "Podcasts", channel: sub.name)
        guard let u = URL(string: ep.audio) else { return }
        let heard = UserDefaults.standard.bool(forKey: "podheard:" + ep.id)
        let pos = heard ? 0 : UserDefaults.standard.double(forKey: "podpos:" + ep.id)
        player.playQueue([QueueItem(title: ep.title, subtitle: sub.name, url: u,
                                     podcastKey: ep.id, startAt: pos,
                                     artworkURL: URL(string: sub.artwork))])
    }

    // Vía única de reproducción (VideoPlayback), como en YouTube.
    func playYT(_ r: YTResult) async {
        UsageReporter.record(tab: "YouTube", channel: r.channel)
        let outcome = await VideoPlayback.waitReady(
            id: r.id, base: CleanupAPI.base, tab: "Inicio") { ytStatus = $0 }
        switch outcome {
        case .ready(let url):
            ytPlaying = r; ytPlayingURL = url; ytStatus = ""
        case .failed(let message):
            ytStatus = message
        }
    }

    func load() async {
        if let freshUsage = await UsageReporter.fetch() { usage = freshUsage }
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
            signingAutoRenew = report.signingAutoRenew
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

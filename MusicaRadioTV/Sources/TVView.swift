import SwiftUI
import AVFoundation
import AVKit
import UIKit

// MARK: - TV TDT

enum IPTV {
    static var listURL: String {
        let v = UserDefaults.standard.string(forKey: "iptvListURL") ?? ""
        return v.isEmpty ? "https://www.tdtchannels.com/lists/tv.m3u8" : v
    }
    static func attr(_ line: String, _ key: String) -> String {
        PureLogic.m3uAttr(line, key)
    }
    static func parse(_ text: String) -> [TVChannel] {
        PureLogic.parseM3U(text)
    }
    static func fetch(_ url: String) async -> [TVChannel] {
        guard let u = URL(string: url) else { return [] }
        var req = URLRequest(url: u)
        req.setValue("MusicaRadioTV/1.0", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let text = String(data: data, encoding: .utf8) else { return [] }
        return parse(text)
    }
    static func load() async -> [TVChannel] {
        let main = await fetch(listURL)
        // Telemadrid no viene en la lista de TDTChannels: se añade desde
        // la lista pública de iptv-org. Si esa lista falla, la principal
        // sigue saliendo igual.
        let extra = await fetch("https://iptv-org.github.io/iptv/countries/es.m3u")
        let autonomicas = ["telemadrid", "onda madrid", "etb", "tv3", "el 33",
                           "esport3", "sx3", "tvg", "canal sur", "television canaria",
                           "la 1 canarias", "la 1 catalunya", "la 2 catalunya",
                           "24 horas", "3cat"]
        let tematicas = ["pluto", "antena 3 internacional", "atrescine", "atreseries",
                         "tve internacional", "tve star", "dmax", "teledeporte",
                         "real madrid", "betis", "france 24", "el pais",
                         "el confidencial", "fifa", "red bull", "sol musica",
                         "historia", "anime", "bob esponja", "mr bean", "south park",
                         "detective conan", "one piece", "cine", "comedia", "crimen",
                         "todo novelas", "love the planet", "naturetime", "waterbear",
                         "mtv", "sensacine", "az corazon", "canal parlamento", "congreso"]
        let conAutonomicas = PureLogic.mergeExtraChannels(main, extra: extra, wanted: autonomicas)
        let conTematicas = PureLogic.mergeExtraChannels(conAutonomicas, extra: extra,
                                                        wanted: tematicas, group: "Temáticas")
        // CNN en Español no está en la lista de España: va en la de EE. UU.
        let extraUS = await fetch("https://iptv-org.github.io/iptv/countries/us.m3u")
        let conCNN = PureLogic.mergeExtraChannels(conTematicas, extra: extraUS,
                                                  wanted: ["cnn en espanol", "cnn originals"],
                                                  group: "Temáticas")
        let uk = ["bbc one", "bbc two", "bbc three", "bbc four", "bbc news",
                  "itv", "channel 4", "u dave", "u eden", "gb news", "talktv",
                  "cnbc", "nbc news", "talksport", "discovery", "animal planet",
                  "dmax", "autentic", "adventure earth", "naturetime", "pbs america",
                  "top gear", "mythbusters", "great movies", "moviesphere",
                  "pluto tv movies", "pluto tv sherlock", "pluto tv sci",
                  "pluto tv sitcoms", "pluto tv classic", "comedy central",
                  "the graham norton", "mr bean", "eurosport", "mutv", "rugbypass",
                  "dazn combat", "fifa", "now 70s", "now 80s", "now rock",
                  "mtv", "qwest", "cartoon network", "nickelodeon", "boomerang",
                  "tlc", "hell s kitchen", "anthony bourdain", "tastemade",
                  "horse country", "red bull"]
        let extraUK = await fetch("https://iptv-org.github.io/iptv/countries/uk.m3u")
        let conUK = PureLogic.mergeExtraChannels(conCNN, extra: extraUK, wanted: uk, group: "UK")
        // CNN Internacional de la lista principal se corta: señales
        // alternativas de la categoría noticias de iptv-org.
        let noticias = await fetch("https://iptv-org.github.io/iptv/categories/news.m3u")
        let conCNNAlt = PureLogic.mergeExtraChannels(conUK, extra: noticias,
                                                     wanted: ["cnn international"],
                                                     group: "Temáticas")
        // Música TV: solo canales comprobados respondiendo el 29-12-2026.
        let musica = ["sol musica", "mtv biggest pop", "mtv classic",
                      "mtv flow latino", "mtv live", "mtv spankin",
                      "trace urban", "trace brazuca hd", "clubbing tv",
                      "deluxe music", "deluxe dance", "deluxe rap",
                      "now 70s", "now 80s", "now rock", "that s 70s",
                      "that s 80s", "70 80 tv", "dancehits80",
                      "dancetv house", "dancetv techno", "dancetv deep",
                      "best of dance", "bandamax", "claro musica",
                      "pluto tv gasolina", "qwest", "bridge rock",
                      "360tunebox", "afrobeat", "molahits", "pop world",
                      "spektra", "activa tv"]
        let extraMusica = await fetch("https://iptv-org.github.io/iptv/categories/music.m3u")
        let conMusica = PureLogic.mergeExtraChannels(conCNNAlt, extra: extraMusica,
                                                     wanted: musica, group: "Música TV")
        // Canales comprobados muertos el 29-12-2026 (404/401/400 en
        // todas sus señales): fuera de la lista.
        let muertos: Set<String> = ["7tv granada", "7tv malaga", "telemotril",
                                    "este canal tv", "imas tv", "teletoledo",
                                    "tv rioja", "popular tv melilla", "hamaika tv",
                                    "durangaldeko tv",
                                    "junta general del principado de asturias",
                                    "consejo de gobierno de la region de murcia",
                                    "int table soccer federation",
                                    "venus media paraguay", "retro plus tv chile",
                                    "betis tv 1080p", "pluto tv comedias romanticas"]
        return conMusica.filter {
            !muertos.contains(PureLogic.searchWords($0.name).joined(separator: " "))
        }
    }
    static func favorites() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: "iptvFavorites") ?? [])
    }
    static func saveFavorites(_ favs: Set<String>) {
        UserDefaults.standard.set(Array(favs), forKey: "iptvFavorites")
    }
    static func favoriteOrder() -> [String] {
        UserDefaults.standard.stringArray(forKey: "iptvFavoriteOrder") ?? []
    }
    static func saveFavoriteOrder(_ order: [String]) {
        UserDefaults.standard.set(order, forKey: "iptvFavoriteOrder")
    }
}

struct TVPlayerView: View {
    let channels: [TVChannel]
    @State var index: Int
    @State var streamIndex = 0
    @State var avPlayer: AVPlayer?
    @State var notice = ""
    @State var overlayVisible = true
    @State var hideTask: Task<Void, Never>?
    @State var watchdogTask: Task<Void, Never>?
    @State var userPaused = false
    @State var failures = 0          // fallos desde abrirlo o desde un minuto bien
    @State var streamFailures = 0    // los de la señal actual
    @State var retryAt: Date?
    @State var gaveUp = false
    // Seguimiento de la señal actual: se mide si la imagen avanza.
    @State var lastAdvance = Date()
    @State var lastLoad = Date()
    @State var lastTime: Double = -1
    @State var lastBuffered: Double = -1
    @State var hasPlayed = false
    @State var forced = false
    @State var steady = 0            // comprobaciones seguidas avanzando
    @Environment(\.dismiss) var dismiss
    @EnvironmentObject var musicPlayer: Player
    var channel: TVChannel? { channels[safe: index] }
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let avPlayer {
                CleanPlayerView(player: avPlayer).ignoresSafeArea()
                    .focusable(true)
                    .onMoveCommand { direction in
                        showOverlay()
                        switch direction {
                        case .left: change(-1)
                        case .right: change(1)
                        default: break
                        }
                    }
                    .onPlayPauseCommand {
                        showOverlay()
                        if gaveUp {
                            notice = ""; start()
                        } else if avPlayer.timeControlStatus != .paused {
                            userPaused = true; avPlayer.pause()
                        } else {
                            userPaused = false
                            lastAdvance = Date(); lastLoad = Date()
                            avPlayer.playImmediately(atRate: 1)
                        }
                    }
            }
            VStack {
                HStack {
                    if let ch = channel {
                        VStack(alignment: .leading) {
                            Text(ch.name).font(.title2).foregroundStyle(.white)
                            Text("◀ ▶ cambiar de canal · \(index + 1) de \(channels.count)")
                                .foregroundStyle(.white.opacity(0.8))
                            if !notice.isEmpty {
                                Text(notice).foregroundStyle(.yellow)
                            }
                        }
                        .padding(14).background(Color.black.opacity(0.6)).cornerRadius(10)
                    }
                    Spacer()
                }
                Spacer()
                if let ch = channel, ch.streams.count > 1 {
                    HStack {
                        Spacer()
                        Button("⏹ Cerrar") { avPlayer?.pause(); dismiss() }
                        Button("Otra señal (\(streamIndex + 1)/\(ch.streams.count))") {
                            streamIndex = (streamIndex + 1) % ch.streams.count
                            notice = ""
                            start()
                        }
                    }
                }
            }.padding(40)
            .opacity(overlayVisible ? 1 : 0)
            .allowsHitTesting(overlayVisible)
        }
        .onAppear { musicPlayer.pauseForVideo(); start(); showOverlay(); startWatchdog() }
        .onDisappear {
            hideTask?.cancel(); watchdogTask?.cancel()
            avPlayer?.pause(); musicPlayer.resumeAfterVideo()
        }
        .onExitCommand { dismiss() }
        .onReceive(NotificationCenter.default.publisher(for: .sleepTimerFired)) { _ in
            avPlayer?.pause(); dismiss()
        }
        .onReceive(NotificationCenter.default.publisher(for: .stopAllVideos)) { _ in
            avPlayer?.pause(); dismiss()
        }
    }
    func showOverlay() {
        overlayVisible = true
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if !Task.isCancelled { overlayVisible = false }
        }
    }
    func change(_ delta: Int) {
        showOverlay()
        guard !channels.isEmpty else { return }
        index = (index + delta + channels.count) % channels.count
        streamIndex = 0
        notice = ""
        start()
    }
    // Vigila que la imagen avance de verdad. Mientras siga llegando señal no
    // se reinicia: empezar de cero dejaba el canal en el primer fotograma.
    func startWatchdog() {
        watchdogTask?.cancel()
        watchdogTask = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled, let p = avPlayer,
                      !userPaused, !gaveUp else { continue }
                if let at = retryAt {
                    if Date() >= at { start(keepCount: true) }
                    continue
                }
                checkSignal(p)
            }
        }
    }
    func checkSignal(_ p: AVPlayer) {
        let now = Date()
        let time = p.currentTime().seconds
        let buffered = (p.currentItem?.loadedTimeRanges ?? [])
            .map { $0.timeRangeValue.end.seconds }.filter { $0.isFinite }.max() ?? -1
        if time.isFinite {
            // Un salto grande es colocarse en el directo, no reproducir.
            let step = lastTime < 0 ? 0 : time - lastTime
            if step > 0.2, step < 6 {
                lastAdvance = now; lastLoad = now
                steady += 1
                if steady >= 3 {
                    hasPlayed = true; forced = false
                    notice = ""
                }
                // Un minuto seguido bien (30 comprobaciones): borrón y cuenta nueva.
                if steady >= 30 { failures = 0; streamFailures = 0 }
            } else { steady = 0 }
            lastTime = time
        }
        if abs(buffered - lastBuffered) > 0.1 { lastBuffered = buffered; lastLoad = now }
        let ahead = time.isFinite && buffered >= 0 ? max(0, buffered - time) : 0
        switch PureLogic.liveRecovery(
            stuck: now.timeIntervalSince(lastAdvance),
            noData: now.timeIntervalSince(lastLoad), ahead: ahead,
            failed: p.currentItem?.status == .failed, forced: forced) {
        case .wait: break
        case .force:
            forced = true
            p.playImmediately(atRate: 1)
        case .reconnect:
            let reason = reportStuck(p, ahead: ahead)
            recover(reason: reason, player: p)
        }
    }
    func recover(reason: String, player: AVPlayer) {
        failures += 1
        streamFailures += 1
        let count = channel?.streams.count ?? 0
        showOverlay()
        switch PureLogic.liveRetry(failures: failures, onStream: streamFailures,
                                   hasPlayed: hasPlayed, streams: count) {
        case .nextStream:
            streamIndex = (streamIndex + 1) % count
            streamFailures = 0; hasPlayed = false
            notice = "Probando otra señal… (" + reason + ")"
            start(keepCount: true)
        case .retry(let wait):
            notice = (hasPlayed ? "Se cortó, reconectando" : "No responde, reintentando")
                + (wait > 0 ? " en \(Int(wait)) s" : "") + "… (" + reason + ")"
            if wait > 0 { retryAt = Date().addingTimeInterval(wait) }
            else { start(keepCount: true) }
        case .giveUp:
            gaveUp = true
            player.pause()
            notice = "Este canal no responde. ⏯ para reintentar (" + reason + ")"
            hideTask?.cancel()      // fijo en pantalla: ya no se intenta más
        }
    }
    // Deja en el registro del panel por qué no avanza, no solo que falló.
    func reportStuck(_ p: AVPlayer, ahead: Double) -> String {
        let state: String
        switch p.timeControlStatus {
        case .paused: state = "pausado"
        case .playing: state = "en marcha sin avanzar"
        default: state = "esperando: " + (p.reasonForWaitingToPlay?.rawValue ?? "?")
        }
        let code = p.currentItem?.errorLog()?.events.last?.errorStatusCode
        let error = (p.currentItem?.error ?? p.error)?.localizedDescription ?? ""
        let reason = "\(state), \(Int(ahead)) s cargados"
            + (code.map { ", código \($0)" } ?? "")
        ClientLog.report(tab: "TV", category: "reproduccion",
                         message: "Canal TDT parado: \(channel?.name ?? "?")"
                            + " (señal \(streamIndex + 1), \(reason)) " + error)
        return reason
    }
    func start(keepCount: Bool = false) {
        guard let ch = channel, let s = ch.streams[safe: streamIndex],
              let u = URL(string: s) else { return }
        UsageReporter.record(tab: "TV", channel: ch.name)
        UserDefaults.standard.set(ch.id, forKey: "lastTVChannel")
        userPaused = false
        lastAdvance = Date(); lastLoad = Date()
        lastTime = -1; lastBuffered = -1; forced = false; steady = 0
        retryAt = nil; gaveUp = false
        if !keepCount { hasPlayed = false; failures = 0; streamFailures = 0 }
        // Sin esto el canal anterior sigue descargando hasta que se libera.
        avPlayer?.pause()
        avPlayer?.replaceCurrentItem(with: nil)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        let p = AVPlayer(url: u)
        avPlayer = p
        // Como en Vídeos y YouTube: arrancar con lo que haya cargado.
        p.playImmediately(atRate: 1)
    }
}

struct TVView: View {
    @AppStorage("focusMode") var focusMode = false
    @State var channels: [TVChannel] = []
    @State var favorites: Set<String> = IPTV.favorites()
    @State var favoriteOrder = IPTV.favoriteOrder()
    @State var epg: [String: [String: String]] = [:]
    @State var loading = false
    @State var status = ""
    @State var query = ""
    @State var playingIndex: Int?
    @State var moving: TVChannel?      // favorito que espera sitio nuevo
    @State var playingList: [TVChannel] = []   // lo que recorren ◀ ▶
    var base: String {
        PureLogic.serviceBase(raw: UserDefaults.standard.string(forKey: "ytdlBase"),
                              fallback: PureLogic.defaultServiceBase)
    }
    var visible: [TVChannel] {
        PureLogic.filterChannels(channels, query: focusMode ? "" : query)
    }
    var filtering: Bool { !focusMode && !PureLogic.searchWords(query).isEmpty }
    func groups(_ visible: [TVChannel]) -> [(String, [TVChannel])] {
        var order: [String] = []
        var map: [String: [TVChannel]] = [:]
        for ch in visible {
            let g = ch.group.isEmpty ? "Otros" : ch.group
            if map[g] == nil { order.append(g) }
            map[g, default: []].append(ch)
        }
        return order.map { ($0, map[$0] ?? []) }
    }
    var body: some View {
        NavigationStack {
            // El buscador va fuera de la lista: dentro, al filtrar desde el
            // teclado los resultados podían no llegar a dibujarse.
            VStack(alignment: .leading, spacing: 16) {
                if loading { WaitingView(label: "Cargando canales TDT…") }
                if !status.isEmpty { Text(status).foregroundStyle(.secondary) }
                if !focusMode { searchBar }
                channelList
            }
            .padding(.horizontal, 80)
            .tabHeader("TV TDT") { Task { await load() } }
            .task { await load() }
            .fullScreenCover(isPresented: Binding(
                get: { playingIndex != nil },
                set: { if !$0 { playingIndex = nil } })) {
                if let i = playingIndex {
                    TVPlayerView(channels: playingList, index: i)
                }
            }
        }
    }
    var searchBar: some View {
        let shown = visible
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 24) {
                TextField("Buscar canal", text: $query).frame(maxWidth: 700)
                if !query.isEmpty { Button("Borrar búsqueda") { query = "" } }
            }
            if filtering && !channels.isEmpty {
                Text(shown.isEmpty ? "Sin canales para «\(query)»"
                     : (shown.count == 1 ? "1 canal" : "\(shown.count) canales") + " para «\(query)»")
                    .font(.headline)
            }
        }
        .focusSection()
    }
    var channelList: some View {
        let shown = visible
        let favs = PureLogic.orderedFavorites(shown, favorites: favorites,
                                              order: favoriteOrder)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if !favs.isEmpty {
                    if let moving {
                        HStack(spacing: 24) {
                            Text("¿Dónde pongo «\(moving.name)»? Pulsa OK en el sitio que quieras.")
                                .font(.headline)
                            Button("Cancelar") { self.moving = nil }
                        }
                        .padding(.top, 16)
                    } else {
                        sectionTitle(favs.count > 1 && !filtering
                            ? "★ Favoritos · mantén pulsado OK para ordenarlos" : "★ Favoritos")
                    }
                    ForEach(favs) { ch in
                        channelRow(ch, in: favs, sortable: favs.count > 1 && !filtering)
                    }
                }
                // Colocando un favorito solo se ven los sitios posibles.
                if moving == nil {
                    ForEach(groups(shown), id: \.0) { group, list in
                        sectionTitle(group)
                        ForEach(list) { ch in channelRow(ch, in: shown, sortable: false) }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 20)
        }
        .focusSection()
        // Cada búsqueda empieza con una lista nueva, arriba del todo.
        .id(query)
        .onChange(of: query) { _, _ in moving = nil }
        .modifier(ExitBackModifier(active: moving != nil) { moving = nil })
    }
    func sectionTitle(_ t: String) -> some View {
        Text(t).font(.headline).foregroundStyle(.secondary).padding(.top, 16)
    }
    func move(_ ch: TVChannel, in favs: [TVChannel], to target: Int) {
        let ids = PureLogic.moved(favs.map { $0.id }, id: ch.id, to: target)
        // Los que hoy no salen en la lista conservan su sitio relativo al final.
        favoriteOrder = ids + favoriteOrder.filter { !ids.contains($0) }
        IPTV.saveFavoriteOrder(favoriteOrder)
    }
    @ViewBuilder func sortMenu(_ ch: TVChannel, in favs: [TVChannel]) -> some View {
        if let i = favs.firstIndex(of: ch) {
            Button("Mover…") { moving = ch }
            if i > 0 {
                Button("Subir") { move(ch, in: favs, to: i - 1) }
                Button("Poner el primero") { move(ch, in: favs, to: 0) }
            }
            if i < favs.count - 1 {
                Button("Bajar") { move(ch, in: favs, to: i + 1) }
                Button("Poner el último") { move(ch, in: favs, to: favs.count - 1) }
            }
        }
    }
    @ViewBuilder func channelRow(_ ch: TVChannel, in list: [TVChannel],
                                 sortable: Bool) -> some View {
        let now = epg[ch.tvgId]?["now"] ?? ""
        let next = epg[ch.tvgId]?["next"] ?? ""
        let last = UserDefaults.standard.string(forKey: "lastTVChannel") == ch.id
        HStack(spacing: 16) {
            if let u = URL(string: ch.logo), !ch.logo.isEmpty {
                CachedAsyncImage(url: u) { $0.resizable() } placeholder: { Color.gray }
                    .frame(width: 72, height: 72).cornerRadius(8)
            }
            Button {
                if let pending = moving {
                    if let target = list.firstIndex(of: ch) { move(pending, in: list, to: target) }
                    moving = nil
                } else {
                    playingList = list
                    playingIndex = list.firstIndex(of: ch)
                }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text((moving?.id == ch.id ? "↕ " : (last ? "▶ " : "")) + ch.name)
                        .font(.headline)
                    if !now.isEmpty {
                        Text("Ahora: \(now)").opacity(0.7).lineLimit(1)
                    }
                    if !next.isEmpty {
                        Text("Después: \(next)").opacity(0.7).lineLimit(1)
                    }
                }
            }
            .buttonStyle(FocusRowStyle())
            .contextMenu { if sortable, moving == nil { sortMenu(ch, in: list) } }
            Button(favorites.contains(ch.id) ? "★" : "☆") {
                if favorites.contains(ch.id) { favorites.remove(ch.id) }
                else { favorites.insert(ch.id) }
                IPTV.saveFavorites(favorites)
            }
            .disabled(moving != nil)
        }
    }
    func load() async {
        loading = true
        var cacheSavedAt: Double?
        if channels.isEmpty,
           let cached = AppCache.load([TVChannel].self, key: "tvChannels"),
           !cached.value.isEmpty {
            channels = cached.value
            cacheSavedAt = cached.savedAt
        }
        let fresh = await IPTV.load()
        if !fresh.isEmpty {
            channels = fresh
            AppCache.save(fresh, key: "tvChannels")
        }
        loading = false
        if fresh.isEmpty, let cacheSavedAt {
            status = AppCache.staleNote(savedAt: cacheSavedAt)
            ClientLog.report(tab: "TV", category: "red",
                             message: "No se pudo cargar la lista TDT; mostrando caché")
        } else {
            status = channels.isEmpty
                ? "No se pudo cargar la lista TDT. Revisa la URL en Ajustes."
                : "\(channels.count) canales · flechas ◀ ▶ cambian de canal al ver"
        }
        // EPG (ahora/después) vía el servicio de casa, que descomprime el XML.
        // La lista TDT es directa y además hay caché: si el panel cae, los
        // canales siguen y solo se pierde la guía, dicho en pantalla.
        var epgError = ""
        if let u = URL(string: base + "/api/epg") {
            var req = URLRequest(url: u); req.timeoutInterval = 8
            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if code == 200,
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: [String: String]] {
                    epg = obj
                } else {
                    epgError = "HTTP \(code)"
                }
            } catch {
                epgError = error.localizedDescription
            }
        }
        if !epgError.isEmpty, !channels.isEmpty {
            status += " · Panel del Mint no responde (\(epgError)): sin guía, canales TDT directos/caché"
        }
    }
}

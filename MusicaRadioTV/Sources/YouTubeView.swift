import SwiftUI
import AVFoundation
import AVKit
import UIKit

struct YTResult: Identifiable, Codable, Hashable {
    let id: String
    let title: String
    let channel: String
    let duration: Int
    let thumbnail: String
    var channelId: String = ""
}

// Vídeos de YouTube vistos en la app (para descargarlos luego desde Descargas).
enum YTWatched {
    static let key = "ytWatched"
    static func load() -> [YTResult] {
        guard let d = UserDefaults.standard.data(forKey: key),
              let v = try? JSONDecoder().decode([YTResult].self, from: d) else { return [] }
        return v
    }
    static func record(id: String, title: String, channel: String) {
        guard !id.isEmpty else { return }
        var items = load().filter { $0.id != id }
        items.insert(YTResult(id: id, title: title.isEmpty ? id : title, channel: channel,
                              duration: 0,
                              thumbnail: "https://i.ytimg.com/vi/\(id)/hqdefault.jpg"), at: 0)
        UserDefaults.standard.set(try? JSONEncoder().encode(Array(items.prefix(100))), forKey: key)
    }
}

struct YTChannel: Identifiable {
    let id: String
    let name: String
    var auto: Bool
    var newVideos: [YTResult]
}

struct YTPlayerView: View {
    let url: URL
    let videoId: String
    let base: String
    var title: String = ""
    var channel: String = ""
    @State var player: AVPlayer?
    @State var segments: [(Double, Double)] = []
    @State var observer: Any?
    @State var seconds: Double = 0
    @State var failed = ""
    @State var cues: [Cue] = []
    @State var subLang: String = UserDefaults.standard.string(forKey: "subtitleLang") ?? "es"
    @State var rate: Float = {
        let v = UserDefaults.standard.float(forKey: "videoRate")
        return v == 0 ? 1 : v
    }()
    @State var subFontSize: Double = {
        let v = UserDefaults.standard.double(forKey: "subtitleFontSize")
        return v == 0 ? 38 : v
    }()
    @State var subTask: Task<Void, Never>?
    @StateObject var ui = VideoChromeModel()
    @FocusState var ytPlayerFocused: Bool
    @EnvironmentObject var musicPlayer: Player
    @Environment(\.dismiss) var dismiss
    static let subLangs = [SubtitleOption(lang: "es", label: "Español"),
                           SubtitleOption(lang: "en", label: "Inglés")]
    var currentCue: String {
        guard subLang != "off" else { return "" }
        return cues.first(where: { seconds >= $0.start && seconds <= $0.end })?.text ?? ""
    }
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if !failed.isEmpty {
                VStack(spacing: 20) {
                    Text("⚠️").font(.largeTitle)
                    Text(failed).font(.title3).foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                    Button("Volver") { dismiss() }
                }.padding(50)
            } else if let player {
                CleanPlayerView(player: player, scrubModel: ui).ignoresSafeArea()
                    .focusable(!ui.panelOpen)
                    .focused($ytPlayerFocused)
                    .modifier(ConditionalMoveCommand(active: !ui.panelOpen) { direction in
                        switch direction {
                        case .left: if ui.scrubbing { ui.nudgeScrub(-10) } else { ui.step(-10) }
                        case .right: if ui.scrubbing { ui.nudgeScrub(10) } else { ui.step(10) }
                        case .down: if !ui.scrubbing { cycleSubtitles(1) }
                        case .up: if !ui.scrubbing { cycleSubtitles(-1) }
                        @unknown default: break
                        }
                    })
                    .onTapGesture {
                        if ui.scrubbing { ui.confirmScrub() }
                        else { ui.openPanel() }
                    }
                VideoChromeView(model: ui,
                                title: title.isEmpty ? "YouTube" : title,
                                subtitle: channel,
                                subChoices: Self.subLangs,
                                subSelected: subLang,
                                cueText: currentCue,
                                subFontSize: subFontSize,
                                actions: panelActions,
                                onPickSubtitle: { selectCC($0) })
                    .ignoresSafeArea()
            } else {
                WaitingView(label: "Preparando vídeo…")
                    .foregroundStyle(.white)
            }
        }
        .onPlayPauseCommand { ui.togglePause() }
        .defaultFocus($ytPlayerFocused, true)
        .task(id: player != nil) {
            // El foco se pide cuando el reproductor ya existe; pedirlo en
            // onAppear (aún preparando) se perdía y el mando dejaba de
            // responder al rato.
            if player != nil {
                try? await Task.sleep(nanoseconds: 200_000_000)
                if !ui.panelOpen { ytPlayerFocused = true }
            }
        }
        .onChange(of: ui.barVisible) { _, visible in
            if !visible && !ui.panelOpen { ytPlayerFocused = true }
        }
        .onChange(of: ui.panelOpen) { _, open in
            if !open {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { ytPlayerFocused = true }
            }
        }
        .onExitCommand {
            if ui.scrubbing { ui.cancelScrub() }
            else if ui.panelOpen { ui.closePanel(); ytPlayerFocused = true }
            else { player?.pause(); dismiss() }
        }
        .onChange(of: musicPlayer.sleepRemaining) { _, left in
            // Fundido de volumen del vídeo en los últimos 30 s.
            if let left, left <= 30 { player?.volume = Float(left) / 30 }
            else { player?.volume = 1 }
        }
        .overlay(alignment: .topTrailing) {
            if let left = musicPlayer.sleepRemaining {
                Text("💤 Se para en \(left / 60):\(String(format: "%02d", left % 60))")
                    .font(.headline).foregroundStyle(.white)
                    .padding(.horizontal, 22).padding(.vertical, 10)
                    .background(Color.black.opacity(0.55), in: Capsule())
                    .padding(36)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .stopAllVideos)) { _ in
            player?.pause(); dismiss()
        }
        .onAppear {
            UsageReporter.record(tab: "YouTube", channel: channel)
            musicPlayer.pauseForVideo(); start(); ytPlayerFocused = true
        }
        .onDisappear {
            ui.stopTimers(); subTask?.cancel()
            if let observer, let player { player.removeTimeObserver(observer) }
            player?.pause()
            musicPlayer.resumeAfterVideo()
        }
    }
    var panelActions: [VideoAction] {
        [
            VideoAction(id: "play", label: ui.paused ? "Seguir" : "Pausa",
                        icon: ui.paused ? "play.fill" : "pause.fill") { ui.togglePause() },
            VideoAction(id: "back", label: "−10 s", icon: "gobackward.10") { ui.step(-10) },
            VideoAction(id: "fwd", label: "+30 s", icon: "goforward.30") { ui.step(30) },
            VideoAction(id: "rate", label: "Velocidad " + rateLabel, icon: "speedometer") {
                cycleRate()
            },
            VideoAction(id: "font-", label: "Letra −", icon: "textformat.size.smaller") {
                setSubFont(subFontSize - 6)
            },
            VideoAction(id: "font+", label: "Letra +", icon: "textformat.size.larger") {
                setSubFont(subFontSize + 6)
            },
            VideoAction(id: "close", label: "Salir", icon: "xmark") {
                player?.pause(); dismiss()
            },
        ]
    }
    var rateLabel: String {
        rate == 1 ? "1×" : String(format: "%g×", rate).replacingOccurrences(of: ".", with: ",")
    }
    func cycleRate() {
        let rates: [Float] = [1, 1.25, 1.5, 2]
        rate = rates[((rates.firstIndex(of: rate) ?? 0) + 1) % rates.count]
        UserDefaults.standard.set(rate, forKey: "videoRate")
        player?.defaultRate = rate
        ui.setRate(rate)
        ui.flash("Velocidad " + rateLabel)
    }
    func setSubFont(_ size: Double) {
        subFontSize = min(64, max(22, size))
        UserDefaults.standard.set(subFontSize, forKey: "subtitleFontSize")
        ui.flash("Letra \(Int(subFontSize))")
    }
    // ▲ ▼: Desactivados / Español / Inglés.
    func cycleSubtitles(_ step: Int) {
        let next = PureLogic.cycleSubtitle(current: subLang,
                                           options: Self.subLangs.map { $0.lang }, step: step)
        subLang = next
        UserDefaults.standard.set(next, forKey: "subtitleLang")
        ui.showPicker()
        reloadCC()
    }
    func selectCC(_ lang: String) {
        subLang = lang
        UserDefaults.standard.set(lang, forKey: "subtitleLang")
        ui.flash("Subtítulos: " + PureLogic.subtitleLabel(lang))
        reloadCC()
    }
    // Cancela la descarga anterior: al pasar rápido ▲▼ solo cuenta la última.
    func reloadCC() {
        subTask?.cancel()
        subTask = Task { await loadCC() }
    }
    func loadCC() async {
        await loadSidecarCC()
        if let item = player?.currentItem {
            await EmbeddedSubtitles.apply(to: item, lang: subLang, useEmbedded: cues.isEmpty)
        }
    }
    func loadSidecarCC() async {
        if subLang == "off" { cues = []; return }
        let lang = subLang
        guard let u = URL(string: base + "/api/youtube/subtitles/" + videoId
                          + "?lang=" + lang) else { return }
        var req = URLRequest(url: u); req.timeoutInterval = 60
        let result = try? await URLSession.shared.data(for: req)
        if Task.isCancelled || lang != subLang { return }
        if let (data, resp) = result,
           (resp as? HTTPURLResponse)?.statusCode == 200,
           let text = String(data: data, encoding: .utf8) {
            cues = PureLogic.parseCues(text)
            if cues.isEmpty { ui.flash("Sin subtítulos en " + PureLogic.subtitleLabel(lang), seconds: 3) }
        } else {
            cues = []
            ui.flash("Este vídeo no tiene subtítulos en " + PureLogic.subtitleLabel(lang), seconds: 3)
        }
    }
    func start() {
        YTWatched.record(id: videoId, title: title, channel: channel)
        let p = AVPlayer(url: url)
        p.appliesMediaSelectionCriteriaAutomatically = false
        p.defaultRate = rate
        player = p
        ui.attach(p, title: title.isEmpty ? "YouTube" : title)
        ui.rate = rate
        p.playImmediately(atRate: rate)
        reloadCC()
        Task {
            if let u = URL(string: base + "/api/youtube/chapters/" + videoId),
               let (data, _) = try? await URLSession.shared.data(from: u),
               let obj = try? JSONSerialization.jsonObject(with: data)
                   as? [String: Any],
               let rows = obj["chapters"] as? [[String: Any]] {
                ui.chapters = PureLogic.normalizeChapters(rows.compactMap {
                    guard let start = ($0["start"] as? NSNumber)?.doubleValue
                    else { return nil }
                    return PureLogic.VideoChapter(
                        start: start, title: $0["title"] as? String ?? "")
                })
            }
        }
        Task {
            if let u = URL(string: base + "/api/sponsorblock/" + videoId),
               let (data, _) = try? await URLSession.shared.data(from: u),
               let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                segments = arr.compactMap { s in
                    guard let a = s["start"] as? Double, let b = s["end"] as? Double else { return nil }
                    return (a, b)
                }
            }
        }
        Task {
            for _ in 0..<30 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if p.currentItem?.status == .failed {
                    failed = "No se pudo reproducir este vídeo de YouTube. "
                        + (p.currentItem?.error?.localizedDescription ?? "")
                    ClientLog.report(tab: "YouTube", category: "reproduccion",
                                     message: "No se pudo reproducir vídeo de YouTube: "
                                         + (p.currentItem?.error?.localizedDescription ?? ""))
                    return
                }
                if p.currentItem?.status == .readyToPlay { return }
            }
        }
        observer = p.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { t in
            let now = t.seconds
            seconds = now
            MainActor.assumeIsolated {
                ui.tick(now)
                if ui.scrubbing { return }
                for (a, b) in segments where now >= a && now < b - 0.5 {
                    p.seek(to: CMTime(seconds: b, preferredTimescale: 600))
                    ui.flash("Patrocinio saltado")
                    break
                }
            }
        }
    }
}


struct YTCommentsView: View {
    let result: YTResult
    let base: String
    @State var comments: [(author: String, text: String, likes: Int, time: String)] = []
    @State var status = "Cargando comentarios…"
    var body: some View {
        List {
            Section {
                HStack(spacing: 16) {
                    CachedAsyncImage(url: URL(string: result.thumbnail)) { $0.resizable() }
                        placeholder: { Color.gray }
                        .frame(width: 240, height: 135).cornerRadius(12)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(PureLogic.cleanVideoTitle(name: result.title, channel: result.channel)).font(.title3.bold()).lineLimit(2)
                        Text(result.channel).foregroundStyle(.secondary)
                        Text(status).foregroundStyle(.secondary)
                    }
                }
            }
            Section("Comentarios") {
                ForEach(Array(comments.enumerated()), id: \.offset) { _, c in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 12) {
                            Text(c.author).font(.headline)
                            Text("♥ \(c.likes)").foregroundStyle(.secondary)
                            if !c.time.isEmpty {
                                Text(c.time).foregroundStyle(.secondary)
                            }
                        }
                        Text(c.text)
                    }
                    .listRowBackground(Color.primary.opacity(0.07))
                }
            }
        }
        .navigationTitle("Comentarios")
        .task { await load() }
    }
    func load() async {
        guard let u = URL(string: base + "/api/youtube/comments/" + result.id) else { return }
        var req = URLRequest(url: u); req.timeoutInterval = 120
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let rows = obj["comments"] as? [[String: Any]] else {
                status = "Sin comentarios ahora."
                return
            }
            comments = rows.compactMap { r in
                guard let text = r["text"] as? String, !text.isEmpty else { return nil }
                return (author: r["author"] as? String ?? "?",
                        text: text,
                        likes: r["likes"] as? Int ?? 0,
                        time: r["time"] as? String ?? "")
            }
            status = comments.isEmpty ? "Este vídeo no tiene comentarios."
                                       : "\(comments.count) comentarios"
        } catch {
            status = "El ordenador de casa no responde. Inténtalo otra vez."
        }
    }
}


// Shorts en vertical: pantalla completa centrada, bucle, flechas
// arriba/abajo para pasar, siguiente y anterior precargados en el servicio.
struct ShortsPlayerView: View {
    @State var items: [YTResult]
    @State var index: Int
    let base: String
    let onDownload: (YTResult) -> Void
    let onRemove: (YTResult) -> Void
    @Environment(\.dismiss) var dismiss
    @State var player: AVPlayer?
    @State var status = "Preparando…"
    @State var loadTask: Task<Void, Never>?
    @State var endObserver: Any?
    @FocusState var playerFocused: Bool
    @EnvironmentObject var musicPlayer: Player
    var current: YTResult? { items.indices.contains(index) ? items[index] : nil }
    var body: some View {
        GeometryReader { geo in
            let w = min(geo.size.width, geo.size.height * 9 / 16)
            let h = w * 16 / 9
            ZStack {
                Color.black.ignoresSafeArea()
                if let player {
                    CleanPlayerView(player: player)
                        .frame(width: w, height: h)
                        .clipped()
                        .focusable(true)
                        .focused($playerFocused)
                        .onMoveCommand { direction in
                            switch direction {
                            case .down: move(1)
                            case .up: move(-1)
                            default: break
                            }
                        }
                        .onPlayPauseCommand {
                            if player.timeControlStatus == .playing { player.pause() }
                            else { player.play() }
                        }
                }
                if player == nil {
                    WaitingView(label: status.isEmpty ? "Preparando vídeo…" : status)
                        .foregroundStyle(.white)
                }
                if let r = current {
                    VStack {
                        HStack {
                            Text("📱 Shorts  \(index + 1)/\(items.count)")
                                .font(.headline).foregroundStyle(.white)
                            Spacer()
                            Button("✕ Cerrar") { dismiss() }
                        }
                        Spacer()
                        HStack(alignment: .bottom) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(PureLogic.cleanVideoTitle(name: r.title, channel: r.channel)).font(.headline).foregroundStyle(.white)
                                    .lineLimit(3)
                                Text(r.channel).foregroundStyle(.white.opacity(0.8))
                                if player != nil && !status.isEmpty {
                                    Text(status).foregroundStyle(.white.opacity(0.8))
                                        .font(.callout)
                                }
                            }
                            .frame(maxWidth: 700, alignment: .leading)
                            Spacer()
                            VStack(spacing: 14) {
                                Button("⬆ Anterior") { move(-1) }
                                Button("⬇ Siguiente") { move(1) }
                                Button("⬇ Descargar") { onDownload(r); status = PureLogic.actionConfirmation("descargar") }
                                Button("Quitar") {
                                    onRemove(r)
                                    items.removeAll { $0.id == r.id }
                                    if items.isEmpty { dismiss() }
                                    else {
                                        index = min(index, items.count - 1)
                                        load()
                                    }
                                }
                            }
                        }
                    }
                    .padding(48)
                }
            }
        }
        .onAppear { musicPlayer.pauseForVideo(); load(); playerFocused = true }
        .onDisappear {
            loadTask?.cancel(); player?.pause()
            musicPlayer.resumeAfterVideo()
            if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        }
        .onExitCommand { dismiss() }
        .onReceive(NotificationCenter.default.publisher(for: .stopAllVideos)) { _ in
            player?.pause(); dismiss()
        }
    }
    func move(_ delta: Int) {
        let next = index + delta
        guard items.indices.contains(next) else {
            status = delta > 0 ? "No hay más Shorts" : "Es el primero"
            return
        }
        index = next
        load()
    }
    func prepare(_ ids: [String]) {
        VideoPlayback.prepare(ids: ids, base: base)
    }
    func load() {
        guard let r = current else { return }
        loadTask?.cancel()
        player?.pause(); player = nil
        status = "Preparando…"
        // Precarga del siguiente y el anterior mientras se ve este.
        var neighbours: [String] = []
        if items.indices.contains(index + 1) { neighbours.append(items[index + 1].id) }
        if items.indices.contains(index - 1) { neighbours.append(items[index - 1].id) }
        prepare([r.id] + neighbours)
        loadTask = Task {
            // Vía única de reproducción (VideoPlayback), como en YouTube.
            let outcome = await VideoPlayback.waitReady(
                id: r.id, base: base, tab: "Shorts", attempts: 90) { status = $0 }
            guard !Task.isCancelled, current?.id == r.id else { return }
            switch outcome {
            case .ready(let url):
                let p = AVPlayer(url: url)
                p.actionAtItemEnd = .none
                player = p
                status = ""
                if let endObserver {
                    NotificationCenter.default.removeObserver(endObserver)
                }
                endObserver = NotificationCenter.default.addObserver(
                    forName: .AVPlayerItemDidPlayToEndTime,
                    object: p.currentItem, queue: .main) { _ in
                    p.seek(to: .zero); p.play()   // bucle
                }
                p.play()
                playerFocused = true
            case .failed(let message):
                if !message.isEmpty { status = message }
            }
        }
    }
}

struct YouTubeView: View {
    @AppStorage("focusMode") var focusMode = false
    @State var query = ""
    @State var link = ""
    @State var channelLink = ""
    @State var results: [YTResult] = []
    @State var channels: [YTChannel] = []
    @State var watchLater: [YTResult] = YouTubeView.loadLater()
    @State var status = ""
    @State var searching = false
    @State var playing: YTResult?
    @State var playingURL: URL?
    @State var jobStatus: [String: String] = [:]
    @State var shorts: [YTResult] = []
    @State var shortsStatus = ""
    @State var showShorts = false
    @State var shortsIndex = 0
    @State var quality = UserDefaults.standard.string(forKey: "ytQuality") ?? "1080"
    var base: String {
        PureLogic.serviceBase(raw: UserDefaults.standard.string(forKey: "ytdlBase"),
                              fallback: PureLogic.defaultServiceBase)
    }
    static func loadLater() -> [YTResult] {
        if let d = UserDefaults.standard.data(forKey: "ytWatchLater"),
           let v = try? JSONDecoder().decode([YTResult].self, from: d) { return v }
        return []
    }
    func saveLater() {
        UserDefaults.standard.set(try? JSONEncoder().encode(watchLater), forKey: "ytWatchLater")
    }
    var newCount: Int { channels.reduce(0) { $0 + $1.newVideos.count } }
    var newVideos: [YTResult] { channels.flatMap { $0.newVideos } }
    @State var commentsFor: YTResult?
    @FocusState var focusedVideo: String?
    @State var lastFocusedVideo = ""
    let gridColumns = [GridItem(.adaptive(minimum: 400, maximum: 420), spacing: 44)]

    // Pestaña estilo YouTube para tvOS: cuadrícula de miniaturas grandes,
    // OK reproduce al momento, mantener pulsado OK abre las acciones
    // (descargar, audio, ver después, comentarios, seguir canal).
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 40) {
                    header
                    if !results.isEmpty {
                        grid("Resultados", results)
                    }
                    if newCount > 0 {
                        grid("Nuevos de tus canales (\(newCount))", newVideos) {
                            Button("Marcar todos como vistos") { Task { await markSeen() } }
                        }
                    }
                    if !watchLater.isEmpty {
                        grid("Ver después", watchLater)
                    }
                    if results.isEmpty && newCount == 0 && watchLater.isEmpty && shorts.isEmpty {
                        Text("Busca algo arriba o sigue canales para ver aquí sus vídeos nuevos.")
                            .foregroundStyle(.secondary)
                    }
                    manageSection
                }
                .padding(.horizontal, 80)
                .padding(.top, 40)
                .padding(.bottom, 60)
            }
            .onChange(of: playingURL) { _, new in
                if new == nil, !lastFocusedVideo.isEmpty {
                    focusedVideo = lastFocusedVideo
                }
            }
            // Que nada se dibuje debajo de la barra del reproductor.
            .clipped()
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(item: $commentsFor) { r in
                YTCommentsView(result: r, base: base)
            }
            .task { await loadChannels() }
            .fullScreenCover(isPresented: $showShorts) {
                ShortsPlayerView(items: shorts, index: shortsIndex, base: base,
                                 onDownload: { r in
                                     Task { await download(url: nil, key: r.id, title: r.title) }
                                 },
                                 onRemove: { r in
                                     let wasLater = watchLater.contains { $0.id == r.id }
                                     shorts.removeAll { $0.id == r.id }
                                     watchLater.removeAll { $0.id == r.id }; saveLater()
                                     if wasLater {
                                         UndoCenter.shared.show(
                                             PureLogic.undoMessage(r.title)) {
                                             if !watchLater.contains(where: { $0.id == r.id }) {
                                                 watchLater.append(r); saveLater()
                                             }
                                         }
                                     }
                                 })
                    .ignoresSafeArea()
            }
            .fullScreenCover(isPresented: Binding(
                get: { playingURL != nil },
                set: { if !$0 { playingURL = nil; playing = nil } })) {
                if let u = playingURL, let r = playing {
                    YTPlayerView(url: u, videoId: r.id, base: base,
                                 title: PureLogic.cleanVideoTitle(name: r.title, channel: r.channel), channel: r.channel)
                        .ignoresSafeArea()
                }
            }
        }
    }

    var header: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline, spacing: 30) {
                Text("YouTube").font(.title2.bold())
                if !focusMode {
                    TextField("Buscar en YouTube", text: $query)
                        .frame(maxWidth: 900)
                        .onSubmit { Task { await search() } }
                }
                Spacer()
                if searching { WaitingView(label: "Buscando en YouTube…") }
            }
            .focusSection()
            if !status.isEmpty {
                Text(PureLogic.plainMessage(status)).font(.headline).foregroundStyle(.secondary)
            }
            Text("OK reproduce · Mantén pulsado OK: descargar, audio, ver después, comentarios · 🎤 En el buscador, mantén pulsado el micrófono del mando para dictar")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder func grid(_ title: String, _ list: [YTResult]) -> some View {
        grid(title, list) { EmptyView() }
    }
    @ViewBuilder func grid<Extra: View>(_ title: String, _ list: [YTResult],
                                        @ViewBuilder extra: () -> Extra) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 24) {
                Text(title).font(.headline)
                extra()
            }
            LazyVGrid(columns: gridColumns, alignment: .leading, spacing: 48) {
                ForEach(list) { r in videoCard(r) }
            }
        }
        .focusSection()
    }

    @ViewBuilder func videoCard(_ r: YTResult) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { lastFocusedVideo = r.id; Task { await play(r) } } label: {
                ZStack(alignment: .bottomTrailing) {
                    CachedAsyncImage(url: URL(string: r.thumbnail)) {
                        $0.resizable().scaledToFill()
                    } placeholder: {
                        ZStack {
                            Color.secondary.opacity(0.25)
                            Image(systemName: "play.rectangle.fill").font(.system(size: 50))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 400, height: 225)
                    .clipped()
                    if r.duration > 0 {
                        Text(PureLogic.clock(Double(r.duration)))
                            .font(.callout.bold().monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Color.black.opacity(0.8))
                            .cornerRadius(6)
                            .padding(10)
                    }
                }
                .frame(width: 400, height: 225)
                .clipShape(RoundedRectangle(cornerRadius: 14))
            }
            .buttonStyle(.card)
            .focused($focusedVideo, equals: r.id)
            .contextMenu { actions(r) }
            Text(PureLogic.cleanVideoTitle(name: r.title, channel: r.channel)).font(.title3.bold()).lineLimit(2)
                .frame(width: 400, alignment: .leading)
            Text(r.channel).font(.headline).foregroundStyle(.secondary).lineLimit(1)
            if let s = jobStatus[r.id] {
                Text(PureLogic.plainMessage(s)).font(.headline).foregroundStyle(s.hasPrefix("✓") ? Color.green : Color.secondary).lineLimit(2)
            }
        }
        .frame(width: 400, alignment: .leading)
    }

    @ViewBuilder func actions(_ r: YTResult) -> some View {
        Button("▶ Ver") { Task { await play(r) } }
        Button("⬇ Descargar vídeo") { jobStatus[r.id] = PureLogic.actionConfirmation("descargar"); Task { await download(url: nil, key: r.id, title: r.title) } }
        Button("🎵 Descargar audio") {
            Task { await download(url: nil, key: r.id, title: r.title, audio: true) }
        }
        if watchLater.contains(where: { $0.id == r.id }) {
            Button("Quitar de Ver después") {
                let index = watchLater.firstIndex { $0.id == r.id } ?? watchLater.count
                watchLater.removeAll { $0.id == r.id }; saveLater()
                jobStatus[r.id] = "✓ Quitado de Ver después"
                UndoCenter.shared.show(PureLogic.undoMessage(r.title)) {
                    if !watchLater.contains(where: { $0.id == r.id }) {
                        watchLater.insert(r, at: min(index, watchLater.count))
                        saveLater()
                        jobStatus[r.id] = PureLogic.actionConfirmation("despues")
                    }
                }
            }
        } else {
            Button("🕐 Ver después") {
                watchLater.append(r); saveLater()
                jobStatus[r.id] = PureLogic.actionConfirmation("despues")
                status = jobStatus[r.id] ?? ""
            }
        }
        Button("💬 Comentarios") { commentsFor = r }
        if !r.channelId.isEmpty && !channels.contains(where: { $0.id == r.channelId }) {
            Button("➕ Seguir canal") {
                jobStatus[r.id] = PureLogic.actionConfirmation("seguir")
                Task { await follow(url: "", channelId: r.channelId, name: r.channel) }
            }
        }
    }

    var shortsRow: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 24) {
                Text("Shorts").font(.headline)
                Button(shorts.isEmpty ? "Ver Shorts" : "Actualizar") {
                    Task { await loadShorts(open: shorts.isEmpty) }
                }
                if !shortsStatus.isEmpty {
                    Text(shortsStatus).foregroundStyle(.secondary)
                }
            }
            if !shorts.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 36) {
                        ForEach(Array(shorts.enumerated()), id: \.element.id) { i, r in
                            VStack(alignment: .leading, spacing: 8) {
                                Button {
                                    shortsIndex = i; showShorts = true
                                } label: {
                                    CachedAsyncImage(url: URL(string: r.thumbnail)) {
                                        $0.resizable().scaledToFill()
                                    } placeholder: { Color.secondary.opacity(0.25) }
                                        .frame(width: 200, height: 356)
                                        .clipShape(RoundedRectangle(cornerRadius: 16))
                                }
                                .buttonStyle(.card)
                                Text(PureLogic.cleanVideoTitle(name: r.title, channel: r.channel)).font(.headline).lineLimit(2)
                                    .frame(width: 200, alignment: .leading)
                            }
                        }
                    }
                    .padding(.vertical, 24)
                }
            }
        }
        .focusSection()
    }

    // Lo menos usado, abajo del todo: enlace directo, calidad y canales.
    @ViewBuilder var manageSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Descargas y canales").font(.headline)
            if !focusMode {
                TextField("Pegar enlace de vídeo o playlist (máx. 100)", text: $link)
                    .onSubmit { Task { await download(url: link, key: link, title: link) } }
                if let s = jobStatus[link], !link.isEmpty {
                    Text(s).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 20) {
                Text("Calidad al descargar")
                ForEach(["720", "1080", "best"], id: \.self) { q in
                    Button((quality == q ? "✓ " : "") + (q == "best" ? "Mejor" : q + "p")) {
                        quality = q
                        UserDefaults.standard.set(q, forKey: "ytQuality")
                    }
                }
            }
            if !focusMode {
                TextField("URL del canal a seguir", text: $channelLink)
                    .onSubmit { Task { await follow(url: channelLink, channelId: "", name: "") } }
            }
            ForEach(channels) { c in
                HStack(spacing: 20) {
                    Text(c.name).font(.headline).lineLimit(1)
                    if !c.newVideos.isEmpty {
                        Text("\(c.newVideos.count) nuevos").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(c.auto ? "⬇ Auto: sí" : "⬇ Auto: no") {
                        Task { await setAuto(c, !c.auto) }
                    }
                    Button("Dejar de seguir") { Task { await unfollow(c) } }
                }
            }
            Button("Comprobar canales ahora") { Task { await checkChannels() } }
        }
        .padding(.top, 20)
        .focusSection()
    }
    func api(_ path: String, method: String = "GET", body: [String: Any]? = nil) async -> Any? {
        var req = URLRequest(url: URL(string: base + path)!)
        req.httpMethod = method
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        guard let (data, _) = try? await URLSession.shared.data(for: req) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }
    func parseResults(_ arr: [[String: Any]]) -> [YTResult] {
        arr.compactMap { r in
            guard let id = r["id"] as? String else { return nil }
            return YTResult(id: id, title: r["title"] as? String ?? "?",
                            channel: r["channel"] as? String ?? "",
                            duration: r["duration"] as? Int ?? 0,
                            thumbnail: r["thumbnail"] as? String ?? "",
                            channelId: r["channel_id"] as? String ?? "")
        }
    }
    func parseChannels(_ arr: [[String: Any]]) -> [YTChannel] {
        arr.compactMap { c in
            guard let id = c["id"] as? String else { return nil }
            return YTChannel(id: id, name: c["name"] as? String ?? "?",
                             auto: c["auto"] as? Bool ?? false,
                             newVideos: parseResults(c["new"] as? [[String: Any]] ?? []))
        }
    }
    func loadChannels() async {
        if let arr = await api("/api/channels") as? [[String: Any]] {
            channels = parseChannels(arr)
        }
    }
    func checkChannels() async {
        status = "Comprobando canales…"
        if let arr = await api("/api/channels/check", method: "POST", body: [:]) as? [[String: Any]] {
            channels = parseChannels(arr)
            status = newCount > 0 ? "\(newCount) vídeos nuevos de tus canales" : "Sin vídeos nuevos"
        } else {
            status = "El ordenador de casa no responde. Inténtalo otra vez."
        }
    }
    func follow(url: String, channelId: String, name: String) async {
        status = "Siguiendo canal…"
        let obj = await api("/api/channels", method: "POST",
                            body: ["url": url, "channel_id": channelId, "name": name, "quality": quality])
        if let o = obj as? [String: Any], o["error"] == nil {
            status = "Canal seguido: \(o["name"] as? String ?? name). Los vídeos actuales quedan marcados como vistos."
            channelLink = ""
        } else if let o = obj as? [String: Any] {
            status = "No se pudo seguir el canal. Inténtalo otra vez."
        } else {
            status = "El ordenador de casa no responde. Inténtalo otra vez."
        }
        await loadChannels()
    }
    func unfollow(_ c: YTChannel) async {
        if let arr = await api("/api/channels/unfollow", method: "POST", body: ["id": c.id]) as? [[String: Any]] {
            channels = parseChannels(arr)
        }
    }
    func setAuto(_ c: YTChannel, _ auto: Bool) async {
        if let arr = await api("/api/channels/auto", method: "POST",
                               body: ["id": c.id, "auto": auto, "quality": quality]) as? [[String: Any]] {
            channels = parseChannels(arr)
            status = auto ? "Descarga automática activada en \(c.name)" : "Descarga automática desactivada en \(c.name)"
        }
    }
    func markSeen() async {
        if let arr = await api("/api/channels/seen", method: "POST", body: [:]) as? [[String: Any]] {
            channels = parseChannels(arr)
        }
    }
    func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        searching = true; status = ""
        defer { searching = false }
        var comps = URLComponents(string: base + "/api/search")!
        comps.queryItems = [URLQueryItem(name: "q", value: q)]
        do {
            let (data, _) = try await URLSession.shared.data(from: comps.url!)
            let arr = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] ?? []
            results = parseResults(arr)
            if results.isEmpty { status = "Sin resultados" }
            // Precarga solo el arranque del primer resultado: al pulsar
            // Ver arranca casi al instante sin descargar el vídeo entero.
            if let first = results.first {
                VideoPlayback.preloadFirst(id: first.id, base: base)
            }
        } catch {
            status = "El ordenador de casa no responde. Revisa que está encendido e inténtalo otra vez."
            ClientLog.report(tab: "YouTube", category: "busqueda",
                             message: "El descargador no responde al buscar en YouTube")
        }
    }
    // Pide al servicio que prepare vídeos en caché (precarga).
    func prepare(_ ids: [String]) {
        VideoPlayback.prepare(ids: ids, base: base)
    }
    func loadShorts(open: Bool) async {
        shortsStatus = "Buscando Shorts…"
        var comps = URLComponents(string: base + "/api/youtube/shorts")!
        comps.queryItems = [URLQueryItem(name: "q", value: query),
                            URLQueryItem(name: "limit", value: "20")]
        do {
            var req = URLRequest(url: comps.url!); req.timeoutInterval = 60
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200,
                  let arr = try JSONSerialization.jsonObject(with: data) as? [[String: Any]]
            else {
                shortsStatus = "Sin Shorts ahora. Inténtalo otra vez."
                return
            }
            shorts = parseResults(arr)
            shortsStatus = shorts.isEmpty ? "Sin Shorts para eso" : ""
            if let first = shorts.first { VideoPlayback.preloadFirst(id: first.id, base: base) }
            if open && !shorts.isEmpty { shortsIndex = 0; showShorts = true }
        } catch {
            shortsStatus = "El ordenador de casa no responde. Inténtalo otra vez."
            ClientLog.report(tab: "YouTube", category: "shorts",
                             message: "El descargador no responde al buscar Shorts")
        }
    }
    func play(_ r: YTResult) async {
        // Precarga también del siguiente de la lista mientras se ve este.
        if let i = results.firstIndex(where: { $0.id == r.id }),
           results.indices.contains(i + 1) {
            prepare([results[i + 1].id])
        }
        // Vía única de reproducción (VideoPlayback), como en Buscar/Inicio.
        let outcome = await VideoPlayback.waitReady(
            id: r.id, base: base, tab: "YouTube") { status = $0 }
        switch outcome {
        case .ready(let url):
            playing = r; playingURL = url; status = ""
        case .failed(let message):
            status = message
        }
    }
    func download(url: String?, key: String, title: String, audio: Bool = false) async {
        var body: [String: Any] = ["title": title, "quality": quality, "audio": audio]
        if let url, !url.isEmpty { body["url"] = url } else { body["id"] = key }
        // Si ya avisó de duplicado, la segunda pulsación descarga igual.
        if (jobStatus[key] ?? "").hasPrefix("Ya está en el disco") { body["force"] = true }
        guard let obj = await api("/api/download", method: "POST", body: body) as? [String: Any] else {
            jobStatus[key] = "El ordenador de casa no responde. Inténtalo otra vez."
            status = jobStatus[key] ?? ""
            return
        }
        if obj["duplicate"] as? Bool == true {
            jobStatus[key] = "Ya está en el disco: \(obj["existing"] as? String ?? ""). "
                + "Pulsa Descargar otra vez para bajarlo igualmente."
            status = jobStatus[key] ?? ""
            return
        }
        guard let jobId = obj["id"] as? String else {
            jobStatus[key] = "El ordenador de casa no responde. Inténtalo otra vez."
            status = jobStatus[key] ?? ""
            return
        }
        jobStatus[key] = "En cola…"
        status = (obj["type"] as? String) == "playlist" ? "Descargando playlist…" : status
        for _ in 0..<900 {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard let jobs = await api("/api/jobs") as? [[String: Any]],
                  let j = jobs.first(where: { ($0["id"] as? String) == jobId }) else { continue }
            let st = j["status"] as? String ?? ""
            let pr = j["progress"] as? Int ?? 0
            let total = j["total"] as? Int ?? 0
            let done = j["done"] as? Int ?? 0
            var text = st == "error" ? "Error: \(j["error"] as? String ?? "")" : "\(st) \(pr)%"
            if total > 0 { text += " · \(done) de \(total)" }
            if let w = j["warning"] as? String, !w.isEmpty { text += " · \(w)" }
            jobStatus[key] = text
            if key == link { status = text }
            if ["hecho", "error", "ya existe"].contains(st) { break }
        }
    }
}

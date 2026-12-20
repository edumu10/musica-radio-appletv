import SwiftUI
import AVFoundation
import AVKit
import UIKit

struct VideoPlayerView: View {
    let entry: DavEntry
    let siblings: [DavEntry]
    let onNext: (DavEntry?) -> Void
    @State var avPlayer: AVPlayer?
    @State var cues: [Cue] = []
    @State var seconds: Double = 0
    @State var stallCount = 0
    @State var rate: Float = {
        let v = UserDefaults.standard.float(forKey: "videoRate")
        return v == 0 ? 1 : v
    }()
    @State var chapters: [PureLogic.VideoChapter] = []
    @State var bufferNote = ""
    @State var preparing = false
    @State var prepareFailed = false
    @State var retryCount = 0
    @State var observerTokens: [Any] = []
    @State var timeObserver: Any?
    @State var prepareTask: Task<Void, Never>?
    @State var subOptions: [(lang: String, label: String)] = []
    @State var subLang: String = UserDefaults.standard.string(forKey: "subtitleLang") ?? "es"
    @State var subFontSize: Double = {
        let v = UserDefaults.standard.double(forKey: "subtitleFontSize")
        return v == 0 ? 38 : v
    }()
    @State var upNext: DavEntry?
    @State var upNextLeft = 0
    @State var upNextTask: Task<Void, Never>?
    @StateObject var ui = VideoChromeModel()
    @FocusState var playerFocused: Bool
    @FocusState var upNextFocused: Bool
    @EnvironmentObject var musicPlayer: Player
    @Environment(\.dismiss) var dismiss
    var currentCue: String {
        guard subLang != "off" else { return "" }
        return cues.first { seconds >= $0.start && seconds <= $0.end }?.text ?? ""
    }
    var siblingIndex: Int? { siblings.firstIndex(where: { $0.id == entry.id }) }
    var nextSibling: DavEntry? {
        guard let i = siblingIndex, siblings.indices.contains(i + 1) else { return nil }
        return siblings[i + 1]
    }
    var previousSibling: DavEntry? {
        guard let i = siblingIndex, siblings.indices.contains(i - 1) else { return nil }
        return siblings[i - 1]
    }
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let avPlayer {
                CleanPlayerView(player: avPlayer, scrubModel: ui)
                    .ignoresSafeArea()
                    .focusable(!ui.panelOpen && upNext == nil)
                    .focused($playerFocused)
                    .modifier(ConditionalMoveCommand(active: !ui.panelOpen && upNext == nil) { direction in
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
            }
            VideoChromeView(model: ui,
                            title: PureLogic.cleanVideoTitle(name: entry.name, channel: entry.channel),
                            subtitle: entry.channel,
                            subChoices: subOptions.map { SubtitleOption(lang: $0.lang, label: $0.label) },
                            subSelected: subLang,
                            cueText: currentCue,
                            subFontSize: subFontSize,
                            actions: panelActions,
                            onPickSubtitle: { selectSubtitle($0) })
                .ignoresSafeArea()
            if preparing || prepareFailed {
                VStack(spacing: 24) {
                    if preparing {
                        WaitingView(label: bufferNote.isEmpty
                                    ? "Preparando vídeo…" : bufferNote)
                    }
                    Text(bufferNote.isEmpty ? "Preparando vídeo…" : bufferNote)
                        .font(.title3).foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                    if prepareFailed {
                        Button("Reintentar") {
                            retryCount = 0
                            start()
                        }
                        .font(.title3)
                    }
                }
                .padding(36)
                .background(Color.black.opacity(0.75))
                .cornerRadius(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !bufferNote.isEmpty {
                VStack {
                    Text(bufferNote)
                        .font(.headline).foregroundStyle(.white)
                        .padding(12).background(Color.black.opacity(0.7)).cornerRadius(8)
                    Spacer()
                }.padding(.top, 140)
            }
            if let next = upNext { upNextCard(next) }
        }
        .onAppear {
            UsageReporter.record(tab: "Vídeos", channel: entry.channel)
            musicPlayer.pauseForVideo(); ui.rate = rate; start(); playerFocused = true
        }
        .onDisappear {
            ui.stopTimers(); upNextTask?.cancel(); prepareTask?.cancel()
            savePosition(); avPlayer?.pause(); removeObservers()
            musicPlayer.resumeAfterVideo()
        }
        .onPlayPauseCommand { ui.togglePause() }
        .defaultFocus($playerFocused, true)
        .task(id: avPlayer != nil) {
            // El foco se pide cuando el reproductor ya existe; pedirlo en
            // onAppear (aún preparando) se perdía y el mando dejaba de
            // responder al rato.
            if avPlayer != nil {
                try? await Task.sleep(nanoseconds: 200_000_000)
                if !ui.panelOpen { playerFocused = true }
            }
        }
        .onChange(of: ui.barVisible) { _, visible in
            if !visible && !ui.panelOpen { playerFocused = true }
        }
        .onChange(of: ui.panelOpen) { _, open in
            if !open {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { playerFocused = true }
            }
        }
        .onExitCommand {
            if ui.scrubbing { ui.cancelScrub() }
            else if upNext != nil { cancelUpNext() }
            else if ui.panelOpen { ui.closePanel(); playerFocused = true }
            else { close() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .sleepTimerFired)) { _ in
            savePosition(); avPlayer?.pause(); dismiss()
        }
        .onChange(of: musicPlayer.sleepRemaining) { _, left in
            // Fundido de volumen del vídeo en los últimos 30 s.
            if let left, left <= 30 { avPlayer?.volume = Float(left) / 30 }
            else { avPlayer?.volume = 1 }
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
            savePosition(); avPlayer?.pause(); dismiss()
        }
    }
    var panelActions: [VideoAction] {
        var list: [VideoAction] = [
            VideoAction(id: "play", label: ui.paused ? "Seguir" : "Pausa",
                        icon: ui.paused ? "play.fill" : "pause.fill") { ui.togglePause() },
            VideoAction(id: "back", label: "−10 s", icon: "gobackward.10") { ui.step(-10) },
            VideoAction(id: "fwd", label: "+30 s", icon: "goforward.30") { ui.step(30) },
        ]
        if let chapter = chapters.first(where: { $0.start > seconds + 5 }) {
            list.append(VideoAction(id: "intro", label: "Saltar intro",
                                    icon: "forward.end.fill") {
                ui.seek(to: chapter.start); ui.closePanel(); playerFocused = true
            })
        }
        list.append(VideoAction(id: "rate", label: "Velocidad \(rateLabel)",
                                icon: "speedometer") { cycleRate() })
        list.append(VideoAction(id: "font-", label: "Letra −", icon: "textformat.size.smaller") {
            setSubFont(subFontSize - 6)
        })
        list.append(VideoAction(id: "font+", label: "Letra +", icon: "textformat.size.larger") {
            setSubFont(subFontSize + 6)
        })
        if let prev = previousSibling {
            list.append(VideoAction(id: "prev", label: "Anterior", icon: "backward.end.fill") {
                savePosition(); onNext(prev)
            })
        }
        if let next = nextSibling {
            list.append(VideoAction(id: "next", label: "Siguiente", icon: "forward.end.alt.fill") {
                savePosition(); onNext(next)
            })
        }
        list.append(VideoAction(id: "close", label: "Salir", icon: "xmark") { close() })
        return list
    }
    // Tarjeta «A continuación» al terminar, como YouTube: 8 s de cuenta
    // atrás; OK lo pone ya, Menu cancela y se queda en este vídeo.
    @ViewBuilder func upNextCard(_ next: DavEntry) -> some View {
        VStack {
            Spacer()
            HStack {
                Spacer()
                VStack(alignment: .leading, spacing: 14) {
                    Text("A continuación en \(upNextLeft) s")
                        .font(.headline).foregroundStyle(.white.opacity(0.8))
                    Text(PureLogic.cleanVideoTitle(name: next.name, channel: next.channel))
                        .font(.title3.bold()).foregroundStyle(.white).lineLimit(2)
                    HStack(spacing: 20) {
                        Button("▶ Ver ahora") { upNextTask?.cancel(); onNext(next) }
                            .focused($upNextFocused)
                        Button("Cancelar") { cancelUpNext() }
                    }
                }
                .padding(30)
                .frame(maxWidth: 760, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 20).fill(Color.black.opacity(0.85)))
            }
        }
        .padding(70)
        .focusSection()
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { upNextFocused = true }
        }
    }
    func startUpNext(_ next: DavEntry) {
        upNext = next
        upNextLeft = 8
        upNextTask?.cancel()
        upNextTask = Task {
            while upNextLeft > 0 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
                upNextLeft -= 1
            }
            if !Task.isCancelled { onNext(next) }
        }
    }
    func cancelUpNext() {
        upNextTask?.cancel()
        upNext = nil
        playerFocused = true
        ui.showBar()
    }
    func close() {
        savePosition(); avPlayer?.pause(); dismiss()
    }
    // ▲ ▼: recorre Desactivados + idiomas que hay junto al vídeo.
    func cycleSubtitles(_ step: Int) {
        let langs = subOptions.map { $0.lang }
        let next = PureLogic.cycleSubtitle(current: subLang, options: langs, step: step)
        ui.showPicker()
        guard next != subLang else {
            if langs.isEmpty { ui.flash("Este vídeo no trae subtítulos") }
            return
        }
        subLang = next
        UserDefaults.standard.set(next, forKey: "subtitleLang")
        Task { await loadSubtitles(refreshList: false) }
    }
    var rateLabel: String {
        rate == 1 ? "1×" : String(format: "%g×", rate).replacingOccurrences(of: ".", with: ",")
    }
    func cycleRate() {
        let rates: [Float] = [1, 1.25, 1.5, 2]
        let i = rates.firstIndex(of: rate) ?? 0
        rate = rates[(i + 1) % rates.count]
        UserDefaults.standard.set(rate, forKey: "videoRate")
        ui.setRate(rate)
        ui.flash("Velocidad " + rateLabel)
    }
    func removeObservers() {
        for token in observerTokens {
            NotificationCenter.default.removeObserver(token)
        }
        observerTokens = []
        if let timeObserver, let avPlayer {
            avPlayer.removeTimeObserver(timeObserver)
        }
        timeObserver = nil
    }
    func start() {
        prepareFailed = false
        // Vídeo del servicio: puede necesitar preparación (remux MKV→MP4).
        // Se sondea con HEAD; si responde 202/error de preparación se
        // espera y se reintenta antes de darlo por fallido.
        guard !entry.relPath.isEmpty else {
            startPlayer(resumeAt: UserDefaults.standard.double(forKey: "pos:" + entry.id))
            return
        }
        preparing = true
        bufferNote = "Preparando vídeo…"
        prepareTask?.cancel()
        prepareTask = Task { await prepareAndStart() }
    }
    func prepareAndStart() async {
        let isMKV = (entry.name as NSString).pathExtension.lowercased() == "mkv"
        for attempt in 0..<15 {
            if Task.isCancelled { return }
            var probeURL = entry.playbackURL
            if !entry.relPath.isEmpty,
               var comps = URLComponents(url: probeURL, resolvingAgainstBaseURL: false) {
                var items = comps.queryItems ?? []
                items.append(URLQueryItem(name: "prepare", value: "1"))
                items.append(URLQueryItem(name: "wait", value: "15"))
                comps.queryItems = items
                if let u = comps.url { probeURL = u }
            }
            var req = URLRequest(url: probeURL)
            req.timeoutInterval = 20
            do {
                let (_, resp) = try await URLSession.shared.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if code == 200 || code == 206 || code == 405 || code == 501 {
                    // Listo (o el servicio no admite HEAD: que decida AVPlayer).
                    preparing = false
                    bufferNote = ""
                    startPlayer(resumeAt: UserDefaults.standard
                        .double(forKey: "pos:" + entry.id))
                    return
                }
                if code == 401 || code == 403 {
                    break
                }
                // 202 y errores transitorios: el servicio está preparando.
                bufferNote = isMKV
                    ? "Preparando vídeo… (convirtiendo MKV, intento \(attempt + 1))"
                    : "Preparando vídeo… (intento \(attempt + 1))"
            } catch {
                if Task.isCancelled { return }
                bufferNote = "Preparando vídeo… (esperando al descargador)"
            }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
        if Task.isCancelled { return }
        preparing = false
        prepareFailed = true
        bufferNote = "No se pudo preparar el vídeo. "
            + "Espera un momento y pulsa Reintentar."
    }
    // Precarga del siguiente vídeo del canal: si es MKV, el servicio
    // empieza el remux mientras se ve el actual.
    func preloadNextSibling() {
        guard let i = siblings.firstIndex(where: { $0.id == entry.id }),
              siblings.indices.contains(i + 1) else { return }
        let next = siblings[i + 1]
        guard !next.relPath.isEmpty,
              var comps = URLComponents(url: next.playbackURL,
                                        resolvingAgainstBaseURL: false)
        else { return }
        var items = comps.queryItems ?? []
        items.append(URLQueryItem(name: "prepare", value: "1"))
        items.append(URLQueryItem(name: "wait", value: "0"))
        comps.queryItems = items
        guard let url = comps.url else { return }
        Task {
            var req = URLRequest(url: url); req.timeoutInterval = 30
            _ = try? await URLSession.shared.data(for: req)
        }
    }
    func startPlayer(resumeAt: Double) {
        preloadNextSibling()
        removeObservers()
        preparing = false
        prepareFailed = false
        let url = entry.playbackURL
        var headers: [String: String] = [:]
        let user = UserDefaults.standard.string(forKey: "davUser") ?? ""
        let pass = UserDefaults.standard.string(forKey: "davPass") ?? ""
        if entry.relPath.isEmpty && !user.isEmpty {
            headers["Authorization"] = "Basic " + Data("\(user):\(pass)".utf8).base64EncodedString()
        }
        let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
        let item = AVPlayerItem(asset: asset)
        // Buffer amplio para archivos grandes si el WiFi flojea.
        item.preferredForwardBufferDuration = 30
        item.canUseNetworkResourcesForLiveStreamingWhilePaused = true
        let p = AVPlayer(playerItem: item)
        // Los subtítulos los decide la app, no los ajustes del sistema.
        p.appliesMediaSelectionCriteriaAutomatically = false
        p.defaultRate = rate          // play() respeta la velocidad elegida
        avPlayer = p
        ui.attach(p, title: PureLogic.cleanVideoTitle(name: entry.name, channel: entry.channel))
        ui.rate = rate
        if resumeAt > 5 {
            p.seek(to: CMTime(seconds: resumeAt, preferredTimescale: 600))
            ui.flash("Sigue donde lo dejaste · " + PureLogic.clock(resumeAt), seconds: 2.5)
        }
        p.playImmediately(atRate: rate)
        Task { await loadChapters(asset: asset) }
        // Si el streaming aún se está preparando (202 en el GET), AVPlayer
        // marca el item como fallido: se reintenta unas veces.
        Task {
            for _ in 0..<45 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if item.status == .readyToPlay {
                    if bufferNote.hasPrefix("Preparando") { bufferNote = "" }
                    return
                }
                if item.status == .failed {
                    guard !entry.relPath.isEmpty, retryCount < 4 else {
                        prepareFailed = true
                        bufferNote = "No se pudo reproducir este vídeo. "
                            + "Pulsa Reintentar o vuelve atrás."
                        ClientLog.report(tab: "Vídeos", category: "reproduccion",
                                         message: "No se pudo reproducir: " + entry.name)
                        return
                    }
                    retryCount += 1
                    preparing = true
                    bufferNote = "Preparando vídeo… (reintento \(retryCount))"
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    let resume = max(seconds,
                                     UserDefaults.standard.double(forKey: "pos:" + entry.id))
                    startPlayer(resumeAt: resume)
                    return
                }
            }
        }
        timeObserver = p.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
            queue: .main) { t in
            seconds = t.seconds
            MainActor.assumeIsolated {
                ui.tick(t.seconds)
                if rate != 1, p.timeControlStatus == .playing, abs(p.rate - rate) > 0.01 {
                    p.rate = rate
                }
                if Int(t.seconds * 2) % 20 == 0 { savePosition() }
            }
        }
        observerTokens.append(NotificationCenter.default.addObserver(
            forName: .AVPlayerItemPlaybackStalled,
            object: item, queue: .main) { _ in
            stallCount += 1
            if stallCount >= 2 {
                item.preferredForwardBufferDuration = 90
                MainActor.assumeIsolated {
                    ui.flash("Red lenta: cargando con más buffer…", seconds: 4)
                }
                p.play()
            }
        })
        observerTokens.append(NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item, queue: .main) { _ in
            UserDefaults.standard.set(true, forKey: "watched:" + entry.id)
            UserDefaults.standard.removeObject(forKey: "pos:" + entry.id)
            SharedStore.removeContinue(id: entry.id)
            MainActor.assumeIsolated {
                if let next = nextSibling {
                    startUpNext(next)
                } else {
                    onNext(nil)
                }
            }
        })
        Task { await loadSubtitles() }
    }
    // Capítulos del archivo (metadatos) y, si no trae, los escritos en
    // la descripción que acompaña al vídeo en el disco.
    func loadChapters(asset: AVURLAsset) async {
        var found: [PureLogic.VideoChapter] = []
        if let groups = try? await asset.loadChapterMetadataGroups(
            bestMatchingPreferredLanguages: ["es", "en"]) {
            for group in groups {
                var title = ""
                if let item = AVMetadataItem.metadataItems(
                    from: group.items,
                    filteredByIdentifier: .commonIdentifierTitle).first,
                   let value = try? await item.load(.stringValue) {
                    title = value ?? ""
                }
                found.append(PureLogic.VideoChapter(
                    start: group.timeRange.start.seconds, title: title))
            }
        }
        found = PureLogic.normalizeChapters(found)
        if found.isEmpty, !entry.relPath.isEmpty {
            var comps = URLComponents(
                string: CleanupAPI.base + "/api/videos/description")!
            comps.queryItems = [URLQueryItem(name: "path",
                                             value: entry.relPath)]
            if let u = comps.url,
               let (data, resp) = try? await URLSession.shared.data(from: u),
               (resp as? HTTPURLResponse)?.statusCode == 200,
               let obj = try? JSONSerialization.jsonObject(with: data)
                   as? [String: Any],
               let desc = obj["description"] as? String {
                found = PureLogic.parseDescriptionChapters(desc)
            }
        }
        chapters = found
        ui.chapters = found
    }
    func savePosition() {
        guard let p = avPlayer else { return }
        let t = p.currentTime().seconds
        if t.isFinite && t > 5 {
            UserDefaults.standard.set(t, forKey: "pos:" + entry.id)
            let dur = p.currentItem?.duration.seconds ?? 0
            SharedStore.recordContinue(ContinueItem(
                id: entry.id, name: entry.name, position: t,
                duration: dur.isFinite ? dur : 0,
                updated: Date().timeIntervalSince1970))
        }
    }
    // Subtítulos .srt/.vtt junto al vídeo, idioma elegible con CC.
    func selectSubtitle(_ lang: String) {
        subLang = lang
        UserDefaults.standard.set(lang, forKey: "subtitleLang")
        ui.flash("Subtítulos: " + PureLogic.subtitleLabel(lang))
        Task { await loadSubtitles(refreshList: false) }
    }
    func setSubFont(_ size: Double) {
        subFontSize = min(64, max(22, size))
        UserDefaults.standard.set(subFontSize, forKey: "subtitleFontSize")
        ui.flash("Letra \(Int(subFontSize))")
    }
    func loadSubtitles(refreshList: Bool = true) async {
        await loadSidecarSubtitles(refreshList: refreshList)
        // Pistas internas del vídeo: se añaden a ▲▼ y se aplican (o se
        // apagan con «Desactivados»).
        guard let item = avPlayer?.currentItem else { return }
        for lang in await EmbeddedSubtitles.languages(of: item)
        where !subOptions.contains(where: { $0.lang == lang }) {
            subOptions.append((lang: lang, label: PureLogic.subtitleLabel(lang) + " (interno)"))
        }
        await EmbeddedSubtitles.apply(to: item, lang: subLang, useEmbedded: cues.isEmpty)
    }
    func loadSidecarSubtitles(refreshList: Bool) async {
        if !entry.relPath.isEmpty, refreshList || subOptions.isEmpty {
            // Idiomas disponibles junto al vídeo.
            var listComps = URLComponents(string: CleanupAPI.base + "/api/videos/subtitles")!
            listComps.queryItems = [URLQueryItem(name: "path", value: entry.relPath)]
            if let u = listComps.url,
               let (data, resp) = try? await URLSession.shared.data(from: u),
               (resp as? HTTPURLResponse)?.statusCode == 200,
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let rows = obj["subtitles"] as? [[String: Any]] {
                subOptions = rows.compactMap { r in
                    guard let lang = r["lang"] as? String else { return nil }
                    return (lang: lang, label: r["label"] as? String ?? lang)
                }
            }
        }
        if !entry.relPath.isEmpty {
            if subLang == "off" { cues = []; return }
            // Idioma elegido; si no está, el primero disponible.
            let wanted = subOptions.contains { $0.lang == subLang }
                ? subLang : (subOptions.first?.lang ?? subLang)
            if wanted != subLang && !subOptions.isEmpty { subLang = wanted }
            var comps = URLComponents(string: CleanupAPI.base + "/api/videos/subtitle")!
            comps.queryItems = [URLQueryItem(name: "path", value: entry.relPath),
                                URLQueryItem(name: "lang", value: wanted == "und" ? "" : wanted)]
            if let u = comps.url,
               let (data, resp) = try? await URLSession.shared.data(from: u),
               (resp as? HTTPURLResponse)?.statusCode == 200,
               let text = String(data: data, encoding: .utf8) {
                cues = parseCues(text)
            } else {
                cues = []
            }
            return
        }
        if subLang == "off" { cues = []; return }
        let videoURL = WebDAV.absolute(entry)
        let baseName = videoURL.deletingPathExtension().absoluteString
        for suffix in [".\(subLang).srt", ".\(subLang).vtt",
                       ".es.srt", ".srt", ".es.vtt", ".vtt"] {
            guard let u = URL(string: baseName + suffix) else { continue }
            let req = WebDAV.request(u, method: "GET")
            if let (data, resp) = try? await URLSession.shared.data(for: req),
               (resp as? HTTPURLResponse)?.statusCode == 200,
               let text = String(data: data, encoding: .utf8) {
                cues = parseCues(text)
                if !cues.isEmpty { return }
            }
        }
        cues = []
    }
    func parseCues(_ text: String) -> [Cue] { PureLogic.parseCues(text) }
    func parseTime(_ s: String) -> Double { PureLogic.parseTime(s) }
}


extension VideoPlayerView {
    static func parseCuesStatic(_ text: String) -> [Cue] {
        PureLogic.parseCues(text)
    }
}

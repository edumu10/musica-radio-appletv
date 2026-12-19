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
    @State var chapterStarts: [Double] = []
    @State var bufferNote = ""
    @State var preparing = false
    @State var prepareFailed = false
    @State var retryCount = 0
    @State var observerTokens: [Any] = []
    @State var timeObserver: Any?
    @State var prepareTask: Task<Void, Never>?
    @State var controlsVisible = true
    @State var hideTask: Task<Void, Never>?
    @State var subOptions: [(lang: String, label: String)] = []
    @State var subLang: String = UserDefaults.standard.string(forKey: "subtitleLang") ?? "es"
    @State var showCC = false
    @State var subFontSize: Double = {
        let v = UserDefaults.standard.double(forKey: "subtitleFontSize")
        return v == 0 ? 34 : v
    }()
    @FocusState var playerFocused: Bool
    @FocusState var ccFocused: Bool
    @EnvironmentObject var musicPlayer: Player
    @Environment(\.dismiss) var dismiss
    var currentCue: String {
        cues.first { seconds >= $0.start && seconds <= $0.end }?.text ?? ""
    }
    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.ignoresSafeArea()
            if let avPlayer {
                CleanPlayerView(player: avPlayer)
                    .ignoresSafeArea()
                    .focusable(true)
                    .focused($playerFocused)
                    .modifier(ConditionalMoveCommand(active: !showCC) { direction in
                        showControls()
                        switch direction {
                        case .left: seek(by: -15)
                        case .right: seek(by: 15)
                        default: break
                        }
                    })
                    .onPlayPauseCommand {
                        showControls()
                        if avPlayer.timeControlStatus == .playing { avPlayer.pause() }
                        else { avPlayer.rate = rate }
                    }
            }
            if preparing || prepareFailed {
                VStack(spacing: 24) {
                    if preparing { ProgressView() }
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
                }.padding(.top, 40)
            }
            VStack {
                Spacer()
                if !currentCue.isEmpty {
                    Text(currentCue)
                        .font(.system(size: subFontSize, weight: .semibold))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white)
                        .padding(12)
                        .background(Color.black.opacity(0.7))
                        .cornerRadius(8)
                }
                if controlsVisible {
                HStack(spacing: 24) {
                    Button("⏪ −10 s") { seek(by: -10) }.font(.title3)
                    Button("+30 s ⏩") { seek(by: 30) }.font(.title3)
                    if let next = chapterStarts.first(where: { $0 > seconds + 5 }) {
                        Button("Saltar intro") { seek(to: next) }.font(.title3)
                    } else {
                        Button("+60 s") { seek(by: 60) }.font(.title3)
                    }
                    Button("Velocidad \(rateLabel)") { cycleRate() }.font(.title3)
                    Button(subLang == "off" ? "CC" : "CC \(subLang.uppercased())") {
                        showCC = true; showControls()
                    }.font(.title3)
                    Button("⏹ Cerrar") { savePosition(); avPlayer?.pause(); dismiss() }
                        .font(.title3)
                    Text("◀ ▶ en el vídeo: salto 15 s, mantener = rápido")
                        .font(.caption).foregroundStyle(.white.opacity(0.8))
                }
                .padding(16)
                .background(Color.black.opacity(0.55))
                .cornerRadius(12)
                .padding(.bottom, 24)
                }
            }
        }
        .overlay {
            if showCC {
                VStack(spacing: 18) {
                    Text("Subtítulos").font(.title2.bold()).foregroundStyle(.white)
                    if subOptions.isEmpty {
                        Text("Sin subtítulos junto a este vídeo.")
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    Button(subLang == "off" ? "✓ Desactivados" : "Desactivados") {
                        selectSubtitle("off")
                    }
                    .focused($ccFocused)
                    ForEach(subOptions, id: \.lang) { opt in
                        Button((subLang == opt.lang ? "✓ " : "") + opt.label) {
                            selectSubtitle(opt.lang)
                        }
                    }
                    HStack(spacing: 16) {
                        Text("Letra").foregroundStyle(.white)
                        Button("A−") { setSubFont(subFontSize - 6) }
                        Button("A+") { setSubFont(subFontSize + 6) }
                    }
                    Button("Cerrar") { showCC = false; showControls() }
                }
                .padding(40)
                .background(Color.black.opacity(0.85))
                .cornerRadius(20)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onExitCommand { showCC = false; showControls(); playerFocused = true }
                .onAppear {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        ccFocused = true
                    }
                }
            }
        }
        .onAppear { musicPlayer.pauseForVideo(); start(); playerFocused = true; showControls() }
        .onDisappear {
            hideTask?.cancel(); prepareTask?.cancel()
            savePosition(); avPlayer?.pause(); removeObservers()
            musicPlayer.resumeAfterVideo()
        }
        .onExitCommand { savePosition(); dismiss() }
        .onReceive(NotificationCenter.default.publisher(for: .sleepTimerFired)) { _ in
            savePosition(); avPlayer?.pause(); dismiss()
        }
        .onReceive(NotificationCenter.default.publisher(for: .stopAllVideos)) { _ in
            savePosition(); avPlayer?.pause(); dismiss()
        }
    }
    var rateLabel: String {
        rate == 1 ? "1×" : String(format: "%g×", rate).replacingOccurrences(of: ".", with: ",")
    }
    func showControls() {
        controlsVisible = true
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if !Task.isCancelled {
                controlsVisible = false
                playerFocused = true
            }
        }
    }
    func seek(by delta: Double) { showControls(); seek(to: max(0, seconds + delta)) }
    func seek(to target: Double) {
        avPlayer?.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                       toleranceBefore: .zero, toleranceAfter: .zero)
    }
    func cycleRate() {
        showControls()
        let rates: [Float] = [1, 1.25, 1.5, 2]
        let i = rates.firstIndex(of: rate) ?? 0
        rate = rates[(i + 1) % rates.count]
        UserDefaults.standard.set(rate, forKey: "videoRate")
        if avPlayer?.timeControlStatus == .playing { avPlayer?.rate = rate }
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
        avPlayer = p
        if resumeAt > 5 {
            p.seek(to: CMTime(seconds: resumeAt, preferredTimescale: 600))
        }
        p.play()
        if rate != 1 { p.rate = rate }
        Task {
            if let groups = try? await asset.loadChapterMetadataGroups(bestMatchingPreferredLanguages: ["es", "en"]) {
                chapterStarts = groups.map { $0.timeRange.start.seconds }
                    .filter { $0.isFinite && $0 > 1 }.sorted()
            }
        }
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
            forInterval: CMTime(seconds: 1, preferredTimescale: 600),
            queue: .main) { t in
            seconds = t.seconds
            if rate != 1, p.timeControlStatus == .playing, abs(p.rate - rate) > 0.01 {
                p.rate = rate
            }
            if Int(t.seconds) % 10 == 0 { savePosition() }
        }
        observerTokens.append(NotificationCenter.default.addObserver(
            forName: .AVPlayerItemPlaybackStalled,
            object: item, queue: .main) { _ in
            stallCount += 1
            if stallCount >= 2 {
                item.preferredForwardBufferDuration = 90
                bufferNote = "Red lenta: cargando con más buffer…"
                p.play()
            }
        })
        observerTokens.append(NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item, queue: .main) { _ in
            UserDefaults.standard.set(true, forKey: "watched:" + entry.id)
            UserDefaults.standard.removeObject(forKey: "pos:" + entry.id)
            SharedStore.removeContinue(id: entry.id)
            if let i = siblings.firstIndex(of: entry), i + 1 < siblings.count {
                onNext(siblings[i + 1])
            } else {
                onNext(nil)
            }
        })
        Task { await loadSubtitles() }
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
        showCC = false
        showControls()
        Task { await loadSubtitles() }
    }
    func setSubFont(_ size: Double) {
        subFontSize = min(64, max(22, size))
        UserDefaults.standard.set(subFontSize, forKey: "subtitleFontSize")
        showControls()
    }
    func loadSubtitles() async {
        if !entry.relPath.isEmpty {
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
            if subLang == "off" { cues = []; return }
            // Idioma elegido; si no está, el primero disponible.
            let wanted = subOptions.contains { $0.lang == subLang }
                ? subLang : (subOptions.first?.lang ?? subLang)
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

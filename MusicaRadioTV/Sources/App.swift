import SwiftUI
import AVFoundation
import AVKit

import UIKit

// Reproductor limpio: sin controles nativos permanentes.
// Los controles propios se muestran al pulsar y se ocultan solos.
struct CleanPlayerView: UIViewRepresentable {
    let player: AVPlayer
    func makeUIView(context: Context) -> PlayerLayerUIView {
        let v = PlayerLayerUIView()
        v.playerLayer.player = player
        v.playerLayer.videoGravity = .resizeAspect
        v.backgroundColor = .black
        return v
    }
    func updateUIView(_ uiView: PlayerLayerUIView, context: Context) {
        if uiView.playerLayer.player !== player { uiView.playerLayer.player = player }
    }
}
final class PlayerLayerUIView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

// Música y Radio para Apple TV: FrameAmp (Plex) + Radio Frame + Vídeos YouTube.
// Se compila en GitHub Actions sin firma y se instala/firma con atvloadly.

struct ExitBackModifier: ViewModifier {
    let active: Bool
    let action: () -> Void
    func body(content: Content) -> some View {
        if active { content.onExitCommand { action() } } else { content }
    }
}

struct Station: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var url: String
    var favorite: Bool = false
}

struct PlexItem: Identifiable, Hashable {
    let id: String
    let title: String
    let subtitle: String
    let thumb: String?
    let type: String
    let partKey: String?
    let durationMs: Int
}

struct QueueItem: Identifiable, Hashable {
    var id = UUID()
    let title: String
    let subtitle: String
    let url: URL
    var ratingKey: String? = nil
    var durationMs: Int = 0
    var isRadio: Bool = false
    var podcastKey: String? = nil
    var startAt: Double = 0
    var artworkURL: URL? = nil   // carátula para el reproductor (no para fondos de listas)
}

struct HistoryItem: Codable, Identifiable, Hashable {
    var id: String          // url emisora o ratingKey
    var kind: String        // radio / track
    var title: String
    var subtitle: String
    var url: String
    var date: Double
}

enum History {
    static func load() -> [HistoryItem] {
        guard let d = UserDefaults.standard.data(forKey: "historyItems"),
              let items = try? JSONDecoder().decode([HistoryItem].self, from: d)
        else { return [] }
        return items.sorted { $0.date > $1.date }
    }
    static func record(_ item: HistoryItem) {
        var items = load().filter { $0.id != item.id }
        items.insert(item, at: 0)
        items = Array(items.prefix(30))
        UserDefaults.standard.set(try? JSONEncoder().encode(items), forKey: "historyItems")
    }
}

enum RepeatMode: String, CaseIterable {
    case off, all, one
    var label: String {
        switch self {
        case .off: return "🔁 No"
        case .all: return "🔁 Todo"
        case .one: return "🔂 Una"
        }
    }
}

@MainActor
final class Player: NSObject, ObservableObject, AVPlayerItemMetadataOutputPushDelegate {
    @Published var title = ""
    @Published var subtitle = ""
    @Published var nowPlaying = ""        // metadatos ICY de la radio
    @Published var isPlaying = false
    @Published var black = false
    @Published var currentRatingKey: String?
    @Published var sleepRemaining: Int?   // segundos del temporizador
    @Published var queueItems: [QueueItem] = []
    @Published var currentIndex = 0
    @Published var currentArtworkURL: URL?
    @Published var repeatMode: RepeatMode =
        RepeatMode(rawValue: UserDefaults.standard.string(forKey: "repeatMode") ?? "off") ?? .off
    @Published var shuffleOn = UserDefaults.standard.bool(forKey: "shuffleOn")
    @Published var rate: Float = {
        let v = UserDefaults.standard.float(forKey: "podcastRate")
        return v == 0 ? 1 : v
    }()
    private var originalOrder: [UUID] = []
    private var sleepTask: Task<Void, Never>?
    private var av: AVPlayer?
    private var queue: [QueueItem] = []
    private var index = 0
    private var blackTask: Task<Void, Never>?
    private var timelineTask: Task<Void, Never>?
    var plex: Plex?

    func playQueue(_ items: [QueueItem], start: Int = 0) {
        queue = items; index = start
        originalOrder = items.map { $0.id }
        if shuffleOn { shuffleUpcoming() }
        syncQueue(); playCurrent()
    }
    private func syncQueue() { queueItems = queue; currentIndex = index }
    private func shuffleUpcoming() {
        guard index + 1 < queue.count else { return }
        let head = Array(queue[...index])
        queue = head + Array(queue[(index + 1)...]).shuffled()
    }
    func jump(to i: Int) {
        guard queue.indices.contains(i) else { return }
        index = i; syncQueue(); playCurrent()
    }
    func removeFromQueue(at i: Int) {
        guard queue.indices.contains(i) else { return }
        let wasCurrent = i == index
        queue.remove(at: i)
        if i < index { index -= 1 }
        if queue.isEmpty {
            av?.pause(); isPlaying = false; title = ""; currentArtworkURL = nil
            updateIdleTimer(); syncQueue(); return
        }
        if index >= queue.count { index = queue.count - 1 }
        syncQueue()
        if wasCurrent { playCurrent() }
    }
    func cycleRepeat() {
        repeatMode = repeatMode == .off ? .all : (repeatMode == .all ? .one : .off)
        UserDefaults.standard.set(repeatMode.rawValue, forKey: "repeatMode")
    }
    func toggleShuffle() {
        shuffleOn.toggle()
        UserDefaults.standard.set(shuffleOn, forKey: "shuffleOn")
        if shuffleOn {
            shuffleUpcoming()
        } else {
            let head = Array(queue[...index])
            let rest = Array(queue[(index + 1)...]).sorted {
                (originalOrder.firstIndex(of: $0.id) ?? 0) < (originalOrder.firstIndex(of: $1.id) ?? 0)
            }
            queue = head + rest
        }
        syncQueue()
    }
    func playRadio(_ s: Station) {
        guard let u = URL(string: s.url) else { return }
        UserDefaults.standard.set(s.url, forKey: "lastStationURL")
        queue = [QueueItem(title: s.name, subtitle: "Radio", url: u, isRadio: true)]
        index = 0; originalOrder = queue.map { $0.id }; syncQueue()
        History.record(HistoryItem(id: s.url, kind: "radio", title: s.name,
                                   subtitle: "Radio", url: s.url,
                                   date: Date().timeIntervalSince1970))
        playCurrent()
    }
    private func playCurrent() {
        guard queue.indices.contains(index) else { return }
        reportTimeline(state: "stopped")
        let item = queue[index]
        title = item.title; subtitle = item.subtitle; nowPlaying = ""
        currentArtworkURL = item.artworkURL
        syncQueue()
        if let key = item.ratingKey {
            History.record(HistoryItem(id: key, kind: "track", title: item.title,
                                       subtitle: item.subtitle, url: item.url.absoluteString,
                                       date: Date().timeIntervalSince1970))
        }
        currentRatingKey = item.ratingKey
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        try? AVAudioSession.sharedInstance().setActive(true)
        let avItem = AVPlayerItem(url: item.url)
        if item.isRadio {
            let output = AVPlayerItemMetadataOutput(identifiers: nil)
            output.setDelegate(self, queue: .main)
            avItem.add(output)
        }
        av = AVPlayer(playerItem: avItem)
        if item.startAt > 5 {
            av?.seek(to: CMTime(seconds: item.startAt, preferredTimescale: 600))
        }
        av?.play(); isPlaying = true; updateIdleTimer()
        if item.podcastKey != nil && rate != 1 { av?.rate = rate }
        NotificationCenter.default.removeObserver(self)
        NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime,
            object: avItem, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.finished() }
        }
        scheduleBlack()
        startTimeline()
    }
    func savePodcastPosition() {
        guard let item = queue[safe: index], let key = item.podcastKey else { return }
        let t = av?.currentTime().seconds ?? 0
        if t.isFinite && t > 5 {
            UserDefaults.standard.set(t, forKey: "podpos:" + key)
        }
    }
    func seekBy(_ delta: Double) {
        guard let av else { return }
        let t = av.currentTime().seconds
        av.seek(to: CMTime(seconds: max(0, (t.isFinite ? t : 0) + delta),
                           preferredTimescale: 600))
        savePodcastPosition()
    }
    func cycleRate() {
        let rates: [Float] = [1, 1.25, 1.5, 2]
        rate = rates[((rates.firstIndex(of: rate) ?? 0) + 1) % rates.count]
        UserDefaults.standard.set(rate, forKey: "podcastRate")
        if isPlaying { av?.rate = rate }
    }
    var isPodcast: Bool { queue[safe: index]?.podcastKey != nil }
    private func finished() {
        if let item = queue[safe: index], let key = item.podcastKey {
            UserDefaults.standard.set(true, forKey: "podheard:" + key)
            UserDefaults.standard.removeObject(forKey: "podpos:" + key)
        }
        if let key = queue[safe: index]?.ratingKey { plex?.scrobble(ratingKey: key) }
        if repeatMode == .one { playCurrent(); return }
        if index + 1 < queue.count { next() }
        else if repeatMode == .all && !queue.isEmpty { index = 0; playCurrent() }
        else { isPlaying = false; black = false; updateIdleTimer() }
    }
    // Sin reposo de pantalla mientras suena música/radio/podcast;
    // al parar o pausar se devuelve el comportamiento normal de tvOS.
    func updateIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = isPlaying
    }
    var isRadio: Bool { queue[safe: index]?.isRadio ?? false }
    func elapsedSeconds() -> Double {
        let t = av?.currentTime().seconds ?? 0
        return t.isFinite ? max(0, t) : 0
    }
    func durationSeconds() -> Double {
        let d = av?.currentItem?.duration.seconds ?? 0
        if d.isFinite && d > 0 { return d }
        let ms = queue[safe: index]?.durationMs ?? 0
        return ms > 0 ? Double(ms) / 1000 : 0
    }
    func toggle() {
        if isPlaying {
            savePodcastPosition()
            av?.pause(); isPlaying = false; black = false; blackTask?.cancel()
            updateIdleTimer()
            reportTimeline(state: "paused")
        } else {
            av?.play(); isPlaying = true; scheduleBlack(); updateIdleTimer()
            reportTimeline(state: "playing")
        }
    }
    func next() {
        if index + 1 < queue.count { index += 1; playCurrent() }
        else if repeatMode == .all && !queue.isEmpty { index = 0; playCurrent() }
    }
    func previous() { if index > 0 { index -= 1; playCurrent() } }
    func wake() { black = false; scheduleBlack() }
    func setSleep(minutes: Int?) {
        sleepTask?.cancel(); sleepRemaining = nil
        guard let minutes, minutes > 0 else { return }
        sleepRemaining = minutes * 60
        sleepTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, let left = self.sleepRemaining else { return }
                if left <= 1 {
                    self.sleepRemaining = nil
                    if self.isPlaying { self.toggle() }
                    self.black = false
                    NotificationCenter.default.post(name: .sleepTimerFired, object: nil)
                    return
                }
                self.sleepRemaining = left - 1
            }
        }
    }
    private func scheduleBlack() {
        // Sin pantalla en negro automática en ningún sitio (Plex, Radio, Podcasts).
        // Petición expresa de Eduardo: nunca se programa el apagado.
        blackTask?.cancel()
        black = false
    }
    // Registro de escuchas en Plex: timeline cada 10 s y al pausar/parar.
    private func startTimeline() {
        timelineTask?.cancel()
        guard queue[safe: index]?.ratingKey != nil
                || queue[safe: index]?.podcastKey != nil else { return }
        reportTimeline(state: "playing")
        timelineTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                guard let self, self.isPlaying else { continue }
                self.reportTimeline(state: "playing")
                self.savePodcastPosition()
            }
        }
    }
    private func reportTimeline(state: String) {
        guard let item = queue[safe: index], let key = item.ratingKey, let plex else { return }
        let seconds = av?.currentTime().seconds ?? 0
        let timeMs = seconds.isFinite ? Int(seconds * 1000) : 0
        plex.timeline(ratingKey: key, state: state, timeMs: timeMs, durationMs: item.durationMs)
    }
    // Metadatos ICY (título de la canción en la radio).
    nonisolated func metadataOutput(_ output: AVPlayerItemMetadataOutput,
                                    didOutputTimedMetadataGroups groups: [AVTimedMetadataGroup],
                                    from track: AVPlayerItemTrack?) {
        for group in groups {
            for meta in group.items {
                if let value = meta.stringValue, !value.isEmpty {
                    Task { @MainActor in self.nowPlaying = value }
                }
            }
        }
    }
}

extension Notification.Name {
    static let sleepTimerFired = Notification.Name("sleepTimerFired")
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

@MainActor
final class Plex: ObservableObject {
    @Published var serverURL = UserDefaults.standard.string(forKey: "plexServer") ?? ""
    @Published var token = UserDefaults.standard.string(forKey: "plexToken") ?? ""
    @Published var pinCode = ""
    @Published var status = ""
    private let clientID = "es.edumu.musicaradiotv"
    var connected: Bool { !serverURL.isEmpty && !token.isEmpty }

    private func headers(_ req: inout URLRequest) {
        req.setValue(clientID, forHTTPHeaderField: "X-Plex-Client-Identifier")
        req.setValue("MusicaRadioTV", forHTTPHeaderField: "X-Plex-Product")
        req.setValue("Apple TV", forHTTPHeaderField: "X-Plex-Device")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if !token.isEmpty { req.setValue(token, forHTTPHeaderField: "X-Plex-Token") }
    }
    func saveManual(server: String, token: String) {
        // Basta la IP corta: 192.168.8.50 -> http://192.168.8.50:32400
        var srv = server.trimmingCharacters(in: .whitespaces)
        if !srv.isEmpty && !srv.contains("://") {
            srv = "http://" + srv + (srv.contains(":") ? "" : ":32400")
        }
        serverURL = srv.hasSuffix("/") ? String(srv.dropLast()) : srv
        if !token.trimmingCharacters(in: .whitespaces).isEmpty { self.token = token }
        UserDefaults.standard.set(serverURL, forKey: "plexServer")
        UserDefaults.standard.set(self.token, forKey: "plexToken")
        status = "Guardado"
    }
    func startPIN() async {
        var req = URLRequest(url: URL(string: "https://plex.tv/api/v2/pins")!)
        req.httpMethod = "POST"; headers(&req)
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let code = obj["code"] as? String, let id = obj["id"] as? Int else {
            status = "No se pudo pedir el código"; return
        }
        pinCode = code
        for _ in 0..<60 {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            var r = URLRequest(url: URL(string: "https://plex.tv/api/v2/pins/\(id)")!)
            headers(&r)
            if let (d, _) = try? await URLSession.shared.data(for: r),
               let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
               let t = o["authToken"] as? String, !t.isEmpty {
                token = t; await findServer(); return
            }
        }
        status = "Código caducado, pide otro"
    }
    private func findServer() async {
        var req = URLRequest(url: URL(string: "https://plex.tv/api/v2/resources?includeHttps=1&includeRelay=0")!)
        headers(&req)
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return }
        for res in arr where (res["provides"] as? String)?.contains("server") == true {
            if let t = res["accessToken"] as? String { token = t }
            let conns = res["connections"] as? [[String: Any]] ?? []
            let sorted = conns.sorted { (($0["local"] as? Bool) ?? false) && !(($1["local"] as? Bool) ?? false) }
            for conn in sorted {
                guard let uri = conn["uri"] as? String,
                      let u = URL(string: uri + "/identity") else { continue }
                var probe = URLRequest(url: u); probe.timeoutInterval = 4; headers(&probe)
                if let (_, resp) = try? await URLSession.shared.data(for: probe),
                   (resp as? HTTPURLResponse)?.statusCode == 200 {
                    saveManual(server: uri, token: token); pinCode = ""
                    status = "Conectado a tu Plex"; return
                }
            }
            if let uri = sorted.first?["uri"] as? String {
                saveManual(server: uri, token: token); pinCode = ""
                status = "Conectado a tu Plex"; return
            }
        }
        status = "Cuenta enlazada, pero no veo el servidor"
    }
    func get(_ path: String) async -> [PlexItem] {
        guard connected, let url = URL(string: serverURL + path) else { return [] }
        var req = URLRequest(url: url); headers(&req)
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let mc = root["MediaContainer"] as? [String: Any] else { return [] }
        var rows = (mc["Metadata"] as? [[String: Any]]) ?? (mc["Directory"] as? [[String: Any]]) ?? []
        // /hubs/search devuelve Hub con Metadata dentro.
        if rows.isEmpty, let hubs = mc["Hub"] as? [[String: Any]] {
            rows = hubs.flatMap { ($0["Metadata"] as? [[String: Any]]) ?? [] }
        }
        return rows.map { r in
            let part = ((r["Media"] as? [[String: Any]])?.first?["Part"] as? [[String: Any]])?.first?["key"] as? String
            return PlexItem(id: "\(r["ratingKey"] ?? r["key"] ?? UUID().uuidString)",
                title: r["title"] as? String ?? "?",
                subtitle: (r["parentTitle"] as? String) ?? (r["grandparentTitle"] as? String) ?? "",
                thumb: (r["thumb"] as? String) ?? (r["parentThumb"] as? String) ?? (r["grandparentThumb"] as? String),
                type: r["type"] as? String ?? "",
                partKey: part,
                durationMs: r["duration"] as? Int ?? 0)
        }
    }
    func sections() async -> [PlexItem] {
        await get("/library/sections").filter { $0.type == "artist" }
    }
    func search(_ query: String) async -> [PlexItem] {
        let q = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
        let items = await get("/hubs/search?query=\(q)&limit=50")
        return items.filter { ["artist", "album", "track", "playlist"].contains($0.type) }
    }
    func timeline(ratingKey: String, state: String, timeMs: Int, durationMs: Int) {
        guard connected else { return }
        let path = "/:/timeline?ratingKey=\(ratingKey)&key=%2Flibrary%2Fmetadata%2F\(ratingKey)"
            + "&state=\(state)&time=\(timeMs)&duration=\(durationMs)"
        guard let url = URL(string: serverURL + path) else { return }
        var req = URLRequest(url: url); headers(&req)
        Task { _ = try? await URLSession.shared.data(for: req) }
    }
    func scrobble(ratingKey: String) {
        guard connected,
              let url = URL(string: "\(serverURL)/:/scrobble?key=\(ratingKey)&identifier=com.plexapp.plugins.library")
        else { return }
        var req = URLRequest(url: url); headers(&req)
        Task { _ = try? await URLSession.shared.data(for: req) }
    }
    func streamURL(for item: PlexItem) -> URL? {
        guard let key = item.partKey else { return nil }
        return URL(string: "\(serverURL)\(key)?X-Plex-Token=\(token)")
    }
    func thumbURL(_ item: PlexItem) -> URL? {
        guard let t = item.thumb else { return nil }
        return URL(string: "\(serverURL)\(t)?X-Plex-Token=\(token)")
    }
    // Letra de la pista si el servidor la tiene (stream de letras en la metadata).
    func lyrics(ratingKey: String) async -> String? {
        guard connected,
              let url = URL(string: "\(serverURL)/library/metadata/\(ratingKey)?includeStreams=1")
        else { return nil }
        var req = URLRequest(url: url); headers(&req)
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let mc = root["MediaContainer"] as? [String: Any],
              let meta = (mc["Metadata"] as? [[String: Any]])?.first,
              let media = (meta["Media"] as? [[String: Any]])?.first,
              let part = (media["Part"] as? [[String: Any]])?.first,
              let streams = part["Stream"] as? [[String: Any]] else { return nil }
        // streamType 4 = letras; también por códec lrc/txt.
        let lyric = streams.first {
            ($0["streamType"] as? Int) == 4
                || ["lrc", "txt"].contains(($0["codec"] as? String ?? "").lowercased())
        }
        guard let key = lyric?["key"] as? String,
              let lurl = URL(string: serverURL + key) else { return nil }
        var lreq = URLRequest(url: lurl); headers(&lreq)
        lreq.setValue("text/plain", forHTTPHeaderField: "Accept")
        guard let (ldata, resp) = try? await URLSession.shared.data(for: lreq),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let text = String(data: ldata, encoding: .utf8), !text.isEmpty else { return nil }
        // Quitar marcas de tiempo [mm:ss.xx] del formato LRC.
        let lines = text.components(separatedBy: .newlines).map { line -> String in
            var l = line
            while l.hasPrefix("["), let close = l.firstIndex(of: "]") {
                l = String(l[l.index(after: close)...])
            }
            return l.trimmingCharacters(in: .whitespaces)
        }
        let cleaned = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }
    func queueItem(_ t: PlexItem, fallbackSubtitle: String) -> QueueItem? {
        streamURL(for: t).map {
            QueueItem(title: t.title,
                      subtitle: t.subtitle.isEmpty ? fallbackSubtitle : t.subtitle,
                      url: $0, ratingKey: t.id, durationMs: t.durationMs,
                      artworkURL: thumbURL(t))
        }
    }
    // Comprobación de salud desde la app: el servidor responde en /identity.
    func healthCheck() async -> (ok: Bool, detail: String) {
        guard connected, let url = URL(string: serverURL + "/identity") else {
            return (false, "Sin enlazar")
        }
        var req = URLRequest(url: url); req.timeoutInterval = 5; headers(&req)
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            return code == 200 ? (true, "Responde") : (false, "HTTP \(code)")
        } catch {
            return (false, "No responde")
        }
    }
}

struct EqualizerView: View {
    let playing: Bool
    var body: some View {
        TimelineView(.animation(minimumInterval: 0.12, paused: !playing)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: 4) {
                ForEach(0..<7, id: \.self) { i in
                    let h = playing
                        ? 10 + 22 * abs(sin(t * 2.2 + Double(i) * 0.9))
                        : 6.0
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color.accentColor)
                        .frame(width: 6, height: h)
                }
            }.frame(height: 36)
        }
    }
}

struct ContentView: View {
    @AppStorage("themeMode") var themeMode = "dark"
    @AppStorage("fontScale") var fontScale = "normal"
    @AppStorage("focusMode") var focusMode = false
    @EnvironmentObject var player: Player
    @EnvironmentObject var plex: Plex
    @FocusState private var blackFocused: Bool
    @State var showLyrics = false
    @State var showQueue = false
    @State var showNowPlaying = false
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color.accentColor.opacity(0.14),
                                    Color.clear, Color.accentColor.opacity(0.06)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .ignoresSafeArea()
            TabView {
                HomeView().tabItem { Label("Inicio", systemImage: "house") }
                // Buscador global: desaparece con el modo sin distracciones.
                if !focusMode {
                    GlobalSearchView().tabItem { Label("Buscar", systemImage: "magnifyingglass") }
                }
                PlexView().tabItem { Label("Música Plex", systemImage: "music.note.list") }
                RadioView().tabItem { Label("Radio", systemImage: "radio") }
                VideosView().tabItem { Label("Vídeos", systemImage: "play.rectangle") }
                YouTubeView().tabItem { Label("YouTube", systemImage: "play.tv") }
                PodcastsView().tabItem { Label("Podcasts", systemImage: "mic") }
                TVView().tabItem { Label("TV", systemImage: "tv") }
                DownloadsView().tabItem { Label("Descargas", systemImage: "arrow.down.circle") }
                SettingsView().tabItem { Label("Ajustes", systemImage: "gearshape") }
            }
            .padding(.bottom, (!player.black && !player.title.isEmpty) ? 120 : 0)
            if player.black {
                // Pantalla en negro: ◀ ▶ anterior/siguiente sin encender;
                // cualquier otra tecla (OK, menú…) despierta.
                Color.black.ignoresSafeArea()
                    .focusable(true)
                    .focused($blackFocused)
                    .onMoveCommand { direction in
                        switch direction {
                        case .left:
                            if player.isPodcast { player.seekBy(-30) } else { player.previous() }
                        case .right:
                            if player.isPodcast { player.seekBy(30) } else { player.next() }
                        default: player.wake()
                        }
                    }
                    .onTapGesture { player.wake() }
                    .onExitCommand { player.wake() }
                    .onAppear { blackFocused = true }
            } else if !player.title.isEmpty {
                VStack { Spacer()
                    HStack {
                        EqualizerView(playing: player.isPlaying)
                        Button { showNowPlaying = true } label: {
                            VStack(alignment: .leading) {
                                Text(player.title).font(.headline)
                                Text(player.nowPlaying.isEmpty ? player.subtitle : player.nowPlaying)
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                        if let left = player.sleepRemaining {
                            Text("💤 \(left / 60):\(String(format: "%02d", left % 60))")
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Reproductor") { showNowPlaying = true }
                        if player.currentRatingKey != nil {
                            Button("Letra") { showLyrics = true }
                        }
                        Button(player.repeatMode.label) { player.cycleRepeat() }
                        Button(player.shuffleOn ? "🔀 Sí" : "🔀 No") { player.toggleShuffle() }
                        Button("Cola") { showQueue = true }
                        if player.isPodcast {
                            Button("−30 s") { player.seekBy(-30) }
                            Button("+30 s") { player.seekBy(30) }
                            Button("Velocidad \(player.rate == 1 ? "1×" : String(format: "%g×", player.rate))") {
                                player.cycleRate()
                            }
                        }
                        Button("⏮") { player.previous() }
                        Button(player.isPlaying ? "⏸" : "▶") { player.toggle() }
                        Button("⏭") { player.next() }
                    }.padding().background(.ultraThinMaterial).shadow(radius: 18, y: -4)
                }
            }
        }
        .preferredColorScheme(themeMode == "light" ? .light : (themeMode == "dark" ? .dark : nil))
        .dynamicTypeSize(fontScale == "xlarge" ? .xxLarge : (fontScale == "large" ? .xLarge : .large))
        .onPlayPauseCommand { player.toggle() }
        .fullScreenCover(isPresented: $showNowPlaying) { NowPlayingView() }
        .fullScreenCover(isPresented: $showQueue) {
            QueueView { showQueue = false }
        }
        .fullScreenCover(isPresented: $showLyrics) {
            LyricsView { showLyrics = false }
        }
    }
}

// Cola editable, reutilizada desde la barra y desde el reproductor.
struct QueueView: View {
    @EnvironmentObject var player: Player
    let onClose: () -> Void
    var body: some View {
        VStack(spacing: 16) {
            Text("Cola de reproducción").font(.title)
            if player.queueItems.isEmpty {
                Text("La cola está vacía.").foregroundStyle(.secondary)
            }
            List {
                ForEach(Array(player.queueItems.enumerated()), id: \.element.id) { i, item in
                    HStack {
                        Button {
                            player.jump(to: i); onClose()
                        } label: {
                            HStack {
                                Text(i == player.currentIndex ? "▶" : "\(i + 1).")
                                VStack(alignment: .leading) {
                                    Text(item.title)
                                    if !item.subtitle.isEmpty {
                                        Text(item.subtitle).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        Spacer()
                        Button("Quitar") { player.removeFromQueue(at: i) }
                    }
                    .listRowBackground(i == player.currentIndex
                        ? Color.accentColor.opacity(0.35)
                        : Color.primary.opacity(0.07))
                }
            }
            Button("Cerrar") { onClose() }
        }
        .padding(60)
        .onExitCommand { onClose() }
    }
}

// Letra de la pista actual si el servidor la tiene.
struct LyricsView: View {
    @EnvironmentObject var player: Player
    @EnvironmentObject var plex: Plex
    let onClose: () -> Void
    @State var text: String?
    @State var loading = true
    var body: some View {
        VStack(spacing: 24) {
            Text(player.title).font(.title)
            if loading {
                Text("Buscando letra…").foregroundStyle(.secondary)
            } else if let text {
                ScrollView {
                    Text(text)
                        .font(.title2)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 1100)
                }
            } else {
                Text("Tu servidor no tiene la letra de esta canción.")
                    .foregroundStyle(.secondary)
            }
            Button("Cerrar") { onClose() }
        }
        .padding(60)
        .onExitCommand { onClose() }
        .task {
            if let key = player.currentRatingKey {
                text = await plex.lyrics(ratingKey: key)
            }
            loading = false
        }
    }
}

// Reproductor a pantalla completa estilo Plexamp (§5.1): carátula grande,
// controles mínimos enfocables y cola accesible. Nunca se apaga solo:
// Player mantiene isIdleTimerDisabled mientras suena.
struct NowPlayingView: View {
    @EnvironmentObject var player: Player
    @Environment(\.dismiss) var dismiss
    @State var showQueue = false
    @State var showLyrics = false
    var body: some View {
        ZStack {
            // Fondo difuminado de la carátula SOLO en el reproductor.
            if let url = player.currentArtworkURL {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else { Color.black }
                }
                .ignoresSafeArea()
                .blur(radius: 60)
                .overlay(Color.black.opacity(0.55).ignoresSafeArea())
            } else {
                Color.black.ignoresSafeArea()
            }
            VStack(spacing: 30) {
                if player.title.isEmpty {
                    Text("Nada sonando").font(.largeTitle.bold()).foregroundStyle(.white)
                    Text("Elige música, radio o un podcast y vuelve aquí.")
                        .foregroundStyle(.white.opacity(0.8))
                } else {
                    artwork
                    VStack(spacing: 8) {
                        Text(player.title).font(.largeTitle.bold())
                            .foregroundStyle(.white).lineLimit(2)
                            .multilineTextAlignment(.center)
                        Text(player.nowPlaying.isEmpty ? player.subtitle : player.nowPlaying)
                            .font(.title2).foregroundStyle(.white.opacity(0.85))
                            .lineLimit(2).multilineTextAlignment(.center)
                        if player.isRadio {
                            Text("📻 Radio en directo").foregroundStyle(.white.opacity(0.8))
                        }
                    }
                    if !player.isRadio {
                        TimelineView(.periodic(from: .now, by: 1)) { _ in
                            let elapsed = player.elapsedSeconds()
                            let duration = player.durationSeconds()
                            VStack(spacing: 8) {
                                if duration > 0 {
                                    ProgressView(value: min(elapsed / duration, 1))
                                        .tint(.white)
                                }
                                HStack {
                                    Text(timeLabel(elapsed))
                                    Spacer()
                                    if duration > 0 { Text("-" + timeLabel(max(duration - elapsed, 0))) }
                                }
                                .foregroundStyle(.white.opacity(0.85))
                            }
                            .frame(maxWidth: 900)
                        }
                    }
                    HStack(spacing: 36) {
                        Button(player.shuffleOn ? "🔀" : "🔀") { player.toggleShuffle() }
                            .font(.title).opacity(player.shuffleOn ? 1 : 0.55)
                        Button("⏮") { player.previous() }.font(.largeTitle)
                        Button(player.isPlaying ? "⏸" : "▶") { player.toggle() }
                            .font(.system(size: 72))
                        Button("⏭") { player.next() }.font(.largeTitle)
                        Button(player.repeatMode == .one ? "🔂" : "🔁") { player.cycleRepeat() }
                            .font(.title).opacity(player.repeatMode == .off ? 0.55 : 1)
                    }
                    HStack(spacing: 20) {
                        Button("Cola") { showQueue = true }
                        if player.currentRatingKey != nil {
                            Button("Letra") { showLyrics = true }
                        }
                        if player.isPodcast {
                            Button("−30 s") { player.seekBy(-30) }
                            Button("+30 s") { player.seekBy(30) }
                            Button("Velocidad \(player.rate == 1 ? "1×" : String(format: "%g×", player.rate))") {
                                player.cycleRate()
                            }
                        }
                    }
                    EqualizerView(playing: player.isPlaying)
                }
                Button("Cerrar") { dismiss() }
            }
            .padding(60)
        }
        .onPlayPauseCommand { player.toggle() }
        .onExitCommand { dismiss() }
        .fullScreenCover(isPresented: $showQueue) {
            QueueView { showQueue = false }
        }
        .fullScreenCover(isPresented: $showLyrics) {
            LyricsView { showLyrics = false }
        }
    }
    @ViewBuilder var artwork: some View {
        if let url = player.currentArtworkURL {
            AsyncImage(url: url) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill()
                } else {
                    artworkPlaceholder
                }
            }
            .frame(width: 520, height: 520)
            .clipped()
            .cornerRadius(24)
            .shadow(radius: 30)
        } else {
            artworkPlaceholder
                .frame(width: 520, height: 520)
                .cornerRadius(24)
        }
    }
    @ViewBuilder var artworkPlaceholder: some View {
        ZStack {
            Color.secondary.opacity(0.35)
            Text(player.isRadio ? "📻" : "🎵").font(.system(size: 180))
        }
    }
    func timeLabel(_ seconds: Double) -> String {
        let s = Int(seconds)
        return "\(s / 60):\(String(format: "%02d", s % 60))"
    }
}

extension View {
    // En tvOS no hay scrollContentBackground; fondo liso del sistema según tema.
    func scrollContentBackgroundHiddenIfAvailable() -> some View { self }
}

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
            .navigationTitle("Inicio")
            .task { await load() }
            .toolbar { Button("Recargar") { Task { await load() } } }
            .fullScreenCover(item: $playing) { video in
                VideoPlayerView(entry: video, siblings: siblings) { next in
                    playing = next
                }
            }
            .fullScreenCover(isPresented: Binding(
                get: { ytPlayingURL != nil },
                set: { if !$0 { ytPlayingURL = nil; ytPlaying = nil } })) {
                if let u = ytPlayingURL, let r = ytPlaying {
                    YTPlayerView(url: u, videoId: r.id, base: CleanupAPI.base)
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
                    AsyncImage(url: imageURL) { phase in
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

    // Igual que en la pestaña YouTube: el servicio prepara y luego suena.
    func playYT(_ r: YTResult) async {
        ytStatus = "Preparando vídeo…"
        for _ in 0..<60 {
            do {
                let (_, resp) = try await URLSession.shared.data(
                    from: URL(string: CleanupAPI.base + "/api/play/" + r.id)!)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if code == 206 || code == 200 {
                    ytPlaying = r
                    ytPlayingURL = URL(string: CleanupAPI.base + "/api/play/" + r.id)
                    ytStatus = ""
                    return
                }
            } catch {
                ytStatus = "El descargador no responde en \(CleanupAPI.base)"
                return
            }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
        ytStatus = "Tarda demasiado en preparar el vídeo"
    }

    func load() async {
        continueItems = SharedStore.continueItems()
        history = History.load()
        favorites = RadioView.load().filter { $0.favorite }
        // Salud/firma en paralelo: no retrasa el resto de Inicio.
        Task {
            let report = await HealthAPI.fetch(plex: plex)
            signingExpiresAt = report.signingExpiresAt
        }
        if plex.connected, let sec = await plex.sections().first {
            albums = Array(await plex.get(
                "/library/sections/\(sec.id)/recentlyAdded?type=9").prefix(12))
        } else {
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
        }
        podNew = await Podcasts.newEpisodes()
        var videos = await WebDAV.serviceVideos()
        if videos.isEmpty { videos = await WebDAV.allVideos() }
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
        loaded = true
    }
}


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
                    AsyncImage(url: u) { $0.resizable() } placeholder: { Color.gray }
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

// Buscador global estilo Spotify (§5.1): una consulta busca en Plex,
// vídeos del disco, radio (vía servicio), podcasts (iTunes) y YouTube
// (vía servicio). Resultados agrupados por tipo, cada uno accionable
// como en su pestaña. Si una fuente falla, su grupo lo dice y el resto
// sigue. La pestaña se oculta con el modo sin distracciones.
struct GlobalSearchView: View {
    @AppStorage("focusMode") var focusMode = false
    @EnvironmentObject var plex: Plex
    @EnvironmentObject var player: Player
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
    @State var subs: [PodcastSub] = PodcastStore.load()

    var body: some View {
        NavigationStack {
            List {
                if focusMode {
                    Text("Buscador oculto por el modo sin distracciones. "
                         + "Se quita en Ajustes.")
                        .foregroundStyle(.secondary)
                } else {
                    Section("Buscar en todo") {
                        TextField("Música, vídeo, radio, podcast o YouTube", text: $query)
                            .onSubmit { Task { await search() } }
                        Button(searching ? "Buscando…" : "🔍 Buscar") {
                            Task { await search() }
                        }
                        .disabled(searching)
                        if searching {
                            Text("Buscando en Plex, vídeos, radio, podcasts y YouTube…")
                                .foregroundStyle(.secondary)
                        }
                        if !actionStatus.isEmpty {
                            Text(actionStatus).foregroundStyle(.secondary)
                        }
                    }
                    if !searched.isEmpty && !searching {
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
                        Section("YouTube") {
                            statusText(ytStatus, empty: ytResults.isEmpty)
                            ForEach(ytResults) { ytRow($0) }
                        }
                    }
                }
            }
            .navigationTitle("Buscar")
            .fullScreenCover(item: $playing) { video in
                VideoPlayerView(entry: video, siblings: siblings) { next in
                    playing = next
                }
            }
            .fullScreenCover(isPresented: Binding(
                get: { ytPlayingURL != nil },
                set: { if !$0 { ytPlayingURL = nil; ytPlaying = nil } })) {
                if let u = ytPlayingURL, let r = ytPlaying {
                    YTPlayerView(url: u, videoId: r.id, base: CleanupAPI.base)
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
                AsyncImage(url: u) { $0.resizable() } placeholder: { Color.gray }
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
                    AsyncImage(url: u) { $0.resizable() } placeholder: { Color.gray }
                        .frame(width: 160, height: 90).cornerRadius(8)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(e.name)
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
                    actionStatus = "Emisora guardada en Radio."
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
                        AsyncImage(url: u) { $0.resizable() } placeholder: { Color.gray }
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
            if subs.contains(where: { $0.feed == sub.feed }) {
                Text("Suscrito ✓").foregroundStyle(.secondary)
            } else {
                Button("Suscribirse") {
                    subs.append(sub)
                    PodcastStore.save(subs)
                    actionStatus = "Suscrito a \(sub.name)."
                }
            }
        }
        .listRowBackground(Color.primary.opacity(0.07))
    }

    // Como en YouTube: cabecera y cada acción en su fila enfocable.
    @ViewBuilder func ytRow(_ r: YTResult) -> some View {
        HStack(spacing: 16) {
            AsyncImage(url: URL(string: r.thumbnail)) { $0.resizable() }
                placeholder: { Color.gray }
                .frame(width: 160, height: 90).cornerRadius(8)
            VStack(alignment: .leading) {
                Text(r.title).font(.headline)
                Text("\(r.channel) · \(r.duration / 60):\(String(format: "%02d", r.duration % 60))")
                    .foregroundStyle(.secondary)
            }
        }
        .listRowBackground(Color.primary.opacity(0.07))
        Button("▶ Ver") { Task { await playYT(r) } }
        Button("⬇ Descargar") { Task { await downloadYT(r) } }
        Button("🕐 Después") {
            var later = YouTubeView.loadLater()
            if !later.contains(where: { $0.id == r.id }) {
                later.append(r)
                UserDefaults.standard.set(try? JSONEncoder().encode(later),
                                          forKey: "ytWatchLater")
            }
            actionStatus = "Guardado en Ver después (pestaña YouTube)."
        }
    }

    func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty, !searching else { return }
        searching = true
        searched = q
        actionStatus = ""
        async let plexPart = searchPlex(q)
        async let videoPart = searchVideos(q)
        async let radioPart = searchRadio(q)
        async let podcastPart = searchPodcasts(q)
        async let ytPart = searchYouTube(q)
        let p = await plexPart, v = await videoPart, r = await radioPart
        let pod = await podcastPart, yt = await ytPart
        plexResults = p.0; plexStatus = p.1
        videoResults = v.0; videoStatus = v.1; allVideos = v.2
        radioResults = r.0; radioStatus = r.1
        podcastResults = pod.0; podcastStatus = pod.1
        ytResults = yt.0; ytStatus = yt.1
        searching = false
    }

    func searchPlex(_ q: String) async -> ([PlexItem], String) {
        guard plex.connected else { return ([], "Plex sin enlazar (pestaña Música).") }
        let items = await plex.search(q)
        return (Array(items.prefix(20)), items.isEmpty ? "Sin resultados en Plex." : "")
    }

    func searchVideos(_ q: String) async -> ([DavEntry], String, [DavEntry]) {
        var videos = await WebDAV.serviceVideos()
        if videos.isEmpty { videos = await WebDAV.allVideos() }
        guard !videos.isEmpty else {
            return ([], "Sin acceso a los vídeos: el descargador no responde.", [])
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
        guard var comps = URLComponents(string: CleanupAPI.base + "/api/radio/search")
        else { return ([], "Dirección del descargador no válida.") }
        comps.queryItems = [URLQueryItem(name: "q", value: q)]
        guard let url = comps.url else { return ([], "Dirección no válida.") }
        var req = URLRequest(url: url); req.timeoutInterval = 20
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else {
            return ([], "La radio no respondió (servicio de casa).")
        }
        let stations = arr.compactMap { r -> Station? in
            guard let name = r["name"] as? String, let url = r["url"] as? String,
                  !name.isEmpty, !url.isEmpty else { return nil }
            return Station(name: name, url: url)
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
            return ([], "YouTube no respondió (servicio de casa).")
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
        actionStatus = "Preparando vídeo…"
        for _ in 0..<60 {
            do {
                let (_, resp) = try await URLSession.shared.data(
                    from: URL(string: CleanupAPI.base + "/api/play/" + r.id)!)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if code == 206 || code == 200 {
                    ytPlaying = r
                    ytPlayingURL = URL(string: CleanupAPI.base + "/api/play/" + r.id)
                    actionStatus = ""
                    return
                }
            } catch {
                actionStatus = "El descargador no responde en \(CleanupAPI.base)"
                return
            }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
        actionStatus = "Tarda demasiado en preparar el vídeo"
    }

    func downloadYT(_ r: YTResult) async {
        let quality = UserDefaults.standard.string(forKey: "ytQuality") ?? "1080"
        var req = URLRequest(url: URL(string: CleanupAPI.base + "/api/download")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: [
            "id": r.id, "title": r.title, "quality": quality, "audio": false])
        if let (data, resp) = try? await URLSession.shared.data(for: req),
           (resp as? HTTPURLResponse)?.statusCode == 200,
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           obj["id"] as? String != nil {
            actionStatus = "Descargando «\(r.title)» al disco (mira la pestaña YouTube)."
        } else {
            actionStatus = "El descargador no responde en \(CleanupAPI.base)"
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
    var body: some View {
        List {
            if loading { Text("Cargando…") }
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
            if children.isEmpty && !loading {
                Text("Sin contenido o no se pudo cargar.").foregroundStyle(.secondary)
            }
        }
        .navigationTitle(item.title)
        .task {
            children = await plex.get("/library/metadata/\(item.id)/children")
            loading = false
        }
    }
    @ViewBuilder func label(_ child: PlexItem) -> some View {
        HStack(spacing: 16) {
            if let u = plex.thumbURL(child) {
                AsyncImage(url: u) { $0.resizable() } placeholder: { Color.gray }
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

// Episodios de un podcast desde el buscador global (como en Podcasts).
struct GlobalPodcastDetailView: View {
    let sub: PodcastSub
    @EnvironmentObject var player: Player
    @State var episodes: [PodcastEpisode] = []
    @State var loading = true
    @State var status = ""
    var body: some View {
        List {
            Section {
                HStack(spacing: 16) {
                    if let u = URL(string: sub.artwork), !sub.artwork.isEmpty {
                        AsyncImage(url: u) { $0.resizable() } placeholder: { Color.gray }
                            .frame(width: 80, height: 80).cornerRadius(8)
                    }
                    VStack(alignment: .leading) {
                        Text(sub.name).font(.headline)
                        if !sub.author.isEmpty {
                            Text(sub.author).foregroundStyle(.secondary)
                        }
                    }
                }
                if loading { Text("Cargando episodios…") }
                if !status.isEmpty { Text(status).foregroundStyle(.secondary) }
                if !loading && episodes.isEmpty {
                    Button("Reintentar") { Task { await load() } }
                }
            }
            Section("Episodios") {
                ForEach(episodes.prefix(60)) { ep in
                    let heard = UserDefaults.standard.bool(forKey: "podheard:" + ep.id)
                    let pos = UserDefaults.standard.double(forKey: "podpos:" + ep.id)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(ep.title).font(.headline)
                        HStack(spacing: 12) {
                            if let d = ep.date {
                                Text(d, style: .date).foregroundStyle(.secondary)
                            }
                            if !ep.duration.isEmpty {
                                Text(ep.duration).foregroundStyle(.secondary)
                            }
                            if heard { Text("✓ escuchado").foregroundStyle(.secondary) }
                            else if pos > 5 {
                                Text("▶ seguir en \(Int(pos) / 60) min")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Button(pos > 5 && !heard ? "▶ Seguir" : "▶ Escuchar") {
                            play(ep)
                        }
                    }
                    .listRowBackground(Color.primary.opacity(0.07))
                }
            }
        }
        .navigationTitle(sub.name)
        .task { await load() }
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
                : "\(eps.count) episodios"
        } else {
            status = "No se pudo cargar el feed de este podcast."
        }
        loading = false
    }
}

struct RadioView: View {
    @AppStorage("focusMode") var focusMode = false
    @EnvironmentObject var player: Player
    @State var stations: [Station] = RadioView.load()
    @State var newName = ""
    @State var newURL = ""
    @State var query = ""
    @State var results: [Station] = []
    @State var searching = false
    @State var searchStatus = ""
    @State var searchTask: Task<Void, Never>?
    @FocusState var searchFocused: Bool
    @State var lastURL = UserDefaults.standard.string(forKey: "lastStationURL") ?? ""
    static let defaults = [
        Station(name: "Sednastream 8150", url: "http://az1.sednastream.com/radio/8150/Live"),
        Station(name: "Café del Mar Radio", url: "https://streams.radio.co/se1a320b47/listen"),
    ]
    static func load() -> [Station] {
        if let d = UserDefaults.standard.data(forKey: "stations"),
           let s = try? JSONDecoder().decode([Station].self, from: d) { return s }
        return defaults
    }
    func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(stations), forKey: "stations")
        SharedStore.writeTopShelf()
    }
    var favorites: [Station] { stations.filter { $0.favorite } }
    var others: [Station] { stations.filter { !$0.favorite } }
    func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { searchStatus = "Escribe el nombre de la emisora"; return }
        searching = true; searchStatus = "Buscando «\(q)»…"
        defer { searching = false }
        // Primero por el servicio de casa, que consulta radio-browser.
        let base = CleanupAPI.base
        if var comps = URLComponents(string: base + "/api/radio/search") {
            comps.queryItems = [URLQueryItem(name: "q", value: q)]
            if let url = comps.url {
                var req = URLRequest(url: url); req.timeoutInterval = 20
                do {
                    let (data, resp) = try await URLSession.shared.data(for: req)
                    let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                    if code == 200,
                       let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                    results = arr.compactMap { r in
                        guard let name = r["name"] as? String, let url = r["url"] as? String,
                              !name.isEmpty, !url.isEmpty else { return nil }
                        return Station(name: name, url: url)
                    }
                    searchStatus = results.isEmpty
                        ? "Sin resultados para «\(q)» en el servicio de casa."
                        : "\(results.count) emisoras encontradas para «\(q)»"
                    return
                    }
                    searchStatus = "El servicio respondió HTTP \(code); probando directo…"
                } catch {
                    searchStatus = "Sin respuesta de \(base) (\(error.localizedDescription)); probando directo…"
                }
            }
        }
        for host in ["de1.api.radio-browser.info", "de2.api.radio-browser.info",
                     "all.api.radio-browser.info"] {
        var comps = URLComponents(string: "https://\(host)/json/stations/search")!
        comps.queryItems = [
            URLQueryItem(name: "name", value: q),
            URLQueryItem(name: "limit", value: "30"),
            URLQueryItem(name: "hidebroken", value: "true"),
            URLQueryItem(name: "order", value: "clickcount"),
            URLQueryItem(name: "reverse", value: "true"),
        ]
        var req = URLRequest(url: comps.url!)
        req.timeoutInterval = 15
        req.setValue("MusicaRadioTV/0.3", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            continue
        }
        results = arr.compactMap { r in
            guard let name = r["name"] as? String, !name.isEmpty else { return nil }
            let url = (r["url_resolved"] as? String) ?? (r["url"] as? String) ?? ""
            guard !url.isEmpty else { return nil }
            let country = r["country"] as? String ?? ""
            return Station(name: country.isEmpty ? name : "\(name) (\(country))", url: url)
        }
        searchStatus = results.isEmpty
            ? "Sin resultados para «\(q)». Prueba con menos palabras."
            : "\(results.count) emisoras encontradas"
        return
        }
        results = []
        searchStatus = "No se pudo buscar: revisa la conexión e inténtalo otra vez."
    }
    @ViewBuilder func stationRow(_ s: Station) -> some View {
        HStack {
            Button {
                player.playRadio(s); lastURL = s.url
            } label: {
                HStack {
                    Text(s.name)
                    if s.url == lastURL {
                        Text("· última").foregroundStyle(.secondary)
                    }
                }
            }
            Spacer()
            Button(s.favorite ? "★" : "☆") {
                if let i = stations.firstIndex(where: { $0.id == s.id }) {
                    stations[i].favorite.toggle(); save()
                }
            }
        }
    }
    var body: some View {
        NavigationStack {
            List {
                if !focusMode {
                Section("Buscar emisora") {
                    TextField("Nombre de la emisora", text: $query)
                        .focused($searchFocused)
                        .onSubmit { Task { await search() } }
                        .onChange(of: query) { _, _ in
                            // Busca solo al dejar de teclear, sin depender del botón.
                            searchTask?.cancel()
                            let q = query.trimmingCharacters(in: .whitespaces)
                            guard q.count >= 2 else { return }
                            searchTask = Task {
                                try? await Task.sleep(nanoseconds: 1_200_000_000)
                                if !Task.isCancelled { await search() }
                            }
                        }
                        .onChange(of: searchFocused) { _, focused in
                            if !focused
                                && !query.trimmingCharacters(in: .whitespaces).isEmpty
                                && results.isEmpty && !searching {
                                Task { await search() }
                            }
                        }
                    Button(searching ? "Buscando…" : "🔍 Buscar") { Task { await search() } }
                    if !searchStatus.isEmpty {
                        Text(searchStatus).font(.headline)
                    }
                    ForEach(results) { s in
                        HStack {
                            Button(s.name) { player.playRadio(s); lastURL = s.url }
                            Spacer()
                            Button("Guardar") {
                                if !stations.contains(where: { $0.url == s.url }) {
                                    stations.append(s); save()
                                }
                            }
                        }
                    }
                }
                if !favorites.isEmpty {
                    Section("Favoritas") {
                        ForEach(favorites) { stationRow($0) }
                    }
                }
                Section("Emisoras") {
                    ForEach(others) { stationRow($0) }
                        .onDelete { offsets in
                            let ids = offsets.map { others[$0].id }
                            stations.removeAll { ids.contains($0.id) }; save()
                        }
                }
                Section("Añadir emisora a mano") {
                    TextField("Nombre", text: $newName)
                    TextField("URL del stream", text: $newURL)
                    Button("Guardar") {
                        guard !newName.isEmpty, !newURL.isEmpty else { return }
                        stations.append(Station(name: newName, url: newURL))
                        newName = ""; newURL = ""; save()
                    }
                }
                }
            }.navigationTitle("Radio")
        }
    }
}

// MARK: - Datos compartidos con la extensión Top Shelf

struct ContinueItem: Codable, Identifiable, Hashable {
    var id: String        // href del vídeo
    var name: String
    var position: Double
    var duration: Double
    var updated: Double
}

enum SharedStore {
    static let suite = "group.es.edumu.musicaradiotv"
    static func continueItems() -> [ContinueItem] {
        guard let d = UserDefaults.standard.data(forKey: "continueItems"),
              let items = try? JSONDecoder().decode([ContinueItem].self, from: d)
        else { return [] }
        return items.sorted { $0.updated > $1.updated }
    }
    static func recordContinue(_ item: ContinueItem) {
        var items = continueItems().filter { $0.id != item.id }
        if item.position > 5 && (item.duration <= 0 || item.position < item.duration - 30) {
            items.insert(item, at: 0)
        }
        items = Array(items.prefix(20))
        UserDefaults.standard.set(try? JSONEncoder().encode(items), forKey: "continueItems")
        writeTopShelf()
    }
    static func removeContinue(id: String) {
        let items = continueItems().filter { $0.id != id }
        UserDefaults.standard.set(try? JSONEncoder().encode(items), forKey: "continueItems")
        writeTopShelf()
    }
    // JSON en el contenedor compartido para la extensión Top Shelf.
    static func writeTopShelf() {
        let defaults = UserDefaults(suiteName: suite)
        let stations = RadioView.load().filter { $0.favorite }
            .map { ["name": $0.name, "url": $0.url] }
        let videos = continueItems().prefix(10)
            .map { ["name": $0.name, "id": $0.id] }
        let payload: [String: Any] = ["favorites": stations, "continue": Array(videos)]
        if let data = try? JSONSerialization.data(withJSONObject: payload) {
            defaults?.set(data, forKey: "topShelf")
        }
    }
}

// MARK: - Vídeos YouTube del disco del router (WebDAV)

struct DavEntry: Identifiable, Hashable {
    let id: String        // href o ruta relativa en el disco
    let name: String
    let isDir: Bool
    var modified: String = ""
    var relPath: String = ""   // ruta en Videos/Youtube si viene del descargador
    var channel: String = ""
    var thumb: String = ""     // miniatura si el servicio la da en /api/videos
    var serviceWatched: Bool = false
    var servicePosition: Double = 0
    var serviceDuration: Double = 0
    var url: URL { URL(string: id) ?? URL(string: "http://invalid")! }
    var isWatched: Bool {
        serviceWatched || UserDefaults.standard.bool(forKey: "watched:" + id)
    }
    // 0…1 si se sabe por dónde va (local o del servicio); nil si no.
    var progressFraction: Double? {
        let pos = max(UserDefaults.standard.double(forKey: "pos:" + id), servicePosition)
        guard pos > 5, serviceDuration > 0 else { return nil }
        return min(pos / serviceDuration, 1)
    }
    var thumbnailURL: URL? {
        if !thumb.isEmpty {
            if thumb.hasPrefix("http") { return URL(string: thumb) }
            return URL(string: CleanupAPI.base + (thumb.hasPrefix("/") ? thumb : "/" + thumb))
        }
        // Sin campo en /api/videos: se pide la miniatura junto al vídeo.
        // Si el servicio aún no tiene ese endpoint, la tarjeta pone un icono.
        guard !relPath.isEmpty,
              var comps = URLComponents(string: CleanupAPI.base + "/api/videos/thumbnail")
        else { return nil }
        comps.queryItems = [URLQueryItem(name: "path", value: relPath)]
        return comps.url
    }
    var playbackURL: URL {
        if !relPath.isEmpty {
            var comps = URLComponents(string: CleanupAPI.base + "/api/videos/stream")!
            comps.queryItems = [URLQueryItem(name: "path", value: relPath)]
            return comps.url!
        }
        return WebDAV.absolute(self)
    }
}

final class DavParser: NSObject, XMLParserDelegate {
    var entries: [DavEntry] = []
    private var href = ""
    private var inHref = false
    private var isDir = false
    private var modified = ""
    private var inModified = false
    func parse(_ data: Data) -> [DavEntry] {
        let p = XMLParser(data: data); p.delegate = self; p.parse()
        return entries
    }
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String]) {
        let tag = elementName.lowercased()
        if tag.hasSuffix("response") { href = ""; isDir = false; modified = "" }
        if tag.hasSuffix("href") { inHref = true }
        if tag.hasSuffix("getlastmodified") { inModified = true }
        if tag.hasSuffix("collection") { isDir = true }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inHref { href += string }
        if inModified { modified += string }
    }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?) {
        let tag = elementName.lowercased()
        if tag.hasSuffix("href") { inHref = false }
        if tag.hasSuffix("getlastmodified") { inModified = false }
        if tag.hasSuffix("response"), !href.isEmpty {
            let clean = href.trimmingCharacters(in: .whitespacesAndNewlines)
            let decoded = clean.removingPercentEncoding ?? clean
            let name = decoded.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                .split(separator: "/").last.map(String.init) ?? decoded
            entries.append(DavEntry(id: clean, name: name, isDir: isDir,
                                    modified: modified.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
    }
}

enum WebDAV {
    static var base: String {
        let v = UserDefaults.standard.string(forKey: "davBase") ?? ""
        return v.isEmpty ? "http://192.168.8.1:6008/disk1_part1/Videos/Youtube/" : v
    }
    static func request(_ url: URL, method: String) -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = method
        let user = UserDefaults.standard.string(forKey: "davUser") ?? ""
        let pass = UserDefaults.standard.string(forKey: "davPass") ?? ""
        if !user.isEmpty {
            let cred = Data("\(user):\(pass)".utf8).base64EncodedString()
            req.setValue("Basic \(cred)", forHTTPHeaderField: "Authorization")
        }
        return req
    }
    static func list(_ url: URL) async -> [DavEntry] {
        var req = request(url, method: "PROPFIND")
        req.setValue("1", forHTTPHeaderField: "Depth")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 207 else { return [] }
        let all = DavParser().parse(data)
        // La primera entrada es la propia carpeta.
        return Array(all.dropFirst()).sorted {
            $0.isDir != $1.isDir ? $0.isDir : $0.name.localizedCompare($1.name) == .orderedAscending
        }
    }
    static let videoExt = ["mp4", "m4v", "mov", "mkv", "webm", "avi"]
    static func isVideo(_ e: DavEntry) -> Bool {
        !e.isDir && videoExt.contains((e.name as NSString).pathExtension.lowercased())
    }
    // Todos los vídeos, entrando en canal/Season 01 (recursivo limitado).
    static func allVideos() async -> [DavEntry] {
        var videos: [DavEntry] = []
        var queue: [(URL, Int)] = [(URL(string: base)!, 0)]
        var visited = Set<String>()
        while !queue.isEmpty && visited.count < 200 {
            let (url, depth) = queue.removeFirst()
            guard visited.insert(url.absoluteString).inserted else { continue }
            for entry in await list(url) {
                if isVideo(entry) { videos.append(entry) }
                else if entry.isDir && depth < 3 { queue.append((absolute(entry), depth + 1)) }
            }
        }
        return videos
    }
    // Vídeos desde el descargador de casa: ya conoce las credenciales del
    // disco y entra en Season 01. Sin teclear nada en la tele.
    static func serviceVideos() async -> [DavEntry] {
        guard let u = URL(string: CleanupAPI.base + "/api/videos"),
              let (data, resp) = try? await URLSession.shared.data(from: u),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arr = obj["videos"] as? [[String: Any]] else { return [] }
        return arr.compactMap { v in
            guard let path = v["path"] as? String, !path.isEmpty else { return nil }
            let parts = path.split(separator: "/").map(String.init)
            return DavEntry(id: path, name: v["name"] as? String ?? parts.last ?? path,
                            isDir: false, modified: v["modified"] as? String ?? "",
                            relPath: path,
                            channel: (v["channel"] as? String)
                                ?? (parts.count > 1 ? parts[0] : "Sin canal"),
                            thumb: (v["thumbnail"] as? String) ?? (v["thumb"] as? String)
                                ?? (v["image"] as? String) ?? (v["poster"] as? String) ?? "",
                            serviceWatched: v["watched"] as? Bool ?? false,
                            servicePosition: (v["position"] as? NSNumber)?.doubleValue ?? 0,
                            serviceDuration: (v["duration"] as? NSNumber)?.doubleValue ?? 0)
        }.sorted { ($0.channel, $0.name) < ($1.channel, $1.name) }
    }
    // Vídeos nuevos desde la última foto guardada. La primera vez no avisa.
    static func checkNews() async -> [DavEntry] {
        var current = await serviceVideos()
        if current.isEmpty { current = await allVideos() }
        guard !current.isEmpty else { return [] }
        let known = UserDefaults.standard.stringArray(forKey: "knownVideoIDs")
        UserDefaults.standard.set(current.map { $0.id }, forKey: "knownVideoIDs")
        guard let known else { return [] }
        let knownSet = Set(known)
        return current.filter { !knownSet.contains($0.id) }
    }
    static func absolute(_ entry: DavEntry) -> URL {
        if entry.id.hasPrefix("http") { return entry.url }
        let baseURL = URL(string: base)!
        let origin = "\(baseURL.scheme ?? "http")://\(baseURL.host ?? "")"
            + (baseURL.port.map { ":\($0)" } ?? "")
        return URL(string: origin + (entry.id.hasPrefix("/") ? entry.id : "/" + entry.id))!
    }
}

struct VideosView: View {
    @AppStorage("focusMode") var focusMode = false
    @State var path: [DavEntry] = []
    @State var entries: [DavEntry] = []
    @State var loading = false
    @State var playing: DavEntry?
    @State var siblings: [DavEntry] = []
    @State var query = ""
    @State var searchResults: [DavEntry] = []
    @State var searching = false
    @State var continueItems: [ContinueItem] = SharedStore.continueItems()
    @State var newVideos: [DavEntry] = []
    @State var serviceVideos: [DavEntry] = []
    @State var loadNote = ""
    @State var ytNew: [YTResult] = []
    @State var openChannel: String?
    @State var lastChannel: String?
    // Panel de detalle a la derecha: sigue al vídeo enfocado en la lista.
    @FocusState var focusedVideoID: String?
    @FocusState var focusedContinueID: String?
    @State var detailVideo: DavEntry?
    @State var descriptionText = ""
    @State var descriptionNote = ""
    @State var descriptionLoading = false
    @State var descriptionCache: [String: String] = [:]
    let videoExt = ["mp4", "m4v", "mov", "mkv", "webm", "avi"]
    var channels: [String] {
        Array(Set(serviceVideos.map { $0.channel })).sorted()
    }
    var currentURL: URL {
        if let last = path.last { return WebDAV.absolute(last) }
        return URL(string: WebDAV.base)!
    }
    func goBack() {
        if openChannel != nil {
            openChannel = nil
        } else if !path.isEmpty {
            path.removeLast()
            Task { await load() }
        }
    }
    var inFolder: Bool { openChannel != nil || !path.isEmpty }
    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
            HStack(alignment: .top, spacing: 28) {
            List {
                if !newVideos.isEmpty && path.isEmpty && openChannel == nil {
                    Section("🆕 \(newVideos.count) vídeos nuevos") {
                        ForEach(newVideos) { e in entryRow(e) }
                    }
                }
                if !focusMode && openChannel == nil && path.isEmpty {
                Section("Buscar") {
                    TextField("Canal o título", text: $query)
                        .onSubmit { Task { await search() } }
                    if searching { Text("Buscando…") }
                    if !searchResults.isEmpty {
                        Button("Limpiar búsqueda") { searchResults = []; query = "" }
                        ForEach(searchResults) { e in entryRow(e) }
                    }
                }
                }
                if path.isEmpty && openChannel == nil && !continueItems.isEmpty && searchResults.isEmpty {
                    Section("Continuar viendo") {
                        ForEach(continueItems) { item in
                            Button {
                                let entry = DavEntry(id: item.id, name: item.name, isDir: false,
                                                     relPath: item.id.hasPrefix("http") || item.id.hasPrefix("/") ? "" : item.id)
                                siblings = [entry]
                                playing = entry
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(item.name)
                                    if item.duration > 0 {
                                        ProgressView(value: min(item.position / item.duration, 1))
                                    }
                                    Text("▶ seguir en \(Int(item.position) / 60) min")
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .focused($focusedContinueID, equals: item.id)
                        }
                    }
                }
                if !path.isEmpty {
                    Button("‹ Volver") { goBack() }
                }
                if loading { Text("Cargando…") }
                if !loadNote.isEmpty && path.isEmpty {
                    Text(loadNote).foregroundStyle(.secondary)
                }
                if path.isEmpty && !serviceVideos.isEmpty && searchResults.isEmpty {
                    if let openChannel {
                        Button("‹ Volver a canales") { goBack() }
                        Section(openChannel) {
                            ForEach(serviceVideos.filter { $0.channel == openChannel }) { e in
                                entryRow(e)
                            }
                        }
                    } else {
                        Section("Canales") {
                            ForEach(channels, id: \.self) { channel in
                                Button {
                                    lastChannel = channel
                                    openChannel = channel
                                } label: {
                                    HStack {
                                        Text("📁 \(channel)")
                                        Spacer()
                                        Text("\(serviceVideos.filter { $0.channel == channel }.count) vídeos")
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .id("channel:" + channel)
                            }
                        }
                    }
                } else {
                    if entries.isEmpty && !loading && serviceVideos.isEmpty {
                        Text("Sin vídeos o sin acceso. Revisa que el descargador de casa "
                             + "responde y que el disco está configurado en su página.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(entries) { e in entryRow(e) }
                }
            }
            .frame(maxWidth: .infinity)
            detailPanel
                .frame(width: 640)
            }
            .padding(.horizontal, 24)
            .navigationTitle(openChannel ?? path.last?.name ?? "Vídeos")
            .modifier(ExitBackModifier(active: inFolder) { goBack() })
            .onChange(of: focusedVideoID) { _, id in
                guard let id else { return }
                let all = serviceVideos + searchResults + newVideos + entries
                if let e = all.first(where: { $0.id == id }) { detailVideo = e }
            }
            .onChange(of: focusedContinueID) { _, id in
                guard let id,
                      let item = continueItems.first(where: { $0.id == id })
                else { return }
                detailVideo = serviceVideos.first(where: { $0.id == id })
                    ?? DavEntry(id: item.id, name: item.name, isDir: false,
                                relPath: item.id.hasPrefix("http") || item.id.hasPrefix("/") ? "" : item.id,
                                servicePosition: item.position,
                                serviceDuration: item.duration)
            }
            .onChange(of: detailVideo?.id) { _, _ in
                if let e = detailVideo { Task { await loadDescription(e) } }
            }
            .onChange(of: openChannel) { _, v in
                if let v, let first = serviceVideos.first(where: { $0.channel == v }) {
                    detailVideo = first
                }
                if v == nil, let lastChannel {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        proxy.scrollTo("channel:" + lastChannel, anchor: .center)
                    }
                }
            }
            .task { await load() }
            .toolbar {
                Button("Recargar") { Task { await load() } }
            }
            .fullScreenCover(item: $playing) { video in
                VideoPlayerView(entry: video, siblings: siblings) { next in
                    playing = next
                }
            }
            }
        }
    }

    // Panel a la derecha de la lista: miniatura, datos y descripción
    // completa del vídeo enfocado. Fondo liso, sin carátula de fondo.
    @ViewBuilder var detailPanel: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let e = detailVideo {
                AsyncImage(url: e.thumbnailURL) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        ZStack {
                            Color.gray.opacity(0.25)
                            Image(systemName: "play.rectangle")
                                .font(.system(size: 72))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(width: 592, height: 333)
                .clipped()
                .cornerRadius(16)
                Text((e.name as NSString).deletingPathExtension)
                    .font(.title2.bold())
                    .lineLimit(3)
                VStack(alignment: .leading, spacing: 6) {
                    if !e.channel.isEmpty {
                        Text(e.channel).font(.headline)
                            .foregroundStyle(.secondary)
                    }
                    if let date = Self.prettyDate(e.modified) {
                        Text(date).foregroundStyle(.secondary)
                    }
                    if e.serviceDuration > 0 {
                        Text("Duración: \(Self.prettyDuration(e.serviceDuration))")
                            .foregroundStyle(.secondary)
                    }
                    if e.isWatched {
                        Text("✓ Visto").foregroundStyle(.secondary)
                    } else if let frac = e.progressFraction {
                        Text("▶ Vas por el \(Int(frac * 100)) %")
                            .foregroundStyle(.secondary)
                        ProgressView(value: frac)
                    }
                }
                Divider()
                if descriptionLoading {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Cargando descripción…")
                            .foregroundStyle(.secondary)
                    }
                } else if !descriptionText.isEmpty {
                    ScrollView {
                        Text(descriptionText)
                            .font(.body)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .focusable(true)
                } else {
                    Text(descriptionNote.isEmpty
                         ? "Sin descripción junto a este vídeo."
                         : descriptionNote)
                        .foregroundStyle(.secondary)
                }
            } else {
                Spacer()
                Image(systemName: "play.rectangle")
                    .font(.system(size: 72))
                    .foregroundStyle(.secondary)
                Text("Selecciona un vídeo y aquí verás su descripción.")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                Spacer()
            }
        }
        .padding(24)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(.ultraThinMaterial)
        .cornerRadius(20)
    }
    static func prettyDate(_ raw: String) -> String? {
        guard !raw.isEmpty else { return nil }
        let inFmt = DateFormatter()
        inFmt.locale = Locale(identifier: "en_US_POSIX")
        inFmt.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let date = inFmt.date(from: raw) else { return raw }
        let outFmt = DateFormatter()
        outFmt.locale = Locale(identifier: "es_ES")
        outFmt.dateStyle = .medium
        outFmt.timeStyle = .none
        return outFmt.string(from: date)
    }
    static func prettyDuration(_ seconds: Double) -> String {
        let total = Int(seconds)
        let h = total / 3600, m = (total % 3600) / 60, sec = total % 60
        return h > 0 ? "\(h) h \(m) min" : "\(m) min \(sec) s"
    }
    // Descripción del vídeo enfocado: del servicio de casa si viene de
    // ahí; si no, el .txt/.description junto al vídeo por WebDAV.
    func loadDescription(_ e: DavEntry) async {
        if let cached = descriptionCache[e.id] {
            descriptionText = cached
            descriptionNote = ""
            descriptionLoading = false
            return
        }
        descriptionText = ""
        descriptionNote = ""
        descriptionLoading = true
        // Pequeña espera: al recorrer la lista no se pide cada vídeo.
        try? await Task.sleep(nanoseconds: 250_000_000)
        guard detailVideo?.id == e.id else { return }
        var text = ""
        var note = ""
        if !e.relPath.isEmpty,
           var comps = URLComponents(string: CleanupAPI.base + "/api/videos/description") {
            comps.queryItems = [URLQueryItem(name: "path", value: e.relPath)]
            if let url = comps.url,
               let (data, resp) = try? await URLSession.shared.data(from: url) {
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                if code == 200 {
                    text = (obj?["description"] as? String) ?? ""
                } else if code != 404 {
                    note = (obj?["error"] as? String)
                        ?? "No se pudo cargar la descripción."
                }
            } else {
                note = "El descargador de casa no responde."
            }
        } else {
            let stem = (WebDAV.absolute(e).absoluteString as NSString)
                .deletingPathExtension
            for suffix in [".txt", ".description"] {
                guard let url = URL(string: stem + suffix) else { continue }
                let req = WebDAV.request(url, method: "GET")
                if let (data, resp) = try? await URLSession.shared.data(for: req),
                   (resp as? HTTPURLResponse)?.statusCode == 200,
                   let t = String(data: data, encoding: .utf8),
                   !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    text = t.trimmingCharacters(in: .whitespacesAndNewlines)
                    break
                }
            }
        }
        guard detailVideo?.id == e.id else { return }
        descriptionLoading = false
        if !text.isEmpty {
            descriptionCache[e.id] = text
            descriptionText = text
        } else {
            descriptionNote = note
        }
    }

    @ViewBuilder func entryRow(_ e: DavEntry) -> some View {
        if e.isDir {
            Button("📁 \(e.name)") {
                searchResults = []
                path.append(e)
                Task { await load() }
            }
        } else if videoExt.contains((e.name as NSString).pathExtension.lowercased()) {
            Button {
                if !e.relPath.isEmpty {
                    siblings = serviceVideos.filter { $0.channel == e.channel }
                } else {
                    siblings = entries.filter {
                        !$0.isDir && videoExt.contains(($0.name as NSString).pathExtension.lowercased())
                    }
                }
                if !siblings.contains(e) { siblings = [e] }
                playing = e
            } label: {
                HStack {
                    Text(e.name).lineLimit(2)
                    Spacer()
                    if e.isWatched {
                        Text("✓ visto").foregroundStyle(.secondary)
                    } else if UserDefaults.standard.double(forKey: "pos:" + e.id) > 5 {
                        Text("▶ seguir").foregroundStyle(.secondary)
                    }
                }
            }
            .focused($focusedVideoID, equals: e.id)
        }
    }
    static func fold(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
    }
    // Búsqueda recursiva limitada (canales y sus vídeos), sin tildes.
    func search() async {
        let q = VideosView.fold(query.trimmingCharacters(in: .whitespaces))
        guard !q.isEmpty else { return }
        searching = true; defer { searching = false }
        if serviceVideos.isEmpty { serviceVideos = await WebDAV.serviceVideos() }
        if !serviceVideos.isEmpty {
            searchResults = Array(serviceVideos.filter {
                VideosView.fold($0.name).contains(q)
                    || VideosView.fold($0.channel).contains(q)
            }.prefix(100))
            detailVideo = searchResults.first
            return
        }
        let all = await WebDAV.allVideos()
        searchResults = Array(all.filter {
            VideosView.fold($0.name).contains(q) || VideosView.fold($0.id).contains(q)
        }.prefix(100))
        detailVideo = searchResults.first
    }
    func load() async {
        loading = true
        if path.isEmpty {
            serviceVideos = await WebDAV.serviceVideos()
            if serviceVideos.isEmpty {
                loadNote = "El descargador no responde; probando el disco directo…"
                entries = await WebDAV.list(currentURL)
            } else {
                loadNote = "\(serviceVideos.count) vídeos en \(channels.count) canales"
                entries = []
            }
            newVideos = await WebDAV.checkNews()
        } else {
            entries = await WebDAV.list(currentURL)
        }
        continueItems = SharedStore.continueItems()
        if detailVideo == nil {
            detailVideo = newVideos.first
                ?? continueItems.first.flatMap { item in
                    serviceVideos.first(where: { $0.id == item.id })
                }
        }
        loading = false
    }
}

struct Cue: Identifiable {
    let id = UUID()
    let start: Double
    let end: Double
    let text: String
}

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
                    .onMoveCommand { direction in
                        showControls()
                        switch direction {
                        case .left: seek(by: -15)
                        case .right: seek(by: 15)
                        default: break
                        }
                    }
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
                .onExitCommand { showCC = false; showControls() }
            }
        }
        .onAppear { start(); playerFocused = true; showControls() }
        .onDisappear {
            hideTask?.cancel(); prepareTask?.cancel()
            savePosition(); avPlayer?.pause(); removeObservers()
        }
        .onExitCommand { savePosition(); dismiss() }
        .onReceive(NotificationCenter.default.publisher(for: .sleepTimerFired)) { _ in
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
    func startPlayer(resumeAt: Double) {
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
    func parseCues(_ text: String) -> [Cue] {
        var result: [Cue] = []
        let blocks = text.replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n\n")
        for block in blocks {
            let lines = block.split(separator: "\n").map(String.init)
            guard let timing = lines.first(where: { $0.contains("-->") }) else { continue }
            let parts = timing.components(separatedBy: "-->")
            guard parts.count == 2 else { continue }
            let start = parseTime(parts[0]), end = parseTime(parts[1])
            let body = lines.filter { !$0.contains("-->") && Int($0) == nil }
                .joined(separator: "\n")
            if !body.isEmpty {
                result.append(Cue(start: start, end: end, text: body))
            }
        }
        return result
    }
    func parseTime(_ s: String) -> Double {
        let clean = s.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: ",", with: ".")
            .split(separator: " ").first.map(String.init) ?? "0"
        let parts = clean.split(separator: ":").compactMap { Double($0) }
        if parts.count == 3 { return parts[0] * 3600 + parts[1] * 60 + parts[2] }
        if parts.count == 2 { return parts[0] * 60 + parts[1] }
        return parts.first ?? 0
    }
}


extension VideoPlayerView {
    static func parseCuesStatic(_ text: String) -> [Cue] {
        var result: [Cue] = []
        func parseTime(_ s: String) -> Double {
            let clean = s.trimmingCharacters(in: .whitespaces)
                .replacingOccurrences(of: ",", with: ".")
                .split(separator: " ").first.map(String.init) ?? "0"
            let parts = clean.split(separator: ":").compactMap { Double($0) }
            if parts.count == 3 { return parts[0] * 3600 + parts[1] * 60 + parts[2] }
            if parts.count == 2 { return parts[0] * 60 + parts[1] }
            return parts.first ?? 0
        }
        let blocks = text.replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n\n")
        for block in blocks {
            let lines = block.split(separator: "\n").map(String.init)
            guard let timing = lines.first(where: { $0.contains("-->") }) else { continue }
            let parts = timing.components(separatedBy: "-->")
            guard parts.count == 2 else { continue }
            let body = lines.filter { !$0.contains("-->") && Int($0) == nil }
                .joined(separator: "\n")
            if !body.isEmpty {
                result.append(Cue(start: parseTime(parts[0]),
                                  end: parseTime(parts[1]), text: body))
            }
        }
        return result
    }
}

// MARK: - Limpiar vistos y duplicados (borrado solo tras lista y confirmación)

enum CleanupAPI {
    static var base: String {
        // Normaliza lo guardado: sin barra final, con http:// si falta.
        var v = (UserDefaults.standard.string(forKey: "ytdlBase") ?? "")
            .trimmingCharacters(in: .whitespaces)
        while v.hasSuffix("/") { v.removeLast() }
        if v.isEmpty { return "http://192.168.8.165:8090" }
        if !v.contains("://") { v = "http://" + v }
        return v
    }
    static func fmtSize(_ bytes: Double?) -> String {
        guard let bytes else { return "tamaño desconocido" }
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
    static func get(_ path: String) async -> [String: Any]? {
        guard let u = URL(string: base + path),
              let (data, _) = try? await URLSession.shared.data(from: u)
        else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
    static func post(_ path: String, _ payload: [String: Any]) async -> [String: Any]? {
        var req = URLRequest(url: URL(string: base + path)!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        guard let (data, _) = try? await URLSession.shared.data(for: req)
        else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
    // Devuelve (entradas borradas tal como se enviaron, bytes liberados, error, fallos).
    static func delete(paths: [String]) async -> (Set<String>, Double, String?, Int) {
        guard let o = await post("/api/videos/delete",
                                 ["paths": paths, "confirm": true]) else {
            return ([], 0, "El descargador no responde en \(base)", 0)
        }
        if let e = o["error"] as? String { return ([], 0, e, 0) }
        let deleted = (o["deleted"] as? [[String: Any]]) ?? []
        let failed = (o["failed"] as? [[String: Any]]) ?? []
        return (Set(deleted.compactMap { $0["input"] as? String }),
                o["freed_bytes"] as? Double ?? 0, nil, failed.count)
    }
    static func cleanLocal(ids: Set<String>) {
        for id in ids {
            UserDefaults.standard.removeObject(forKey: "watched:" + id)
            UserDefaults.standard.removeObject(forKey: "pos:" + id)
            SharedStore.removeContinue(id: id)
        }
        if var known = UserDefaults.standard.stringArray(forKey: "knownVideoIDs") {
            known.removeAll { ids.contains($0) }
            UserDefaults.standard.set(known, forKey: "knownVideoIDs")
        }
    }
}

// MARK: - Salud del servicio (GET /api/health, contrato tolerante)
//
// Forma esperada (la que debe servir el Descargador):
//   { "components": {
//       "downloader": {"ok": true,  "detail": "..."},
//       "plex":       {"ok": true,  "detail": "..."},
//       "router_disk":{"ok": false, "detail": "..."},
//       "media_113":  {"ok": true,  "detail": "..."} },
//     "signing_expires_at": "2026-12-26T09:45:00+01:00" }
// Se aceptan variantes: components como lista [{name,status,detail}],
// claves en la raíz, valores bool o "ok"/"error", y la fecha de firma
// como ISO 8601, epoch (s o ms) o signing_days_remaining. Si el endpoint
// no existe o cambia, todo sale rojo/«sin datos» y la app sigue igual.

enum HealthState { case ok, error, unknown }

struct HealthComponent: Identifiable {
    let id: String
    let label: String
    var state: HealthState
    var detail: String
}

struct HealthReport {
    var components: [HealthComponent]
    var signingExpiresAt: Date?
}

enum HealthAPI {
    static let slots: [(id: String, label: String)] = [
        ("downloader", "Descargador"),
        ("plex", "Plex"),
        ("router_disk", "Disco del router"),
        ("media_113", "Equipo 192.168.8.113"),
    ]

    static func fetch(plex: Plex?) async -> HealthReport {
        var found: [String: (HealthState, String)] = [:]
        var signing: Date?
        var serviceAnswered = false
        if let u = URL(string: CleanupAPI.base + "/api/health") {
            var req = URLRequest(url: u); req.timeoutInterval = 8
            if let (data, resp) = try? await URLSession.shared.data(for: req),
               (resp as? HTTPURLResponse)?.statusCode == 200,
               let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                serviceAnswered = true
                collect(from: root, into: &found)
                signing = signingDate(in: root)
            }
        }
        // Plex se comprueba también desde la app: es lo que la app usa.
        var plexLocal: (ok: Bool, detail: String)?
        if let plex { plexLocal = await plex.healthCheck() }

        let components = slots.map { slot -> HealthComponent in
            if slot.id == "plex", let local = plexLocal {
                return HealthComponent(id: slot.id, label: slot.label,
                                       state: local.ok ? .ok : .error,
                                       detail: local.detail)
            }
            if let hit = found[slot.id] {
                return HealthComponent(id: slot.id, label: slot.label,
                                       state: hit.0,
                                       detail: hit.1.isEmpty
                                           ? (hit.0 == .ok ? "OK" : "Error") : hit.1)
            }
            if slot.id == "downloader" {
                return HealthComponent(id: slot.id, label: slot.label,
                                       state: serviceAnswered ? .ok : .error,
                                       detail: serviceAnswered ? "Responde"
                                           : "Sin respuesta / sin datos")
            }
            return HealthComponent(id: slot.id, label: slot.label,
                                   state: .unknown, detail: "Sin datos")
        }
        return HealthReport(components: components, signingExpiresAt: signing)
    }

    // Normaliza claves: "router-disk", "Router Disk", "disk_router" -> parecido.
    private static func slot(forKey raw: String) -> String? {
        let k = raw.lowercased().filter { $0.isLetter || $0.isNumber }
        if k.contains("113") || k == "mediapc" || k.contains("mediapc") { return "media_113" }
        if k.contains("plex") { return "plex" }
        if k.contains("router") || k.contains("disco") || k == "disk"
            || k.contains("webdav") { return "router_disk" }
        if k.contains("download") || k.contains("descargador") || k.contains("ytdl")
            || k == "service" || k == "api" || k == "self" { return "downloader" }
        return nil
    }

    private static func parse(_ value: Any) -> (HealthState, String)? {
        if let b = value as? Bool { return (b ? .ok : .error, "") }
        if let s = value as? String {
            switch s.lowercased() {
            case "ok", "healthy", "up", "online", "true", "running": return (.ok, "")
            case "error", "down", "offline", "fail", "failed", "false": return (.error, "")
            default: return (.unknown, s)
            }
        }
        if let d = value as? [String: Any] {
            let detail = (d["detail"] as? String) ?? (d["message"] as? String)
                ?? (d["error"] as? String) ?? (d["reason"] as? String) ?? ""
            for key in ["ok", "healthy", "online", "up", "status", "state", "result"] {
                if let v = d[key], let parsed = parse(v) {
                    return (parsed.0, detail.isEmpty ? parsed.1 : detail)
                }
            }
            if !detail.isEmpty { return (.unknown, detail) }
        }
        return nil
    }

    private static func collect(from root: [String: Any],
                                into found: inout [String: (HealthState, String)]) {
        // components/services/checks como diccionario o como lista.
        for containerKey in ["components", "services", "checks", "health"] {
            if let dict = root[containerKey] as? [String: Any] {
                for (key, value) in dict {
                    if let slot = slot(forKey: key), let parsed = parse(value),
                       found[slot] == nil {
                        found[slot] = parsed
                    }
                }
            }
            if let list = root[containerKey] as? [[String: Any]] {
                for entry in list {
                    let name = (entry["name"] as? String) ?? (entry["id"] as? String)
                        ?? (entry["component"] as? String) ?? ""
                    if let slot = slot(forKey: name), let parsed = parse(entry),
                       found[slot] == nil {
                        found[slot] = parsed
                    }
                }
            }
        }
        // Y claves sueltas en la raíz.
        for (key, value) in root {
            if let slot = slot(forKey: key), let parsed = parse(value),
               found[slot] == nil {
                found[slot] = parsed
            }
        }
    }

    private static func signingDate(in root: [String: Any]) -> Date? {
        var scopes: [[String: Any]] = [root]
        for key in ["signing", "atvloadly", "signature", "cert", "certificate"] {
            if let d = root[key] as? [String: Any] { scopes.append(d) }
        }
        if let comps = root["components"] as? [String: Any] {
            for key in ["signing", "atvloadly", "signature"] {
                if let d = comps[key] as? [String: Any] { scopes.append(d) }
            }
        }
        let dateKeys = ["signing_expires_at", "signingExpiresAt", "signing_expiry",
                        "expires_at", "expiresAt", "expiry", "expiration",
                        "valid_until", "not_after"]
        for scope in scopes {
            for key in dateKeys {
                if let v = scope[key], let date = parseDate(v) { return date }
            }
            for key in ["signing_days_remaining", "days_remaining", "days_left"] {
                if let n = scope[key] as? NSNumber {
                    return Date().addingTimeInterval(n.doubleValue * 86_400)
                }
            }
        }
        return nil
    }

    private static func parseDate(_ value: Any) -> Date? {
        if let n = value as? NSNumber {
            let v = n.doubleValue
            // Epoch en segundos o milisegundos; valores pequeños no son fecha.
            if v > 1_000_000_000_000 { return Date(timeIntervalSince1970: v / 1000) }
            if v > 1_000_000_000 { return Date(timeIntervalSince1970: v) }
            return nil
        }
        guard let s = value as? String, !s.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: s) { return d }
        iso.formatOptions = [.withInternetDateTime]
        if let d = iso.date(from: s) { return d }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Europe/Madrid")
        for fmt in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd"] {
            f.dateFormat = fmt
            if let d = f.date(from: s) { return d }
        }
        return nil
    }

    // Texto del aviso de Inicio; nil si no hay dato o quedan >3 días.
    static func signingWarning(expiresAt: Date?) -> String? {
        guard let expiresAt else { return nil }
        let seconds = expiresAt.timeIntervalSinceNow
        let calendar = Calendar.current
        let days = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: Date()),
            to: calendar.startOfDay(for: expiresAt)).day ?? 99
        let f = DateFormatter()
        f.locale = Locale(identifier: "es_ES")
        f.dateStyle = .medium; f.timeStyle = .short
        let when = f.string(from: expiresAt)
        if seconds < 0 {
            return "⚠️ La firma caducó el \(when). Renueva la app con atvloadly."
        }
        if days > 3 { return nil }
        if days <= 0 { return "⚠️ La firma caduca hoy (\(when))." }
        if days == 1 { return "⚠️ La firma caduca en 1 día (\(when))." }
        return "⚠️ La firma caduca en \(days) días (\(when))."
    }
}

struct CleanupItem: Identifiable {
    let id: String          // href guardado al verlo
    var name: String
    var path: String = ""
    var size: Double?
    var exists: Bool = true
    var selected: Bool = true
}

struct WatchedCleanupView: View {
    @State var items: [CleanupItem] = []
    @State var loading = false
    @State var deleting = false
    @State var status = ""
    @State var confirm = false
    var selected: [CleanupItem] { items.filter { $0.selected } }
    var selectedSize: Double { selected.compactMap { $0.size }.reduce(0, +) }
    var body: some View {
        List {
            Section {
                Text("Vídeos marcados como vistos en esta app. Desmarca los que quieras conservar; no se borra nada hasta que confirmes. Al borrar se quitan también su miniatura, descripción y subtítulos.")
                    .foregroundStyle(.secondary)
                if loading { Text("Buscando vistos y tamaños…") }
                if !status.isEmpty { Text(status) }
                if items.isEmpty && !loading {
                    Text("No hay vídeos marcados como vistos.").foregroundStyle(.secondary)
                }
                HStack {
                    Button("Marcar todos") { for i in items.indices { items[i].selected = true } }
                    Button("Desmarcar todos") { for i in items.indices { items[i].selected = false } }
                    Button("Recargar") { Task { await load() } }
                }
            }
            ForEach(items.indices, id: \.self) { i in
                Button {
                    items[i].selected.toggle()
                } label: {
                    HStack(alignment: .top) {
                        Text(items[i].selected ? "☑" : "☐").font(.title3)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(items[i].name)
                            Text((items[i].path.isEmpty ? items[i].id : items[i].path)
                                 + " · " + CleanupAPI.fmtSize(items[i].size)
                                 + (items[i].exists ? "" : " · ya no está en el disco"))
                                .foregroundStyle(.secondary).font(.caption)
                        }
                        Spacer()
                    }
                }
            }
            if !items.isEmpty {
                Section {
                    Button(role: .destructive) {
                        confirm = true
                    } label: {
                        Text(deleting ? "Borrando…"
                             : "Borrar seleccionados (\(selected.count) · \(CleanupAPI.fmtSize(selectedSize)))")
                    }
                    .disabled(selected.isEmpty || deleting)
                }
            }
        }
        .navigationTitle("Limpiar vistos")
        .task { await load() }
        .alert("¿Borrar \(selected.count) vídeos vistos?", isPresented: $confirm) {
            Button("Borrar definitivamente", role: .destructive) {
                Task { await deleteSelected() }
            }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Se borrarán del disco del router (\(CleanupAPI.fmtSize(selectedSize)) aprox.), con su miniatura, descripción y subtítulos. No se puede deshacer.")
        }
    }
    func load() async {
        loading = true; defer { loading = false }
        let ids = UserDefaults.standard.dictionaryRepresentation().keys
            .filter { $0.hasPrefix("watched:") }
            .map { String($0.dropFirst("watched:".count)) }
            .filter { UserDefaults.standard.bool(forKey: "watched:" + $0) }
        items = ids.map { id in
            let decoded = id.removingPercentEncoding ?? id
            let name = decoded.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                .split(separator: "/").last.map(String.init) ?? decoded
            return CleanupItem(id: id, name: name)
        }.sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
        guard !items.isEmpty else { status = ""; return }
        guard let o = await CleanupAPI.post("/api/videos/info",
                                            ["paths": items.map { $0.id }]) else {
            status = "El descargador no responde en \(CleanupAPI.base); sin tamaños."
            return
        }
        if let e = o["error"] as? String {
            status = e
            return
        }
        status = ""
        for v in (o["videos"] as? [[String: Any]]) ?? [] {
            guard let input = v["input"] as? String,
                  let i = items.firstIndex(where: { $0.id == input }) else { continue }
            items[i].path = v["path"] as? String ?? ""
            items[i].size = v["size"] as? Double
            items[i].exists = v["exists"] as? Bool ?? true
            if !items[i].exists { items[i].selected = false }
        }
    }
    func deleteSelected() async {
        deleting = true; defer { deleting = false }
        let paths = selected.map { $0.id }
        let (deleted, freed, error, failed) = await CleanupAPI.delete(paths: paths)
        if let error { status = error; return }
        CleanupAPI.cleanLocal(ids: deleted)
        items.removeAll { deleted.contains($0.id) }
        status = "Borrados \(deleted.count) vídeos, liberados \(CleanupAPI.fmtSize(freed))."
            + (failed > 0 ? " \(failed) no se pudieron borrar." : "")
    }
}

struct DupFile {
    var name: String
    var path: String
    var size: Double
    var modified: String
    var keep: Bool
    var selected: Bool
}

struct DupGroup {
    var title: String
    var reason: String
    var files: [DupFile]
}

struct DuplicatesView: View {
    @State var groups: [DupGroup] = []
    @State var loading = false
    @State var deleting = false
    @State var status = ""
    @State var criterion = ""
    @State var confirm = false
    var selectedFiles: [DupFile] { groups.flatMap { $0.files }.filter { $0.selected } }
    var selectedSize: Double { selectedFiles.map { $0.size }.reduce(0, +) }
    var leavesNone: Bool {
        groups.contains { g in !g.files.isEmpty && g.files.allSatisfy { $0.selected } }
    }
    var body: some View {
        List {
            Section {
                Text("Duplicados por mismo título (sin el prefijo S01E…) o mismo tamaño exacto. Se propone conservar uno y borrar el resto; puedes cambiar la selección. Nada se borra hasta que confirmes.")
                    .foregroundStyle(.secondary)
                if !criterion.isEmpty {
                    Text(criterion).foregroundStyle(.secondary).font(.caption)
                }
                if loading { Text("Escaneando la carpeta de vídeos…") }
                if !status.isEmpty { Text(status) }
                if groups.isEmpty && !loading && status.isEmpty {
                    Text("Sin duplicados.").foregroundStyle(.secondary)
                }
                Button("Volver a escanear") { Task { await load() } }
            }
            ForEach(groups.indices, id: \.self) { gi in
                Section("\(groups[gi].title) · \(groups[gi].reason)") {
                    ForEach(groups[gi].files.indices, id: \.self) { fi in
                        Button {
                            groups[gi].files[fi].selected.toggle()
                        } label: {
                            HStack(alignment: .top) {
                                Text(groups[gi].files[fi].selected ? "☑" : "☐").font(.title3)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(groups[gi].files[fi].name)
                                    Text(groups[gi].files[fi].path + " · "
                                         + CleanupAPI.fmtSize(groups[gi].files[fi].size)
                                         + (groups[gi].files[fi].modified.isEmpty
                                            ? "" : " · " + groups[gi].files[fi].modified))
                                        .foregroundStyle(.secondary).font(.caption)
                                }
                                Spacer()
                                if groups[gi].files[fi].keep {
                                    Text("Conservar").foregroundStyle(.green)
                                } else if groups[gi].files[fi].selected {
                                    Text("Borrar").foregroundStyle(.red)
                                }
                            }
                        }
                    }
                }
            }
            if !groups.isEmpty {
                Section {
                    if leavesNone {
                        Text("En algún grupo están marcados todos: deja al menos uno sin marcar.")
                            .foregroundStyle(.red)
                    }
                    Button(role: .destructive) {
                        confirm = true
                    } label: {
                        Text(deleting ? "Borrando…"
                             : "Borrar seleccionados (\(selectedFiles.count) · \(CleanupAPI.fmtSize(selectedSize)))")
                    }
                    .disabled(selectedFiles.isEmpty || deleting || leavesNone)
                }
            }
        }
        .navigationTitle("Duplicados")
        .task { await load() }
        .alert("¿Borrar \(selectedFiles.count) duplicados?", isPresented: $confirm) {
            Button("Borrar definitivamente", role: .destructive) {
                Task { await deleteSelected() }
            }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Se borrarán del disco del router (\(CleanupAPI.fmtSize(selectedSize)) aprox.), con su miniatura, descripción y subtítulos. Quedará al menos una copia de cada grupo. No se puede deshacer.")
        }
    }
    func load() async {
        loading = true; defer { loading = false }
        guard let o = await CleanupAPI.get("/api/duplicates") else {
            status = "El descargador no responde en \(CleanupAPI.base)"
            groups = []
            return
        }
        if let e = o["error"] as? String {
            status = e
            groups = []
            return
        }
        criterion = o["criterion"] as? String ?? ""
        groups = ((o["groups"] as? [[String: Any]]) ?? []).map { g in
            let keep = g["keep"] as? String ?? ""
            let files = ((g["files"] as? [[String: Any]]) ?? []).map { f in
                let path = f["path"] as? String ?? ""
                return DupFile(name: f["name"] as? String ?? path,
                               path: path,
                               size: f["size"] as? Double ?? 0,
                               modified: f["modified"] as? String ?? "",
                               keep: path == keep,
                               selected: path != keep)
            }
            return DupGroup(title: g["title"] as? String ?? "Duplicado",
                            reason: g["reason"] as? String ?? "", files: files)
        }
        let scanned = o["scanned"] as? Int ?? 0
        status = groups.isEmpty
            ? "Sin duplicados entre \(scanned) vídeos escaneados."
            : "\(groups.count) grupos entre \(scanned) vídeos. Liberarías \(CleanupAPI.fmtSize(selectedSize))."
        if o["truncated"] as? Bool == true {
            status += " Escaneo recortado por tamaño de la carpeta."
        }
    }
    func deleteSelected() async {
        deleting = true; defer { deleting = false }
        let paths = selectedFiles.map { $0.path }
        let (deleted, freed, error, failed) = await CleanupAPI.delete(paths: paths)
        if let error { status = error; return }
        // Limpiar estado local de los borrados (por ruta o href que la contenga).
        let localIDs = UserDefaults.standard.dictionaryRepresentation().keys
            .filter { $0.hasPrefix("watched:") || $0.hasPrefix("pos:") }
            .map { String($0.drop(while: { $0 != ":" }).dropFirst()) }
            .filter { id in deleted.contains { (id.removingPercentEncoding ?? id).hasSuffix($0) } }
        CleanupAPI.cleanLocal(ids: Set(localIDs))
        for gi in groups.indices {
            groups[gi].files.removeAll { deleted.contains($0.path) }
        }
        groups.removeAll { $0.files.count < 2 }
        status = "Borrados \(deleted.count) duplicados, liberados \(CleanupAPI.fmtSize(freed))."
            + (failed > 0 ? " \(failed) no se pudieron borrar." : "")
    }
}

struct SettingsView: View {
    @AppStorage("focusMode") var focusMode = false
    @AppStorage("themeMode") var themeMode = "dark"
    @AppStorage("fontScale") var fontScale = "normal"
    @State var diskText = ""
    @State var backupText = ""
    @State var health: [HealthComponent] = []
    @State var healthLoading = false
    @State var signingExpiresAt: Date?
    @EnvironmentObject var plex: Plex
    @EnvironmentObject var player: Player
    @State var server = ""
    @State var token = ""
    @State var ytdlBase = UserDefaults.standard.string(forKey: "ytdlBase") ?? ""
    @State var davBase = UserDefaults.standard.string(forKey: "davBase") ?? ""
    @State var davUser = UserDefaults.standard.string(forKey: "davUser") ?? ""
    @State var davPass = UserDefaults.standard.string(forKey: "davPass") ?? ""
    @State var iptvList = UserDefaults.standard.string(forKey: "iptvListURL") ?? ""
    var body: some View {
        NavigationStack {
            Form {
                Section("Modo sin distracciones") {
                    Toggle("Ocultar buscadores", isOn: $focusMode)
                    Text("Oculta la pestaña Buscar y los buscadores de cada pestaña. Se quita con este mismo interruptor.")
                        .foregroundStyle(.secondary)
                }
                Section("Aspecto") {
                    Picker("Tema", selection: $themeMode) {
                        Text("Oscuro").tag("dark")
                        Text("Claro").tag("light")
                        Text("Sistema").tag("system")
                    }
                    Picker("Tamaño de letra", selection: $fontScale) {
                        Text("Normal").tag("normal")
                        Text("Grande").tag("large")
                        Text("Muy grande").tag("xlarge")
                    }
                }
                Section("Estado de servicios") {
                    Button(healthLoading ? "Comprobando…" : "Comprobar ahora") {
                        Task { await checkHealth() }
                    }
                    .disabled(healthLoading)
                    if health.isEmpty && !healthLoading {
                        Text("Semáforo del descargador, Plex, el disco del router y el equipo 192.168.8.113.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(health) { component in
                        HStack(spacing: 16) {
                            Circle()
                                .fill(component.state == .ok ? Color.green
                                      : (component.state == .error ? Color.red : Color.gray))
                                .frame(width: 22, height: 22)
                            Text(component.label)
                            Spacer()
                            Text(component.detail).foregroundStyle(.secondary)
                        }
                    }
                    if let signingExpiresAt {
                        Text("Firma de la app: caduca el "
                             + signingExpiresAt.formatted(
                                date: .abbreviated, time: .shortened))
                            .foregroundStyle(.secondary)
                    }
                }
                Section("Disco del router") {
                    Button("Ver espacio y tamaño de vídeos") { Task { await loadDiskStats() } }
                    if !diskText.isEmpty { Text(diskText) }
                }
                Section("Limpiar disco") {
                    NavigationLink("Limpiar vistos") { WatchedCleanupView() }
                    NavigationLink("Buscar duplicados") { DuplicatesView() }
                    Text("Primero ves la lista y eliges; el borrado pide confirmación y solo toca la carpeta de vídeos.")
                        .foregroundStyle(.secondary)
                }
                Section("Copia de configuración") {
                    Button("Guardar copia en el descargador") { Task { await saveBackup() } }
                    Button("Restaurar copia") { Task { await restoreBackup() } }
                    if !backupText.isEmpty { Text(backupText).foregroundStyle(.secondary) }
                    Text("Guarda favoritas, ver después, historial y ajustes. No incluye contraseñas ni el token de Plex.")
                        .foregroundStyle(.secondary)
                }
                Section("Temporizador de apagado") {
                    HStack {
                        Button("No") { player.setSleep(minutes: nil) }
                        Button("15 min") { player.setSleep(minutes: 15) }
                        Button("30 min") { player.setSleep(minutes: 30) }
                        Button("60 min") { player.setSleep(minutes: 60) }
                    }
                    if let left = player.sleepRemaining {
                        Text("Se parará en \(left / 60):\(String(format: "%02d", left % 60))")
                            .foregroundStyle(.secondary)
                    }
                }
                Section("Descargador YouTube") {
                    TextField("http://192.168.8.165:8090", text: $ytdlBase)
                    Button("Guardar descargador") {
                        UserDefaults.standard.set(ytdlBase, forKey: "ytdlBase")
                    }
                }
                Section("Vídeos WebDAV (disco del router)") {
                    TextField("http://192.168.8.1:6008/disk1_part1/Videos/Youtube/", text: $davBase)
                    TextField("Usuario (si pide)", text: $davUser)
                    SecureField("Contraseña (si pide)", text: $davPass)
                    Button("Guardar WebDAV") {
                        UserDefaults.standard.set(davBase, forKey: "davBase")
                        UserDefaults.standard.set(davUser, forKey: "davUser")
                        UserDefaults.standard.set(davPass, forKey: "davPass")
                    }
                }
                Section("TV TDT (lista M3U)") {
                    TextField("https://www.tdtchannels.com/lists/tv.m3u8", text: $iptvList)
                    Button("Guardar lista TV") {
                        UserDefaults.standard.set(iptvList, forKey: "iptvListURL")
                    }
                    Text("Vacío = lista TDTChannels de siempre. Los favoritos y el último canal se guardan en la app.")
                        .foregroundStyle(.secondary)
                }
                Section("Plex manual") {
                    TextField("IP del servidor, ej. 192.168.8.50", text: $server)
                    TextField("Token (solo si no enlazaste con código)", text: $token)
                    Button("Guardar conexión") { plex.saveManual(server: server, token: token) }
                    if plex.connected { Text("Conectado: \(plex.serverURL)") }
                }
            }
            .navigationTitle("Ajustes")
            .task { await checkHealth() }
        }
    }
    func checkHealth() async {
        healthLoading = true
        let report = await HealthAPI.fetch(plex: plex)
        health = report.components
        signingExpiresAt = report.signingExpiresAt
        healthLoading = false
    }
    var ytdl: String {
        let v = UserDefaults.standard.string(forKey: "ytdlBase") ?? ""
        return v.isEmpty ? "http://192.168.8.165:8090" : v
    }
    func gb(_ bytes: Double) -> String {
        String(format: "%.1f GB", bytes / 1_000_000_000).replacingOccurrences(of: ".", with: ",")
    }
    func loadDiskStats() async {
        diskText = "Consultando el disco…"
        guard let u = URL(string: ytdl + "/api/diskstats"),
              let (data, _) = try? await URLSession.shared.data(from: u),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            diskText = "El descargador no responde en \(ytdl)"
            return
        }
        if let e = o["error"] as? String, o["videos_files"] == nil {
            diskText = e; return
        }
        var lines: [String] = []
        if let free = o["free_bytes"] as? Double {
            lines.append("Libre: \(gb(free))")
            if let total = o["total_bytes"] as? Double {
                lines.append("Total: \(gb(total))")
            }
        }
        if let files = o["videos_files"] as? Int, let size = o["videos_bytes"] as? Double {
            lines.append("Carpeta de vídeos: \(files) archivos, \(gb(size))")
        }
        if let note = o["note"] as? String { lines.append(note) }
        if let e = o["error"] as? String { lines.append(e) }
        diskText = lines.isEmpty ? "Sin datos del disco." : lines.joined(separator: "\n")
    }
    // Copia sin credenciales: solo preferencias y listas.
    static let backupDataKeys = ["stations", "ytWatchLater", "historyItems",
                                 "continueItems", "knownVideoIDs", "podcastSubs",
                                 "iptvFavorites", "podcastKnown"]
    static let backupScalarKeys = ["blackDelay", "repeatMode", "shuffleOn",
                                   "ytQuality", "videoRate", "ytdlBase", "davBase",
                                   "lastStationURL", "focusMode", "themeMode", "fontScale",
                                   "iptvListURL", "lastTVChannel", "podcastRate"]
    func saveBackup() async {
        backupText = "Guardando copia…"
        var payload: [String: Any] = [:]
        for k in Self.backupDataKeys {
            if let d = UserDefaults.standard.data(forKey: k),
               let obj = try? JSONSerialization.jsonObject(with: d) {
                payload[k] = obj
            } else if let arr = UserDefaults.standard.stringArray(forKey: k) {
                payload[k] = arr
            }
        }
        for k in Self.backupScalarKeys {
            if let v = UserDefaults.standard.object(forKey: k) { payload[k] = v }
        }
        var req = URLRequest(url: URL(string: ytdl + "/api/app-backup")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ts = o["saved_at"] as? Double else {
            backupText = "No se pudo guardar. ¿Responde el descargador en \(ytdl)?"
            return
        }
        let f = DateFormatter(); f.dateStyle = .short; f.timeStyle = .short
        backupText = "Copia guardada el \(f.string(from: Date(timeIntervalSince1970: ts)))"
    }
    func restoreBackup() async {
        backupText = "Buscando copia…"
        guard let u = URL(string: ytdl + "/api/app-backup"),
              let (data, resp) = try? await URLSession.shared.data(from: u) else {
            backupText = "El descargador no responde en \(ytdl)"
            return
        }
        guard (resp as? HTTPURLResponse)?.statusCode == 200,
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            backupText = "Todavía no hay copia guardada."
            return
        }
        for k in Self.backupDataKeys {
            guard let v = o[k] else { continue }
            if let arr = v as? [String],
               ["knownVideoIDs", "iptvFavorites", "podcastKnown"].contains(k) {
                UserDefaults.standard.set(arr, forKey: k)
            } else if let d = try? JSONSerialization.data(withJSONObject: v) {
                UserDefaults.standard.set(d, forKey: k)
            }
        }
        for k in Self.backupScalarKeys {
            if let v = o[k] { UserDefaults.standard.set(v, forKey: k) }
        }
        focusMode = UserDefaults.standard.bool(forKey: "focusMode")
        themeMode = UserDefaults.standard.string(forKey: "themeMode") ?? themeMode
        fontScale = UserDefaults.standard.string(forKey: "fontScale") ?? fontScale
        var when = ""
        if let ts = o["saved_at"] as? Double {
            let f = DateFormatter(); f.dateStyle = .short; f.timeStyle = .short
            when = " del \(f.string(from: Date(timeIntervalSince1970: ts)))"
        }
        backupText = "Copia restaurada\(when). Cierra la app del todo y reábrela para verlo todo."
    }
}

@main
struct MusicaRadioTVApp: App {
    @StateObject var player = Player()
    @StateObject var plex = Plex()
    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(player)
                .environmentObject(plex)
                .onAppear { player.plex = plex }
        }
    }
}

struct YTResult: Identifiable, Codable, Hashable {
    let id: String
    let title: String
    let channel: String
    let duration: Int
    let thumbnail: String
    var channelId: String = ""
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
    @State var player: AVPlayer?
    @State var segments: [(Double, Double)] = []
    @State var notice = ""
    @State var observer: Any?
    @State var seconds: Double = 0
    @State var failed = ""
    @State var cues: [Cue] = []
    @State var subLang: String = UserDefaults.standard.string(forKey: "subtitleLang") ?? "es"
    @State var showCC = false
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if !failed.isEmpty {
                VStack(spacing: 20) {
                    Text("⚠️").font(.largeTitle)
                    Text(failed).font(.title3).foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                    Text("Pulsa Menu para volver y prueba otra vez o descárgalo.")
                        .foregroundStyle(.white.opacity(0.8))
                }.padding(50)
            } else if let player {
                CleanPlayerView(player: player).ignoresSafeArea()
                    .focusable(true)
                    .onMoveCommand { direction in
                        switch direction {
                        case .left:
                            player.seek(to: CMTime(seconds: max(0, seconds - 15), preferredTimescale: 600))
                        case .right:
                            player.seek(to: CMTime(seconds: seconds + 15, preferredTimescale: 600))
                        default: break
                        }
                    }
                    .onPlayPauseCommand {
                        if player.timeControlStatus == .playing { player.pause() } else { player.play() }
                    }
            }
            if subLang != "off",
               let cue = cues.first(where: { seconds >= $0.start && seconds <= $0.end }) {
                VStack { Spacer()
                    Text(cue.text)
                        .font(.system(size: 34, weight: .semibold))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white)
                        .padding(12).background(Color.black.opacity(0.7)).cornerRadius(8)
                }.padding(.bottom, 90)
            }
            if showCC {
                VStack(spacing: 18) {
                    Text("Subtítulos").font(.title2.bold()).foregroundStyle(.white)
                    Button(subLang == "off" ? "✓ Desactivados" : "Desactivados") { selectCC("off") }
                    Button(subLang == "es" ? "✓ Español" : "Español") { selectCC("es") }
                    Button(subLang == "en" ? "✓ English" : "English") { selectCC("en") }
                    Button("Cerrar") { showCC = false }
                }
                .padding(40).background(Color.black.opacity(0.85)).cornerRadius(20)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onExitCommand { showCC = false }
            }
            VStack {
                HStack { Spacer()
                    Button(subLang == "off" ? "CC" : "CC \(subLang.uppercased())") {
                        showCC = true
                    }
                }
                Spacer()
            }.padding(40)
            if !notice.isEmpty {
                VStack { Spacer()
                    Text(notice).font(.headline).padding()
                        .background(.black.opacity(0.7)).cornerRadius(12)
                }.padding(.bottom, 60)
            }
        }
        .onAppear { start() }
        .onDisappear {
            if let observer, let player { player.removeTimeObserver(observer) }
            player?.pause()
        }
    }
    func selectCC(_ lang: String) {
        subLang = lang
        UserDefaults.standard.set(lang, forKey: "subtitleLang")
        showCC = false
        Task { await loadCC() }
    }
    func loadCC() async {
        if subLang == "off" { cues = []; return }
        guard let u = URL(string: base + "/api/youtube/subtitles/" + videoId
                          + "?lang=" + subLang) else { return }
        var req = URLRequest(url: u); req.timeoutInterval = 60
        if let (data, resp) = try? await URLSession.shared.data(for: req),
           (resp as? HTTPURLResponse)?.statusCode == 200,
           let text = String(data: data, encoding: .utf8) {
            cues = VideoPlayerView.parseCuesStatic(text)
            if cues.isEmpty { notice = "Sin subtítulos en \(subLang.uppercased())" }
        } else {
            cues = []
            notice = "Sin subtítulos en \(subLang.uppercased()) para este vídeo"
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { notice = "" }
        }
    }
    func start() {
        Task { await loadCC() }
        let p = AVPlayer(url: url)
        player = p
        p.play()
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
                    return
                }
                if p.currentItem?.status == .readyToPlay { return }
            }
        }
        observer = p.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 2), queue: .main) { t in
            let now = t.seconds
            seconds = now
            for (a, b) in segments where now >= a && now < b - 0.5 {
                p.seek(to: CMTime(seconds: b, preferredTimescale: 2))
                notice = "Patrocinio saltado"
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { notice = "" }
                break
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
                    AsyncImage(url: URL(string: result.thumbnail)) { $0.resizable() }
                        placeholder: { Color.gray }
                        .frame(width: 240, height: 135).cornerRadius(12)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(result.title).font(.headline)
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
                status = "Sin comentarios (HTTP \(code))."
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
            status = "El descargador no responde: \(error.localizedDescription)"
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
    @State var quality = UserDefaults.standard.string(forKey: "ytQuality") ?? "1080"
    var base: String {
        let v = UserDefaults.standard.string(forKey: "ytdlBase") ?? ""
        return v.isEmpty ? "http://192.168.8.165:8090" : v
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
    var body: some View {
        NavigationStack {
            List {
                if newCount > 0 {
                    Section("🆕 Nuevos de tus canales (\(newCount))") {
                        ForEach(channels) { c in
                            ForEach(c.newVideos) { r in resultRow(r) }
                        }
                        Button("Marcar todos como vistos") { Task { await markSeen() } }
                    }
                }
                if !focusMode {
                Section("Buscar en YouTube") {
                    TextField("Qué quieres ver", text: $query)
                        .onSubmit { Task { await search() } }
                    if searching { Text("Buscando…") }
                    Picker("Calidad al descargar", selection: $quality) {
                        Text("720p").tag("720")
                        Text("1080p").tag("1080")
                        Text("Mejor").tag("best")
                    }.onChange(of: quality) { _, v in
                        UserDefaults.standard.set(v, forKey: "ytQuality")
                    }
                }
                Section("Enlace de vídeo o playlist") {
                    TextField("https://youtube.com/watch?v=… o playlist?list=…", text: $link)
                        .onSubmit { Task { await download(url: link, key: link, title: link) } }
                    Text("Si es una playlist se descargan todos (máx. 100).")
                        .foregroundStyle(.secondary)
                }
                }
                Section("Canales seguidos") {
                    if !focusMode {
                        TextField("URL del canal a seguir", text: $channelLink)
                            .onSubmit { Task { await follow(url: channelLink, channelId: "", name: "") } }
                    }
                    ForEach(channels) { c in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(c.name).font(.headline)
                            if !c.newVideos.isEmpty {
                                Text("\(c.newVideos.count) nuevos").foregroundStyle(.secondary)
                            }
                            HStack {
                                Button(c.auto ? "⬇ Auto: sí" : "⬇ Auto: no") {
                                    Task { await setAuto(c, !c.auto) }
                                }
                                Button("Dejar de seguir") { Task { await unfollow(c) } }
                            }
                        }
                    }
                    Button("Comprobar canales ahora") { Task { await checkChannels() } }
                }
                if !watchLater.isEmpty {
                    Section("Ver después") {
                        ForEach(watchLater) { r in
                            resultHeader(r)
                                .listRowBackground(Color.primary.opacity(0.07))
                            Button("▶ Ver") { Task { await play(r) } }
                            NavigationLink { YTCommentsView(result: r, base: base) } label: {
                                Text("💬 Comentarios")
                            }
                            Button("⬇ Descargar") {
                                Task { await download(url: nil, key: r.id, title: r.title) }
                            }
                            Button("Quitar de Ver después") {
                                watchLater.removeAll { $0.id == r.id }; saveLater()
                            }
                        }
                    }
                }
                if !status.isEmpty { Text(status).foregroundStyle(.secondary) }
                ForEach(results) { r in resultRow(r) }
            }
            .navigationTitle("YouTube")
            .task { await loadChannels() }
            .fullScreenCover(isPresented: Binding(
                get: { playingURL != nil },
                set: { if !$0 { playingURL = nil; playing = nil } })) {
                if let u = playingURL, let r = playing {
                    YTPlayerView(url: u, videoId: r.id, base: base)
                        .ignoresSafeArea()
                }
            }
        }
    }
    @ViewBuilder func resultHeader(_ r: YTResult) -> some View {
        HStack(spacing: 16) {
            AsyncImage(url: URL(string: r.thumbnail)) { $0.resizable() }
                placeholder: { Color.gray }
                .frame(width: 160, height: 90).cornerRadius(8)
            VStack(alignment: .leading) {
                Text(r.title).font(.headline)
                Text("\(r.channel) · \(r.duration / 60):\(String(format: "%02d", r.duration % 60))")
                    .foregroundStyle(.secondary)
                if let s = jobStatus[r.id] { Text(s).foregroundStyle(.secondary) }
            }
        }
    }
    // Cada acción en su propia fila: en tvOS el foco va fila a fila y así
    // Ver, Descargar, Audio, Después y Seguir se eligen con las flechas.
    @ViewBuilder func resultRow(_ r: YTResult) -> some View {
        resultHeader(r)
            .listRowBackground(Color.primary.opacity(0.07))
        Button("▶ Ver") { Task { await play(r) } }
        NavigationLink { YTCommentsView(result: r, base: base) } label: {
            Text("💬 Comentarios")
        }
        Button("⬇ Descargar") { Task { await download(url: nil, key: r.id, title: r.title) } }
        Button("🎵 Audio") { Task { await download(url: nil, key: r.id, title: r.title, audio: true) } }
        Button("🕐 Después") {
            if !watchLater.contains(where: { $0.id == r.id }) {
                watchLater.append(r); saveLater()
            }
            status = "Guardado en Ver después"
        }
        if !r.channelId.isEmpty && !channels.contains(where: { $0.id == r.channelId }) {
            Button("➕ Seguir canal") {
                Task { await follow(url: "", channelId: r.channelId, name: r.channel) }
            }
        }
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
            status = "El descargador no responde en \(base)"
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
            status = "Error: \(o["error"] as? String ?? "")"
        } else {
            status = "El descargador no responde en \(base)"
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
        } catch {
            status = "El descargador no responde en \(base). ¿Está encendido el servidor de casa?"
        }
    }
    func play(_ r: YTResult) async {
        status = "Preparando vídeo…"
        for _ in 0..<60 {
            do {
                let (_, resp) = try await URLSession.shared.data(
                    from: URL(string: base + "/api/play/" + r.id)!)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if code == 206 || code == 200 {
                    playing = r
                    playingURL = URL(string: base + "/api/play/" + r.id)
                    status = ""
                    return
                }
            } catch {
                status = "El descargador no responde en \(base)"
                return
            }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
        status = "Tarda demasiado en preparar el vídeo"
    }
    func download(url: String?, key: String, title: String, audio: Bool = false) async {
        var body: [String: Any] = ["title": title, "quality": quality, "audio": audio]
        if let url, !url.isEmpty { body["url"] = url } else { body["id"] = key }
        guard let obj = await api("/api/download", method: "POST", body: body) as? [String: Any],
              let jobId = obj["id"] as? String else {
            jobStatus[key] = "El descargador no responde en \(base)"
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

// MARK: - Podcasts (iTunes Search + RSS) y TV TDT (M3U TDTChannels)

struct PodcastSub: Codable, Identifiable, Hashable {
    var id: String { feed }
    var name: String
    var feed: String
    var artwork: String = ""
    var author: String = ""
}

struct PodcastEpisode: Identifiable, Hashable {
    var id: String { guid.isEmpty ? audio : guid }
    var title: String
    var audio: String
    var guid: String = ""
    var date: Date?
    var duration: String = ""
    var summary: String = ""
}

enum PodcastStore {
    static func load() -> [PodcastSub] {
        guard let d = UserDefaults.standard.data(forKey: "podcastSubs"),
              let v = try? JSONDecoder().decode([PodcastSub].self, from: d)
        else { return [] }
        return v
    }
    static func save(_ subs: [PodcastSub]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(subs), forKey: "podcastSubs")
    }
    // GUIDs conocidos para avisar de episodios nuevos sin falsos la primera vez.
    static func known() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: "podcastKnown") ?? [])
    }
    static func markKnown(_ ids: [String]) {
        var k = known(); k.formUnion(ids)
        UserDefaults.standard.set(Array(k.suffix(2000)), forKey: "podcastKnown")
    }
}

final class RSSParser: NSObject, XMLParserDelegate {
    var channelTitle = ""
    var channelImage = ""
    var episodes: [PodcastEpisode] = []
    private var inItem = false
    private var text = ""
    private var cur = PodcastEpisode(title: "", audio: "")
    func parse(_ data: Data) -> (String, String, [PodcastEpisode]) {
        let p = XMLParser(data: data)
        p.delegate = self
        p.parse()
        return (channelTitle, channelImage, episodes)
    }
    func parser(_ parser: XMLParser, didStartElement name: String,
                namespaceURI: String?, qualifiedName qName: String?,
                attributes attrs: [String: String]) {
        text = ""
        switch name {
        case "item": inItem = true; cur = PodcastEpisode(title: "", audio: "")
        case "enclosure": if inItem { cur.audio = attrs["url"] ?? cur.audio }
        case "itunes:image", "image":
            if let href = attrs["href"], !href.isEmpty {
                if inItem {} else if channelImage.isEmpty { channelImage = href }
            }
        default: break
        }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        text += String(data: CDATABlock, encoding: .utf8) ?? ""
    }
    func parser(_ parser: XMLParser, didEndElement name: String,
                namespaceURI: String?, qualifiedName qName: String?) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if inItem {
            switch name {
            case "title": cur.title = t
            case "guid": cur.guid = t
            case "itunes:duration": cur.duration = t
            case "description", "itunes:summary":
                if cur.summary.isEmpty { cur.summary = String(t.prefix(400)) }
            case "pubDate":
                let f = DateFormatter()
                f.locale = Locale(identifier: "en_US_POSIX")
                for fmt in ["EEE, dd MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm:ss zzz",
                            "EEE, dd MMM yyyy HH:mm Z"] {
                    f.dateFormat = fmt
                    if let d = f.date(from: t) { cur.date = d; break }
                }
            case "item":
                if !cur.audio.isEmpty && !cur.title.isEmpty { episodes.append(cur) }
                inItem = false
            default: break
            }
        } else if name == "title" && channelTitle.isEmpty {
            channelTitle = t
        }
        text = ""
    }
}

enum Podcasts {
    // Primero por el servicio de casa (/api/podcast/episodes, parseo y
    // caché allí); si no responde, directo al RSS desde la tele.
    static func fetchFeed(_ feed: String) async -> (String, String, [PodcastEpisode])? {
        if var comps = URLComponents(string: CleanupAPI.base + "/api/podcast/episodes") {
            comps.queryItems = [URLQueryItem(name: "url", value: feed)]
            if let u = comps.url {
                var req = URLRequest(url: u); req.timeoutInterval = 30
                if let (data, resp) = try? await URLSession.shared.data(for: req),
                   (resp as? HTTPURLResponse)?.statusCode == 200,
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let rows = obj["episodes"] as? [[String: Any]] {
                    let eps = rows.compactMap { r -> PodcastEpisode? in
                        guard let title = r["title"] as? String,
                              let audio = r["audio"] as? String,
                              !title.isEmpty, !audio.isEmpty else { return nil }
                        var ep = PodcastEpisode(title: title, audio: audio,
                                                guid: r["guid"] as? String ?? "",
                                                duration: r["duration"] as? String ?? "",
                                                summary: r["summary"] as? String ?? "")
                        if let ds = r["date"] as? String {
                            let f = DateFormatter()
                            f.locale = Locale(identifier: "en_US_POSIX")
                            for fmt in ["EEE, dd MMM yyyy HH:mm:ss Z",
                                        "EEE, dd MMM yyyy HH:mm:ss zzz",
                                        "EEE, dd MMM yyyy HH:mm Z"] {
                                f.dateFormat = fmt
                                if let d = f.date(from: ds) { ep.date = d; break }
                            }
                        }
                        return ep
                    }
                    if !eps.isEmpty {
                        return (obj["title"] as? String ?? "",
                                obj["image"] as? String ?? "", eps)
                    }
                }
            }
        }
        guard let u = URL(string: feed) else { return nil }
        var req = URLRequest(url: u)
        req.timeoutInterval = 20
        req.setValue("MusicaRadioTV/1.0", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return RSSParser().parse(data)
    }
    static func search(_ query: String) async -> [PodcastSub] {
        await searchWithStatus(query).0
    }
    // Como search, pero dice si iTunes respondió (para el buscador global).
    static func searchWithStatus(_ query: String) async -> ([PodcastSub], Bool) {
        var comps = URLComponents(string: "https://itunes.apple.com/search")!
        comps.queryItems = [URLQueryItem(name: "term", value: query),
                            URLQueryItem(name: "media", value: "podcast"),
                            URLQueryItem(name: "country", value: "ES"),
                            URLQueryItem(name: "limit", value: "30")]
        guard let u = comps.url,
              let (data, resp) = try? await URLSession.shared.data(from: u),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = root["results"] as? [[String: Any]] else { return ([], false) }
        return (rows.compactMap { r in
            guard let feed = r["feedUrl"] as? String, !feed.isEmpty else { return nil }
            return PodcastSub(name: r["collectionName"] as? String ?? "?",
                              feed: feed,
                              artwork: r["artworkUrl600"] as? String
                                  ?? r["artworkUrl100"] as? String ?? "",
                              author: r["artistName"] as? String ?? "")
        }, true)
    }
    // Episodios nuevos de las suscripciones (primera vez: marca y no avisa).
    static func newEpisodes() async -> [(PodcastSub, PodcastEpisode)] {
        let subs = PodcastStore.load()
        guard !subs.isEmpty else { return [] }
        let known = PodcastStore.known()
        let firstTime = known.isEmpty
        var fresh: [(PodcastSub, PodcastEpisode)] = []
        var allIDs: [String] = []
        for sub in subs.prefix(20) {
            guard let (_, _, eps) = await fetchFeed(sub.feed) else { continue }
            let recent = Array(eps.prefix(5))
            allIDs += recent.map { $0.id }
            if !firstTime {
                for ep in recent where !known.contains(ep.id) {
                    fresh.append((sub, ep))
                }
            }
        }
        PodcastStore.markKnown(allIDs)
        return fresh
    }
}

struct PodcastsView: View {
    @AppStorage("focusMode") var focusMode = false
    @EnvironmentObject var player: Player
    @State var subs: [PodcastSub] = PodcastStore.load()
    @State var query = ""
    @State var rssLink = ""
    @State var results: [PodcastSub] = []
    @State var searching = false
    @State var status = ""
    @State var episodes: [PodcastEpisode] = []
    @State var loadingEps = false
    @State var epStatus = ""
    @State var fresh: [(PodcastSub, PodcastEpisode)] = []
    @State var jobStatus: [String: String] = [:]
    var base: String {
        let v = UserDefaults.standard.string(forKey: "ytdlBase") ?? ""
        return v.isEmpty ? "http://192.168.8.165:8090" : v
    }
    var body: some View {
        NavigationStack {
            List {
                if !fresh.isEmpty {
                    Section("🆕 Episodios nuevos (\(fresh.count))") {
                        ForEach(Array(fresh.enumerated()), id: \.offset) { _, pair in
                            episodeRow(pair.1, sub: pair.0)
                        }
                    }
                }
                Group {
                    if !focusMode {
                        Section("Buscar podcasts") {
                            TextField("Nombre del podcast", text: $query)
                                .onSubmit { Task { await doSearch() } }
                            if searching { Text("Buscando…") }
                            ForEach(results) { r in
                                HStack(spacing: 16) {
                                    artwork(r.artwork)
                                    VStack(alignment: .leading) {
                                        Text(r.name).font(.headline)
                                        if !r.author.isEmpty {
                                            Text(r.author).foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    if subs.contains(where: { $0.feed == r.feed }) {
                                        Text("Suscrito ✓").foregroundStyle(.secondary)
                                    } else {
                                        Button("Suscribirse") { subscribe(r) }
                                    }
                                }
                                .listRowBackground(Color.primary.opacity(0.07))
                            }
                        }
                        Section("Suscribirse por RSS") {
                            TextField("https://…/feed.xml", text: $rssLink)
                                .onSubmit { Task { await subscribeRSS() } }
                        }
                    }
                    Section("Mis podcasts") {
                        if subs.isEmpty {
                            Text("Busca un podcast o pega su RSS para suscribirte.")
                                .foregroundStyle(.secondary)
                        }
                        ForEach(subs) { sub in
                            HStack(spacing: 16) {
                                NavigationLink {
                                    GlobalPodcastDetailView(sub: sub)
                                } label: {
                                    HStack(spacing: 16) {
                                        artwork(sub.artwork)
                                        VStack(alignment: .leading) {
                                            Text(sub.name).font(.headline)
                                            if !sub.author.isEmpty {
                                                Text(sub.author).foregroundStyle(.secondary)
                                            }
                                            Text("Ver episodios ›")
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                Spacer()
                                Button("Quitar") {
                                    subs.removeAll { $0.feed == sub.feed }
                                    PodcastStore.save(subs)
                                }
                            }
                            .listRowBackground(Color.primary.opacity(0.07))
                        }
                    }
                }
                if !status.isEmpty { Text(status).foregroundStyle(.secondary) }
            }
            .navigationTitle("Podcasts")
            .task {
                subs = PodcastStore.load()
                fresh = await Podcasts.newEpisodes()
            }
            .toolbar { Button("Recargar") { Task { fresh = await Podcasts.newEpisodes() } } }
        }
    }
    @ViewBuilder func artwork(_ url: String) -> some View {
        if let u = URL(string: url), !url.isEmpty {
            AsyncImage(url: u) { $0.resizable() } placeholder: { Color.gray }
                .frame(width: 80, height: 80).cornerRadius(8)
        } else {
            Text("🎙").font(.largeTitle).frame(width: 80, height: 80)
        }
    }
    @ViewBuilder func episodeRow(_ ep: PodcastEpisode, sub: PodcastSub) -> some View {
        let heard = UserDefaults.standard.bool(forKey: "podheard:" + ep.id)
        let pos = UserDefaults.standard.double(forKey: "podpos:" + ep.id)
        VStack(alignment: .leading, spacing: 6) {
            Text(ep.title).font(.headline)
            HStack(spacing: 12) {
                if let d = ep.date {
                    Text(d, style: .date).foregroundStyle(.secondary)
                }
                if !ep.duration.isEmpty {
                    Text(ep.duration).foregroundStyle(.secondary)
                }
                if heard { Text("✓ escuchado").foregroundStyle(.secondary) }
                else if pos > 5 {
                    Text("▶ seguir en \(Int(pos) / 60) min").foregroundStyle(.secondary)
                }
            }
            if !ep.summary.isEmpty {
                Text(ep.summary).foregroundStyle(.secondary).lineLimit(2)
            }
            if let s = jobStatus[ep.id] { Text(s).foregroundStyle(.secondary) }
            HStack {
                Button(pos > 5 && !heard ? "▶ Seguir" : "▶ Escuchar") { play(ep, sub: sub) }
                Button("⬇ Al disco") { Task { await download(ep, sub: sub) } }
                Button(heard ? "Marcar no escuchado" : "Marcar escuchado") {
                    UserDefaults.standard.set(!heard, forKey: "podheard:" + ep.id)
                    status = heard ? "Marcado como no escuchado" : "Marcado como escuchado"
                }
            }
        }
        .listRowBackground(Color.primary.opacity(0.07))
    }
    func play(_ ep: PodcastEpisode, sub: PodcastSub) {
        guard let u = URL(string: ep.audio) else { return }
        let heard = UserDefaults.standard.bool(forKey: "podheard:" + ep.id)
        let pos = heard ? 0 : UserDefaults.standard.double(forKey: "podpos:" + ep.id)
        player.playQueue([QueueItem(title: ep.title, subtitle: sub.name, url: u,
                                     podcastKey: ep.id, startAt: pos,
                                     artworkURL: URL(string: sub.artwork))])
    }
    func subscribe(_ sub: PodcastSub) {
        if !subs.contains(where: { $0.feed == sub.feed }) {
            subs.append(sub); PodcastStore.save(subs)
        }
        status = "Suscrito a \(sub.name)"
        Task { _ = await Podcasts.newEpisodes() }
    }
    func subscribeRSS() async {
        let link = rssLink.trimmingCharacters(in: .whitespaces)
        guard !link.isEmpty else { return }
        status = "Leyendo RSS…"
        guard let (title, image, eps) = await Podcasts.fetchFeed(link), !eps.isEmpty else {
            status = "No se pudo leer ese RSS"
            return
        }
        subscribe(PodcastSub(name: title.isEmpty ? link : title, feed: link, artwork: image))
        rssLink = ""
    }
    func doSearch() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        searching = true; defer { searching = false }
        results = await Podcasts.search(q)
        if results.isEmpty { status = "Sin resultados" }
    }
    @ViewBuilder func detailView(_ sub: PodcastSub) -> some View {
        List {
            Section {
                HStack(spacing: 16) {
                    artwork(sub.artwork)
                    VStack(alignment: .leading) {
                        Text(sub.name).font(.headline)
                        if !sub.author.isEmpty {
                            Text(sub.author).foregroundStyle(.secondary)
                        }
                    }
                }
                if loadingEps { Text("Cargando episodios…") }
                if !epStatus.isEmpty { Text(epStatus).foregroundStyle(.secondary) }
                if !loadingEps && episodes.isEmpty {
                    Button("Reintentar") { Task { await open(sub) } }
                }
            }
            Section("Episodios") {
                ForEach(episodes.prefix(60)) { ep in episodeRow(ep, sub: sub) }
            }
        }
        .navigationTitle(sub.name)
        .task { await open(sub) }
    }
    func open(_ sub: PodcastSub) async {
        loadingEps = true; episodes = []; epStatus = ""
        if let (_, _, eps) = await Podcasts.fetchFeed(sub.feed) {
            episodes = eps
            epStatus = eps.isEmpty
                ? "Este podcast no trae episodios con audio en su feed."
                : "\(eps.count) episodios"
            PodcastStore.markKnown(eps.prefix(5).map { $0.id })
            fresh.removeAll { $0.0.feed == sub.feed }
        } else {
            epStatus = "No se pudo cargar el feed de este podcast. "
                + "Revisa la conexión y pulsa Reintentar."
        }
        loadingEps = false
    }
    func download(_ ep: PodcastEpisode, sub: PodcastSub) async {
        var req = URLRequest(url: URL(string: base + "/api/podcast/download")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: [
            "url": ep.audio, "title": ep.title, "podcast": sub.name,
            "artwork": sub.artwork])
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let jobId = obj["id"] as? String else {
            jobStatus[ep.id] = "El descargador no responde en \(base)"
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

// MARK: - TV TDT

struct TVChannel: Identifiable, Hashable {
    var id: String { tvgId.isEmpty ? name : tvgId + "|" + name }
    var name: String
    var group: String
    var logo: String
    var tvgId: String
    var streams: [String]
}

enum IPTV {
    static var listURL: String {
        let v = UserDefaults.standard.string(forKey: "iptvListURL") ?? ""
        return v.isEmpty ? "https://www.tdtchannels.com/lists/tv.m3u8" : v
    }
    static func attr(_ line: String, _ key: String) -> String {
        guard let r = line.range(of: key + "=\"") else { return "" }
        let rest = line[r.upperBound...]
        guard let end = rest.firstIndex(of: "\"") else { return "" }
        return String(rest[..<end])
    }
    static func parse(_ text: String) -> [TVChannel] {
        var channels: [TVChannel] = []
        var index: [String: Int] = [:]
        var pending: TVChannel?
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#EXTINF") {
                let name = line.components(separatedBy: ",").last?
                    .trimmingCharacters(in: .whitespaces) ?? "?"
                pending = TVChannel(name: name,
                                    group: attr(line, "group-title"),
                                    logo: attr(line, "tvg-logo"),
                                    tvgId: attr(line, "tvg-id"),
                                    streams: [])
            } else if line.hasPrefix("http"), var ch = pending {
                ch.streams = [line]
                if let i = index[ch.id] {
                    if !channels[i].streams.contains(line) {
                        channels[i].streams.append(line)
                    }
                } else {
                    index[ch.id] = channels.count
                    channels.append(ch)
                }
                pending = nil
            }
        }
        return channels
    }
    static func load() async -> [TVChannel] {
        guard let u = URL(string: listURL) else { return [] }
        var req = URLRequest(url: u)
        req.setValue("MusicaRadioTV/1.0", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let text = String(data: data, encoding: .utf8) else { return [] }
        return parse(text)
    }
    static func favorites() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: "iptvFavorites") ?? [])
    }
    static func saveFavorites(_ favs: Set<String>) {
        UserDefaults.standard.set(Array(favs), forKey: "iptvFavorites")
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
    @Environment(\.dismiss) var dismiss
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
                        if avPlayer.timeControlStatus == .playing { avPlayer.pause() } else { avPlayer.play() }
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
                        Button("Otra señal (\(streamIndex + 1)/\(ch.streams.count))") {
                            streamIndex = (streamIndex + 1) % ch.streams.count
                            start()
                        }
                    }
                }
            }.padding(40)
            .opacity(overlayVisible ? 1 : 0)
            .allowsHitTesting(overlayVisible)
        }
        .onAppear { start(); showOverlay() }
        .onDisappear { hideTask?.cancel(); avPlayer?.pause() }
        .onExitCommand { dismiss() }
        .onReceive(NotificationCenter.default.publisher(for: .sleepTimerFired)) { _ in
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
        start()
    }
    func start() {
        guard let ch = channel, let s = ch.streams[safe: streamIndex],
              let u = URL(string: s) else { return }
        UserDefaults.standard.set(ch.id, forKey: "lastTVChannel")
        notice = ""
        let p = AVPlayer(url: u)
        avPlayer = p
        p.play()
        // Si en 8 s no está reproduciendo, avisar y probar la siguiente señal.
        let expected = ch.id
        Task {
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard channel?.id == expected, let p = avPlayer,
                  p.timeControlStatus != .playing else { return }
            if streamIndex + 1 < ch.streams.count {
                streamIndex += 1
                notice = "Probando otra señal…"
                start()
            } else {
                notice = "Este canal no responde ahora mismo"
            }
        }
    }
}

struct TVView: View {
    @AppStorage("focusMode") var focusMode = false
    @State var channels: [TVChannel] = []
    @State var favorites: Set<String> = IPTV.favorites()
    @State var epg: [String: [String: String]] = [:]
    @State var loading = false
    @State var status = ""
    @State var query = ""
    @State var playingIndex: Int?
    var base: String {
        let v = UserDefaults.standard.string(forKey: "ytdlBase") ?? ""
        return v.isEmpty ? "http://192.168.8.165:8090" : v
    }
    var visible: [TVChannel] {
        let q = VideosView.fold(query.trimmingCharacters(in: .whitespaces))
        guard !q.isEmpty else { return channels }
        return channels.filter { VideosView.fold($0.name).contains(q) }
    }
    var groups: [(String, [TVChannel])] {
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
            List {
                if loading { Text("Cargando canales TDT…") }
                if !status.isEmpty { Text(status).foregroundStyle(.secondary) }
                if !focusMode {
                    Section("Buscar canal") {
                        TextField("Nombre del canal", text: $query)
                    }
                }
                let favs = visible.filter { favorites.contains($0.id) }
                if !favs.isEmpty {
                    Section("★ Favoritos") {
                        ForEach(favs) { ch in channelRow(ch) }
                    }
                }
                ForEach(groups, id: \.0) { group, list in
                    Section(group) {
                        ForEach(list) { ch in channelRow(ch) }
                    }
                }
            }
            .navigationTitle("TV TDT")
            .task { await load() }
            .toolbar { Button("Recargar") { Task { await load() } } }
            .fullScreenCover(isPresented: Binding(
                get: { playingIndex != nil },
                set: { if !$0 { playingIndex = nil } })) {
                if let i = playingIndex {
                    TVPlayerView(channels: visible, index: i)
                }
            }
        }
    }
    @ViewBuilder func channelRow(_ ch: TVChannel) -> some View {
        let now = epg[ch.tvgId]?["now"] ?? ""
        let next = epg[ch.tvgId]?["next"] ?? ""
        let last = UserDefaults.standard.string(forKey: "lastTVChannel") == ch.id
        HStack(spacing: 16) {
            if let u = URL(string: ch.logo), !ch.logo.isEmpty {
                AsyncImage(url: u) { $0.resizable() } placeholder: { Color.gray }
                    .frame(width: 72, height: 72).cornerRadius(8)
            }
            Button {
                playingIndex = visible.firstIndex(of: ch)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text((last ? "▶ " : "") + ch.name).font(.headline)
                    if !now.isEmpty {
                        Text("Ahora: \(now)").foregroundStyle(.secondary).lineLimit(1)
                    }
                    if !next.isEmpty {
                        Text("Después: \(next)").foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            Spacer()
            Button(favorites.contains(ch.id) ? "★" : "☆") {
                if favorites.contains(ch.id) { favorites.remove(ch.id) }
                else { favorites.insert(ch.id) }
                IPTV.saveFavorites(favorites)
            }
        }
        .listRowBackground(Color.primary.opacity(0.07))
    }
    func load() async {
        loading = true
        channels = await IPTV.load()
        loading = false
        status = channels.isEmpty
            ? "No se pudo cargar la lista TDT. Revisa la URL en Ajustes."
            : "\(channels.count) canales · flechas ◀ ▶ cambian de canal al ver"
        // EPG (ahora/después) vía el servicio de casa, que descomprime el XML.
        if let u = URL(string: base + "/api/epg"),
           let (data, resp) = try? await URLSession.shared.data(from: u),
           (resp as? HTTPURLResponse)?.statusCode == 200,
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: [String: String]] {
            epg = obj
        }
    }
}

// MARK: - Descargas: Real-Debrid y álbumes de Spotify (servicio de casa)

struct RDTorrent: Identifiable, Hashable {
    var id: String; var filename: String; var bytes: Int64; var status: String
    var links: Int; var added: String
}
struct RDFile: Identifiable, Hashable {
    var id: Int { index }
    var index: Int; var path: String; var bytes: Int64
}
struct RDCandidate: Identifiable, Hashable {
    var id: String { source + "-" + movieId }
    var source: String; var movieId: String; var title: String
    var originalTitle: String; var year: Int; var overview: String; var poster: String
    var dict: [String: Any] {
        ["source": source, "id": movieId, "title": title,
         "original_title": originalTitle, "year": year, "overview": overview,
         "poster": poster]
    }
}
struct SPArtist: Identifiable, Hashable {
    var id: String; var name: String; var url: String
}
struct SPAlbum: Identifiable, Hashable {
    var id: String; var name: String; var url: String; var year: Int; var tracks: Int
}

struct DownloadsView: View {
    @AppStorage("focusMode") var focusMode = false
    @State var rdStatus = ""
    @State var rdQuery = ""
    @State var torrents: [RDTorrent] = []
    @State var destination = "pelis"
    @State var plexRename = true
    @State var identify = true
    @State var rdMessage = ""
    @State var loading = false
    @State var detailTorrent: RDTorrent?
    @State var detailFiles: [RDFile] = []
    @State var selectedFiles: Set<Int> = []
    @State var candidates: [RDCandidate] = []
    @State var pendingTorrentId = ""
    @State var pendingFileIndexes: [Int]?
    @State var jobLines: [(kind: String, line: String)] = []
    @State var kind = "youtube"
    var folderText: String {
        switch kind {
        case "pelis": return "📁 Carpeta: //192.168.8.113/Pelis"
        case "series": return "📁 Carpeta: //192.168.8.113/Series"
        case "spotify": return "📁 Carpeta: //192.168.8.113/Musica/<álbum>"
        case "podcast": return "📁 Carpeta: disco del router · Musica/Podcasts/<podcast>"
        default: return "📁 Carpeta: disco del router · Videos/Youtube/<canal>/Season 01"
        }
    }
    var kindJobs: [String] {
        let want = kind == "pelis" ? "rd-pelis" : kind == "series" ? "rd-series" : kind
        return jobLines.filter { $0.kind == want }.map { $0.line }
    }

    @State var spQuery = ""
    @State var spArtists: [SPArtist] = []
    @State var spAlbums: [SPAlbum] = []
    @State var spSelected: Set<String> = []
    @State var spMessage = ""
    @State var spLoading = false

    var base: String {
        let v = UserDefaults.standard.string(forKey: "ytdlBase") ?? ""
        return v.isEmpty ? "http://192.168.8.165:8090" : v
    }
    func human(_ n: Int64) -> String {
        if n <= 0 { return "?" }
        let units = ["B", "KB", "MB", "GB", "TB"]
        var v = Double(n); var i = 0
        while v >= 1024 && i < 4 { v /= 1024; i += 1 }
        return i == 0 ? "\(n) B" : String(format: "%.2f %@", v, units[i])
    }
    func normalized(_ s: String) -> String {
        s.folding(options: .diacriticInsensitive, locale: Locale(identifier: "es_ES"))
            .lowercased()
    }
    var filteredTorrents: [RDTorrent] {
        let q = normalized(rdQuery.trimmingCharacters(in: .whitespaces))
        if q.isEmpty { return torrents }
        return torrents.filter { normalized($0.filename).contains(q) }
    }
    var body: some View {
        NavigationStack {
            List {
                Section("Tipo de descarga") {
                    Picker("Tipo", selection: $kind) {
                        Text("YouTube").tag("youtube")
                        Text("Películas RD").tag("pelis")
                        Text("Series RD").tag("series")
                        Text("Canciones Spotify").tag("spotify")
                        Text("Podcasts").tag("podcast")
                    }
                    .onChange(of: kind) { _, v in
                        if v == "pelis" || v == "series" { destination = v }
                    }
                    Text(folderText).foregroundStyle(.secondary)
                    if kind == "youtube" {
                        Text("Busca y descarga vídeos en la pestaña YouTube; aquí ves sus trabajos.")
                            .foregroundStyle(.secondary)
                    }
                    if kind == "podcast" {
                        Text("Descarga episodios desde la pestaña Podcasts; aquí ves sus trabajos.")
                            .foregroundStyle(.secondary)
                    }
                }
                if kind == "pelis" || kind == "series" {
                Section(kind == "pelis" ? "Películas Real-Debrid" : "Series Real-Debrid") {
                    if !rdStatus.isEmpty { Text(rdStatus).foregroundStyle(.secondary) }
                    if !focusMode {
                        TextField("Buscar en tus torrents", text: $rdQuery)
                            .onSubmit { Task { await loadTorrents() } }
                    }
                    Text(folderText).foregroundStyle(.secondary)
                    Toggle("Renombrar para Plex", isOn: $plexRename)
                    Toggle("Identificar película", isOn: $identify)
                    Button(loading ? "Cargando…" : "⟳ Actualizar torrents") {
                        Task { await loadTorrents() }
                    }
                    if !rdMessage.isEmpty { Text(rdMessage).foregroundStyle(.secondary) }
                }
                if !candidates.isEmpty {
                    Section("¿Qué película es?") {
                        ForEach(candidates) { c in
                            VStack(alignment: .leading, spacing: 6) {
                                Text("\(c.title) (\(c.year))").font(.headline)
                                if !c.originalTitle.isEmpty {
                                    Text(c.originalTitle).foregroundStyle(.secondary)
                                }
                                if !c.overview.isEmpty {
                                    Text(c.overview).foregroundStyle(.secondary).lineLimit(3)
                                }
                                Button("✔ Usar esta película") {
                                    Task { await downloadTorrent(id: pendingTorrentId,
                                                                 fileIndexes: pendingFileIndexes,
                                                                 movie: c, skipIdentify: false) }
                                }
                            }
                        }
                        Button("Descargar sin identificar") {
                            Task { await downloadTorrent(id: pendingTorrentId,
                                                         fileIndexes: pendingFileIndexes,
                                                         movie: nil, skipIdentify: true) }
                        }
                        Button("Cancelar") { candidates = [] }
                    }
                }
                if let t = detailTorrent {
                    Section("Archivos de \(t.filename)") {
                        ForEach(detailFiles) { f in
                            Toggle(isOn: Binding(
                                get: { selectedFiles.contains(f.index) },
                                set: { on in
                                    if on { selectedFiles.insert(f.index) }
                                    else { selectedFiles.remove(f.index) }
                                })) {
                                VStack(alignment: .leading) {
                                    Text(f.path)
                                    Text(human(f.bytes)).foregroundStyle(.secondary)
                                }
                            }
                        }
                        Button("⬇ Descargar seleccionados (\(selectedFiles.count))") {
                            Task { await downloadTorrent(id: t.id,
                                                         fileIndexes: Array(selectedFiles).sorted(),
                                                         movie: nil, skipIdentify: false) }
                        }
                        Button("Cerrar archivos") { detailTorrent = nil; detailFiles = [] }
                    }
                }
                Section("Mis torrents (\(filteredTorrents.count))") {
                    ForEach(filteredTorrents) { t in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(t.filename).font(.headline)
                            Text("\(human(t.bytes)) · \(t.status == "downloaded" ? "listo" : t.status) · \(t.links) enlaces")
                                .foregroundStyle(.secondary)
                            if t.status == "downloaded" {
                                HStack {
                                    Button("⬇ Descargar") {
                                        Task { await downloadTorrent(id: t.id, fileIndexes: nil,
                                                                     movie: nil, skipIdentify: false) }
                                    }
                                    Button("Archivos…") { Task { await loadFiles(t) } }
                                }
                            }
                        }
                        .listRowBackground(Color.primary.opacity(0.07))
                    }
                }
                }
                if kind == "spotify" {
                Section("Canciones Spotify") {
                    if !focusMode {
                        TextField("Nombre del artista", text: $spQuery)
                            .onSubmit { Task { await searchArtist() } }
                    }
                    Button(spLoading ? "Buscando…" : "Buscar artista") {
                        Task { await searchArtist() }
                    }
                    if !spMessage.isEmpty { Text(spMessage).foregroundStyle(.secondary) }
                    ForEach(spArtists) { a in
                        Button(a.name) { Task { await loadAlbums(a) } }
                    }
                    ForEach(spAlbums) { a in
                        Toggle(isOn: Binding(
                            get: { spSelected.contains(a.id) },
                            set: { on in
                                if on { spSelected.insert(a.id) } else { spSelected.remove(a.id) }
                            })) {
                            VStack(alignment: .leading) {
                                Text(a.name).font(.headline)
                                Text("\(a.year) · \(a.tracks) pistas").foregroundStyle(.secondary)
                            }
                        }
                        .listRowBackground(Color.primary.opacity(0.07))
                    }
                    if !spAlbums.isEmpty {
                        Button("⬇ Descargar álbumes marcados (\(spSelected.count))") {
                            Task { await downloadAlbums() }
                        }
                    }
                }
                }
                Section("Trabajos") {
                    if kindJobs.isEmpty {
                        Text("Ningún trabajo de este tipo todavía.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(kindJobs, id: \.self) { line in
                        Text(line).foregroundStyle(.secondary)
                    }
                    Button("⟳ Actualizar trabajos") { Task { await loadJobs() } }
                }
            }
            .navigationTitle("Descargas")
            .task { await loadStatus(); await loadJobs() }
        }
    }
    func api(_ path: String, method: String = "GET", body: [String: Any]? = nil) async -> (Int, Any?) {
        guard let url = URL(string: base + path) else { return (0, nil) }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 180
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        guard let (data, resp) = try? await URLSession.shared.data(for: req) else { return (0, nil) }
        return ((resp as? HTTPURLResponse)?.statusCode ?? 0,
                try? JSONSerialization.jsonObject(with: data))
    }
    func loadStatus() async {
        let (_, obj) = await api("/api/rd/status")
        if let o = obj as? [String: Any] {
            if let e = o["error"] as? String {
                rdStatus = e
            } else {
                let days = o["premium_days"] as? Int
                rdStatus = "👤 \(o["username"] as? String ?? "") · \(o["type"] as? String ?? "") · caduca \(o["expiration"] as? String ?? "")"
                    + (days != nil ? " (\(days!) días)" : "")
            }
        } else {
            rdStatus = "El descargador no responde en \(base)"
        }
    }
    func loadTorrents() async {
        loading = true; defer { loading = false }
        let (_, obj) = await api("/api/rd/torrents")
        if let o = obj as? [String: Any], let e = o["error"] as? String {
            rdMessage = e; torrents = []; return
        }
        guard let arr = obj as? [[String: Any]] else {
            rdMessage = "El descargador no responde en \(base)"; return
        }
        torrents = arr.compactMap { t in
            guard let id = t["id"] as? String else { return nil }
            return RDTorrent(id: id, filename: t["filename"] as? String ?? "?",
                             bytes: (t["bytes"] as? NSNumber)?.int64Value ?? 0,
                             status: t["status"] as? String ?? "",
                             links: t["links"] as? Int ?? 0,
                             added: t["added"] as? String ?? "")
        }
        rdMessage = "\(torrents.count) torrents cargados"
        await loadStatus()
    }
    func loadFiles(_ t: RDTorrent) async {
        let (_, obj) = await api("/api/rd/torrents/" + t.id)
        guard let o = obj as? [String: Any] else {
            rdMessage = "El descargador no responde en \(base)"; return
        }
        if let e = o["error"] as? String { rdMessage = e; return }
        detailFiles = (o["files"] as? [[String: Any]] ?? []).map { f in
            RDFile(index: f["index"] as? Int ?? 0, path: f["path"] as? String ?? "?",
                   bytes: (f["bytes"] as? NSNumber)?.int64Value ?? 0)
        }
        selectedFiles = Set(detailFiles.map { $0.index })
        detailTorrent = t
    }
    func downloadTorrent(id: String, fileIndexes: [Int]?, movie: RDCandidate?, skipIdentify: Bool) async {
        var body: [String: Any] = ["torrent_id": id, "destination": destination,
                                   "plex": plexRename, "identificar": identify,
                                   "skip_identify": skipIdentify]
        if let fileIndexes { body["file_indexes"] = fileIndexes }
        if let movie { body["movie"] = movie.dict }
        rdMessage = "Encolando…"
        let (code, obj) = await api("/api/rd/download", method: "POST", body: body)
        guard let o = obj as? [String: Any] else {
            rdMessage = "El descargador no responde en \(base)"; return
        }
        if code == 409, o["needs_choice"] as? Bool == true {
            pendingTorrentId = id
            pendingFileIndexes = fileIndexes
            candidates = (o["candidates"] as? [[String: Any]] ?? []).prefix(10).map { c in
                RDCandidate(source: c["source"] as? String ?? "",
                            movieId: c["id"] as? String ?? "",
                            title: c["title"] as? String ?? "?",
                            originalTitle: c["original_title"] as? String ?? "",
                            year: c["year"] as? Int ?? 0,
                            overview: c["overview"] as? String ?? "",
                            poster: c["poster"] as? String ?? "")
            }
            rdMessage = o["error"] as? String ?? "Elige la película"
            return
        }
        candidates = []
        if let e = o["error"] as? String {
            rdMessage = "Error: \(e)"
        } else {
            let n = (o["jobs"] as? [[String: Any]])?.count ?? 0
            var text = "En cola: \(n) archivo(s)"
            if let m = o["movie"] as? [String: Any] {
                text += " · \(m["title"] as? String ?? "") (\(m["year"] as? Int ?? 0))"
            }
            rdMessage = text
        }
        await loadJobs()
    }
    func searchArtist() async {
        let q = spQuery.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        spLoading = true; defer { spLoading = false }
        spMessage = "Buscando artista… (puede tardar unos segundos)"
        var comps = URLComponents(string: base + "/api/spotify/search")!
        comps.queryItems = [URLQueryItem(name: "q", value: q)]
        guard let url = comps.url,
              let (data, _) = try? await URLSession.shared.data(from: url),
              let obj = try? JSONSerialization.jsonObject(with: data) else {
            spMessage = "El descargador no responde en \(base)"; return
        }
        if let o = obj as? [String: Any], let e = o["error"] as? String {
            spMessage = e; return
        }
        spArtists = (obj as? [[String: Any]] ?? []).compactMap { a in
            guard let id = a["id"] as? String else { return nil }
            return SPArtist(id: id, name: a["name"] as? String ?? "?", url: a["url"] as? String ?? "")
        }
        spAlbums = []; spSelected = []
        spMessage = spArtists.isEmpty ? "Sin resultados" : "Elige el artista"
    }
    func loadAlbums(_ a: SPArtist) async {
        spLoading = true; defer { spLoading = false }
        spMessage = "Leyendo discografía de \(a.name)…"
        let (_, obj) = await api("/api/spotify/artist/" + a.id + "/albums")
        if let o = obj as? [String: Any], let e = o["error"] as? String {
            spMessage = e; return
        }
        spAlbums = (obj as? [[String: Any]] ?? []).compactMap { al in
            guard let id = al["id"] as? String else { return nil }
            return SPAlbum(id: id, name: al["name"] as? String ?? "?",
                           url: al["url"] as? String ?? "",
                           year: al["year"] as? Int ?? 0,
                           tracks: al["tracks"] as? Int ?? 0)
        }
        spSelected = []
        spMessage = "\(spAlbums.count) álbumes (sin lanzamientos de menos de 3 pistas)"
    }
    func downloadAlbums() async {
        let sel = spAlbums.filter { spSelected.contains($0.id) }
        guard !sel.isEmpty else { spMessage = "Marca algún álbum."; return }
        let body: [String: Any] = ["albums": sel.map {
            ["name": $0.name, "url": $0.url, "tracks": $0.tracks] as [String: Any]
        }]
        let (_, obj) = await api("/api/spotify/download", method: "POST", body: body)
        if let o = obj as? [String: Any], let e = o["error"] as? String {
            spMessage = "Error: \(e)"
        } else if obj != nil {
            spMessage = "En cola. Se verá en Trabajos."
        } else {
            spMessage = "El descargador no responde en \(base)"
        }
        await loadJobs()
    }
    func loadJobs() async {
        let (_, obj) = await api("/api/jobs")
        guard let arr = obj as? [[String: Any]] else { return }
        jobLines = arr.suffix(30).reversed().map { j in
            var line = "\(j["title"] as? String ?? "") — \(j["status"] as? String ?? "") \(j["progress"] as? Int ?? 0)%"
            if let speed = j["speed"] as? Int, speed > 0 {
                line += " · \(human(Int64(speed)))/s"
            }
            if let eta = j["eta"] as? Int, eta > 0 {
                line += " · quedan \(eta / 60):\(String(format: "%02d", eta % 60))"
            }
            if let e = j["error"] as? String, !e.isEmpty { line += " · \(e)" }
            if let n = j["note"] as? String, !n.isEmpty { line += " · \(n)" }
            if let f = j["file"] as? String, !f.isEmpty {
                line += "\n📁 \(j["folder"] as? String ?? "") · \(f)"
            }
            return (kind: j["kind"] as? String ?? "youtube", line: line)
        }
    }
}

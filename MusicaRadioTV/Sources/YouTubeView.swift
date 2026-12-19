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
                    ClientLog.report(tab: "YouTube", category: "reproduccion",
                                     message: "No se pudo reproducir vídeo de YouTube: "
                                         + (p.currentItem?.error?.localizedDescription ?? ""))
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
                    CachedAsyncImage(url: URL(string: result.thumbnail)) { $0.resizable() }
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
            CachedAsyncImage(url: URL(string: r.thumbnail)) { $0.resizable() }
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
            ClientLog.report(tab: "YouTube", category: "busqueda",
                             message: "El descargador no responde al buscar en YouTube")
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
                ClientLog.report(tab: "YouTube", category: "red",
                                 message: "El descargador no responde al preparar vídeo")
                return
            }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
        status = "Tarda demasiado en preparar el vídeo"
        ClientLog.report(tab: "YouTube", category: "reproduccion",
                         message: "Tarda demasiado en preparar el vídeo")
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

import SwiftUI
import AVFoundation

// Música y Radio para Apple TV: FrameAmp (Plex) + Radio Frame en una app.
// v0.1 preparada sin compilar (sin Mac local): se compila en GitHub Actions
// sin firma y se instala/firma con atvloadly, igual que Nuvio y MonkTV.

struct Station: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var url: String
}

struct PlexItem: Identifiable, Hashable {
    let id: String          // ratingKey
    let title: String
    let subtitle: String
    let thumb: String?      // ruta relativa en el servidor
    let type: String        // artist / album / track / playlist
    let partKey: String?    // solo pistas
}

@MainActor
final class Player: ObservableObject {
    @Published var title = ""
    @Published var subtitle = ""
    @Published var isPlaying = false
    @Published var black = false
    private var av: AVPlayer?
    private var queue: [(title: String, subtitle: String, url: URL)] = []
    private var index = 0
    private var blackTask: Task<Void, Never>?
    var blackDelay: Double {
        let v = UserDefaults.standard.double(forKey: "blackDelay")
        return v == 0 ? 8 : v
    }

    func playQueue(_ items: [(String, String, URL)], start: Int = 0) {
        queue = items.map { ($0.0, $0.1, $0.2) }
        index = start
        playCurrent()
    }
    func playRadio(_ s: Station) {
        guard let u = URL(string: s.url) else { return }
        queue = [(s.name, "Radio", u)]; index = 0; playCurrent()
    }
    private func playCurrent() {
        guard queue.indices.contains(index) else { return }
        let item = queue[index]
        title = item.title; subtitle = item.subtitle
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        try? AVAudioSession.sharedInstance().setActive(true)
        av = AVPlayer(url: item.url)
        av?.play(); isPlaying = true
        NotificationCenter.default.removeObserver(self)
        NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime,
            object: av?.currentItem, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.next() }
        }
        scheduleBlack()
    }
    func toggle() {
        if isPlaying { av?.pause(); isPlaying = false; black = false; blackTask?.cancel() }
        else { av?.play(); isPlaying = true; scheduleBlack() }
    }
    func next() { if index + 1 < queue.count { index += 1; playCurrent() } }
    func previous() { if index > 0 { index -= 1; playCurrent() } }
    func wake() { black = false; scheduleBlack() }
    private func scheduleBlack() {
        blackTask?.cancel()
        guard isPlaying else { return }
        let d = blackDelay
        blackTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(d * 1_000_000_000))
            if !Task.isCancelled { self?.black = true }
        }
    }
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
        serverURL = server.hasSuffix("/") ? String(server.dropLast()) : server
        self.token = token
        UserDefaults.standard.set(serverURL, forKey: "plexServer")
        UserDefaults.standard.set(token, forKey: "plexToken")
        status = "Guardado"
    }
    // Enlace con código en plex.tv/link, como FrameAmp.
    func startPIN() async {
        var req = URLRequest(url: URL(string: "https://plex.tv/api/v2/pins?strong=true")!)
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
            // Preferir conexión local (misma red que el Mac mini).
            let sorted = conns.sorted { (($0["local"] as? Bool) ?? false) && !(($1["local"] as? Bool) ?? false) }
            if let uri = sorted.first?["uri"] as? String {
                saveManual(server: uri, token: token); pinCode = ""; status = "Conectado a tu Plex"; return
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
        let rows = (mc["Metadata"] as? [[String: Any]]) ?? (mc["Directory"] as? [[String: Any]]) ?? []
        return rows.map { r in
            let part = ((r["Media"] as? [[String: Any]])?.first?["Part"] as? [[String: Any]])?.first?["key"] as? String
            return PlexItem(id: "\(r["ratingKey"] ?? r["key"] ?? UUID().uuidString)",
                title: r["title"] as? String ?? "?",
                subtitle: (r["parentTitle"] as? String) ?? (r["grandparentTitle"] as? String) ?? "",
                thumb: r["thumb"] as? String,
                type: r["type"] as? String ?? "",
                partKey: part)
        }
    }
    func sections() async -> [PlexItem] {
        await get("/library/sections").filter { $0.type == "artist" }
    }
    func streamURL(for item: PlexItem) -> URL? {
        guard let key = item.partKey else { return nil }
        return URL(string: "\(serverURL)\(key)?X-Plex-Token=\(token)")
    }
    func thumbURL(_ item: PlexItem) -> URL? {
        guard let t = item.thumb else { return nil }
        return URL(string: "\(serverURL)\(t)?X-Plex-Token=\(token)")
    }
}

struct ContentView: View {
    @EnvironmentObject var player: Player
    var body: some View {
        ZStack {
            TabView {
                PlexView().tabItem { Label("Música Plex", systemImage: "music.note.list") }
                RadioView().tabItem { Label("Radio", systemImage: "radio") }
                SettingsView().tabItem { Label("Ajustes", systemImage: "gearshape") }
            }
            if player.black {
                Color.black.ignoresSafeArea()
                    .onTapGesture { player.wake() }
            } else if !player.title.isEmpty {
                VStack { Spacer()
                    HStack {
                        VStack(alignment: .leading) {
                            Text(player.title).font(.headline)
                            Text(player.subtitle).font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(player.isPlaying ? "⏸" : "▶") { player.toggle() }
                        Button("⏭") { player.next() }
                    }.padding().background(.thinMaterial)
                }
            }
        }
        .onPlayPauseCommand { player.toggle() }
    }
}

struct PlexView: View {
    @EnvironmentObject var plex: Plex
    @EnvironmentObject var player: Player
    @State var items: [PlexItem] = []
    @State var pathTitle = "Artistas"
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
                        Text("O conexión manual en Ajustes.").foregroundStyle(.secondary)
                    }
                } else {
                    List(items) { item in
                        Button {
                            Task { await open(item) }
                        } label: {
                            HStack {
                                if let u = plex.thumbURL(item) {
                                    AsyncImage(url: u) { $0.resizable() } placeholder: { Color.gray }
                                        .frame(width: 80, height: 80).cornerRadius(8)
                                }
                                VStack(alignment: .leading) {
                                    Text(item.title)
                                    if !item.subtitle.isEmpty { Text(item.subtitle).foregroundStyle(.secondary) }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(pathTitle)
            .task { await loadHome() }
            .toolbar {
                Button("Artistas") { Task { await loadHome() } }
                Button("Álbumes") { Task { await loadAlbums() } }
                Button("Listas") { Task { items = await plex.get("/playlists?playlistType=audio"); pathTitle = "Listas" } }
            }
        }
    }
    func loadHome() async {
        guard plex.connected else { return }
        pathTitle = "Artistas"
        if let s = await plex.sections().first {
            items = await plex.get("/library/sections/\(s.id)/all?type=8")
        }
    }
    func loadAlbums() async {
        pathTitle = "Álbumes"
        if let s = await plex.sections().first {
            items = await plex.get("/library/sections/\(s.id)/all?type=9")
        }
    }
    func open(_ item: PlexItem) async {
        switch item.type {
        case "artist":
            pathTitle = item.title
            items = await plex.get("/library/metadata/\(item.id)/children")
        case "album", "playlist":
            let tracks = item.type == "album"
                ? await plex.get("/library/metadata/\(item.id)/children")
                : await plex.get("/playlists/\(item.id)/items")
            let queue: [(String, String, URL)] = tracks.compactMap { t in
                plex.streamURL(for: t).map { (t.title, t.subtitle.isEmpty ? item.title : t.subtitle, $0) }
            }
            if !queue.isEmpty { player.playQueue(queue) }
            items = tracks; pathTitle = item.title
        case "track":
            if let u = plex.streamURL(for: item) {
                player.playQueue([(item.title, item.subtitle, u)])
            }
        default: break
        }
    }
}

struct RadioView: View {
    @EnvironmentObject var player: Player
    @State var stations: [Station] = RadioView.load()
    @State var newName = ""
    @State var newURL = ""
    @State var query = ""
    @State var results: [Station] = []
    @State var searching = false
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
    }
    func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        searching = true; defer { searching = false }
        var comps = URLComponents(string: "https://de1.api.radio-browser.info/json/stations/search")!
        comps.queryItems = [
            URLQueryItem(name: "name", value: q),
            URLQueryItem(name: "limit", value: "30"),
            URLQueryItem(name: "hidebroken", value: "true"),
            URLQueryItem(name: "order", value: "clickcount"),
            URLQueryItem(name: "reverse", value: "true"),
        ]
        var req = URLRequest(url: comps.url!)
        req.setValue("MusicaRadioTV/0.2", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            results = []; return
        }
        results = arr.compactMap { r in
            guard let name = r["name"] as? String, !name.isEmpty else { return nil }
            let url = (r["url_resolved"] as? String) ?? (r["url"] as? String) ?? ""
            guard !url.isEmpty else { return nil }
            let country = r["country"] as? String ?? ""
            return Station(name: country.isEmpty ? name : "\(name) (\(country))", url: url)
        }
    }
    var body: some View {
        NavigationStack {
            List {
                ForEach(stations) { s in
                    Button(s.name) { player.playRadio(s) }
                }
                .onDelete { stations.remove(atOffsets: $0); save() }
                Section("Buscar emisora") {
                    TextField("Nombre de la emisora", text: $query)
                        .onSubmit { Task { await search() } }
                    Button(searching ? "Buscando…" : "Buscar") { Task { await search() } }
                    ForEach(results) { s in
                        HStack {
                            Button(s.name) { player.playRadio(s) }
                            Spacer()
                            Button("Guardar") {
                                if !stations.contains(where: { $0.url == s.url }) {
                                    stations.append(s); save()
                                }
                            }
                        }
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
            }.navigationTitle("Radio")
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var plex: Plex
    @State var server = ""
    @State var token = ""
    @State var delay = UserDefaults.standard.double(forKey: "blackDelay") == 0 ? 8.0
        : UserDefaults.standard.double(forKey: "blackDelay")
    var body: some View {
        NavigationStack {
            Form {
                Section("Pantalla en negro (segundos)") {
                    Picker("Segundos", selection: $delay) {
                        ForEach([5.0, 8, 15, 30, 60], id: \.self) { Text("\(Int($0))").tag($0) }
                    }.onChange(of: delay) { _, v in UserDefaults.standard.set(v, forKey: "blackDelay") }
                }
                Section("Plex manual") {
                    TextField("http://192.168.8.x:32400", text: $server)
                    TextField("X-Plex-Token", text: $token)
                    Button("Guardar conexión") { plex.saveManual(server: server, token: token) }
                    if plex.connected { Text("Conectado: \(plex.serverURL)") }
                }
            }.navigationTitle("Ajustes")
        }
    }
}

@main
struct MusicaRadioTVApp: App {
    @StateObject var player = Player()
    @StateObject var plex = Plex()
    var body: some Scene {
        WindowGroup {
            ContentView().environmentObject(player).environmentObject(plex)
        }
    }
}

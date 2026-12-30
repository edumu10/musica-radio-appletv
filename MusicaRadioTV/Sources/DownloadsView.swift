import SwiftUI
import AVFoundation
import AVKit
import UIKit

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
    var id: String; var name: String; var url: String; var image: String = ""
}
struct SPAlbum: Identifiable, Hashable {
    var id: String; var name: String; var url: String; var year: Int; var tracks: Int; var image: String = ""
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
        case "pelis": return "📁 Carpeta: Mint · Pelis"
        case "series": return "📁 Carpeta: Mint · Series"
        case "spotify": return "📁 Carpeta: Mint · Música/<artista>/<álbum>"
        case "podcast": return "📁 Carpeta: disco del router · Musica/Podcasts/<podcast>"
        default: return "📁 Carpeta: disco del router · Videos/Youtube/<canal>"
        }
    }
    var kindJobs: [String] {
        let want = kind == "pelis" ? "rd-pelis" : kind == "series" ? "rd-series" : kind
        return jobLines.filter { $0.kind == want }.map { $0.line }
    }

    @State var spQuery = ""
    @State var spArtists: [SPArtist] = []
    @State var spArtistShown = ""
    @State var spAlbums: [SPAlbum] = []
    @State var spSelected: Set<String> = []
    @State var spMessage = ""
    @State var spLoading = false
    @State var ytWatched: [YTResult] = []
    @State var podListened: [PodcastListened.Item] = []
    @State var selected: Set<String> = []
    @State var podJob: [String: String] = [:]
    @ObservedObject var podLib = PodcastLibrary.shared
    @State var ytJob: [String: String] = [:]
    @State var link = ""
    @AppStorage("ytQuality") var quality = "1080"

    var base: String {
        PureLogic.serviceBase(raw: UserDefaults.standard.string(forKey: "ytdlBase"),
                              fallback: PureLogic.defaultServiceBase)
    }
    func human(_ n: Int64) -> String {
        if n <= 0 { return "?" }
        let units = ["B", "KB", "MB", "GB", "TB"]
        var v = Double(n); var i = 0
        while v >= 1024 && i < 4 { v /= 1024; i += 1 }
        return i == 0 ? "\(n) B" : String(format: "%.2f %@", v, units[i])
    }
    func normalized(_ s: String) -> String { PureLogic.normalized(s) }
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
                        selected = []
                        if v == "pelis" || v == "series" { destination = v }
                    }
                    Text(folderText).foregroundStyle(.secondary)
                    if kind == "youtube" && ytWatched.isEmpty {
                        Text("Aquí saldrán los vídeos que veas en la pestaña YouTube, para descargarlos.")
                            .foregroundStyle(.secondary)
                    }
                    if kind == "podcast" && podListened.isEmpty && podLib.subs.isEmpty {
                        Text("Aquí saldrán los episodios que escuches y tus podcasts suscritos.")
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
                // Lo que tienes en Real-Debrid, lo último primero. OK descarga
                // al PC; mantener pulsado OK para elegir archivos sueltos.
                Section("En tu Real-Debrid (\(filteredTorrents.count)) · OK marca · mantén pulsado para elegir archivos") {
                    if loading && torrents.isEmpty { WaitingView(label: "Cargando tus torrents…").foregroundStyle(.secondary) }
                    selectionRows(filteredTorrents.filter { $0.status == "downloaded" }.map(\.id)) {
                        await downloadSelectedTorrents()
                    }
                    ForEach(filteredTorrents) { t in
                        Button {
                            guard t.status == "downloaded" else {
                                rdMessage = "«\(t.filename)» aún no está listo en Real-Debrid (\(t.status))."
                                return
                            }
                            toggle(t.id)
                        } label: {
                            HStack(spacing: 16) {
                                Image(systemName: t.status != "downloaded" ? "hourglass"
                                      : (selected.contains(t.id) ? "checkmark.circle.fill" : "circle"))
                                    .font(.title3)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(t.filename).font(.headline).lineLimit(1)
                                    Text("\(human(t.bytes)) · \(t.status == "downloaded" ? "listo" : t.status)\(t.added.isEmpty ? "" : " · " + String(t.added.prefix(10)))")
                                        .font(.callout).opacity(0.7)
                                }
                            }
                        }
                        .buttonStyle(FocusRowStyle())
                        .listRowBackground(Color.clear)
                        .contextMenu {
                            Button("Elegir archivos…") { Task { await loadFiles(t) } }
                        }
                    }
                }
                }
                if kind == "youtube" {
                    Section("Descargar de YouTube") {
                        if !focusMode {
                            TextField("Pegar enlace de vídeo o playlist (máx. 100)", text: $link)
                                .onSubmit { Task { await downloadLink() } }
                            Button("⬇ Descargar enlace") { Task { await downloadLink() } }
                            if let s = ytJob[linkKey] {
                                Text(s).foregroundStyle(.secondary)
                            }
                        }
                        Picker("Calidad al descargar", selection: $quality) {
                            Text("720p").tag("720")
                            Text("1080p").tag("1080")
                            Text("Mejor").tag("best")
                        }
                    }
                }
                if kind == "youtube" && !ytWatched.isEmpty {
                    // Lo visto en la app, lo último primero. OK descarga el
                    // vídeo al disco; mantener pulsado para solo el audio.
                    Section("Vistos (\(ytWatched.count)) · OK marca · mantén pulsado para solo audio") {
                        selectionRows(ytWatched.map(\.id)) {
                            for v in ytWatched where selected.contains(v.id) {
                                selected.remove(v.id)
                                Task { await downloadYT(v, audio: false) }
                            }
                        }
                        ForEach(ytWatched) { v in
                            Button {
                                toggle(v.id)
                            } label: {
                                HStack(spacing: 20) {
                                    Image(systemName: selected.contains(v.id) ? "checkmark.circle.fill" : "circle")
                                        .font(.title3)
                                    CachedAsyncImage(url: URL(string: v.thumbnail)) {
                                        $0.resizable().scaledToFill()
                                    } placeholder: { Color.secondary.opacity(0.25) }
                                        .frame(width: 160, height: 90)
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(PureLogic.cleanVideoTitle(name: v.title, channel: v.channel)).font(.headline).lineLimit(2)
                                        Text(ytJob[v.id] ?? v.channel).font(.callout).opacity(0.7)
                                    }
                                }
                            }
                            .buttonStyle(FocusRowStyle())
                            .listRowBackground(Color.clear)
                            .contextMenu {
                                Button("Descargar solo audio") { Task { await downloadYT(v, audio: true) } }
                                Button("Quitar de la lista") {
                                    ytWatched.removeAll { $0.id == v.id }
                                    UserDefaults.standard.set(try? JSONEncoder().encode(ytWatched),
                                                              forKey: YTWatched.key)
                                }
                            }
                        }
                    }
                }
                if kind == "podcast" && !podListened.isEmpty {
                    Section("Escuchados (\(podListened.count)) · OK marca") {
                        selectionRows(podListened.map(\.id)) {
                            for e in podListened where selected.contains(e.id) {
                                selected.remove(e.id)
                                Task { await downloadPod(e) }
                            }
                        }
                        ForEach(podListened) { e in
                            Button { toggle(e.id) } label: {
                                HStack(spacing: 20) {
                                    Image(systemName: selected.contains(e.id) ? "checkmark.circle.fill" : "circle")
                                        .font(.title3)
                                    CachedAsyncImage(url: URL(string: e.artwork)) {
                                        $0.resizable().scaledToFill()
                                    } placeholder: { Color.secondary.opacity(0.25) }
                                        .frame(width: 90, height: 90)
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(e.title).font(.headline).lineLimit(1)
                                        Text(podJob[e.id] ?? e.podcast).font(.callout).opacity(0.7)
                                    }
                                }
                            }
                            .buttonStyle(FocusRowStyle())
                            .listRowBackground(Color.clear)
                            .contextMenu {
                                Button("Quitar de la lista") {
                                    podListened.removeAll { $0.id == e.id }
                                    UserDefaults.standard.set(try? JSONEncoder().encode(podListened),
                                                              forKey: PodcastListened.key)
                                }
                            }
                        }
                    }
                }
                if kind == "podcast" && !podLib.subs.isEmpty {
                    Section("Lista completa · elige un podcast y mantén pulsado un episodio para descargarlo") {
                        ForEach(podLib.subs) { sub in
                            NavigationLink(value: sub) {
                                HStack(spacing: 20) {
                                    CachedAsyncImage(url: URL(string: sub.artwork)) {
                                        $0.resizable().scaledToFill()
                                    } placeholder: { Color.secondary.opacity(0.25) }
                                        .frame(width: 90, height: 90)
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                    Text(sub.name).font(.headline).lineLimit(1)
                                }
                            }
                        }
                    }
                }
                if kind == "spotify" {
                // Estilo Spotify: artistas en fila con foto redonda; discos en
                // cuadrícula con carátula, OK marca/desmarca.
                Section("Canciones Spotify") {
                    TextField("Buscar artista", text: $spQuery)
                        .onSubmit { Task { await searchArtist() } }
                    if spLoading || !spMessage.isEmpty {
                        Text(spLoading ? "Buscando…" : spMessage).foregroundStyle(.secondary)
                    }
                }
                if !spArtists.isEmpty {
                    Section("Artistas") {
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 40) {
                                ForEach(spArtists) { a in
                                    ArtworkCard(url: URL(string: a.image), title: a.name,
                                                subtitle: spArtistShown == a.id ? "▼ discos" : "",
                                                size: 180, round: true,
                                                placeholderIcon: "person.fill") {
                                        Task { await loadAlbums(a) }
                                    }
                                }
                            }
                            .padding(.vertical, 20)
                        }
                        .listRowBackground(Color.clear)
                        .focusSection()
                    }
                }
                if !spAlbums.isEmpty {
                    Section("Discos (\(spAlbums.count)) · OK marca") {
                        let all = spAlbums.allSatisfy { spSelected.contains($0.id) }
                        Button(all ? "Quitar toda la selección" : "Seleccionar todo (\(spAlbums.count))") {
                            spSelected = all ? [] : Set(spAlbums.map(\.id))
                        }
                        Button("⬇ Descargar seleccionados (\(spSelected.count))") {
                            Task { await downloadAlbums() }
                        }
                        .disabled(spSelected.isEmpty)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 220, maximum: 220), spacing: 40)],
                                  alignment: .leading, spacing: 40) {
                            ForEach(spAlbums) { a in
                                ZStack(alignment: .topTrailing) {
                                    ArtworkCard(url: URL(string: a.image), title: a.name,
                                                subtitle: "\(a.year > 0 ? String(a.year) + " · " : "")\(a.tracks) pistas",
                                                size: 220, placeholderIcon: "opticaldisc") {
                                        if spSelected.contains(a.id) { spSelected.remove(a.id) }
                                        else { spSelected.insert(a.id) }
                                    }
                                    Image(systemName: spSelected.contains(a.id)
                                          ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 40))
                                        .foregroundStyle(spSelected.contains(a.id) ? Color.green : Color.white)
                                        .shadow(radius: 6)
                                        .padding(10)
                                        .allowsHitTesting(false)
                                }
                            }
                        }
                        .padding(.vertical, 20)
                        .listRowBackground(Color.clear)
                        .focusSection()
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
            .tabHeader("Descargas")
            .task { await loadStatus(); await loadJobs() }
            .onAppear { ytWatched = YTWatched.load(); podListened = PodcastListened.load() }
            .navigationDestination(for: PodcastSub.self) { GlobalPodcastDetailView(sub: $0, downloadMode: true) }
            .task(id: kind) {
                if (kind == "pelis" || kind == "series") && torrents.isEmpty {
                    await loadTorrents()
                }
            }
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
    func toggle(_ id: String) {
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
    }
    // Dos filas propias (una por botón) para que el foco no se atasque.
    @ViewBuilder func selectionRows(_ ids: [String],
                                    download: @escaping () async -> Void) -> some View {
        let all = !ids.isEmpty && ids.allSatisfy { selected.contains($0) }
        let n = ids.filter { selected.contains($0) }.count
        Button(all ? "Quitar toda la selección" : "Seleccionar todo (\(ids.count))") {
            if all { selected.subtract(ids) } else { selected.formUnion(ids) }
        }
        Button("⬇ Descargar seleccionados (\(n))") { Task { await download() } }
            .disabled(n == 0)
    }
    // De una en una: si alguna película pide elegir título, se espera a
    // que la elijas antes de seguir con la siguiente.
    func downloadSelectedTorrents() async {
        let ids = filteredTorrents.filter { selected.contains($0.id) }.map(\.id)
        for id in ids {
            selected.remove(id)
            await downloadTorrent(id: id, fileIndexes: nil, movie: nil, skipIdentify: false)
            while !candidates.isEmpty {
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
    }
    func downloadPod(_ e: PodcastListened.Item) async {
        podJob[e.id] = "Enviando…"
        let (_, obj) = await api("/api/podcast/download", method: "POST",
                                 body: ["url": e.audio, "title": e.title,
                                        "podcast": e.podcast, "artwork": e.artwork])
        guard let o = obj as? [String: Any], let jobId = o["id"] as? String else {
            podJob[e.id] = "El ordenador de casa no responde. Inténtalo otra vez."; return
        }
        podJob[e.id] = "En cola…"
        for _ in 0..<600 {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            let (_, jo) = await api("/api/jobs")
            guard let jobs = jo as? [[String: Any]],
                  let j = jobs.first(where: { ($0["id"] as? String) == jobId }) else { continue }
            let st = j["status"] as? String ?? ""
            let pr = j["progress"] as? Int ?? 0
            podJob[e.id] = st == "error" ? "Error: \(j["error"] as? String ?? "")"
                : (st == "hecho" ? "✓ En el disco" : "\(st) \(pr)%")
            if ["hecho", "error", "ya existe"].contains(st) { break }
        }
    }
    func downloadYT(_ v: YTResult, audio: Bool) async {
        await sendYT(["id": v.id, "title": v.title, "audio": audio], key: v.id)
    }
    var linkKey: String { link.trimmingCharacters(in: .whitespacesAndNewlines) }
    func downloadLink() async {
        let url = linkKey
        guard !url.isEmpty else { return }
        await sendYT(["url": url, "title": url, "audio": false], key: url)
    }
    func sendYT(_ request: [String: Any], key: String) async {
        let before = ytJob[key] ?? ""
        guard before != "Enviando…", before != "En cola…" else { return }
        var body = request
        body["quality"] = quality
        // Si ya avisó de duplicado, la segunda pulsación descarga igual.
        if before.hasPrefix("Ya está en el disco") { body["force"] = true }
        ytJob[key] = "Enviando…"
        let (_, obj) = await api("/api/download", method: "POST", body: body)
        if let o = obj as? [String: Any], o["duplicate"] as? Bool == true {
            ytJob[key] = "Ya está en el disco: \(o["existing"] as? String ?? ""). "
                + "Pulsa Descargar otra vez para bajarlo igualmente."
            return
        }
        guard let o = obj as? [String: Any], let jobId = o["id"] as? String else {
            ytJob[key] = "El ordenador de casa no responde. Inténtalo otra vez."; return
        }
        ytJob[key] = "En cola…"
        for _ in 0..<900 {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            let (_, jo) = await api("/api/jobs")
            guard let jobs = jo as? [[String: Any]],
                  let j = jobs.first(where: { ($0["id"] as? String) == jobId }) else { continue }
            let st = j["status"] as? String ?? ""
            let pr = j["progress"] as? Int ?? 0
            ytJob[key] = st == "error" ? "Error: \(j["error"] as? String ?? "")"
                : (st == "hecho" ? "✓ Descargado" : "\(st) \(pr)%")
            // Las playlists cuentan vídeos.
            if let total = j["total"] as? Int, total > 0 {
                ytJob[key, default: ""] += " · \(j["done"] as? Int ?? 0) de \(total)"
            }
            if let w = j["warning"] as? String, !w.isEmpty { ytJob[key, default: ""] += " · \(w)" }
            if ["hecho", "error", "ya existe"].contains(st) { break }
        }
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
            rdStatus = "El ordenador de casa no responde. Inténtalo otra vez."
        }
    }
    func loadTorrents() async {
        loading = true; defer { loading = false }
        let (_, obj) = await api("/api/rd/torrents")
        if let o = obj as? [String: Any], let e = o["error"] as? String {
            rdMessage = e; torrents = []; return
        }
        guard let arr = obj as? [[String: Any]] else {
            rdMessage = "El ordenador de casa no responde. Inténtalo otra vez."; return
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
            rdMessage = "El ordenador de casa no responde. Inténtalo otra vez."; return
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
            rdMessage = "El ordenador de casa no responde. Inténtalo otra vez."; return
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
            spMessage = "El ordenador de casa no responde. Inténtalo otra vez."; return
        }
        if let o = obj as? [String: Any], let e = o["error"] as? String {
            spMessage = e; return
        }
        spArtists = (obj as? [[String: Any]] ?? []).compactMap { a in
            guard let id = a["id"] as? String else { return nil }
            return SPArtist(id: id, name: a["name"] as? String ?? "?", url: a["url"] as? String ?? "",
                            image: a["image"] as? String ?? "")
        }
        spAlbums = []; spSelected = []
        spMessage = spArtists.isEmpty ? "Sin resultados" : "Elige el artista"
    }
    func loadAlbums(_ a: SPArtist) async {
        spLoading = true; defer { spLoading = false }
        spMessage = "Leyendo discografía de \(a.name)…"
        spArtistShown = a.id
        let (_, obj) = await api("/api/spotify/artist/" + a.id + "/albums")
        if let o = obj as? [String: Any], let e = o["error"] as? String {
            spMessage = e; return
        }
        spAlbums = (obj as? [[String: Any]] ?? []).compactMap { al in
            guard let id = al["id"] as? String else { return nil }
            return SPAlbum(id: id, name: al["name"] as? String ?? "?",
                           url: al["url"] as? String ?? "",
                           year: al["year"] as? Int ?? 0,
                           tracks: al["tracks"] as? Int ?? 0,
                           image: al["image"] as? String ?? "")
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
            spMessage = "El ordenador de casa no responde. Inténtalo otra vez."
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

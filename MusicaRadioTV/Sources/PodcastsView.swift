import SwiftUI
import AVFoundation
import AVKit
import UIKit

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
            CachedAsyncImage(url: u) { $0.resizable() } placeholder: { Color.gray }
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
            ClientLog.report(tab: "Podcasts", category: "red",
                             message: "No se pudo leer el RSS de un podcast")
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

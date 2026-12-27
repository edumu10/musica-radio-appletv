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

// Episodios escuchados en la app (para descargarlos desde Descargas).
enum PodcastListened {
    struct Item: Codable, Identifiable, Hashable {
        var id: String; var title: String; var podcast: String
        var audio: String; var artwork: String; var date: Double
    }
    static let key = "podcastListened"
    static func load() -> [Item] {
        guard let d = UserDefaults.standard.data(forKey: key),
              let v = try? JSONDecoder().decode([Item].self, from: d) else { return [] }
        return v
    }
    static func record(_ item: Item) {
        var items = load().filter { $0.id != item.id }
        items.insert(item, at: 0)
        UserDefaults.standard.set(try? JSONEncoder().encode(Array(items.prefix(100))), forKey: key)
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
                if cur.summary.isEmpty { cur.summary = PureLogic.plainSummary(t) }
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
                if episodes.count >= 200 { parser.abortParsing() }  // igual que el panel
            default: break
            }
        } else if name == "title" && channelTitle.isEmpty {
            channelTitle = t
        } else if name == "url" && channelImage.isEmpty {
            channelImage = t  // <image><url>, si no hay itunes:image
        }
        text = ""
    }
}

enum Podcasts {
    // Primero por el servicio de casa (/api/podcast/episodes, parseo y
    // caché allí); si está apagado o falla, directo al RSS desde la tele.
    static func fetchFeed(_ feed: String) async -> (String, String, [PodcastEpisode])? {
        if await PanelStatus.shared.reachable(),
           var comps = URLComponents(string: CleanupAPI.base + "/api/podcast/episodes") {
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
    // Directo a iTunes, sin el Mint; dice también si respondió.
    static func searchWithStatus(_ query: String) async -> ([PodcastSub], Bool) {
        var comps = URLComponents(string: "https://itunes.apple.com/search")!
        comps.queryItems = [URLQueryItem(name: "term", value: query),
                            URLQueryItem(name: "media", value: "podcast"),
                            URLQueryItem(name: "country", value: "ES"),
                            URLQueryItem(name: "limit", value: "30")]
        guard let u = comps.url else { return ([], false) }
        var req = URLRequest(url: u); req.timeoutInterval = 15
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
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

// Una sola lista de suscripciones para toda la app (Podcasts, Buscar,
// ficha del podcast). Antes cada pestaña tenía su copia y al guardar
// una pisaba lo que había guardado la otra.
@MainActor
final class PodcastLibrary: ObservableObject {
    static let shared = PodcastLibrary()
    @Published private(set) var subs: [PodcastSub] = PodcastStore.load()

    func reload() { subs = PodcastStore.load() }
    func isSubscribed(_ sub: PodcastSub) -> Bool {
        subs.contains { $0.feed == sub.feed }
    }
    func subscribe(_ sub: PodcastSub) {
        reload()
        guard !isSubscribed(sub) else { return }
        subs.append(sub)
        persist()
    }
    func unsubscribe(_ sub: PodcastSub) {
        reload()
        subs.removeAll { $0.feed == sub.feed }
        persist()
    }
    func toggle(_ sub: PodcastSub) {
        isSubscribed(sub) ? unsubscribe(sub) : subscribe(sub)
    }
    private func persist() {
        PodcastStore.save(subs)
        UserDefaults.standard.synchronize()
        // Copia en casa al momento: sobrevive a una reinstalación.
        Task { await SettingsBackup.uploadIfChanged() }
    }
}

// Pestaña Podcasts: cuadrícula de carátulas (como Música), un único
// elemento enfocable por hueco para que arriba/Menu lleven siempre a
// la barra de pestañas.
struct PodcastsView: View {
    @AppStorage("focusMode") var focusMode = false
    @EnvironmentObject var player: Player
    @ObservedObject var lib = PodcastLibrary.shared
    @State var query = ""
    @State var rssLink = ""
    @State var results: [PodcastSub] = []
    @State var searching = false
    @State var status = ""
    @State var fresh: [(PodcastSub, PodcastEpisode)] = []
    @State var path: [PodcastSub] = []

    let columns = [GridItem(.adaptive(minimum: 250, maximum: 250), spacing: 50)]

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 40) {
                    if !focusMode { searchBar }
                    if !status.isEmpty { Text(PureLogic.plainMessage(status)).font(.headline).foregroundStyle(status.hasPrefix("✓") ? Color.green : Color.secondary) }
                    if !results.isEmpty {
                        Text("Resultados").font(.headline)
                        LazyVGrid(columns: columns, alignment: .leading, spacing: 50) {
                            ForEach(results) { r in card(r) }
                        }
                        .focusSection()
                    }
                    if !fresh.isEmpty {
                        Text("Episodios nuevos (\(fresh.count))").font(.headline)
                        VStack(spacing: 12) {
                            ForEach(Array(fresh.prefix(10).enumerated()), id: \.offset) { _, pair in
                                Button { play(pair.1, sub: pair.0) } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(pair.1.title).font(.title3.bold()).lineLimit(2)
                                        Text(pair.0.name).font(.headline).opacity(0.85)
                                    }
                                }
                                .buttonStyle(FocusRowStyle())
                            }
                        }
                        .focusSection()
                    }
                    Text("Mis podcasts").font(.headline)
                    if lib.subs.isEmpty {
                        Text("Busca un podcast y pulsa en él para ver episodios y suscribirte.")
                            .foregroundStyle(.secondary)
                    } else {
                        LazyVGrid(columns: columns, alignment: .leading, spacing: 50) {
                            ForEach(lib.subs) { s in card(s) }
                        }
                        .focusSection()
                    }
                }
                .padding(.horizontal, 80)
                .padding(.bottom, 60)
            }
            .tabHeader("Podcasts") { Task { fresh = await Podcasts.newEpisodes() } }
            .navigationDestination(for: PodcastSub.self) { s in
                GlobalPodcastDetailView(sub: s)
            }
            .task {
                lib.reload()
                fresh = await Podcasts.newEpisodes()
            }
        }
    }

    var searchBar: some View {
        HStack(spacing: 30) {
            TextField("Buscar podcast", text: $query)
                .frame(maxWidth: 700)
                .onSubmit { Task { await doSearch() } }
            TextField("o pega su RSS", text: $rssLink)
                .frame(maxWidth: 600)
                .onSubmit { Task { await subscribeRSS() } }
            if searching { WaitingView(label: "Buscando podcasts…") }
        }
        .focusSection()
    }

    func card(_ s: PodcastSub) -> some View {
        let subscribed = lib.isSubscribed(s)
        return ArtworkCard(url: URL(string: s.artwork), title: s.name,
                           subtitle: subscribed && results.contains(s) ? "Suscrito ✓" : s.author,
                           placeholderIcon: "mic") {
            path.append(s)
        }
        .contextMenu {
            Button(subscribed ? "Quitar suscripción" : "Suscribirse") {
                lib.toggle(s)
                status = subscribed ? "✓ Quitado: \(s.name)" : PureLogic.actionConfirmation("suscribir") + ": \(s.name)"
                if subscribed {
                    UndoCenter.shared.show(PureLogic.undoMessage(s.name)) {
                        lib.subscribe(s)
                        status = PureLogic.actionConfirmation("suscribir") + ": " + s.name
                    }
                }
            }
            Button("Ver episodios") { path.append(s) }
        }
    }

    func play(_ ep: PodcastEpisode, sub: PodcastSub) {
        UsageReporter.record(tab: "Podcasts", channel: sub.name)
        guard let u = URL(string: ep.audio) else { return }
        let heard = UserDefaults.standard.bool(forKey: "podheard:" + ep.id)
        let pos = heard ? 0 : UserDefaults.standard.double(forKey: "podpos:" + ep.id)
        player.playQueue([QueueItem(title: ep.title, subtitle: sub.name, url: u,
                                     podcastKey: ep.id, startAt: pos,
                                     artworkURL: URL(string: sub.artwork))])
    }
    func subscribeRSS() async {
        let link = rssLink.trimmingCharacters(in: .whitespaces)
        guard !link.isEmpty else { return }
        status = "Leyendo el enlace…"
        guard let (title, image, eps) = await Podcasts.fetchFeed(link), !eps.isEmpty else {
            status = "No se pudo leer ese enlace. Revisa la dirección e inténtalo otra vez."
            ClientLog.report(tab: "Podcasts", category: "red",
                             message: "No se pudo leer el RSS de un podcast")
            return
        }
        let s = PodcastSub(name: title.isEmpty ? link : title, feed: link, artwork: image)
        lib.subscribe(s)
        status = "Suscrito a \(s.name)"
        rssLink = ""
    }
    func doSearch() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { results = []; return }
        searching = true; defer { searching = false }
        status = ""
        let (found, answered) = await Podcasts.searchWithStatus(q)
        results = found
        if !answered { status = "No se pudo buscar: revisa la conexión e inténtalo otra vez." }
        else if found.isEmpty { status = "Sin resultados" }
    }
}

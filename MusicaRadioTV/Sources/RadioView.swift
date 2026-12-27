import SwiftUI
import AVFoundation
import AVKit
import UIKit

// Buscador de emisoras de la app (Radio y Buscar): directo al directorio
// público, sin pasar por el Mint. El Mint queda de repuesto.
enum RadioDirectory {
    static let hosts = ["de1", "de2", "fi1", "all"].map { "https://\($0).api.radio-browser.info" }

    // nil: no ha contestado nadie. Lista vacía: no hay emisoras con ese nombre.
    static func search(_ query: String) async -> [Station]? {
        for host in hosts {
            if Task.isCancelled { return nil }
            if let found = await fetch(host + "/json/stations/search", [
                URLQueryItem(name: "name", value: query),
                URLQueryItem(name: "limit", value: "30"),
                URLQueryItem(name: "hidebroken", value: "true"),
                URLQueryItem(name: "order", value: "clickcount"),
                URLQueryItem(name: "reverse", value: "true"),
            ], timeout: 8) { return found }
        }
        guard !Task.isCancelled, await PanelStatus.shared.reachable() else { return nil }
        return await fetch(CleanupAPI.base + "/api/radio/search",
                           [URLQueryItem(name: "q", value: query)], timeout: 20)
    }
    private static func fetch(_ address: String, _ items: [URLQueryItem],
                              timeout: TimeInterval) async -> [Station]? {
        guard var comps = URLComponents(string: address) else { return nil }
        comps.queryItems = items
        guard let url = comps.url else { return nil }
        var req = URLRequest(url: url); req.timeoutInterval = timeout
        req.setValue("MusicaRadioTV/1.0", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return PureLogic.parseStations(data)?.map { Station(name: $0.name, url: $0.url) }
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
    @State var favNote = ""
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
        let found = await RadioDirectory.search(q)
        if Task.isCancelled { return }  // se siguió escribiendo
        results = found ?? []
        guard let found else {
            searchStatus = "No se pudo buscar: revisa la conexión e inténtalo otra vez."
            ClientLog.report(tab: "Radio", category: "busqueda",
                             message: "Búsqueda de emisoras sin respuesta (radio-browser y servicio)")
            return
        }
        searchStatus = found.isEmpty
            ? "Sin resultados para «\(q)». Prueba con menos palabras."
            : "\(found.count) emisoras encontradas"
    }
    @ViewBuilder func stationRow(_ s: Station) -> some View {
        Button {
            player.playRadio(s); lastURL = s.url
        } label: {
            HStack(spacing: 18) {
                Image(systemName: player.isRadio && player.title == s.name && player.isPlaying
                      ? "dot.radiowaves.left.and.right" : "radio")
                    .frame(width: 44)
                Text(s.name).font(.title3).lineLimit(1)
                if s.url == lastURL {
                    Text("· última").opacity(0.7)
                }
                Spacer()
                if s.favorite { Image(systemName: "star.fill") }
            }
        }
        .buttonStyle(FocusRowStyle())
        // Mantener pulsado OK: favorita, subir o borrar (en tvOS no hay
        // deslizar para borrar).
        .contextMenu {
            Button(s.favorite ? "Quitar de favoritas" : "Añadir a favoritas") {
                if let i = stations.firstIndex(where: { $0.id == s.id }) {
                    let wasFavorite = stations[i].favorite
                    stations[i].favorite.toggle(); save()
                    favNote = PureLogic.actionConfirmation(
                        stations[i].favorite ? "favorita" : "quitar-favorita")
                        + ": " + s.name
                    if wasFavorite {
                        UndoCenter.shared.show(
                            PureLogic.undoMessage("favorita " + s.name)) {
                            if let j = stations.firstIndex(where: { $0.id == s.id }) {
                                stations[j].favorite = true; save()
                            }
                        }
                    }
                }
            }
            Button("Subir al principio") {
                if let i = stations.firstIndex(where: { $0.id == s.id }) {
                    let st = stations.remove(at: i)
                    stations.insert(st, at: 0); save()
                }
            }
            Button("Borrar emisora", role: .destructive) {
                let index = stations.firstIndex { $0.id == s.id } ?? stations.count
                stations.removeAll { $0.id == s.id }; save()
                UndoCenter.shared.show(PureLogic.undoMessage(s.name)) {
                    if !stations.contains(where: { $0.id == s.id }) {
                        stations.insert(s, at: min(index, stations.count)); save()
                    }
                }
            }
        }
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Radio").font(.title2.bold())
                        Spacer()
                        Text("Mantén pulsado OK sobre una emisora para favorita o borrar")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Text(favNote.isEmpty ? "Las emisoras guardadas suenan directas." : favNote)
                        .foregroundStyle(.secondary)
                    if !favorites.isEmpty {
                        sectionTitle("Favoritas")
                        VStack(spacing: 10) { ForEach(favorites) { stationRow($0) } }
                            .focusSection()
                    }
                    sectionTitle(favorites.isEmpty ? "Emisoras" : "Otras emisoras")
                    VStack(spacing: 10) { ForEach(others) { stationRow($0) } }
                        .focusSection()
                    // El buscador se oculta en modo sin distracciones;
                    // las emisoras guardadas se ven siempre.
                    if !focusMode {
                        sectionTitle("Buscar emisora")
                        HStack(spacing: 20) {
                            TextField("Nombre de la emisora", text: $query)
                                .focused($searchFocused)
                                .onSubmit { Task { await search() } }
                                .onChange(of: query) { _, _ in
                                    // Busca solo al dejar de teclear.
                                    searchTask?.cancel()
                                    let q = query.trimmingCharacters(in: .whitespaces)
                                    guard q.count >= 2 else { return }
                                    searchTask = Task {
                                        try? await Task.sleep(nanoseconds: 1_200_000_000)
                                        if !Task.isCancelled { await search() }
                                    }
                                }
                            Button(searching ? "Buscando…" : "🔍 Buscar") { Task { await search() } }
                            if searching { WaitingView(label: "Buscando emisoras…") }
                        }
                        if !searchStatus.isEmpty {
                            Text(PureLogic.plainMessage(searchStatus)).font(.headline).foregroundStyle(.secondary)
                        }
                        VStack(spacing: 10) {
                            ForEach(results) { s in
                                HStack(spacing: 20) {
                                    Button { player.playRadio(s); lastURL = s.url } label: {
                                        HStack {
                                            Image(systemName: "play.fill").frame(width: 44)
                                            Text(s.name).font(.title3).lineLimit(1)
                                        }
                                    }
                                    .buttonStyle(FocusRowStyle())
                                    let saved = stations.contains(where: { $0.url == s.url })
                                    Button(saved ? "✓ Guardada" : "Guardar") {
                                        if !saved { stations.append(s); save() }
                                    }
                                    .disabled(saved)
                                }
                            }
                        }
                        .focusSection()
                        sectionTitle("Añadir emisora a mano")
                        HStack(spacing: 20) {
                            TextField("Nombre", text: $newName)
                            TextField("URL del stream", text: $newURL)
                            Button("Guardar") {
                                let name = newName.trimmingCharacters(in: .whitespaces)
                                let url = newURL.trimmingCharacters(in: .whitespaces)
                                guard !name.isEmpty, URL(string: url)?.scheme != nil else { return }
                                stations.append(Station(name: name, url: url))
                                newName = ""; newURL = ""; save()
                            }
                        }
                    }
                }
                .padding(.horizontal, 80)
                .padding(.vertical, 40)
            }
            .toolbar(.hidden, for: .navigationBar)
        }
    }
    func sectionTitle(_ t: String) -> some View {
        Text(t).font(.headline).foregroundStyle(.secondary).padding(.top, 10)
    }
}

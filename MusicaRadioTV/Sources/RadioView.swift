import SwiftUI
import AVFoundation
import AVKit
import UIKit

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
        ClientLog.report(tab: "Radio", category: "busqueda",
                         message: "Búsqueda de emisoras sin respuesta (servicio y radio-browser)")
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

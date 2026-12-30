import SwiftUI
import AVFoundation
import AVKit
import UIKit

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
    // Olvida la conexión para volver a la pantalla del código.
    func unlink() {
        token = ""; pinCode = ""; status = ""
        UserDefaults.standard.removeObject(forKey: "plexToken")
    }
    // Lanza PlexFailure si Plex no contesta bien: una lista vacía significa
    // que de verdad no hay nada.
    func fetch(_ path: String) async throws -> [PlexItem] {
        guard connected, let url = URL(string: serverURL + path) else { return [] }
        var req = URLRequest(url: url); headers(&req)
        req.timeoutInterval = 20
        let reply: (Data, URLResponse)
        do {
            reply = try await URLSession.shared.data(for: req)
        } catch {
            if Task.isCancelled { throw CancellationError() }  // se cambió de pantalla
            throw PlexFailure.unreachable
        }
        if let code = (reply.1 as? HTTPURLResponse)?.statusCode,
           let failure = PlexFailure.from(status: code) { throw failure }
        guard let root = try? JSONSerialization.jsonObject(with: reply.0) as? [String: Any],
              let mc = root["MediaContainer"] as? [String: Any] else { throw PlexFailure.badReply }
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
                durationMs: r["duration"] as? Int ?? 0,
                artist: (r["grandparentTitle"] as? String) ?? "",
                album: (r["parentTitle"] as? String) ?? "",
                year: (r["year"] as? Int) ?? 0,
                index: (r["index"] as? Int) ?? 0)
        }
    }
    func sections() async throws -> [PlexItem] {
        try await fetch("/library/sections").filter { $0.type == "artist" }
    }
    func search(_ query: String) async throws -> [PlexItem] {
        // «Simon & Garfunkel», «AC/DC»: & / + ? # deben ir codificados.
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?#/")
        let q = query.addingPercentEncoding(withAllowedCharacters: allowed) ?? query
        let items = try await fetch("/hubs/search?query=\(q)&limit=50")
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
    // La misma canción, convertida por Plex a algo que la Apple TV entiende.
    func convertedURL(ratingKey: String) -> URL? {
        guard connected else { return nil }
        let path = PureLogic.plexConversionPath(
            ratingKey: ratingKey, session: UUID().uuidString, clientID: clientID)
        return path.isEmpty ? nil
            : URL(string: PureLogic.plexAbsolute(path, server: serverURL, token: token))
    }
    func thumbURL(_ item: PlexItem) -> URL? {
        guard let t = item.thumb else { return nil }
        return URL(string: "\(serverURL)\(t)?X-Plex-Token=\(token)")
    }
    // Carátula reducida por el propio Plex (transcodificador de fotos):
    // las cuadrículas cargan mucho más rápido que con la imagen original.
    func thumbURL(_ item: PlexItem, size: Int) -> URL? {
        guard let t = item.thumb, var comps = URLComponents(string: serverURL + "/photo/:/transcode")
        else { return nil }
        comps.queryItems = [
            URLQueryItem(name: "width", value: String(size)),
            URLQueryItem(name: "height", value: String(size)),
            URLQueryItem(name: "minSize", value: "1"),
            URLQueryItem(name: "upscale", value: "1"),
            URLQueryItem(name: "url", value: t),
            URLQueryItem(name: "X-Plex-Token", value: token),
        ]
        return comps.url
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
                      artworkURL: thumbURL(t), artist: t.artist, album: t.album)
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

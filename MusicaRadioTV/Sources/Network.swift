import SwiftUI
import AVFoundation
import AVKit
import UIKit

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

// MARK: - Limpiar vistos y duplicados (borrado solo tras lista y confirmación)

// ¿Está encendido el Mint? Se pregunta una vez por minuto como mucho, para
// no esperar medio minuto en cada cosa que también se puede hacer sin él.
actor PanelStatus {
    static let shared = PanelStatus()
    private var checkedAt: Date?
    private var isUp = false
    func reachable() async -> Bool {
        if let checkedAt, Date().timeIntervalSince(checkedAt) < 60 { return isUp }
        // Sin texto que buscar, esta ruta contesta al momento.
        guard let u = URL(string: CleanupAPI.base + "/api/radio/search") else { return false }
        var req = URLRequest(url: u); req.timeoutInterval = 3
        let up = (try? await URLSession.shared.data(for: req)) != nil
        if !Task.isCancelled { isUp = up; checkedAt = Date() }
        return up
    }
}

enum CleanupAPI {
    static var base: String {
        PureLogic.serviceBase(raw: UserDefaults.standard.string(forKey: "ytdlBase"),
                              fallback: PureLogic.defaultServiceBase)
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
        // Borrar vídeos pide la clave del panel, si tiene una puesta.
        let user = UserDefaults.standard.string(forKey: "panelUser") ?? ""
        let pass = UserDefaults.standard.string(forKey: "panelPass") ?? ""
        if !user.isEmpty || !pass.isEmpty {
            req.setValue("Basic " + Data("\(user):\(pass)".utf8).base64EncodedString(),
                         forHTTPHeaderField: "Authorization")
        }
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        guard let (data, _) = try? await URLSession.shared.data(for: req)
        else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
    // Devuelve (entradas borradas tal como se enviaron, bytes liberados, error, fallos).
    static func delete(paths: [String]) async -> (Set<String>, Double, String?, Int) {
        guard let o = await post("/api/videos/delete",
                                 ["paths": paths, "confirm": true]) else {
            return ([], 0, "El ordenador de casa no responde. Inténtalo otra vez.", 0)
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
    var signingAutoRenew: Bool?
    var panelError: String?
    var checkedAt: Date = Date()
}

enum HealthAPI {
    static let slots: [(id: String, label: String)] = [
        ("downloader", "Descargador"),
        ("plex", "Plex"),
        ("router_disk", "Disco del router"),
        ("media_113", "Discos del Mint (Pelis, Series, Música)"),
        ("panel_backup", "Copia del panel (fuera del Mint)"),
        ("hls_cache", "Caché HLS (vídeos en curso)"),
        ("restart_updates", "Actualización al reiniciar"),
        ("autoprueba", "Autoprueba diaria"),
        ("ytdlp", "yt-dlp"),
    ]

    static func fetch(plex: Plex?) async -> HealthReport {
        var found: [String: (HealthState, String)] = [:]
        var signing: Date?
        var signingAutoRenew: Bool?
        var panelError: String?
        var serviceAnswered = false
        if let u = URL(string: CleanupAPI.base + "/api/health") {
            var req = URLRequest(url: u); req.timeoutInterval = 8
            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if code == 200,
                   let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    serviceAnswered = true
                    collect(from: root, into: &found)
                    signing = signingDate(in: root)
                    signingAutoRenew = signingAutoRenewValue(in: root)
                } else {
                    panelError = "HTTP \(code) en \(CleanupAPI.base)/api/health"
                }
            } catch {
                panelError = "\(error.localizedDescription) en \(CleanupAPI.base)/api/health"
            }
        } else {
            panelError = "dirección del panel no válida: \(CleanupAPI.base)"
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
        return HealthReport(components: components, signingExpiresAt: signing,
                            signingAutoRenew: signingAutoRenew,
                            panelError: serviceAnswered ? nil : panelError)
    }

    // Normaliza claves: "router-disk", "Router Disk", "disk_router" -> parecido.
    private static func slot(forKey raw: String) -> String? {
        let k = raw.lowercased().filter { $0.isLetter || $0.isNumber }
        if k.contains("autoprueba") || k.contains("selftest") { return "autoprueba" }
        if k == "ytdlp" { return "ytdlp" }
        if k.contains("hls") { return "hls_cache" }
        if k.contains("restart") || k.contains("reinici") { return "restart_updates" }
        if k.contains("backup") || k.contains("copia") { return "panel_backup" }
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

    private static func signingAutoRenewValue(in root: [String: Any]) -> Bool? {
        var scopes: [[String: Any]] = [root]
        if let comps = root["components"] as? [String: Any] {
            for key in ["atvloadly", "signing", "signature"] {
                if let d = comps[key] as? [String: Any] { scopes.append(d) }
            }
        }
        for key in ["atvloadly", "signing", "signature"] {
            if let d = root[key] as? [String: Any] { scopes.append(d) }
        }
        for scope in scopes {
            for key in ["signing_auto_renew", "auto_renew", "autoRenew",
                        "automatic_renewal"] {
                if let v = scope[key] as? Bool { return v }
                if let n = scope[key] as? NSNumber { return n.boolValue }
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

    // Texto del aviso: menos de 48 h y sin renovación automática que
    // conste. Con renovación automática no se asusta a nadie.
    static func signingWarning(expiresAt: Date?,
                               autoRenew: Bool? = nil) -> String? {
        guard let expiresAt else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "es_ES")
        f.timeZone = TimeZone(identifier: "Europe/Madrid")
        f.dateStyle = .medium; f.timeStyle = .short
        return PureLogic.signingWarning(
            secondsRemaining: expiresAt.timeIntervalSinceNow,
            autoRenew: autoRenew,
            when: f.string(from: expiresAt))
    }
}

import Foundation

// Lógica pura sin UIKit/SwiftUI: la usa la app tvOS y también el target
// de tests de macOS (sin firma), así se puede probar en GitHub Actions.

struct Cue: Identifiable {
    let id = UUID()
    let start: Double
    let end: Double
    let text: String
}

struct TVChannel: Identifiable, Hashable, Codable {
    var id: String { tvgId.isEmpty ? name : tvgId + "|" + name }
    var name: String
    var group: String
    var logo: String
    var tvgId: String
    var streams: [String]
}

// Cola de audio guardada para «Seguir con…» al reabrir la app. Las
// direcciones de Plex van sin servidor ni token: se ponen los de ahora.
struct SavedQueue: Codable, Equatable {
    struct Item: Codable, Equatable {
        var title: String
        var subtitle: String
        var url: String
        var fromPlex: Bool
        var ratingKey: String?
        var durationMs: Int
        var podcastKey: String?
        var artwork: String?
        var artist: String
        var album: String
        var key: String { ratingKey ?? podcastKey ?? url }
    }
    var items: [Item]
    var index: Int
}

// Por qué no se pudo leer Plex: no es lo mismo que una biblioteca vacía.
enum PlexFailure: Error, Equatable {
    case unreachable
    case unauthorized
    case http(Int)
    case badReply

    static func from(status: Int) -> PlexFailure? {
        switch status {
        case 200..<300: return nil
        case 401, 403: return .unauthorized
        default: return .http(status)
        }
    }
    var message: String {
        switch self {
        case .unreachable:
            return "Plex no responde. Comprueba que el servidor está encendido."
        case .unauthorized:
            return "Plex ya no acepta esta conexión. Vuelve a enlazarlo."
        case .http(let code):
            return "Plex ha dado un error (\(code)). Inténtalo otra vez."
        case .badReply:
            return "Plex ha contestado algo que no se entiende. Inténtalo otra vez."
        }
    }
}

enum PureLogic {
    // MARK: Radio y podcasts sin el Mint

    // Emisoras de radio-browser (país aparte) o del panel (ya en el nombre).
    // nil si la respuesta no es una lista de emisoras.
    static func parseStations(_ data: Data) -> [(name: String, url: String)]? {
        guard let rows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]]
        else { return nil }
        var seen = Set<String>()
        return rows.compactMap { row in
            let name = (row["name"] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let url = [row["url_resolved"], row["url"]]
                .compactMap { $0 as? String }.first { !$0.isEmpty } ?? ""
            guard !name.isEmpty, !url.isEmpty, seen.insert(url).inserted else { return nil }
            let country = row["country"] as? String ?? ""
            return (country.isEmpty ? name : "\(name) (\(country))", url)
        }
    }
    // Descripción de un episodio sin etiquetas, como la da el panel.
    static func plainSummary(_ html: String) -> String {
        String(html.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .prefix(400)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Progreso en la copia de ajustes

    // Marca (visto / escuchado) que corresponde a cada posición guardada.
    static let progressKinds = [(position: "pos:", mark: "watched:"),
                                (position: "podpos:", mark: "podheard:")]

    // Va como lista {id, v} y no como diccionario: la copia diaria del panel
    // vacía las claves que parecen secretos («…la clave del éxito.mp4»).
    static func progressPayload(_ values: [String: Any]) -> [[String: Any]] {
        values.keys.sorted().compactMap { key in
            guard let number = values[key] as? NSNumber else { return nil }
            if progressKinds.contains(where: { key.hasPrefix($0.mark) }) {
                return number.boolValue ? ["id": key, "v": 1] : nil
            }
            guard progressKinds.contains(where: { key.hasPrefix($0.position) }),
                  number.doubleValue > 5 else { return nil }
            return ["id": key, "v": Int(number.doubleValue)]
        }
    }

    // Qué poner al restaurar. Lo que ya hay en la tele es más reciente que
    // la copia: no se pisa, ni se reabre algo que aquí ya está visto.
    static func progressToRestore(_ raw: Any?, local: [String: Any])
        -> (marks: [String], positions: [String: Double]) {
        var marks: [String] = []
        var positions: [String: Double] = [:]
        for entry in (raw as? [[String: Any]]) ?? [] {
            guard let key = entry["id"] as? String, local[key] == nil,
                  let value = (entry["v"] as? NSNumber)?.doubleValue else { continue }
            if progressKinds.contains(where: { key.hasPrefix($0.mark) }) {
                if value > 0 { marks.append(key) }
            } else if let kind = progressKinds.first(where: { key.hasPrefix($0.position) }) {
                let mark = kind.mark + String(key.dropFirst(kind.position.count))
                if value > 5, (local[mark] as? NSNumber)?.boolValue != true {
                    positions[key] = value
                }
            }
        }
        return (marks, positions)
    }

    // MARK: Canciones que fallan

    enum TrackRecovery: Equatable {
        case retry(after: Double)   // la misma, pedida de nuevo
        case convert                // la misma, convertida por Plex
        case skip
    }
    // Casi siempre es un fallo pasajero al pedirla y al insistir suena:
    // dos reintentos, luego convertida, y solo entonces la siguiente.
    static func trackRecovery(attempts: Int, canConvert: Bool, converted: Bool) -> TrackRecovery {
        if converted { return .skip }
        let waits = [0.8, 2.0]
        if waits.indices.contains(attempts) { return .retry(after: waits[attempts]) }
        return canConvert ? .convert : .skip
    }

    // Segunda línea del reproductor: artista y álbum, sin repetir. Radio y
    // podcasts no traen ninguno y se quedan con su texto de siempre.
    static func trackLine(artist: String, album: String, fallback: String) -> String {
        if artist.isEmpty { return fallback }
        return album.isEmpty || album == artist ? artist : artist + " · " + album
    }
    // Play con la cola terminada: lo añadido después o, si no hay, desde el principio.
    static func restartIndex(index: Int, count: Int) -> Int {
        index + 1 < count ? index + 1 : 0
    }

    // Favoritos de TV en el orden elegido; los que aún no tienen, al final
    // y en el orden de la lista de canales.
    static func orderedFavorites(_ channels: [TVChannel], favorites: Set<String>,
                                 order: [String]) -> [TVChannel] {
        let place = Dictionary(order.enumerated().map { ($1, $0) },
                               uniquingKeysWith: { first, _ in first })
        return channels.filter { favorites.contains($0.id) }.enumerated()
            .sorted { a, b in
                let x = place[a.element.id] ?? Int.max, y = place[b.element.id] ?? Int.max
                return x == y ? a.offset < b.offset : x < y
            }
            .map { $0.element }
    }
    // Mueve uno dentro del orden; el destino se ajusta a los extremos.
    static func moved(_ ids: [String], id: String, to target: Int) -> [String] {
        guard let from = ids.firstIndex(of: id) else { return ids }
        var result = ids
        result.remove(at: from)
        result.insert(id, at: min(max(target, 0), result.count))
        return result
    }

    enum LiveRetry: Equatable {
        case retry(after: Double)
        case nextStream
        case giveUp
    }
    // Qué hacer cuando un canal falla. `failures`: fallos desde que lo
    // abriste o desde que se vio un minuto seguido. `onStream`: los de esta
    // señal. Cada vez espera más, y al final para: un canal muerto no se
    // pide eternamente.
    static func liveRetry(failures: Int, onStream: Int, hasPlayed: Bool,
                          streams: Int) -> LiveRetry {
        if failures >= max(6, streams * 2) { return .giveUp }
        if streams > 1, !hasPlayed || onStream >= 3 { return .nextStream }
        let waits: [Double] = [0, 2, 5, 10, 20]
        return .retry(after: waits[min(max(onStream - 1, 0), waits.count - 1)])
    }

    enum LiveRecovery: Equatable {
        case wait        // avanza, o sigue llegando señal
        case force       // hay vídeo cargado pero no arranca: empujarlo
        case reconnect   // fallo, sin datos o parado demasiado tiempo
    }
    // Canal de TV en directo que no avanza. Segundos sin avanzar la imagen,
    // segundos sin llegar datos nuevos y segundos ya cargados por delante.
    static func liveRecovery(stuck: Double, noData: Double, ahead: Double,
                             failed: Bool, forced: Bool) -> LiveRecovery {
        // Con un respiro: sin él, un canal caído se pediría sin parar.
        if failed { return stuck > 4 ? .reconnect : .wait }
        if stuck > 30 || noData > 10 { return .reconnect }
        if ahead >= 2 {
            // Con vídeo de sobra y ya empujado, esperar más no sirve.
            if forced { return stuck > 12 ? .reconnect : .wait }
            if stuck > 4 { return .force }
        }
        return .wait
    }

    // Formatos que no abre: se piden ya convertidos, sin probar antes.
    static func needsConversion(fileExtension: String) -> Bool {
        ["ogg", "oga", "opus", "wma", "ape", "wv", "mpc", "tta", "dsf", "dff", "mka"]
            .contains(fileExtension.lowercased())
    }
    // Ruta para que Plex mande la canción convertida a AAC (sin token).
    static func plexConversionPath(ratingKey: String, session: String, clientID: String) -> String {
        var comps = URLComponents()
        comps.path = "/music/:/transcode/universal/start.m3u8"
        comps.queryItems = [
            ("path", "/library/metadata/" + ratingKey), ("mediaIndex", "0"), ("partIndex", "0"),
            ("protocol", "hls"), ("directPlay", "0"), ("directStream", "1"),
            ("directStreamAudio", "1"), ("musicBitrate", "320"), ("session", session),
            ("X-Plex-Client-Identifier", clientID), ("X-Plex-Product", "MusicaRadioTV"),
            ("X-Plex-Platform", "tvOS"), ("X-Plex-Device", "Apple TV"),
            ("X-Plex-Client-Profile-Extra", "add-transcode-target(type=musicProfile"
                + "&context=streaming&protocol=hls&container=mpegts&audioCodec=aac)"),
        ].map { URLQueryItem(name: $0.0, value: $0.1) }
        return comps.string ?? ""
    }

    // MARK: Cola guardada

    static func withoutPlexToken(_ url: String) -> String {
        guard let mark = url.firstIndex(of: "?") else { return url }
        let query = url[url.index(after: mark)...].split(separator: "&")
            .filter { !$0.lowercased().hasPrefix("x-plex-token=") }
        return String(url[..<mark]) + (query.isEmpty ? "" : "?" + query.joined(separator: "&"))
    }
    // «http://servidor:32400/a?X-Plex-Token=…» -> «/a»; nil si no es de Plex.
    static func plexRelative(_ url: String, server: String) -> String? {
        guard !server.isEmpty, url.hasPrefix(server + "/") else { return nil }
        return withoutPlexToken(String(url.dropFirst(server.count)))
    }
    static func plexAbsolute(_ path: String, server: String, token: String) -> String {
        server + path + (path.contains("?") ? "&" : "?") + "X-Plex-Token=" + token
    }
    // Parte de la cola que se guarda (la biblioteca entera no hace falta).
    static func queueWindow(count: Int, index: Int, limit: Int = 500) -> Range<Int> {
        let lower = max(0, min(index - 50, count - limit))
        return lower..<min(count, lower + limit)
    }
    // Por dónde seguir. La posición se guarda más a menudo que la cola, así
    // que manda la canción a la que pertenece, no el índice.
    static func queueStart(keys: [String], index: Int, positionKey: String?,
                           seconds: Double) -> (index: Int, seconds: Double) {
        let safe = min(max(0, index), max(0, keys.count - 1))
        guard let positionKey else { return (safe, 0) }
        if keys.indices.contains(safe), keys[safe] == positionKey { return (safe, seconds) }
        if let found = keys.firstIndex(of: positionKey) { return (found, seconds) }
        return (safe, 0)
    }

    // Búsqueda sin tildes ni mayúsculas (Vídeos, TV, Descargas).
    static func fold(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
    }
    static func normalized(_ s: String) -> String {
        s.folding(options: .diacriticInsensitive, locale: Locale(identifier: "es_ES"))
            .lowercased()
    }

    // Base del descargador: sin barra final, con http:// si falta.
    // Descargador de casa: desde dic-2026 está en el panel del Linux Mint.
    static let defaultServiceBase = "http://192.168.8.113:8090"
    // Direcciones antiguas (Docker de Proxmox, ya parado): si alguien la dejó
    // guardada en Ajustes, se usa la nueva sin tener que teclear nada.
    static let retiredServiceBases = ["192.168.8.165:8090"]

    static func serviceBase(raw: String?, fallback: String) -> String {
        var v = (raw ?? "").trimmingCharacters(in: .whitespaces)
        while v.hasSuffix("/") { v.removeLast() }
        if v.isEmpty { return fallback }
        if retiredServiceBases.contains(where: { v.hasSuffix($0) }) { return fallback }
        if !v.contains("://") { v = "http://" + v }
        return v
    }

    // Subtítulos SRT/VTT -> cues.
    static func parseTime(_ s: String) -> Double {
        let clean = s.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: ",", with: ".")
            .split(separator: " ").first.map(String.init) ?? "0"
        let parts = clean.split(separator: ":").compactMap { Double($0) }
        if parts.count == 3 { return parts[0] * 3600 + parts[1] * 60 + parts[2] }
        if parts.count == 2 { return parts[0] * 60 + parts[1] }
        return parts.first ?? 0
    }
    static func parseCues(_ text: String) -> [Cue] {
        var result: [Cue] = []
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

    // Lista M3U (TDTChannels): canales con señales alternativas agrupadas.
    static func m3uAttr(_ line: String, _ key: String) -> String {
        guard let r = line.range(of: key + "=\"") else { return "" }
        let rest = line[r.upperBound...]
        guard let end = rest.firstIndex(of: "\"") else { return "" }
        return String(rest[..<end])
    }
    static func parseM3U(_ text: String) -> [TVChannel] {
        var channels: [TVChannel] = []
        var index: [String: Int] = [:]
        var pending: TVChannel?
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#EXTINF") {
                let name = line.components(separatedBy: ",").last?
                    .trimmingCharacters(in: .whitespaces) ?? "?"
                pending = TVChannel(name: name,
                                    group: m3uAttr(line, "group-title"),
                                    logo: m3uAttr(line, "tvg-logo"),
                                    tvgId: m3uAttr(line, "tvg-id"),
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

    // Palabras para comparar: minúsculas, sin tildes, y cualquier cosa que no
    // sea letra o número (también espacios raros o invisibles) separa.
    static func searchWords(_ text: String) -> [String] {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive],
                     locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }
    // Canales que responden a la búsqueda, en su orden. «la 2» y «la2»
    // encuentran lo mismo. Si el texto seguido no aparece, valen los que
    // tengan todas las palabras en cualquier orden. Vacía: todos.
    static func filterChannels(_ channels: [TVChannel], query: String) -> [TVChannel] {
        let wanted = searchWords(query)
        guard !wanted.isEmpty else { return channels }
        let phrase = wanted.joined(separator: " "), compact = wanted.joined()
        let direct = channels.filter { channel in
            let words = searchWords(channel.name)
            return words.joined(separator: " ").contains(phrase)
                || words.indices.contains { words[$0...].joined().hasPrefix(compact) }
        }
        if !direct.isEmpty { return direct }
        return channels.filter { channel in
            let words = searchWords(channel.name)
            return wanted.allSatisfy { w in words.contains { $0.hasPrefix(w) } }
        }
    }

    // Canales que la lista principal no trae (Telemadrid no está en
    // TDTChannels): se toman de la lista extra y se añaden sin duplicar
    // los que ya estén, comparando por palabras del nombre.
    static func mergeExtraChannels(_ main: [TVChannel], extra: [TVChannel],
                                   wanted: [String], group: String = "Autonómicas") -> [TVChannel] {
        var result = main
        var have = Set(main.map { searchWords($0.name).joined(separator: " ") })
        for ch in extra {
            let name = searchWords(ch.name).joined(separator: " ")
            guard !ch.name.contains("Geo-blocked"),
                  wanted.contains(where: { name.hasPrefix($0) }),
                  !have.contains(name) else { continue }
            have.insert(name)
            var c = ch
            c.group = group
            result.append(c)
        }
        return result
    }

    // Copia automática de ajustes: qué hacer al arrancar.
    // - Sin ajustes locales (reinstalación): restaurar si hay copia.
    // - Con ajustes locales más nuevos que la copia: subir.
    // - Copia más nueva que lo local: no tocar nada (ni pisar lo local
    //   con la copia ni la copia con lo local); queda la manual.
    // - Sin ajustes locales y sin respuesta del panel: esperar. Puede haber
    //   una copia buena, así que no se sube nada hasta poder mirarlo.
    enum BackupAction: Equatable { case restore, upload, none, wait }
    static func backupAction(hasLocalSettings: Bool,
                             localUpdatedAt: Double?,
                             remoteSavedAt: Double?,
                             remoteReachable: Bool = true,
                             pendingRestore: Bool = false) -> BackupAction {
        if !remoteReachable {
            return hasLocalSettings && !pendingRestore ? .none : .wait
        }
        // Restauración pendiente: lo local es de después de reinstalar.
        if pendingRestore, remoteSavedAt != nil { return .restore }
        if !hasLocalSettings {
            return remoteSavedAt != nil ? .restore : .none
        }
        guard let remoteSavedAt else { return .upload }
        guard let localUpdatedAt else { return .upload }
        if localUpdatedAt > remoteSavedAt + 1 { return .upload }
        return .none
    }

    // Mensaje para /api/client-log sin credenciales: fuera query de URLs
    // y valores de token/password/etc.; recortado a 500 caracteres.
    static func sanitizeLogMessage(_ raw: String) -> String {
        var s = raw
        let patterns = [
            #"(?i)(token|password|passwd|authorization|api[_-]?key|secret|cookie)\s*[:=]\s*\S+"#,
            #"(https?://[^\s?]+)\?[^\s]*"#,
        ]
        for (i, pattern) in patterns.enumerated() {
            guard let re = try? NSRegularExpression(pattern: pattern) else { continue }
            let template = i == 0 ? "$1=[oculto]" : "$1"
            s = re.stringByReplacingMatches(
                in: s, range: NSRange(s.startIndex..., in: s), withTemplate: template)
        }
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.count > 500 { s = String(s.prefix(500)) }
        return s
    }

    // Límite de frecuencia del client-log: mismo error como mucho cada
    // 60 s y máximo 20 envíos por minuto en total.
    static func shouldSendLog(now: Double, lastSameAt: Double?,
                              sentInLastMinute: Int) -> Bool {
        if sentInLastMinute >= 20 { return false }
        if let lastSameAt, now - lastSameAt < 60 { return false }
        return true
    }

    static func cacheIsStale(savedAt: Double, now: Double, maxAge: Double) -> Bool {
        now - savedAt > maxAge
    }

    // Letra sincronizada LRC -> líneas con tiempo (karaoke).
    static func parseLRC(_ text: String) -> [LyricLine] {
        var lines: [LyricLine] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("["), let close = line.firstIndex(of: "]")
            else { continue }
            let stamp = String(line[line.index(after: line.startIndex)..<close])
            let parts = stamp.split(separator: ":")
            guard parts.count == 2, let minutes = Double(parts[0]),
                  let seconds = Double(parts[1].replacingOccurrences(of: ",", with: "."))
            else { continue }
            let body = String(line[line.index(after: close)...])
                .trimmingCharacters(in: .whitespaces)
            lines.append(LyricLine(time: minutes * 60 + seconds, text: body))
        }
        return lines.sorted { $0.time < $1.time }
    }

    // Título limpio de vídeo: solo la parte relevante. Fuera la
    // extensión, la fecha inicial (2026-11-18, 18/11/2026…), el
    // canal/serie repetido (al principio o al final) y el código de
    // episodio (S01E001, s01e1, T01E02…), esté donde esté:
    // "2026-11-18 - Canal - S01E001 - Título.mp4" -> "Título". Sin
    // código de episodio ni canal conocido no se toca el título, para
    // no comerse un "Título - Parte 2" legítimo.
    static func cleanVideoTitle(name: String, channel: String = "") -> String {
        var t = name.trimmingCharacters(in: .whitespaces)
        for ext in [".mp4", ".m4v", ".mov", ".mkv", ".webm", ".avi"] {
            if t.lowercased().hasSuffix(ext) { t = String(t.dropLast(ext.count)) }
        }
        t = t.trimmingCharacters(in: .whitespaces)
        let original = t
        let epPattern = #"\b[STst]\d{1,2}[Ee]\d{1,3}\b"#
        func folded(_ s: String) -> String {
            s.folding(options: [.diacriticInsensitive, .caseInsensitive],
                      locale: Locale(identifier: "es_ES"))
                .trimmingCharacters(in: .whitespaces)
        }
        func isChannel(_ s: String) -> Bool {
            !channel.isEmpty && folded(s) == folded(channel)
        }
        // Fecha completa como tramo: 2026-11-18, 18/11/2026, 20261118…
        func isDateSegment(_ s: String) -> Bool {
            let v = s.trimmingCharacters(in: CharacterSet(charactersIn: " []()"))
            return v.range(
                of: #"^(\d{4}[-/]\d{1,2}[-/]\d{1,2}|\d{1,2}[-/]\d{1,2}[-/]\d{2,4}|\d{8})$"#,
                options: .regularExpression) != nil
        }
        // Fecha pegada al principio: "2026-11-18 - Título",
        // "[18/11/2026] Título", "2026/11/18: Título".
        func stripLeadingDate(_ s: String) -> String {
            var v = s
            for _ in 0..<2 {
                let stripped = v.replacingOccurrences(
                    of: #"^[\[\(]?(\d{4}[-/]\d{1,2}[-/]\d{1,2}|\d{1,2}[-/]\d{1,2}[-/]\d{2,4})[\]\)]?\s*(?:[-–—|:·]\s*)?"#,
                    with: "", options: .regularExpression)
                if stripped == v { break }
                v = stripped.trimmingCharacters(in: .whitespaces)
            }
            return v
        }
        // Tramo que solo es un hashtag (con número de programa detrás):
        // "#ESDLB 718", "#directo".
        func isHashtagSegment(_ s: String) -> Bool {
            let v = s.trimmingCharacters(in: CharacterSet(charactersIn: " []()"))
            return v.range(of: #"^#[A-Za-zÁÉÍÓÚÜÑáéíóúüñ][\wÁÉÍÓÚÜÑáéíóúüñ]*(\s+\d+)?$"#,
                           options: .regularExpression) != nil
        }
        // Hashtags pegados al título: "Título #ESDLB 718", "Título #directo".
        // Se conserva un "#1" legítimo (número, no etiqueta).
        func stripHashtags(_ s: String) -> String {
            var v = s.replacingOccurrences(
                of: #"\s*#[A-Za-zÁÉÍÓÚÜÑáéíóúüñ][\wÁÉÍÓÚÜÑáéíóúüñ]*(\s+\d+)?(?=\s*($|[-–—|:·]))"#,
                with: "", options: .regularExpression)
            v = v.replacingOccurrences(
                of: #"^#[A-Za-zÁÉÍÓÚÜÑáéíóúüñ][\wÁÉÍÓÚÜÑáéíóúüñ]*(\s+\d+)?\s*[-–—|:·]?\s*"#,
                with: "", options: .regularExpression)
            return v
        }
        // Fecha pegada al final: "Título - 2026-11-18", "Título (18/11/2026)".
        func stripTrailingDate(_ s: String) -> String {
            s.replacingOccurrences(
                of: #"\s*[-–—|:·]?\s*[\[\(]?(\d{4}[-/]\d{1,2}[-/]\d{1,2}|\d{1,2}[-/]\d{1,2}[-/]\d{2,4})[\]\)]?\s*$"#,
                with: "", options: .regularExpression)
        }
        func isEpisodeSegment(_ s: String) -> Bool {
            let v = s.trimmingCharacters(in: CharacterSet(charactersIn: " []()"))
            return v.range(of: #"^([STst]\d{1,2}[Ee]\d{1,3}|[Ee]\d{2,3})$"#,
                           options: .regularExpression) != nil
        }
        // Tramos separados por " - ", " – ", " — " o " | ".
        func segments(_ s: String) -> [String] {
            s.replacingOccurrences(of: " – ", with: " - ")
                .replacingOccurrences(of: " — ", with: " - ")
                .replacingOccurrences(of: " | ", with: " - ")
                .components(separatedBy: " - ")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
        }
        func tidy(_ s: String) -> String {
            var v = s.replacingOccurrences(
                of: #"\s*[-·|:–—]\s*[-·|:–—]\s*"#, with: " - ",
                options: .regularExpression)
            v = v.trimmingCharacters(
                in: CharacterSet(charactersIn: " -·|:–—[]()"))
            while v.contains("  ") {
                v = v.replacingOccurrences(of: "  ", with: " ")
            }
            return v.trimmingCharacters(in: .whitespaces)
        }

        t = stripLeadingDate(t)
        var parts = segments(t)
        // Tramos que no son título, estén donde estén: fecha, hashtag
        // o el canal repetido. Solo si queda algo relevante detrás.
        if parts.count > 1 {
            let kept = parts.filter {
                !isDateSegment($0) && !isHashtagSegment($0) && !isChannel($0)
            }
            if !kept.isEmpty {
                parts = kept
                t = parts.joined(separator: " - ")
            }
        }
        if let idx = parts.firstIndex(where: isEpisodeSegment) {
            // Con código de episodio, lo relevante va detrás de él;
            // delante solo hay canal/serie. Si no hay nada detrás,
            // se queda lo de delante sin el primer tramo (la serie).
            let after = parts[(idx + 1)...].filter { !isChannel($0) }
            if !after.isEmpty {
                t = after.joined(separator: " - ")
            } else {
                var before = Array(parts[..<idx]).filter { !isChannel($0) }
                if before.count > 1 { before.removeFirst() }
                t = before.joined(separator: " - ")
            }
            parts = segments(t)
        } else if let r = t.range(of: epPattern, options: .regularExpression) {
            // Código pegado al texto: "Serie S01E01 Título",
            // "[S01E01] Título" o "Título S01E01".
            let after = tidy(String(t[r.upperBound...]))
            let before = tidy(String(t[..<r.lowerBound]))
            if !after.isEmpty && !before.isEmpty {
                // Delante del código va la serie; el título va detrás,
                // salvo que detrás solo quede un resto corto.
                t = after.count >= 4 ? after : before
            } else {
                t = after.isEmpty ? before : after
            }
            parts = segments(t)
        }
        // Canal repetido al principio o al final (también con ":").
        if parts.count > 1 {
            if isChannel(parts.first ?? "") { parts.removeFirst() }
            while parts.count > 1, isDateSegment(parts.first ?? "") {
                parts.removeFirst()
            }
            if parts.count > 1, isChannel(parts.last ?? "") {
                parts.removeLast()
            }
            t = parts.joined(separator: " - ")
        } else if !channel.isEmpty {
            for sep in [": ", " - ", " | "] {
                let prefix = channel + sep
                if t.lowercased().hasPrefix(prefix.lowercased()) {
                    t = String(t.dropFirst(prefix.count))
                    break
                }
            }
        }
        // Por si quedara otro código de episodio suelto.
        t = t.replacingOccurrences(
            of: #"[\(\[]?\b[STst]\d{1,2}[Ee]\d{1,3}\b[\)\]]?"#, with: "",
            options: .regularExpression)
        t = tidy(stripTrailingDate(stripHashtags(stripLeadingDate(t))))
        return t.isEmpty ? original : t
    }

    // Descripción troceada para leerla con ▲ ▼ en la ficha: párrafos
    // partidos en trozos de unas pocas líneas, sin cortar palabras.
    // Cada pulsación baja/sube un trozo y el último siempre se alcanza.
    static func descriptionChunks(_ text: String,
                                  maxChars: Int = 280) -> [String] {
        var chunks: [String] = []
        for paragraph in text.components(separatedBy: "\n") {
            let p = paragraph.trimmingCharacters(in: .whitespaces)
            if p.isEmpty { continue }
            var current = ""
            for word in p.split(separator: " ") {
                if current.isEmpty {
                    current = String(word)
                } else if current.count + 1 + word.count <= maxChars {
                    current += " " + word
                } else {
                    chunks.append(current)
                    current = String(word)
                }
            }
            if !current.isEmpty { chunks.append(current) }
        }
        return chunks
    }

    // Subtítulos con arriba/abajo en el reproductor de vídeo: recorre
    // "off" + idiomas disponibles. step +1 = siguiente, -1 = anterior;
    // da la vuelta en los extremos. Si el actual no está, empieza en "off".
    static func cycleSubtitle(current: String, options: [String], step: Int) -> String {
        let all = ["off"] + options.filter { $0 != "off" }
        guard all.count > 1 else { return "off" }
        let i = all.firstIndex(of: current) ?? 0
        let n = all.count
        return all[((i + step) % n + n) % n]
    }

    // Etiqueta legible de un idioma de subtítulos.
    static func subtitleLabel(_ lang: String) -> String {
        switch lang.lowercased() {
        case "off", "": return "Desactivados"
        case "es", "spa", "es-es": return "Español"
        case "en", "eng", "en-us", "en-gb": return "Inglés"
        case "fr", "fre", "fra": return "Francés"
        case "de", "ger", "deu": return "Alemán"
        case "it", "ita": return "Italiano"
        case "pt", "por", "pt-br": return "Portugués"
        case "ca", "cat": return "Catalán"
        case "und": return "Sin idioma"
        default: return lang.uppercased()
        }
    }

    // Tiempo "m:ss" o "h:mm:ss" para barras de progreso.
    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let s = Int(seconds.rounded(.down))
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, sec) }
        return String(format: "%d:%02d", m, sec)
    }

    // «Anterior» como en Spotify/Plexamp: si la pista lleva más de 3 s,
    // vuelve a su inicio; si no, salta a la anterior.
    static func previousRestartsTrack(elapsed: Double, index: Int) -> Bool {
        elapsed > 3 || index == 0
    }

    // Saltos acumulados con ◀ ▶ (como YouTube): pulsaciones seguidas en
    // menos de 1,2 s suman; la etiqueta muestra el total ("+30 s").
    static func accumulateSeek(previous: Double, lastAt: Double?, now: Double,
                               step: Double) -> Double {
        if let lastAt, now - lastAt < 1.2, (previous > 0) == (step > 0) {
            return previous + step
        }
        return step
    }
    static func seekLabel(_ total: Double) -> String {
        let v = Int(total)
        return v >= 0 ? "+\(v) s" : "−\(abs(v)) s"
    }

    // Scrubbing deslizando el dedo por el pad del mando: un deslizamiento
    // completo recorre la mitad del vídeo, con un mínimo de 1 minuto
    // (vídeos cortos, precisión) y un máximo de 15 minutos (películas:
    // se repite el gesto para ir más lejos, como en las apps comerciales).
    static func scrubSpan(duration: Double) -> Double {
        guard duration.isFinite, duration > 0 else { return 60 }
        return min(max(duration * 0.5, 60), 900)
    }
    // Sensibilidad del deslizamiento (Ajustes): la normal va un poco
    // más baja que en la 1.0.6 (petición de Eduardo), lenta aún menos
    // y rápida por encima de la de siempre.
    static func scrubSensitivityFactor(_ setting: String) -> Double {
        switch setting {
        case "slow": return 0.4
        case "fast": return 1.25
        default: return 0.7
        }
    }
    static func scrubSpan(duration: Double, sensitivity: String) -> Double {
        scrubSpan(duration: duration) * scrubSensitivityFactor(sensitivity)
    }
    static func scrubTarget(from: Double, fraction: Double,
                            duration: Double, sensitivity: String) -> Double {
        let f = fraction.isFinite ? fraction : 0
        var t = max(0, from + f * scrubSpan(duration: duration,
                                            sensitivity: sensitivity))
        if duration.isFinite, duration > 0 {
            t = min(t, max(0, duration - 1))
        }
        return t
    }
    // Clave de caché de miniatura del avance: un fotograma cada 5 s basta
    // para reconocer el destino sin pedir cientos de imágenes.
    static func scrubThumbKey(target: Double) -> Int {
        max(0, Int((target / 5).rounded()))
    }
    // Destino al deslizar `fraction` del pad (1 = deslizamiento completo
    // a la derecha) desde `from`, sin salirse del vídeo.
    static func scrubTarget(from: Double, fraction: Double,
                            duration: Double) -> Double {
        let f = fraction.isFinite ? fraction : 0
        var t = max(0, from + f * scrubSpan(duration: duration))
        if duration.isFinite, duration > 0 {
            t = min(t, max(0, duration - 1))
        }
        return t
    }
    // Solo cuenta como scrubbing el deslizamiento claramente horizontal:
    // deslizar en vertical sigue siendo para subtítulos/foco.
    static func isHorizontalScrub(width: Double, height: Double) -> Bool {
        abs(width) >= 12 && abs(width) > abs(height) * 0.8
    }
    static func scrubDeltaLabel(from: Double, target: Double) -> String {
        let d = Int((target - from).rounded())
        if d == 0 { return "Sin mover" }
        let sign = d > 0 ? "+" : "−"
        let a = abs(d)
        if a < 60 { return "\(sign)\(a) s" }
        return "\(sign)\(a / 60):" + String(format: "%02d", a % 60)
    }
    // HLS progresivo: destino más allá de lo ya generado/cargado. No es
    // un error: se salta igual y AVPlayer espera, pero hay que decirlo.
    static func beyondBuffered(target: Double, bufferedEnd: Double) -> Bool {
        bufferedEnd > 0 && target > bufferedEnd + 5
    }

    // Índice de la línea que suena en `elapsed` (-1 si aún no empezó).
    static func currentLyricIndex(lines: [LyricLine], elapsed: Double) -> Int {
        var current = -1
        for (i, line) in lines.enumerated() where elapsed >= line.time {
            current = i
        }
        return current
    }
    // Catálogo de botones que deben tener acción en cada pestaña.
    // Los tests lo comprueban y el chequeo estático de CI
    // (Tests/check_buttons.py) rompe el build si aparece un botón
    // sin acción o una copia divergente de la reproducción.
    struct TabButtonSpec: Equatable {
        let tab: String
        let id: String
        let label: String
    }
    static let tabButtons: [TabButtonSpec] = [
        .init(tab: "Inicio", id: "ver", label: "Ver"),
        .init(tab: "Inicio", id: "escuchar-podcast", label: "Escuchar"),
        .init(tab: "Inicio", id: "radio", label: "Radio"),
        .init(tab: "Buscar", id: "ver", label: "▶ Ver"),
        .init(tab: "Buscar", id: "descargar", label: "⬇ Descargar"),
        .init(tab: "Buscar", id: "despues", label: "🕐 Después"),
        .init(tab: "Buscar", id: "buscar", label: "🔍 Buscar"),
        .init(tab: "YouTube", id: "ver", label: "Ver"),
        .init(tab: "YouTube", id: "descargar", label: "Descargar"),
        .init(tab: "YouTube", id: "despues", label: "Ver después"),
        .init(tab: "Shorts", id: "descargar", label: "⬇ Descargar"),
        .init(tab: "Shorts", id: "quitar", label: "Quitar"),
        .init(tab: "Vídeos", id: "reproducir", label: "Reproducir"),
        .init(tab: "Música", id: "reproducir", label: "Reproducir"),
        .init(tab: "Radio", id: "reproducir", label: "Reproducir"),
        .init(tab: "Podcasts", id: "escuchar", label: "▶ Escuchar"),
        .init(tab: "Podcasts", id: "descargar", label: "Descargar al disco"),
        .init(tab: "Reproductor", id: "pausa", label: "Pausa"),
        .init(tab: "Reproductor", id: "parar", label: "⏹ Parar"),
        .init(tab: "Ajustes", id: "comprobar-salud", label: "Comprobar ahora"),
        .init(tab: "Ajustes", id: "copia-panel", label: "Hacer copia ahora"),
        .init(tab: "Ajustes", id: "errores", label: "Actualizar errores"),
        .init(tab: "Ajustes", id: "autoprueba", label: "Ejecutar autoprueba ahora"),
        .init(tab: "Inicio", id: "deshacer", label: "↩ Deshacer"),
        .init(tab: "Inicio", id: "acciones-rapidas", label: "Marcar visto"),
        .init(tab: "Vídeos", id: "acciones-rapidas", label: "Marcar visto"),
        .init(tab: "Ayuda", id: "como-se-hace", label: "¿Cómo se hace?"),
        .init(tab: "Reproductor", id: "capitulos", label: "Capítulos"),
        .init(tab: "Más", id: "abrir-pestana", label: "Más"),
        .init(tab: "Inicio", id: "barra-reproductor", label: "Reproductor"),
    ]
    static func buttons(tab: String) -> [TabButtonSpec] {
        tabButtons.filter { $0.tab == tab }
    }

    // Aviso de firma: solo si caduca en menos de 48 h y no consta que
    // atvloadly la renueve sola. `when` ya viene formateado con fecha y
    // hora exactas para que el texto sea comprobable en tests.
    static func signingWarning(secondsRemaining: Double,
                               autoRenew: Bool?,
                               when: String) -> String? {
        if secondsRemaining < 0 {
            return "⚠️ La firma caducó el \(when). Deja Apple TV y dockge encendidos esta noche para renovarla."
        }
        guard secondsRemaining < 48 * 3600, autoRenew != true else { return nil }
        let hours = max(1, Int((secondsRemaining / 3600).rounded(.up)))
        return "⚠️ La firma caduca el \(when) (en unas \(hours) h). Deja Apple TV y dockge encendidos esta noche para renovarla."
    }

    // Modo degradado en llano: qué pasó y qué sigue, en una frase.
    // El detalle técnico queda en Últimos errores, no en pantalla.
    static func panelDegradedMessage(error: String) -> String {
        _ = error
        return "⚠️ El ordenador de casa no responde. Radio, podcasts y TV siguen; descargas y YouTube, más tarde."
    }

    // Textos cortos y claros (auditoría UX): cualquier mensaje técnico
    // (URL, IP, HTTP, error crudo) se convierte en una frase llana con
    // qué pasó y qué hacer. Los mensajes ya claros pasan tal cual.
    static func plainMessage(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return "" }
        let low = s.lowercased()
        if low.contains("ya está en el disco") {
            return "Ya está en el disco. Pulsa Descargar otra vez si lo quieres igual."
        }
        let technical = ["http://", "https://", "192.168.", "/api/", "http ",
                         "descargador no responde", "panel del mint",
                         "servicio de casa", "localizeddescription",
                         "the operation", "timed out", "timeout"]
        if technical.contains(where: { low.contains($0) }) {
            return "El ordenador de casa no responde. Revisa que está encendido e inténtalo otra vez."
        }
        if low.hasPrefix("error") {
            return "Algo ha fallado. Inténtalo otra vez en un momento."
        }
        // Sin tecnicismos pero largo: primera frase, que se lea de un vistazo.
        if s.count > 110, let dot = s.firstIndex(of: ".") {
            return String(s[...dot])
        }
        return s
    }

    // Confirmación visible al instante en la propia tarjeta (UX):
    // cada acción deja un ✓ claro sin salir de la tarjeta.
    static func actionConfirmation(_ action: String) -> String {
        switch action {
        case "descargar": return "✓ Descargando al disco"
        case "despues": return "✓ Guardado en Ver después"
        case "seguir": return "✓ Siguiendo el canal"
        case "favorita": return "✓ Guardada en favoritas"
        case "quitar-favorita": return "✓ Quitada de favoritas"
        case "suscribir": return "✓ Suscrito"
        default: return "✓ Hecho"
        }
    }

    // Orden de filas de Inicio según uso (Inicio que aprende): mayor
    // puntuación primero y, en empate, el orden fijo de siempre. Con
    // muy poco uso registrado no se mueve nada, para que un toque
    // suelto no reordene la pantalla. «Continuar viendo» va siempre
    // primero: es lo último que dejaste a medias.
    static func orderedHomeSections(_ sections: [String],
                                    scores: [String: Int],
                                    byUsage: Bool) -> [String] {
        guard byUsage else { return sections }
        let total = sections.reduce(0) { $0 + (scores[$1] ?? 0) }
        guard total >= 5 else { return sections }
        let pinned = sections.filter { $0 == "continue" }
        let rest = sections.filter { $0 != "continue" }
        return pinned + rest.enumerated().sorted {
            let a = scores[$0.element] ?? 0
            let b = scores[$1.element] ?? 0
            return a == b ? $0.offset < $1.offset : a > b
        }.map { $0.element }
    }

    // Inicio simple (pedido de Eduardo 20-12-2026): solo Continuar
    // viendo, Novedades y Añadidos recientemente, en ese orden fijo.
    // «Lo de siempre» va aparte, arriba. Nada de filas por canal ni
    // secciones que dupliquen otras pestañas (favoritas en Radio,
    // álbumes en Música, podcasts en Podcasts).
    static func homeSections(hasContinue: Bool, hasNews: Bool,
                             hasLatest: Bool) -> [String] {
        var sections: [String] = []
        if hasContinue { sections.append("continue") }
        if hasNews { sections.append("news") }
        if hasLatest { sections.append("latest") }
        return sections
    }

    // Añadidos recientemente sin repetir vídeos que ya salen arriba
    // (Continuar viendo o Novedades) ni duplicados dentro de la fila.
    static func homeLatestIds(_ ids: [String], excluding: [String],
                              limit: Int = 12) -> [String] {
        let excluded = Set(excluding)
        var seen = Set<String>()
        var out: [String] = []
        for id in ids where !excluded.contains(id) && !seen.contains(id) {
            seen.insert(id)
            out.append(id)
            if out.count >= limit { break }
        }
        return out
    }

    // Espera que habla: qué se hace y cuántos segundos lleva; si se
    // alarga, lo dice en llano en vez de dejar un girador mudo.
    static func waitingLabel(_ base: String, elapsedSeconds: Double) -> String {
        let clean = base.trimmingCharacters(in: .whitespaces)
        let secs = max(0, Int(elapsedSeconds))
        if secs < 3 { return clean }
        if secs < 15 { return "\(clean) (\(secs) s)" }
        return "\(clean) Sigue trabajando… (\(secs) s)"
    }

    // Texto del aviso con Deshacer: qué se quitó, en una frase.
    static func undoMessage(_ what: String) -> String {
        let clean = what.trimmingCharacters(in: .whitespaces)
        return clean.isEmpty ? "Quitado." : "Quitado: \(clean)"
    }

    static func orderedByUsage(_ names: [String],
                               counts: [String: Int],
                               byUsage: Bool) -> [String] {
        orderedHomeSections(names, scores: counts, byUsage: byUsage)
    }

    // Capítulos de un vídeo (del archivo o de YouTube): inicio + título.
    struct VideoChapter: Equatable, Identifiable {
        var id: Double { start }
        let start: Double
        let title: String
    }
    // Ordena, quita duplicados pegados y pone título a los que no traen.
    static func normalizeChapters(_ raw: [VideoChapter],
                                  duration: Double = 0) -> [VideoChapter] {
        var out: [VideoChapter] = []
        for ch in raw.sorted(by: { $0.start < $1.start }) {
            guard ch.start.isFinite, ch.start >= 0 else { continue }
            if duration > 0, ch.start >= duration { continue }
            if let last = out.last, ch.start - last.start < 5 { continue }
            let title = ch.title.trimmingCharacters(in: .whitespaces)
            out.append(VideoChapter(
                start: ch.start,
                title: title.isEmpty ? "Capítulo \(out.count + 1)" : title))
        }
        return out.count >= 2 ? out : []
    }
    // Capítulos escritos en la descripción: "0:00 Intro", "12:34 Tema".
    static func parseDescriptionChapters(_ text: String) -> [VideoChapter] {
        var out: [VideoChapter] = []
        let pattern = #"^\s*(?:[-•*]\s*)?(?:\[(\d{1,2}:\d{2}(?::\d{2})?)\]|(\d{1,2}:\d{2}(?::\d{2})?))\s*[-–—|:·]?\s+(.+)$"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        for line in text.components(separatedBy: .newlines) {
            let ns = NSRange(line.startIndex..., in: line)
            guard let m = re.firstMatch(in: line, range: ns),
                  m.numberOfRanges >= 4 else { continue }
            func group(_ i: Int) -> String? {
                guard i < m.numberOfRanges, m.range(at: i).location != NSNotFound,
                      let r = Range(m.range(at: i), in: line) else { return nil }
                return String(line[r])
            }
            guard let stamp = group(1) ?? group(2),
                  let title = group(3)?.trimmingCharacters(in: .whitespaces),
                  !title.isEmpty else { continue }
            out.append(VideoChapter(start: parseTime(stamp), title: title))
        }
        // Solo vale si empieza cerca del principio, como en YouTube.
        guard let first = out.first, first.start <= 30 else { return [] }
        return normalizeChapters(out)
    }
    static func currentChapterIndex(chapters: [VideoChapter],
                                    elapsed: Double) -> Int {
        var current = -1
        for (i, ch) in chapters.enumerated() where elapsed >= ch.start {
            current = i
        }
        return current
    }

    // MARK: Qué secciones se ven

    enum TabMode: String, CaseIterable {
        case automatic = "Automática", pinned = "Siempre visible", hidden = "Oculta"
    }
    // Inicio y Ajustes son fijas; Buscar va con el modo sin distracciones.
    static let configurableTabs = ["Música", "Radio", "Vídeos", "YouTube", "TV",
                                   "Podcasts", "Descargas", "Ayuda"]

    // Las listas se guardan como texto: «Radio,TV».
    static func tabNames(_ list: String) -> [String] {
        list.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
    static func tabMode(_ tab: String, pinned: String, hidden: String) -> TabMode {
        guard configurableTabs.contains(tab) else { return .automatic }
        if tabNames(pinned).contains(tab) { return .pinned }   // si está en las dos, gana
        return tabNames(hidden).contains(tab) ? .hidden : .automatic
    }
    static func settingTabMode(_ tab: String, to mode: TabMode, pinned: String,
                               hidden: String) -> (pinned: String, hidden: String) {
        var pins = tabNames(pinned).filter { $0 != tab }
        var hides = tabNames(hidden).filter { $0 != tab }
        if mode == .pinned { pins.append(tab) }
        if mode == .hidden { hides.append(tab) }
        return (pins.joined(separator: ","), hides.joined(separator: ","))
    }

    // MARK: Tarjetas del lanzador

    static let moreCard = "Más"

    // Qué tarjetas salen y dónde. Las ocultas en Ajustes no salen en ningún
    // lado, y Buscar se va con el modo sin distracciones. Ajustes no se puede
    // ocultar, así que «Más» nunca queda vacía.
    static func launcherCards(pinned: String = "", hidden: String = "",
                              focusMode: Bool = false)
        -> (main: [String], small: [String], more: [String]) {
        func shown(_ cards: [String]) -> [String] {
            cards.filter { tabMode($0, pinned: pinned, hidden: hidden) != .hidden
                && !(focusMode && $0 == "Buscar") }
        }
        return (shown(["FooTube", "Butaca", "Música", "Radio"]),
                shown(["TV", "Podcasts", "Vídeos"]) + [moreCard],
                shown(["Inicio", "Buscar", "YouTube", "Descargas", "Ajustes", "Ayuda"]))
    }
    // Dónde empieza el foco: en la última tarjeta usada, si sigue estando.
    static func firstFocus(last: String, main: [String], small: [String]) -> String {
        (main + small).contains(last) ? last : (main.first ?? moreCard)
    }

    // «Seguir viendo»: lo de las dos apps junto, primero lo último que se vio.
    static func newestFirst<T>(_ items: [T], limit: Int = 10, date: (T) -> Date) -> [T] {
        Array(items.sorted { date($0) > date($1) }.prefix(limit))
    }

    // tvOS avisa a los 512 KB de ajustes y cierra la app al llegar a 1 MB.
    // Salón avisa antes, a los 400.
    static func settingsSizeText(bytes: Int) -> (text: String, isWarning: Bool) {
        let kb = (bytes + 1023) / 1024
        guard kb >= 400 else { return ("\(kb) KB de 1.000", false) }
        return ("\(kb) KB de 1.000. Queda poco sitio: borra historial en FooTube o canales y listas que no uses. Si se llena, el Apple TV cierra la app.", true)
    }

    // ¿La versión `latest` es más nueva que `current`? Comparación
    // numérica por tramos ("0.8.10" > "0.8.9"); admite prefijo "v".
    static func isNewerVersion(latest: String, current: String) -> Bool {
        func parts(_ v: String) -> [Int] {
            v.trimmingCharacters(in: .whitespaces)
                .drop(while: { $0 == "v" || $0 == "V" })
                .split(separator: ".")
                .map { Int($0.filter { $0.isNumber }) ?? 0 }
        }
        let a = parts(latest), b = parts(current)
        guard !a.isEmpty, !b.isEmpty else { return false }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }
}

struct LyricLine: Identifiable, Equatable {
    let id = UUID()
    let time: Double
    let text: String
    static func == (a: LyricLine, b: LyricLine) -> Bool {
        a.time == b.time && a.text == b.text
    }
}

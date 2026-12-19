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

enum PureLogic {
    // Búsqueda sin tildes ni mayúsculas (Vídeos, TV, Descargas).
    static func fold(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
    }
    static func normalized(_ s: String) -> String {
        s.folding(options: .diacriticInsensitive, locale: Locale(identifier: "es_ES"))
            .lowercased()
    }

    // Base del descargador: sin barra final, con http:// si falta.
    static func serviceBase(raw: String?, fallback: String) -> String {
        var v = (raw ?? "").trimmingCharacters(in: .whitespaces)
        while v.hasSuffix("/") { v.removeLast() }
        if v.isEmpty { return fallback }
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

    // Copia automática de ajustes: qué hacer al arrancar.
    // - Sin ajustes locales (reinstalación): restaurar si hay copia.
    // - Con ajustes locales más nuevos que la copia: subir.
    // - Copia más nueva que lo local: no tocar nada (ni pisar lo local
    //   con la copia ni la copia con lo local); queda la manual.
    enum BackupAction: Equatable { case restore, upload, none }
    static func backupAction(hasLocalSettings: Bool,
                             localUpdatedAt: Double?,
                             remoteSavedAt: Double?) -> BackupAction {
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

    // Título limpio de vídeo del disco: fuera extensión y prefijo de
    // canal repetido; "S01E001 - Título" -> "S01E001 · Título".
    static func cleanVideoTitle(name: String, channel: String = "") -> String {
        var t = name
        for ext in [".mp4", ".m4v", ".mov", ".mkv", ".webm", ".avi"] {
            if t.lowercased().hasSuffix(ext) { t = String(t.dropLast(ext.count)) }
        }
        t = t.trimmingCharacters(in: .whitespaces)
        if !channel.isEmpty, t.hasPrefix(channel + " - ") {
            t = String(t.dropFirst(channel.count + 3))
        }
        // Sin canal conocido: "Algo - S01E001 - Título" -> quita el primer tramo.
        if let r = t.range(of: #"^.+? - (S\d{2}E\d{2,3}) - "#,
                           options: .regularExpression) {
            let ep = t[r].components(separatedBy: " - ").dropFirst().first ?? ""
            t = ep + " - " + String(t[r.upperBound...])
        }
        if let r = t.range(of: #"^(S\d{2}E\d{2,3}) - "#,
                           options: .regularExpression) {
            let ep = String(t[r]).replacingOccurrences(of: " - ", with: "")
            t = ep + " · " + String(t[r.upperBound...])
        }
        return t.trimmingCharacters(in: .whitespaces)
    }

    // Índice de la línea que suena en `elapsed` (-1 si aún no empezó).
    static func currentLyricIndex(lines: [LyricLine], elapsed: Double) -> Int {
        var current = -1
        for (i, line) in lines.enumerated() where elapsed >= line.time {
            current = i
        }
        return current
    }
}

struct LyricLine: Identifiable, Equatable {
    var id: Double { time }
    let time: Double
    let text: String
}

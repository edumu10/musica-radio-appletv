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
        return "⚠️ El ordenador de casa no responde. Radio y TV siguen; descargas y YouTube, más tarde."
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

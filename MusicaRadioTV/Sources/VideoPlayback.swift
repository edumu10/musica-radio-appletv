import Foundation

// Única vía para preparar y reproducir un vídeo de YouTube en toda la
// app (Inicio, Buscar, YouTube y Shorts). Antes cada pestaña tenía su
// copia de preparar/sondear y divergían: en Buscar «Ver» llegó a
// descargar el vídeo entero para sondear si estaba listo. Aquí el
// contrato es uno: POST /api/play/prepare, sondeo de
// /api/play/<id>/status con progreso visible y URL H.264 lista.
// La reproducción en sí la hacen YTPlayerView/VideoPlayerView, que ya
// comparten cromo, pausa con comandos remotos, un solo audio y CC.
enum VideoPlayback {
    enum Outcome {
        case ready(URL)
        case failed(String)
    }

    // Precarga del primer resultado de una búsqueda: el panel prepara
    // solo los primeros segmentos y pausa ffmpeg; si se busca otra
    // cosa, el token nuevo cancela la precarga anterior en el panel.
    private static var preloadSeq = 0
    private static let preloadLock = NSLock()

    static func preloadFirst(id: String, base: String) {
        preloadLock.lock(); preloadSeq += 1; let seq = preloadSeq; preloadLock.unlock()
        let token = "\(seq)-\(UUID().uuidString)"
        Task {
            guard let url = URL(string: base + "/api/play/preload") else { return }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(
                withJSONObject: ["id": id, "token": token])
            _ = try? await URLSession.shared.data(for: req)
        }
    }

    // Precarga en segundo plano (siguiente, vecinos).
    static func prepare(ids: [String], base: String) {
        guard !ids.isEmpty else { return }
        Task { await prepareNow(ids: ids, base: base) }
    }

    static func prepareNow(ids: [String], base: String) async {
        guard !ids.isEmpty,
              let url = URL(string: base + "/api/play/prepare") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["ids": ids])
        _ = try? await URLSession.shared.data(for: req)
    }

    // Prepara el vídeo y espera a que esté listo, contando el progreso
    // por onStatus. Nunca descarga el vídeo para sondear.
    static func waitReady(id: String, base: String, tab: String,
                          attempts: Int = 170,
                          onStatus: (String) -> Void) async -> Outcome {
        onStatus("Preparando vídeo…")
        await prepareNow(ids: [id], base: base)
        let started = Date()
        for _ in 0..<attempts {
            if Task.isCancelled { return .failed("") }
            do {
                guard let url = URL(string: base + "/api/play/" + id + "/status")
                else { return .failed("Dirección del descargador no válida") }
                var req = URLRequest(url: url)
                req.timeoutInterval = 10
                let (data, _) = try await URLSession.shared.data(for: req)
                if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    switch obj["status"] as? String ?? "" {
                    case "ready", "streaming":
                        // streaming: HLS progresivo, arranca con los
                        // primeros segmentos sin esperar la descarga entera.
                        let path = obj["stream_url"] as? String
                            ?? "/api/play/" + id
                        if let play = URL(string: base + path) {
                            return .ready(play)
                        }
                        return .failed("Dirección del descargador no válida")
                    case "error":
                        ClientLog.report(tab: tab, category: "reproduccion",
                                         message: "Error preparando vídeo de YouTube")
                        return .failed("No se pudo preparar: \(obj["error"] as? String ?? "")")
                    default:
                        let pr = obj["progress"] as? Int ?? 0
                        let secs = Int(Date().timeIntervalSince(started))
                        onStatus(pr > 0 ? "Preparando vídeo… \(pr)% (\(secs) s)"
                                        : "Preparando vídeo… (\(secs) s)")
                    }
                }
            } catch {
                if Task.isCancelled { return .failed("") }
                ClientLog.report(tab: tab, category: "red",
                                 message: "El descargador no responde al preparar vídeo")
                return .failed("El ordenador de casa no responde. Inténtalo otra vez.")
            }
            try? await Task.sleep(nanoseconds: 700_000_000)
        }
        ClientLog.report(tab: tab, category: "reproduccion",
                         message: "Tarda demasiado en preparar el vídeo")
        return .failed("Tarda demasiado en preparar el vídeo")
    }
}

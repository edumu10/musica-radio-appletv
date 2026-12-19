import SwiftUI
import UIKit

// Fiabilidad: copia automática de ajustes en el descargador, envío de
// errores a POST /api/client-log y caché local (listas + miniaturas).
// Sin credenciales en ningún payload: la copia reutiliza las claves de
// la copia manual (sin contraseñas ni token de Plex) y el log se sanea.

// MARK: - Errores al servicio (POST /api/client-log)

enum ClientLog {
    private static let lock = NSLock()
    private static var lastByKey: [String: Double] = [:]
    private static var sentAt: [Double] = []

    // Fire-and-forget con límite de frecuencia; si el servicio no tiene
    // el endpoint o no responde, se ignora en silencio (nunca recursivo).
    static func report(tab: String, category: String, message: String) {
        let clean = PureLogic.sanitizeLogMessage(message)
        guard !clean.isEmpty else { return }
        let now = Date().timeIntervalSince1970
        let key = tab + "|" + category + "|" + clean
        lock.lock()
        sentAt = sentAt.filter { now - $0 < 60 }
        let allowed = PureLogic.shouldSendLog(
            now: now, lastSameAt: lastByKey[key], sentInLastMinute: sentAt.count)
        if allowed {
            lastByKey[key] = now
            sentAt.append(now)
        }
        lock.unlock()
        guard allowed, let url = URL(string: CleanupAPI.base + "/api/client-log")
        else { return }
        let iso = ISO8601DateFormatter().string(from: Date())
        // Contrato del servicio: {ts, tab, level, message, app_version}.
        // La categoría va en el mensaje para que no se pierda.
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"]
            as? String ?? ""
        let payload: [String: Any] = [
            "ts": iso,
            "tab": tab,
            "level": "error",
            "message": "[" + category + "] " + clean,
            "app_version": version,
        ]
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 5
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        Task { _ = try? await URLSession.shared.data(for: req) }
    }
}

// MARK: - Copia automática de configuración

enum SettingsBackup {
    // Mismas claves que la copia manual: preferencias y listas, sin
    // contraseñas (davPass) ni token de Plex.
    static let dataKeys = ["stations", "ytWatchLater", "historyItems",
                           "continueItems", "knownVideoIDs", "podcastSubs",
                           "iptvFavorites", "podcastKnown"]
    static let scalarKeys = ["blackDelay", "repeatMode", "shuffleOn",
                             "ytQuality", "videoRate", "ytdlBase", "davBase",
                             "lastStationURL", "focusMode", "themeMode", "fontScale",
                             "iptvListURL", "lastTVChannel", "podcastRate"]
    static let stringArrayKeys = ["knownVideoIDs", "iptvFavorites", "podcastKnown"]

    static let localUpdatedKey = "settingsBackupLocalUpdatedAt"
    static let lastUploadedKey = "settingsBackupLastUploadedAt"
    static let lastRestoredKey = "settingsBackupLastRestoredAt"
    static let hashKey = "settingsBackupHash"

    static var hasLocalSettings: Bool {
        (dataKeys + scalarKeys).contains {
            UserDefaults.standard.object(forKey: $0) != nil
        }
    }

    static func payload() -> [String: Any] {
        var payload: [String: Any] = [:]
        for k in dataKeys {
            if let d = UserDefaults.standard.data(forKey: k),
               let obj = try? JSONSerialization.jsonObject(with: d) {
                payload[k] = obj
            } else if let arr = UserDefaults.standard.stringArray(forKey: k) {
                payload[k] = arr
            }
        }
        for k in scalarKeys {
            if let v = UserDefaults.standard.object(forKey: k) { payload[k] = v }
        }
        return payload
    }

    // Huella estable del payload para detectar cambios sin subir a ciegas.
    static func payloadHash(_ payload: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(
            withJSONObject: payload, options: [.sortedKeys]) else { return "" }
        var hash: UInt64 = 1469598103934665603
        for byte in data {
            hash ^= UInt64(byte)
            hash = hash &* 1099511628211
        }
        return String(hash, radix: 16)
    }

    static func apply(_ o: [String: Any]) {
        for k in dataKeys {
            guard let v = o[k] else { continue }
            if let arr = v as? [String], stringArrayKeys.contains(k) {
                UserDefaults.standard.set(arr, forKey: k)
            } else if let d = try? JSONSerialization.data(withJSONObject: v) {
                UserDefaults.standard.set(d, forKey: k)
            }
        }
        for k in scalarKeys {
            if let v = o[k] { UserDefaults.standard.set(v, forKey: k) }
        }
    }

    static func fetchRemote() async -> [String: Any]? {
        guard let u = URL(string: CleanupAPI.base + "/api/app-backup") else { return nil }
        var req = URLRequest(url: u); req.timeoutInterval = 4
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return o
    }

    // Sube la copia; devuelve la fecha guardada por el servicio.
    @discardableResult
    static func upload() async -> Double? {
        let body = payload()
        var req = URLRequest(url: URL(string: CleanupAPI.base + "/api/app-backup")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 8
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ts = o["saved_at"] as? Double else { return nil }
        let defaults = UserDefaults.standard
        defaults.set(ts, forKey: lastUploadedKey)
        defaults.set(payloadHash(body), forKey: hashKey)
        if defaults.double(forKey: localUpdatedKey) < ts {
            defaults.set(ts, forKey: localUpdatedKey)
        }
        return ts
    }

    enum SyncResult { case restored(Double), uploaded(Double), none }

    // Al arrancar: restaura sola si no hay ajustes locales (reinstalación
    // tras caducar la firma) y sube si lo local es más nuevo que la copia.
    // Nunca pisa ajustes más nuevos con una copia vieja (marca de tiempo).
    static func syncOnLaunch() async -> SyncResult {
        let defaults = UserDefaults.standard
        let remote = await fetchRemote()
        let remoteSavedAt = remote?["saved_at"] as? Double
        let localUpdated = defaults.object(forKey: localUpdatedKey) as? Double
        switch PureLogic.backupAction(hasLocalSettings: hasLocalSettings,
                                      localUpdatedAt: localUpdated,
                                      remoteSavedAt: remoteSavedAt) {
        case .restore:
            guard let remote, let remoteSavedAt else { return .none }
            apply(remote)
            defaults.set(remoteSavedAt, forKey: localUpdatedKey)
            defaults.set(Date().timeIntervalSince1970, forKey: lastRestoredKey)
            defaults.set(payloadHash(payload()), forKey: hashKey)
            return .restored(remoteSavedAt)
        case .upload:
            // Sin cambios desde la última subida no se re-sube (sin bucles).
            if remoteSavedAt != nil,
               defaults.string(forKey: hashKey) == payloadHash(payload()) {
                return .none
            }
            if let ts = await upload() { return .uploaded(ts) }
            return .none
        case .none:
            // Primera vez con ajustes y copia al día: fijar huella.
            if defaults.string(forKey: hashKey) == nil {
                defaults.set(payloadHash(payload()), forKey: hashKey)
            }
            return .none
        }
    }

    // Vigilancia de cambios mientras la app está abierta: si la huella
    // cambia, marca la hora local y sube (sin pisar una copia más nueva).
    static func uploadIfChanged() async {
        let defaults = UserDefaults.standard
        let current = payloadHash(payload())
        guard defaults.string(forKey: hashKey) != current else { return }
        let now = Date().timeIntervalSince1970
        defaults.set(now, forKey: localUpdatedKey)
        if let remote = await fetchRemote(),
           let remoteSavedAt = remote["saved_at"] as? Double,
           remoteSavedAt > now + 1 {
            return  // la copia del servicio es más nueva: no pisarla
        }
        _ = await upload()
    }
}

// MARK: - Caché local de listas (Inicio instantáneo)

enum AppCache {
    private struct Wrapper<T: Codable>: Codable {
        var savedAt: Double
        var value: T
    }
    private static var dir: URL? {
        guard let base = FileManager.default.urls(
            for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let d = base.appendingPathComponent("appcache", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    static func save<T: Codable>(_ value: T, key: String) {
        guard let dir else { return }
        let wrapper = Wrapper(savedAt: Date().timeIntervalSince1970, value: value)
        if let data = try? JSONEncoder().encode(wrapper) {
            try? data.write(to: dir.appendingPathComponent(key + ".json"),
                            options: .atomic)
        }
    }
    static func load<T: Codable>(_ type: T.Type, key: String) -> (value: T, savedAt: Double)? {
        guard let dir,
              let data = try? Data(contentsOf: dir.appendingPathComponent(key + ".json")),
              let wrapper = try? JSONDecoder().decode(Wrapper<T>.self, from: data)
        else { return nil }
        return (wrapper.value, wrapper.savedAt)
    }
    static func staleNote(savedAt: Double) -> String {
        let f = DateFormatter(); f.dateStyle = .short; f.timeStyle = .short
        return "Mostrando datos guardados del "
            + f.string(from: Date(timeIntervalSince1970: savedAt))
            + " (el servicio no responde; se actualizará solo)."
    }
}

// MARK: - Miniaturas con caché (memoria + disco)

struct CachedImagePhase {
    var image: Image?
}

// Sustituto de CachedAsyncImage con caché propia: la miniatura se ve al
// instante en aperturas siguientes aunque el servicio tarde o no responda.
struct CachedCachedAsyncImage<Content: View, Placeholder: View>: View {
    let url: URL?
    let content: (Image) -> Content
    let placeholder: () -> Placeholder
    var phaseContent: ((CachedImagePhase) -> Content)? = nil
    @State private var uiImage: UIImage?

    init(url: URL?, @ViewBuilder content: @escaping (Image) -> Content,
         @ViewBuilder placeholder: @escaping () -> Placeholder) {
        self.url = url
        self.content = content
        self.placeholder = placeholder
    }
    var body: some View {
        Group {
            if let uiImage {
                content(Image(uiImage: uiImage))
            } else if let phaseContent {
                phaseContent(CachedImagePhase(image: nil))
            } else {
                placeholder()
            }
        }
        .task(id: url) { await load() }
    }
    private func load() async {
        guard let url else { return }
        if let hit = ThumbnailCache.shared.image(for: url) {
            uiImage = hit
            return
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let image = UIImage(data: data) else { return }
        ThumbnailCache.shared.store(image, data: data, for: url)
        uiImage = image
    }
}

extension CachedCachedAsyncImage where Placeholder == Color {
    // Variante tipo CachedAsyncImage(url) { phase in ... }
    init(url: URL?, @ViewBuilder phaseContent: @escaping (CachedImagePhase) -> Content) {
        self.url = url
        self.content = { image in phaseContent(CachedImagePhase(image: image)) }
        self.placeholder = { Color.clear }
        self.phaseContent = phaseContent
    }
}

final class ThumbnailCache {
    static let shared = ThumbnailCache()
    private let memory = NSCache<NSString, UIImage>()
    private var dir: URL? {
        guard let base = FileManager.default.urls(
            for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let d = base.appendingPathComponent("thumbnails", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    private func fileURL(for url: URL) -> URL? {
        var hash: UInt64 = 1469598103934665603
        for byte in url.absoluteString.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1099511628211
        }
        return dir?.appendingPathComponent(String(hash, radix: 16) + ".img")
    }
    func image(for url: URL) -> UIImage? {
        if let hit = memory.object(forKey: url.absoluteString as NSString) {
            return hit
        }
        guard let file = fileURL(for: url),
              let data = try? Data(contentsOf: file),
              let image = UIImage(data: data) else { return nil }
        memory.setObject(image, forKey: url.absoluteString as NSString)
        return image
    }
    func store(_ image: UIImage, data: Data, for url: URL) {
        memory.setObject(image, forKey: url.absoluteString as NSString)
        if let file = fileURL(for: url) {
            try? data.write(to: file, options: .atomic)
        }
    }
}

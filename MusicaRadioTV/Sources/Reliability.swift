import SwiftUI
import UIKit
import ImageIO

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


// MARK: - Estadísticas de uso (solo en casa, en el panel del Mint)

struct UsageCount: Identifiable {
    var id: String { name }
    let name: String
    let count: Int
}

struct UsageStats {
    var tabs: [UsageCount] = []
    var channels: [UsageCount] = []
    var total: Int = 0
    var tabCounts: [String: Int] {
        Dictionary(uniqueKeysWithValues: tabs.map { ($0.name, $0.count) })
    }
    var channelCounts: [String: Int] {
        Dictionary(uniqueKeysWithValues: channels.map { ($0.name, $0.count) })
    }
}

enum UsageReporter {
    private static let lock = NSLock()
    private static var lastByKey: [String: Double] = [:]

    // Fire-and-forget: si el panel no responde, el uso no se registra y
    // la app sigue igual. Mismo tab/canal como mucho una vez por minuto
    // para no inflar cuentas al navegar o al reaparecer una vista.
    static func record(tab: String, channel: String = "") {
        let cleanTab = tab.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanChannel = String(channel
            .trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        guard !cleanTab.isEmpty else { return }
        let now = Date().timeIntervalSince1970
        let key = cleanTab + "|" + cleanChannel
        lock.lock()
        let allowed = now - (lastByKey[key] ?? 0) >= 60
        if allowed { lastByKey[key] = now }
        lock.unlock()
        guard allowed, let url = URL(string: CleanupAPI.base + "/api/usage")
        else { return }
        var payload: [String: Any] = ["tab": cleanTab]
        if !cleanChannel.isEmpty { payload["channel"] = cleanChannel }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 4
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        Task { _ = try? await URLSession.shared.data(for: req) }
    }

    static func fetch() async -> UsageStats? {
        guard let u = URL(string: CleanupAPI.base + "/api/usage") else { return nil }
        var req = URLRequest(url: u); req.timeoutInterval = 6
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        func counts(_ key: String) -> [UsageCount] {
            ((o[key] as? [[String: Any]]) ?? []).compactMap { row in
                guard let name = row["name"] as? String, !name.isEmpty,
                      let count = (row["count"] as? NSNumber)?.intValue
                else { return nil }
                return UsageCount(name: name, count: count)
            }
        }
        return UsageStats(tabs: counts("tabs"), channels: counts("channels"),
                          total: (o["total"] as? NSNumber)?.intValue ?? 0)
    }
}

// MARK: - Copia automática de configuración

enum SettingsBackup {
    // Mismas claves que la copia manual: preferencias y listas, sin
    // contraseñas (davPass) ni token de Plex.
    static let dataKeys = ["stations", "ytWatchLater", "historyItems",
                           "continueItems", "knownVideoIDs", "podcastSubs",
                           "iptvFavorites", "iptvFavoriteOrder", "podcastKnown", "ytWatched", "podcastListened"]
    static let scalarKeys = ["blackDelay", "repeatMode", "shuffleOn",
                             "ytQuality", "videoRate", "ytdlBase", "davBase",
                             "lastStationURL", "focusMode", "themeMode", "fontScale",
                             "iptvListURL", "lastTVChannel", "podcastRate", "homeOrderByUsage",
                             "scrubSensitivity", "groupTabs", "pinnedTabs", "hiddenTabs"]
    static let stringArrayKeys = ["knownVideoIDs", "iptvFavorites", "iptvFavoriteOrder",
                                  "podcastKnown"]

    static let progressKey = "progress"
    static let localUpdatedKey = "settingsBackupLocalUpdatedAt"
    static let lastUploadedKey = "settingsBackupLastUploadedAt"
    static let lastRestoredKey = "settingsBackupLastRestoredAt"
    static let hashKey = "settingsBackupHash"
    // App recién instalada que aún no ha podido mirar si hay copia: mientras
    // esté puesta no se sube nada solo, para no pisar una copia buena.
    static let pendingRestoreKey = "settingsBackupPendingRestore"
    static var pendingRestore: Bool { UserDefaults.standard.bool(forKey: pendingRestoreKey) }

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
        // El historial antiguo guardó direcciones de Plex con su token.
        if let history = payload["historyItems"] as? [[String: Any]] {
            payload["historyItems"] = history.map { item -> [String: Any] in
                var clean = item
                if let url = item["url"] as? String {
                    clean["url"] = PureLogic.withoutPlexToken(url)
                }
                return clean
            }
        }
        // Por dónde iba cada vídeo y podcast, y lo ya visto o escuchado.
        let progress = PureLogic.progressPayload(UserDefaults.standard.dictionaryRepresentation())
        if !progress.isEmpty { payload[progressKey] = progress }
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
        let progress = PureLogic.progressToRestore(
            o[progressKey], local: UserDefaults.standard.dictionaryRepresentation())
        for key in progress.marks { UserDefaults.standard.set(true, forKey: key) }
        for (key, seconds) in progress.positions {
            UserDefaults.standard.set(seconds, forKey: key)
        }
        UserDefaults.standard.removeObject(forKey: pendingRestoreKey)
    }

    // «No hay copia» (404) y «el panel no responde» no son lo mismo: con lo
    // segundo no se sabe si hay una copia buena.
    enum RemoteCopy { case found([String: Any]), missing, unreachable }

    static func checkRemote() async -> RemoteCopy {
        guard let u = URL(string: CleanupAPI.base + "/api/app-backup") else { return .unreachable }
        var req = URLRequest(url: u); req.timeoutInterval = 4
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let code = (resp as? HTTPURLResponse)?.statusCode else { return .unreachable }
        if code == 404 { return .missing }
        guard code == 200,
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return .unreachable }
        return .found(o)
    }

    static func fetchRemote() async -> [String: Any]? {
        if case .found(let o) = await checkRemote() { return o }
        return nil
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
        defaults.removeObject(forKey: pendingRestoreKey)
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
        let copy = await checkRemote()
        var remote: [String: Any]?
        var reachable = true
        switch copy {
        case .found(let o): remote = o
        case .missing: break
        case .unreachable: reachable = false
        }
        let remoteSavedAt = remote?["saved_at"] as? Double
        let localUpdated = defaults.object(forKey: localUpdatedKey) as? Double
        switch PureLogic.backupAction(hasLocalSettings: hasLocalSettings,
                                      localUpdatedAt: localUpdated,
                                      remoteSavedAt: remoteSavedAt,
                                      remoteReachable: reachable,
                                      pendingRestore: pendingRestore) {
        case .wait:
            defaults.set(true, forKey: pendingRestoreKey)
            return .none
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
            guard reachable else { return .none }
            defaults.removeObject(forKey: pendingRestoreKey)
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
        guard !pendingRestore else { return }
        let defaults = UserDefaults.standard
        let current = payloadHash(payload())
        guard defaults.string(forKey: hashKey) != current else { return }
        let now = Date().timeIntervalSince1970
        defaults.set(now, forKey: localUpdatedKey)
        switch await checkRemote() {
        case .unreachable:
            return  // no se sabe qué copia hay: se intentará en el siguiente aviso
        case .found(let remote):
            if let remoteSavedAt = remote["saved_at"] as? Double, remoteSavedAt > now + 1 {
                return  // la copia del servicio es más nueva: no pisarla
            }
        case .missing:
            break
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
    static func remove(key: String) {
        guard let dir else { return }
        try? FileManager.default.removeItem(at: dir.appendingPathComponent(key + ".json"))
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
struct CachedAsyncImage<Content: View, Placeholder: View>: View {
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
    // Memoria al instante; disco y descarga fuera del hilo principal, con
    // la imagen reducida (las carátulas de Plex pueden ser de 3000 px y
    // decodificarlas en el hilo principal daba tirones al mover el foco).
    private func load() async {
        guard let url else { uiImage = nil; return }
        if let hit = ThumbnailCache.shared.memoryImage(for: url) {
            uiImage = hit
            return
        }
        uiImage = nil   // sin la miniatura anterior mientras carga la nueva
        if let disk = await Task.detached(priority: .userInitiated, operation: {
            ThumbnailCache.shared.diskImage(for: url)
        }).value {
            if !Task.isCancelled { uiImage = disk }
            return
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return }
        let image = await Task.detached(priority: .userInitiated, operation: {
            ThumbnailCache.shared.storeDownloaded(data, for: url)
        }).value
        if !Task.isCancelled, let image { uiImage = image }
    }
}

extension CachedAsyncImage where Placeholder == Color {
    // Variante tipo CachedAsyncImage(url) { phase in ... }
    init(url: URL?, @ViewBuilder phaseContent: @escaping (CachedImagePhase) -> Content) {
        self.url = url
        self.content = { image in phaseContent(CachedImagePhase(image: image)) }
        self.placeholder = { Color.clear }
        self.phaseContent = phaseContent
    }
}

final class ThumbnailCache: @unchecked Sendable {
    static let shared = ThumbnailCache()
    static let maxPixel: CGFloat = 800
    private let memory: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 400
        c.totalCostLimit = 150 * 1024 * 1024
        return c
    }()
    private let dir: URL? = {
        guard let base = FileManager.default.urls(
            for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let d = base.appendingPathComponent("thumbnails", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()
    private func fileURL(for url: URL) -> URL? {
        var hash: UInt64 = 1469598103934665603
        for byte in url.absoluteString.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1099511628211
        }
        return dir?.appendingPathComponent(String(hash, radix: 16) + ".img")
    }
    private func remember(_ image: UIImage, for url: URL) {
        let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
        memory.setObject(image, forKey: url.absoluteString as NSString, cost: cost)
    }
    // Decodifica y reduce con ImageIO (rápido y con poca memoria).
    static func decode(_ data: Data) -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary)
        else { return UIImage(data: data) }
        return UIImage(cgImage: cg)
    }
    func memoryImage(for url: URL) -> UIImage? {
        memory.object(forKey: url.absoluteString as NSString)
    }
    func diskImage(for url: URL) -> UIImage? {
        guard let file = fileURL(for: url),
              let data = try? Data(contentsOf: file),
              let image = ThumbnailCache.decode(data) else { return nil }
        remember(image, for: url)
        return image
    }
    // Memoria o disco (lo usa el reproductor para la carátula del sistema).
    func image(for url: URL) -> UIImage? {
        memoryImage(for: url) ?? diskImage(for: url)
    }
    func storeDownloaded(_ data: Data, for url: URL) -> UIImage? {
        guard let image = ThumbnailCache.decode(data) else { return nil }
        remember(image, for: url)
        if let file = fileURL(for: url) {
            try? data.write(to: file, options: .atomic)
        }
        return image
    }
    func store(_ image: UIImage, data: Data, for url: URL) {
        remember(image, for: url)
        if let file = fileURL(for: url) {
            try? data.write(to: file, options: .atomic)
        }
    }
}

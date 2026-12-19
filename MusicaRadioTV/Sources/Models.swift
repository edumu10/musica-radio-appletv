import SwiftUI
import AVFoundation
import AVKit
import UIKit

struct Station: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var url: String
    var favorite: Bool = false
}

struct PlexItem: Identifiable, Hashable, Codable {
    let id: String
    let title: String
    let subtitle: String
    let thumb: String?
    let type: String
    let partKey: String?
    let durationMs: Int
    var artist: String = ""
    var album: String = ""
}

struct QueueItem: Identifiable, Hashable {
    var id = UUID()
    let title: String
    let subtitle: String
    let url: URL
    var ratingKey: String? = nil
    var durationMs: Int = 0
    var isRadio: Bool = false
    var podcastKey: String? = nil
    var startAt: Double = 0
    var artworkURL: URL? = nil   // carátula para el reproductor (no para fondos de listas)
    var artist: String = ""
    var album: String = ""
}

struct HistoryItem: Codable, Identifiable, Hashable {
    var id: String          // url emisora o ratingKey
    var kind: String        // radio / track
    var title: String
    var subtitle: String
    var url: String
    var date: Double
}

enum History {
    static func load() -> [HistoryItem] {
        guard let d = UserDefaults.standard.data(forKey: "historyItems"),
              let items = try? JSONDecoder().decode([HistoryItem].self, from: d)
        else { return [] }
        return items.sorted { $0.date > $1.date }
    }
    static func record(_ item: HistoryItem) {
        var items = load().filter { $0.id != item.id }
        items.insert(item, at: 0)
        items = Array(items.prefix(30))
        UserDefaults.standard.set(try? JSONEncoder().encode(items), forKey: "historyItems")
    }
}

enum RepeatMode: String, CaseIterable {
    case off, all, one
    var label: String {
        switch self {
        case .off: return "🔁 No"
        case .all: return "🔁 Todo"
        case .one: return "🔂 Una"
        }
    }
}

// MARK: - Datos compartidos con la extensión Top Shelf

struct ContinueItem: Codable, Identifiable, Hashable {
    var id: String        // href del vídeo
    var name: String
    var position: Double
    var duration: Double
    var updated: Double
}

enum SharedStore {
    static let suite = "group.es.edumu.musicaradiotv"
    static func continueItems() -> [ContinueItem] {
        guard let d = UserDefaults.standard.data(forKey: "continueItems"),
              let items = try? JSONDecoder().decode([ContinueItem].self, from: d)
        else { return [] }
        return items.sorted { $0.updated > $1.updated }
    }
    static func recordContinue(_ item: ContinueItem) {
        var items = continueItems().filter { $0.id != item.id }
        if item.position > 5 && (item.duration <= 0 || item.position < item.duration - 30) {
            items.insert(item, at: 0)
        }
        items = Array(items.prefix(20))
        UserDefaults.standard.set(try? JSONEncoder().encode(items), forKey: "continueItems")
        writeTopShelf()
    }
    static func removeContinue(id: String) {
        let items = continueItems().filter { $0.id != id }
        UserDefaults.standard.set(try? JSONEncoder().encode(items), forKey: "continueItems")
        writeTopShelf()
    }
    // JSON en el contenedor compartido para la extensión Top Shelf.
    static func writeTopShelf() {
        let defaults = UserDefaults(suiteName: suite)
        let stations = RadioView.load().filter { $0.favorite }
            .map { ["name": $0.name, "url": $0.url] }
        let videos = continueItems().prefix(10)
            .map { ["name": $0.name, "id": $0.id] }
        let payload: [String: Any] = ["favorites": stations, "continue": Array(videos)]
        if let data = try? JSONSerialization.data(withJSONObject: payload) {
            defaults?.set(data, forKey: "topShelf")
        }
    }
}

// MARK: - Vídeos YouTube del disco del router (WebDAV)

struct DavEntry: Identifiable, Hashable, Codable {
    let id: String        // href o ruta relativa en el disco
    let name: String
    let isDir: Bool
    var modified: String = ""
    var relPath: String = ""   // ruta en Videos/Youtube si viene del descargador
    var channel: String = ""
    var thumb: String = ""     // miniatura si el servicio la da en /api/videos
    var serviceWatched: Bool = false
    var servicePosition: Double = 0
    var serviceDuration: Double = 0
    var url: URL { URL(string: id) ?? URL(string: "http://invalid")! }
    var isWatched: Bool {
        serviceWatched || UserDefaults.standard.bool(forKey: "watched:" + id)
    }
    // 0…1 si se sabe por dónde va (local o del servicio); nil si no.
    var progressFraction: Double? {
        let pos = max(UserDefaults.standard.double(forKey: "pos:" + id), servicePosition)
        guard pos > 5, serviceDuration > 0 else { return nil }
        return min(pos / serviceDuration, 1)
    }
    var thumbnailURL: URL? {
        if !thumb.isEmpty {
            if thumb.hasPrefix("http") { return URL(string: thumb) }
            return URL(string: CleanupAPI.base + (thumb.hasPrefix("/") ? thumb : "/" + thumb))
        }
        // Sin campo en /api/videos: se pide la miniatura junto al vídeo.
        // Si el servicio aún no tiene ese endpoint, la tarjeta pone un icono.
        guard !relPath.isEmpty,
              var comps = URLComponents(string: CleanupAPI.base + "/api/videos/thumbnail")
        else { return nil }
        comps.queryItems = [URLQueryItem(name: "path", value: relPath)]
        return comps.url
    }
    var playbackURL: URL {
        if !relPath.isEmpty {
            var comps = URLComponents(string: CleanupAPI.base + "/api/videos/stream")!
            comps.queryItems = [URLQueryItem(name: "path", value: relPath)]
            return comps.url!
        }
        return WebDAV.absolute(self)
    }
}

// Cue y TVChannel viven en PureLogic.swift (lógica pura testeable).

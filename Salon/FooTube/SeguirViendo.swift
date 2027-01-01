import FooTubeCore
import Foundation

/// Un vídeo de FooTube a medias, para la fila «Seguir viendo» del lanzador.
public struct FooTubePending: Sendable {
    public let id: String
    public let title: String
    public let image: URL?
    /// Lo visto, de 0 a 1.
    public let fraction: Double
    public let updated: Date
}

/// Lee lo guardado sin abrir FooTube. Es la misma lista que su «Seguir viendo».
@MainActor
public enum FooTubeContinue {
    public static func items() -> [FooTubePending] {
        let entries = Dictionary(WatchHistory().entries().map { ($0.videoID, $0) }) { first, _ in first }
        return videos(entries).compactMap { video in
            guard let entry = entries[video.id] else { return nil }
            // Las direcciones pueden venir de otros aparatos: solo las de YouTube, como en FooTube.
            return FooTubePending(id: video.id.rawValue, title: video.title,
                                  image: video.thumbnail.flatMap { ArtworkURL.isAllowed($0) ? $0 : nil },
                                  fraction: entry.progress, updated: entry.updatedAt)
        }
    }

    /// Lo quita de la fila, aquí y en FooTube, hasta que se vuelva a poner. No borra por dónde iba.
    public static func remove(_ id: String) {
        guard let entry = WatchHistory().entries().first(where: { $0.videoID.rawValue == id }) else { return }
        ContinueWatching().remove(entry)
    }

    static func video(_ id: String) -> VideoSummary? {
        WatchHistory().entries().first { $0.videoID.rawValue == id }?.video
    }

    private static func videos(_ entries: [VideoID: WatchEntry]) -> [VideoSummary] {
        let recent = entries.values.sorted { $0.updatedAt > $1.updatedAt }.compactMap(\.video)
        return ContinueWatching.videos(recent, removed: ContinueWatching().removed()) { entries[$0] }
    }
}

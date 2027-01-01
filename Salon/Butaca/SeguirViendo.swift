import Foundation

/// Una película o un episodio de Butaca a medias, para la fila «Seguir viendo» del lanzador.
public struct ButacaPending: Sendable {
    public let id: String
    public let title: String
    public let image: URL?
    /// Lo visto, de 0 a 1.
    public let fraction: Double
    public let updated: Date
}

/// Lee lo guardado sin abrir Butaca. Es la misma lista que su «Seguir viendo».
@MainActor
public enum ButacaContinue {
    public static func items() -> [ButacaPending] {
        LibraryStore().continueWatching.map {
            ButacaPending(id: $0.key, title: $0.title,
                          image: ($0.meta.background ?? $0.meta.poster).flatMap { URL(string: $0) },
                          fraction: $0.fraction, updated: $0.updated)
        }
    }

    /// Lo mismo que «Quitar de Seguir viendo» en Butaca: olvida por dónde iba.
    public static func remove(_ id: String) {
        let library = LibraryStore()
        if let item = library.progress[id] { library.forget(item) }
    }
}

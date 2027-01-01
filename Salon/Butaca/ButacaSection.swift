import AVFoundation
import SwiftUI

/// Butaca dentro de Salón. Hace lo mismo que `ButacaApp`, menos actualizarse
/// sola: instalaría la app suelta, y aquí las versiones llegan con Salón.
/// Al salir se libera todo; sus datos ya están guardados.
public struct ButacaSection: View {
    @StateObject private var session = ButacaSession()
    @Environment(\.scenePhase) private var phase
    private let onVideo: (Bool) -> Void

    /// `onVideo` avisa de que empieza (true) o termina (false) un vídeo.
    public init(onVideo: @escaping (Bool) -> Void) {
        self.onVideo = onVideo
    }

    public var body: some View {
        RootView()
            .environmentObject(session.addons)
            .environmentObject(session.library)
            .environmentObject(session.server)
            .environmentObject(session.updater)
            .environmentObject(session.newEpisodes)
            .modifier(ApprovalPrompt(server: session.server))
            .onReceive(session.updater.$playing.dropFirst().removeDuplicates()) { playing in
                if playing {
                    try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
                }
                onVideo(playing)
            }
            .onChange(of: phase, initial: true) { _, phase in
                // tvOS corta la conexión al suspender la app, así que se abre de nuevo al volver.
                if phase == .active { session.server.start() } else if phase == .background { session.server.stop() }
            }
            .onDisappear { session.server.stop() }
            .preferredColorScheme(.dark)
            .task {
                await session.addons.bootstrap()
                await session.addons.addSubtitlesOnce()
                await session.addons.refresh()
            }
    }
}

/// Los almacenes de Butaca, creados una sola vez por visita.
@MainActor
private final class ButacaSession: ObservableObject {
    let addons: AddonStore
    let library: LibraryStore
    let server: AddonServer
    let updater: Updater
    let newEpisodes = NewEpisodesStore()

    init() {
        let addons = AddonStore()
        let library = LibraryStore()
        let updater = Updater(version: ButacaVersion.text)
        let server = AddonServer(store: addons, library: library)
        // El permiso no se puede mostrar encima de un vídeo.
        server.isBusy = { updater.playing }
        self.addons = addons
        self.library = library
        self.updater = updater
        self.server = server
        // Las carátulas caben mejor en una caché amplia.
        if URLCache.shared.diskCapacity < 256 << 20 {
            URLCache.shared = URLCache(memoryCapacity: 64 << 20, diskCapacity: 256 << 20)
        }
    }
}

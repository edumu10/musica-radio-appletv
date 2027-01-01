import AVFoundation
import FooTubeCore
import SwiftUI

/// FooTube dentro de Salón. Hace lo mismo que `FooTubeApp`, que solo puede
/// existir como app. Sus datos se guardan solos; al salir se libera el resto.
public struct FooTubeSection: View {
    @StateObject private var session = FooTubeSession()
    @Environment(\.scenePhase) private var phase
    private let resume: String?
    private let onVideo: (Bool) -> Void
    private let onFinished: () -> Void
    @State private var started = false
    /// Se ha cerrado el vídeo elegido en el lanzador y se vuelve a él.
    @State private var leaving = false

    /// `resume` es el vídeo elegido en «Seguir viendo»: se abre por donde iba y, al
    /// cerrarlo, `onFinished` pide volver al lanzador.
    /// `onVideo` avisa de que empieza (true) o termina (false) un vídeo.
    public init(resume: String? = nil, onVideo: @escaping (Bool) -> Void, onFinished: @escaping () -> Void = {}) {
        self.resume = resume
        self.onVideo = onVideo
        self.onFinished = onFinished
    }

    public var body: some View {
        RootView(catalog: FooTubeSession.catalog, playback: session.playback,
                 subscriptions: session.subscriptions, feed: session.feed)
            .environment(session.history)
            .environment(session.watchLater)
            .environment(session.queue)
            .environment(session.settings)
            .environment(session.sync)
            .onChange(of: session.playback.session != nil) { _, playing in
                if playing {
                    try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
                }
                onVideo(playing)
                if !playing { leaveIfDone() }
            }
            // Tapa la portada de FooTube mientras se cierra el vídeo.
            .overlay { if leaving { Color.black.ignoresSafeArea() } }
            .task {
                guard !started else { return }
                started = true
                if let video = resume.flatMap({ FooTubeContinue.video($0) }) { session.playback.play(video) }
            }
            .onChange(of: phase, initial: true) { _, phase in
                session.sync.scenePhaseChanged(to: phase)
                if phase == .background { session.playback.setSleepTimer(nil) }
            }
            .onDisappear {
                // Con un vídeo delante no se ha salido de la sección.
                guard session.playback.session == nil else { return }
                session.playback.setSleepTimer(nil)
                session.sync.scenePhaseChanged(to: .background)
            }
    }

    /// Si el vídeo falla no se sale: FooTube enseña el motivo y deja reintentar.
    private func leaveIfDone() {
        guard resume != nil, session.playback.failure == nil, session.playback.status == .idle else { return }
        leaving = true
        Task {
            // tvOS no cierra dos pantallas a la vez: primero, la del vídeo.
            try? await Task.sleep(for: .seconds(0.8))
            onFinished()
        }
    }
}

/// Los modelos de FooTube, creados una sola vez por visita.
@MainActor
private final class FooTubeSession: ObservableObject {
    static let catalog = InnerTubeCatalog()

    let history = WatchHistoryModel(store: WatchHistory())
    let settings = SettingsModel(store: SkipSettingsStore())
    let subscriptions = SubscriptionsModel(store: SubscriptionStore())
    let feed = FeedModel(service: FeedService(catalog: FooTubeSession.catalog), cache: FeedCache())
    let watchLater = WatchLaterModel(store: WatchLaterStore())
    let queue = QueueModel()
    let sync: SyncModel
    let playback: PlaybackController

    private static var resolver: any StreamResolver {
        #if targetEnvironment(simulator)
            if let url = UserDefaults.standard.string(forKey: "salon-video-prueba").flatMap(URL.init(string:)) {
                return TestResolver(url: url)
            }
        #endif
        return YouTubeKitResolver()
    }

    init() {
        let subscriptions = self.subscriptions
        feed.onAvatars = { subscriptions.fillAvatars($0) }
        let sync = SyncModel(subscriptions: subscriptions, watchLater: watchLater, history: history, settings: settings)
        playback = PlaybackController(
            resolver: Self.resolver,
            catalog: Self.catalog,
            sponsorBlock: SponsorBlockClient(),
            history: history,
            settings: settings,
            queue: queue)
        playback.onPlayerClosed = { sync.playerClosed() }
        self.sync = sync
    }
}

#if targetEnvironment(simulator)
    /// Solo para las pruebas: YouTube no entrega vídeos a las máquinas de GitHub.
    private struct TestResolver: StreamResolver {
        let url: URL
        func resolve(_ videoID: VideoID) async throws(ResolveError) -> ResolvedStream {
            ResolvedStream(videoID: videoID, url: url, kind: .muxed(itag: 18, height: 360))
        }
    }
#endif

import SwiftUI
import AVFoundation
import AVKit
import MediaPlayer
import UIKit

// Reproductor de audio único de la app (música Plex, radio, podcasts).
// v0.6: un solo AVPlayer reutilizado, «Reproduciendo ahora» del sistema
// (Centro de control y botones del mando aunque estés en otra pantalla),
// reconexión automática de la radio, salto de pistas que fallan y
// «Anterior» que reinicia la pista si ya lleva unos segundos.
@MainActor
final class Player: NSObject, ObservableObject, AVPlayerItemMetadataOutputPushDelegate {
    @Published var title = ""
    @Published var subtitle = ""
    @Published var nowPlaying = ""        // metadatos ICY de la radio
    @Published var isPlaying = false
    @Published var buffering = false      // cargando / esperando red
    @Published var errorMessage = ""      // aviso breve para la barra
    @Published var black = false          // se mantiene por compatibilidad: nunca se activa
    @Published var currentRatingKey: String?
    @Published var sleepRemaining: Int?   // segundos del temporizador
    @Published var queueItems: [QueueItem] = []
    @Published var currentIndex = 0
    @Published var currentArtworkURL: URL?
    @Published var currentArtist = ""
    @Published var currentAlbum = ""
    @Published var pausedByVideo = false
    private var wasPlayingBeforeVideo = false
    private var resumeTask: Task<Void, Never>?
    @Published var repeatMode: RepeatMode =
        RepeatMode(rawValue: UserDefaults.standard.string(forKey: "repeatMode") ?? "off") ?? .off
    @Published var shuffleOn = UserDefaults.standard.bool(forKey: "shuffleOn")
    @Published var rate: Float = {
        let v = UserDefaults.standard.float(forKey: "podcastRate")
        return v == 0 ? 1 : v
    }()
    private var originalOrder: [UUID] = []
    private var sleepTask: Task<Void, Never>?
    private let av = AVPlayer()
    private var queue: [QueueItem] = []
    private var index = 0
    private var timelineTask: Task<Void, Never>?
    private var itemObservers: [NSObjectProtocol] = []
    private var statusObservation: NSKeyValueObservation?
    private var controlObservation: NSKeyValueObservation?
    private var radioRetry = 0
    private var radioRetryTask: Task<Void, Never>?
    private var errorTask: Task<Void, Never>?
    private var consecutiveFailures = 0
    private var convertedID: UUID?          // pista que suena convertida por Plex
    private var lastStart: Double = 0
    private var attempts = 0                // reintentos de la pista actual
    private var trackRetryTask: Task<Void, Never>?
    private var artworkTask: Task<Void, Never>?
    private var nowPlayingArtwork: MPMediaItemArtwork?
    // Precarga del siguiente de la cola: su AVPlayerItem se prepara
    // mientras suena el actual para que el cambio sea casi instantáneo.
    private var preloaded: (url: URL, item: AVPlayerItem)?
    // Última cola de música o podcasts, para «Seguir con…» al reabrir la
    // app. La radio no la pisa; pararla o terminarla la borra.
    @Published private(set) var savedQueue: SavedQueue?
    private var queueSaveTask: Task<Void, Never>?
    private var queueFinished = false
    private static let savedQueueKey = "audioQueue"
    private static let savedPositionKey = "audioQueuePosition"
    var plex: Plex?

    override init() {
        super.init()
        av.automaticallyWaitsToMinimizeStalling = true
        controlObservation = av.observe(\.timeControlStatus, options: [.new]) { [weak self] p, _ in
            let waiting = p.timeControlStatus == .waitingToPlayAtSpecifiedRate
            Task { @MainActor in
                guard let self else { return }
                self.buffering = waiting
                self.updateNowPlayingTime()
            }
        }
        setupRemoteCommands()
        savedQueue = AppCache.load(SavedQueue.self, key: Self.savedQueueKey)?.value
    }

    // MARK: - Cola guardada

    // Se puede ofrecer: hay cola guardada y no hay otra puesta (salvo radio).
    var canResumeQueue: Bool { savedStart != nil && (queueItems.isEmpty || isRadio) }
    var savedStart: (item: SavedQueue.Item, index: Int, seconds: Double)? {
        guard let savedQueue, !savedQueue.items.isEmpty else { return nil }
        let position = UserDefaults.standard.dictionary(forKey: Self.savedPositionKey)
        let start = PureLogic.queueStart(
            keys: savedQueue.items.map { $0.key }, index: savedQueue.index,
            positionKey: position?["key"] as? String,
            seconds: (position?["seconds"] as? NSNumber)?.doubleValue ?? 0)
        return (savedQueue.items[start.index], start.index, start.seconds)
    }
    // Devuelve un mensaje si no se puede seguir (Plex apagado, sin enlazar).
    func resumeSavedQueue() async -> String? {
        guard let saved = savedQueue, let start = savedStart else { return nil }
        if saved.items.contains(where: { $0.fromPlex }) {
            guard let plex, plex.connected else { return "Enlaza Plex en la pestaña Música para seguir." }
            let health = await plex.healthCheck()
            guard health.ok else { return PlexFailure.unreachable.message }
        }
        let items = saved.items.compactMap { queueItem(from: $0) }
        guard items.count == saved.items.count else { return "No se pudo recuperar la cola." }
        // Sin playQueue: volvería a barajar lo que quedaba por sonar.
        queue = items
        index = start.index
        originalOrder = items.map { $0.id }
        consecutiveFailures = 0
        playCurrent(resumeAt: start.seconds)
        return nil
    }
    private func queueItem(from saved: SavedQueue.Item) -> QueueItem? {
        func address(_ text: String) -> URL? {
            guard saved.fromPlex, text.hasPrefix("/") else { return URL(string: text) }
            guard let plex else { return nil }
            return URL(string: PureLogic.plexAbsolute(text, server: plex.serverURL, token: plex.token))
        }
        guard let url = address(saved.url) else { return nil }
        return QueueItem(title: saved.title, subtitle: saved.subtitle, url: url,
                         ratingKey: saved.ratingKey, durationMs: saved.durationMs,
                         podcastKey: saved.podcastKey,
                         artworkURL: saved.artwork.flatMap { address($0) },
                         artist: saved.artist, album: saved.album)
    }
    // Agrupa cambios seguidos: un solo guardado al segundo de parar.
    private func scheduleQueueSave() {
        queueSaveTask?.cancel()
        queueSaveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            self?.saveQueue()
        }
    }
    private func saveQueue() {
        guard !queue.isEmpty, !isRadio, !queueFinished, let plex else { return }
        let window = PureLogic.queueWindow(count: queue.count, index: index)
        let server = plex.serverURL
        let items = queue[window].map { item -> SavedQueue.Item in
            let url = item.url.absoluteString
            let relative = PureLogic.plexRelative(url, server: server)
            let artwork = item.artworkURL?.absoluteString
            return SavedQueue.Item(
                title: item.title, subtitle: item.subtitle, url: relative ?? url,
                fromPlex: relative != nil, ratingKey: item.ratingKey,
                durationMs: item.durationMs, podcastKey: item.podcastKey,
                artwork: artwork.map { PureLogic.plexRelative($0, server: server) ?? $0 },
                artist: item.artist, album: item.album)
        }
        let saved = SavedQueue(items: items, index: index - window.lowerBound)
        guard saved != savedQueue else { return }
        savedQueue = saved
        AppCache.save(saved, key: Self.savedQueueKey)
    }
    private func saveQueuePosition(_ seconds: Double) {
        // Con pistas fallando (Plex caído) se conserva la última que sonó.
        guard let item = queue[safe: index], !item.isRadio, !queueFinished,
              consecutiveFailures == 0 else { return }
        let key = item.ratingKey ?? item.podcastKey ?? item.url.absoluteString
        let position: [String: Any] = ["key": key, "seconds": seconds]
        UserDefaults.standard.set(position, forKey: Self.savedPositionKey)
    }
    // Al salir de la app: sin esperar al guardado agrupado.
    func saveQueueNow() {
        queueSaveTask?.cancel()
        saveQueue()
        saveQueuePosition(elapsedSeconds())
    }
    private func clearSavedQueue() {
        queueSaveTask?.cancel()
        savedQueue = nil
        AppCache.remove(key: Self.savedQueueKey)
        UserDefaults.standard.removeObject(forKey: Self.savedPositionKey)
    }

    // Tras restaurar la copia automática de ajustes al arrancar.
    func reloadPreferences() {
        repeatMode = RepeatMode(
            rawValue: UserDefaults.standard.string(forKey: "repeatMode") ?? "off") ?? .off
        shuffleOn = UserDefaults.standard.bool(forKey: "shuffleOn")
        let v = UserDefaults.standard.float(forKey: "podcastRate")
        rate = v == 0 ? 1 : v
    }
    func playQueue(_ items: [QueueItem], start: Int = 0) {
        guard !items.isEmpty else { return }
        queue = items; index = min(max(0, start), items.count - 1)
        originalOrder = items.map { $0.id }
        consecutiveFailures = 0
        if shuffleOn { shuffleUpcoming() }
        syncQueue(); playCurrent()
    }
    // Añadir al final o justo después de la actual (como Spotify/Plexamp).
    func enqueue(_ items: [QueueItem], next playNext: Bool) {
        guard !items.isEmpty else { return }
        if queue.isEmpty || isRadio { playQueue(items); return }
        if playNext {
            queue.insert(contentsOf: items, at: min(index + 1, queue.count))
        } else {
            queue.append(contentsOf: items)
        }
        originalOrder += items.map { $0.id }
        preloaded = nil
        syncQueue()
        preloadNext()
        flashError(playNext ? "Sonará a continuación" : "Añadido a la cola")
    }
    private func syncQueue() {
        queueItems = queue; currentIndex = index
        updateRemoteCommands()
        scheduleQueueSave()
    }
    private func shuffleUpcoming() {
        guard queue.indices.contains(index), index + 1 < queue.count else { return }
        let head = Array(queue[...index])
        queue = head + Array(queue[(index + 1)...]).shuffled()
        preloaded = nil
    }
    func jump(to i: Int) {
        guard queue.indices.contains(i) else { return }
        index = i; syncQueue(); playCurrent(resumeAt: 0)
    }
    func removeFromQueue(at i: Int) {
        guard queue.indices.contains(i) else { return }
        let wasCurrent = i == index
        queue.remove(at: i)
        if i < index { index -= 1 }
        if queue.isEmpty { stop(); return }
        if index >= queue.count { index = queue.count - 1 }
        preloaded = nil
        syncQueue()
        if wasCurrent { playCurrent(resumeAt: 0) } else { preloadNext() }
    }
    func cycleRepeat() {
        repeatMode = repeatMode == .off ? .all : (repeatMode == .all ? .one : .off)
        UserDefaults.standard.set(repeatMode.rawValue, forKey: "repeatMode")
        updateRemoteCommands()
        preloadNext()
    }
    func toggleShuffle() {
        shuffleOn.toggle()
        UserDefaults.standard.set(shuffleOn, forKey: "shuffleOn")
        guard queue.indices.contains(index) else { return }
        if shuffleOn {
            shuffleUpcoming()
        } else if index + 1 < queue.count {
            let head = Array(queue[...index])
            let rest = Array(queue[(index + 1)...]).sorted {
                (originalOrder.firstIndex(of: $0.id) ?? 0) < (originalOrder.firstIndex(of: $1.id) ?? 0)
            }
            queue = head + rest
            preloaded = nil
        }
        syncQueue()
        preloadNext()
    }
    func playRadio(_ s: Station) {
        guard let u = URL(string: s.url.trimmingCharacters(in: .whitespaces)) else {
            flashError("La dirección de la emisora no es válida")
            return
        }
        UsageReporter.record(tab: "Radio", channel: s.name)
        UserDefaults.standard.set(s.url, forKey: "lastStationURL")
        queue = [QueueItem(title: s.name, subtitle: "Radio", url: u, isRadio: true)]
        index = 0; originalOrder = queue.map { $0.id }; syncQueue()
        radioRetry = 0
        History.record(HistoryItem(id: s.url, kind: "radio", title: s.name,
                                   subtitle: "Radio", url: s.url,
                                   date: Date().timeIntervalSince1970))
        playCurrent()
    }
    private func playCurrent(resumeAt: Double? = nil, converted: Bool = false,
                             retrying: Bool = false) {
        guard queue.indices.contains(index) else { return }
        // Coordinador único: una sola fuente de sonido en toda la app.
        resumeTask?.cancel()
        radioRetryTask?.cancel()
        trackRetryTask?.cancel()
        if !retrying { attempts = 0 }
        pausedByVideo = false
        wasPlayingBeforeVideo = false
        NotificationCenter.default.post(name: .stopAllVideos, object: nil)
        reportTimeline(state: "stopped")
        queueFinished = false
        let item = queue[index]
        title = item.title; subtitle = item.subtitle; nowPlaying = ""
        if currentArtworkURL != item.artworkURL { nowPlayingArtwork = nil }
        currentArtworkURL = item.artworkURL
        currentArtist = item.artist; currentAlbum = item.album
        syncQueue()
        if let key = item.ratingKey {
            History.record(HistoryItem(id: key, kind: "track", title: item.title,
                                       subtitle: item.subtitle,
                                       url: PureLogic.withoutPlexToken(item.url.absoluteString),
                                       date: Date().timeIntervalSince1970))
        }
        if let key = item.podcastKey {
            PodcastListened.record(PodcastListened.Item(
                id: key, title: item.title, podcast: item.subtitle,
                audio: item.url.absoluteString,
                artwork: item.artworkURL?.absoluteString ?? "",
                date: Date().timeIntervalSince1970))
        }
        currentRatingKey = item.ratingKey
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        try? AVAudioSession.sharedInstance().setActive(true)
        let avItem: AVPlayerItem
        convertedID = nil
        if let key = item.ratingKey, let url = plex?.convertedURL(ratingKey: key),
           converted || PureLogic.needsConversion(fileExtension: item.url.pathExtension) {
            convertedID = item.id
            avItem = AVPlayerItem(url: url)
        } else if let preloaded, preloaded.url == item.url, preloaded.item.status != .failed {
            avItem = preloaded.item
        } else {
            avItem = AVPlayerItem(url: item.url)
        }
        preloaded = nil
        avItem.preferredForwardBufferDuration = item.isRadio ? 10 : 30
        if item.isRadio {
            let output = AVPlayerItemMetadataOutput(identifiers: nil)
            output.setDelegate(self, queue: .main)
            avItem.add(output)
        }
        observe(avItem, isRadio: item.isRadio)
        av.replaceCurrentItem(with: avItem)
        av.defaultRate = item.podcastKey != nil ? rate : 1
        let start = resumeAt ?? item.startAt
        lastStart = start
        saveQueuePosition(start)
        if start > 5 {
            av.seek(to: CMTime(seconds: start, preferredTimescale: 600))
        }
        av.play()
        isPlaying = true
        updateIdleTimer()
        startTimeline()
        preloadNext()
        updateNowPlaying()
        loadArtwork(item.artworkURL)
    }
    // Observadores por pista; se quitan al cambiar (antes se acumulaban).
    private func observe(_ avItem: AVPlayerItem, isRadio: Bool) {
        for o in itemObservers { NotificationCenter.default.removeObserver(o) }
        itemObservers = []
        // Los avisos de una pista ya cambiada no cuentan contra la nueva.
        let observed = ObjectIdentifier(avItem)
        statusObservation = avItem.observe(\.status, options: [.new]) { [weak self] it, _ in
            let failed = it.status == .failed
            let ready = it.status == .readyToPlay
            let message = it.error?.localizedDescription ?? ""
            Task { @MainActor in
                guard let self, self.isCurrent(observed) else { return }
                if ready { self.consecutiveFailures = 0; self.updateNowPlaying() }
                if failed { self.handleFailure(message) }
            }
        }
        itemObservers.append(NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: avItem, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.finished() }
        })
        itemObservers.append(NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime, object: avItem, queue: .main) { [weak self] n in
            let err = (n.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?
                .localizedDescription ?? ""
            Task { @MainActor in
                guard let self, self.isCurrent(observed) else { return }
                self.handleFailure(err)
            }
        })
        if isRadio {
            // Radio cortada (WiFi, servidor): se reconecta sola si en 6 s
            // no se ha recuperado.
            itemObservers.append(NotificationCenter.default.addObserver(
                forName: .AVPlayerItemPlaybackStalled, object: avItem, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.scheduleRadioReconnect(after: 6) }
            })
        }
    }
    private func isCurrent(_ observed: ObjectIdentifier) -> Bool {
        av.currentItem.map { ObjectIdentifier($0) } == observed
    }
    private func handleFailure(_ detail: String) {
        guard let item = queue[safe: index] else { return }
        let converted = convertedID == item.id
        let format = item.ratingKey == nil ? ""
            : " (" + item.url.pathExtension + (converted ? ", convertida" : "") + ")"
        ClientLog.report(tab: "Reproductor", category: "reproduccion",
                         message: "Fallo al reproducir: " + item.title + format + " " + detail)
        if !item.isRadio {
            let position = max(elapsedSeconds(), lastStart)
            // Si había sonado un buen rato, es otro fallo distinto.
            if position - lastStart > 30 { attempts = 0 }
            let canConvert = item.ratingKey.flatMap { plex?.convertedURL(ratingKey: $0) } != nil
            switch PureLogic.trackRecovery(attempts: attempts, canConvert: canConvert,
                                           converted: converted) {
            case .retry(let seconds):
                attempts += 1
                trackRetryTask?.cancel()
                trackRetryTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                    // En pausa no se arranca: al seguir ya se pide de nuevo.
                    guard let self, !Task.isCancelled, self.isPlaying,
                          self.queue[safe: self.index]?.id == item.id else { return }
                    self.playCurrent(resumeAt: position, retrying: true)
                }
                return
            case .convert:
                playCurrent(resumeAt: position, converted: true, retrying: true)
                return
            case .skip: break
            }
        }
        if item.isRadio {
            scheduleRadioReconnect(after: 2)
            return
        }
        consecutiveFailures += 1
        // Una pista rota no para la música: se salta (máx. 5 seguidas).
        if consecutiveFailures < 5, index + 1 < queue.count {
            flashError("No se pudo reproducir «\(item.title)». Pasando a la siguiente…")
            index += 1
            playCurrent(resumeAt: 0)
        } else {
            flashError("No se pudo reproducir «\(item.title)»")
            isPlaying = false
            updateIdleTimer()
            updateNowPlaying()
        }
    }
    private func scheduleRadioReconnect(after seconds: Double) {
        guard isRadio, isPlaying else { return }
        radioRetryTask?.cancel()
        radioRetryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard let self, !Task.isCancelled, self.isRadio, self.isPlaying else { return }
            if self.av.timeControlStatus == .playing { self.radioRetry = 0; return }
            guard self.radioRetry < 6 else {
                self.flashError("La emisora no responde. Prueba otra o más tarde.")
                self.isPlaying = false
                self.updateIdleTimer()
                self.updateNowPlaying()
                return
            }
            self.radioRetry += 1
            let attempt = self.radioRetry
            self.flashError("Reconectando la radio… (\(attempt))")
            self.playCurrent()
            self.radioRetry = attempt
        }
    }
    func flashError(_ text: String) {
        errorMessage = text
        errorTask?.cancel()
        errorTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard let self, !Task.isCancelled else { return }
            self.errorMessage = ""
        }
    }
    // Prepara el siguiente elemento de la cola (canción o episodio).
    private func preloadNext() {
        let nextIndex = index + 1 < queue.count ? index + 1
            : (repeatMode == .all && !queue.isEmpty ? 0 : -1)
        guard nextIndex >= 0, nextIndex != index, let next = queue[safe: nextIndex],
              !next.isRadio,
              next.ratingKey == nil
                || !PureLogic.needsConversion(fileExtension: next.url.pathExtension)
        else { return }
        if preloaded?.url == next.url { return }
        let item = AVPlayerItem(url: next.url)
        item.preferredForwardBufferDuration = 30
        preloaded = (next.url, item)
        // Si la precarga falla se tira: usarla después haría saltar la canción.
        Task { [weak self] in
            let playable = (try? await item.asset.load(.isPlayable)) ?? false
            if !playable, self?.preloaded?.item === item { self?.preloaded = nil }
        }
    }
    // Un solo audio a la vez: al empezar un vídeo se pausa la
    // música/radio/podcast; al salir se reanuda solo si estaba sonando.
    func pauseForVideo() {
        resumeTask?.cancel()
        if isPlaying {
            wasPlayingBeforeVideo = true
            toggle()
        }
        if !title.isEmpty { pausedByVideo = true }
    }
    func resumeAfterVideo() {
        // Espera breve: si entra otro vídeo enseguida (siguiente episodio),
        // pauseForVideo cancela la reanudación y no hay solape ni parpadeo.
        resumeTask?.cancel()
        resumeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled, let self else { return }
            let shouldResume = self.pausedByVideo
                && self.wasPlayingBeforeVideo && !self.isPlaying
            self.pausedByVideo = false
            self.wasPlayingBeforeVideo = false
            if shouldResume { self.toggle() }
        }
    }
    // Parada clara: detiene el audio y vacía la cola (la barra desaparece).
    func stop() {
        // Parar la radio no borra la música que quedó a medias.
        if !isRadio { clearSavedQueue() }
        reportTimeline(state: "stopped")
        savePodcastPosition()
        radioRetryTask?.cancel()
        trackRetryTask?.cancel()
        av.pause()
        av.replaceCurrentItem(with: nil)
        for o in itemObservers { NotificationCenter.default.removeObserver(o) }
        itemObservers = []
        statusObservation = nil
        preloaded = nil
        queue = []; queueItems = []; index = 0; currentIndex = 0
        title = ""; subtitle = ""; nowPlaying = ""
        currentArtworkURL = nil; currentRatingKey = nil
        currentArtist = ""; currentAlbum = ""
        isPlaying = false; black = false; buffering = false
        pausedByVideo = false; wasPlayingBeforeVideo = false
        queueFinished = false
        // Fuera temporizador y fundido: si no, lo siguiente sonaba casi mudo.
        setSleep(minutes: nil)
        artworkTask?.cancel(); nowPlayingArtwork = nil
        timelineTask?.cancel()
        updateIdleTimer()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }
    func seekTo(_ seconds: Double) {
        // Moverse por la última pista ya terminada: play sigue desde ahí.
        if queueFinished { queueFinished = false; scheduleQueueSave() }
        av.seek(to: CMTime(seconds: max(0, seconds), preferredTimescale: 600)) { [weak self] _ in
            Task { @MainActor in self?.updateNowPlayingTime() }
        }
        savePodcastPosition()
    }
    func savePodcastPosition() {
        guard let item = queue[safe: index], let key = item.podcastKey else { return }
        let t = av.currentTime().seconds
        if t.isFinite && t > 5 {
            UserDefaults.standard.set(t, forKey: "podpos:" + key)
        }
    }
    func seekBy(_ delta: Double) {
        guard !isRadio else { return }
        let t = av.currentTime().seconds
        seekTo((t.isFinite ? t : 0) + delta)
    }
    func cycleRate() {
        let rates: [Float] = [1, 1.25, 1.5, 2]
        rate = rates[((rates.firstIndex(of: rate) ?? 0) + 1) % rates.count]
        UserDefaults.standard.set(rate, forKey: "podcastRate")
        if isPodcast {
            av.defaultRate = rate          // se mantiene tras pausar/seguir
            if isPlaying { av.rate = rate }
        }
        updateNowPlayingTime()
    }
    var isPodcast: Bool { queue[safe: index]?.podcastKey != nil }
    private func finished() {
        if let item = queue[safe: index], let key = item.podcastKey {
            UserDefaults.standard.set(true, forKey: "podheard:" + key)
            UserDefaults.standard.removeObject(forKey: "podpos:" + key)
        }
        if let key = queue[safe: index]?.ratingKey { plex?.scrobble(ratingKey: key) }
        if repeatMode == .one { playCurrent(resumeAt: 0); return }
        if index + 1 < queue.count { index += 1; playCurrent(resumeAt: 0) }
        else if repeatMode == .all && !queue.isEmpty { index = 0; playCurrent(resumeAt: 0) }
        else {
            isPlaying = false; black = false; updateIdleTimer(); updateNowPlaying()
            if !isRadio { queueFinished = true; clearSavedQueue() }
        }
    }
    // Sin reposo de pantalla mientras suena música/radio/podcast;
    // al parar o pausar se devuelve el comportamiento normal de tvOS.
    func updateIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = isPlaying
    }
    // Artista y álbum, o lo que traiga la radio o el podcast.
    var detailLine: String {
        if !nowPlaying.isEmpty { return nowPlaying }
        return PureLogic.trackLine(artist: currentArtist, album: currentAlbum,
                                   fallback: subtitle)
    }
    var isRadio: Bool { queue[safe: index]?.isRadio ?? false }
    var hasNext: Bool { index + 1 < queue.count || (repeatMode == .all && queue.count > 1) }
    func elapsedSeconds() -> Double {
        let t = av.currentTime().seconds
        return t.isFinite ? max(0, t) : 0
    }
    func durationSeconds() -> Double {
        let d = av.currentItem?.duration.seconds ?? 0
        if d.isFinite && d > 0 { return d }
        let ms = queue[safe: index]?.durationMs ?? 0
        return ms > 0 ? Double(ms) / 1000 : 0
    }
    func toggle() {
        guard !queue.isEmpty else { return }
        if isPlaying {
            savePodcastPosition()
            saveQueuePosition(elapsedSeconds())
            av.pause(); isPlaying = false; black = false
            radioRetryTask?.cancel()
            updateIdleTimer()
            reportTimeline(state: "paused")
        } else {
            if isRadio {
                // Radio en directo: al seguir, vuelve al directo.
                radioRetry = 0
                playCurrent()
                return
            }
            if queueFinished {
                index = PureLogic.restartIndex(index: index, count: queue.count)
                playCurrent(resumeAt: 0)
                return
            }
            if av.currentItem == nil || av.currentItem?.status == .failed {
                playCurrent(resumeAt: elapsedSeconds()); return
            }
            av.play(); isPlaying = true; updateIdleTimer()
            reportTimeline(state: "playing")
        }
        updateNowPlaying()
    }
    func play() { if !isPlaying { toggle() } }
    func pause() { if isPlaying { toggle() } }
    func next() {
        guard !queue.isEmpty, !isRadio else { return }
        consecutiveFailures = 0
        if index + 1 < queue.count { index += 1; playCurrent(resumeAt: 0) }
        else if repeatMode == .all { index = 0; playCurrent(resumeAt: 0) }
        else { flashError("No hay nada más en la cola") }
    }
    func previous() {
        guard !queue.isEmpty, !isRadio else { return }
        consecutiveFailures = 0
        if PureLogic.previousRestartsTrack(elapsed: elapsedSeconds(), index: index) {
            seekTo(0)
        } else {
            index -= 1; playCurrent(resumeAt: 0)
        }
    }
    func wake() { black = false }
    func setSleep(minutes: Int?) {
        sleepTask?.cancel(); sleepRemaining = nil; av.volume = 1
        guard let minutes, minutes > 0 else { return }
        sleepRemaining = minutes * 60
        sleepTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, let left = self.sleepRemaining else { return }
                // Fundido de volumen en los últimos 30 s.
                self.av.volume = left <= 30 ? Float(left) / 30 : 1
                if left <= 1 {
                    self.sleepRemaining = nil
                    self.av.volume = 1
                    if self.isPlaying { self.toggle() }
                    NotificationCenter.default.post(name: .sleepTimerFired, object: nil)
                    return
                }
                self.sleepRemaining = left - 1
            }
        }
    }
    // Registro de escuchas en Plex: timeline cada 10 s y al pausar/parar.
    private func startTimeline() {
        timelineTask?.cancel()
        guard queue[safe: index]?.ratingKey != nil
                || queue[safe: index]?.podcastKey != nil else { return }
        reportTimeline(state: "playing")
        timelineTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                guard let self else { return }
                guard self.isPlaying else { continue }
                self.reportTimeline(state: "playing")
                self.savePodcastPosition()
                self.saveQueuePosition(self.elapsedSeconds())
            }
        }
    }
    private func reportTimeline(state: String) {
        guard let item = queue[safe: index], let key = item.ratingKey, let plex else { return }
        let seconds = av.currentTime().seconds
        let timeMs = seconds.isFinite ? Int(seconds * 1000) : 0
        plex.timeline(ratingKey: key, state: state, timeMs: timeMs, durationMs: item.durationMs)
    }

    // MARK: - «Reproduciendo ahora» del sistema y botones del mando

    private func setupRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in if self?.pausedByVideo != true { self?.play() } }
            return .success
        }
        c.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in if self?.pausedByVideo != true { self?.pause() } }
            return .success
        }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in if self?.pausedByVideo != true { self?.toggle() } }
            return .success
        }
        c.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in if self?.pausedByVideo != true { self?.next() } }
            return .success
        }
        c.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in if self?.pausedByVideo != true { self?.previous() } }
            return .success
        }
        c.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let e = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let t = e.positionTime
            Task { @MainActor in if self?.pausedByVideo != true { self?.seekTo(t) } }
            return .success
        }
    }
    private func updateNowPlaying() {
        guard let item = queue[safe: index] else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: nowPlaying.isEmpty ? item.title : nowPlaying,
            MPMediaItemPropertyArtist: item.isRadio ? item.title
                : (item.artist.isEmpty ? item.subtitle : item.artist),
            MPNowPlayingInfoPropertyIsLiveStream: item.isRadio,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if !item.album.isEmpty { info[MPMediaItemPropertyAlbumTitle] = item.album }
        if !item.isRadio {
            let d = durationSeconds()
            if d > 0 { info[MPMediaItemPropertyPlaybackDuration] = d }
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsedSeconds()
        }
        let playbackRate: Double = isPlaying ? Double(av.rate == 0 ? 1 : av.rate) : 0
        info[MPNowPlayingInfoPropertyPlaybackRate] = playbackRate
        if let nowPlayingArtwork { info[MPMediaItemPropertyArtwork] = nowPlayingArtwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        updateRemoteCommands()
    }
    // También al cambiar la cola: añadir una canción activa «siguiente».
    private func updateRemoteCommands() {
        guard let item = queue[safe: index] else { return }
        let c = MPRemoteCommandCenter.shared()
        c.nextTrackCommand.isEnabled = !item.isRadio && hasNext
        c.previousTrackCommand.isEnabled = !item.isRadio
        c.changePlaybackPositionCommand.isEnabled = !item.isRadio
    }
    private func updateNowPlayingTime() {
        guard var info = MPNowPlayingInfoCenter.default().nowPlayingInfo, !isRadio else { return }
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsedSeconds()
        let playbackRate: Double = isPlaying ? Double(av.rate) : 0
        info[MPNowPlayingInfoPropertyPlaybackRate] = playbackRate
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
    private func loadArtwork(_ url: URL?) {
        artworkTask?.cancel()
        guard let url, nowPlayingArtwork == nil else { return }
        artworkTask = Task { [weak self] in
            var image = ThumbnailCache.shared.image(for: url)
            if image == nil,
               let (data, resp) = try? await URLSession.shared.data(from: url),
               (resp as? HTTPURLResponse)?.statusCode == 200 {
                image = UIImage(data: data)
            }
            guard let self, !Task.isCancelled, let image,
                  self.currentArtworkURL == url else { return }
            self.nowPlayingArtwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            self.updateNowPlaying()
        }
    }

    // Metadatos ICY (título de la canción en la radio).
    nonisolated func metadataOutput(_ output: AVPlayerItemMetadataOutput,
                                    didOutputTimedMetadataGroups groups: [AVTimedMetadataGroup],
                                    from track: AVPlayerItemTrack?) {
        var found: String?
        for group in groups {
            for meta in group.items {
                if let value = meta.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !value.isEmpty {
                    found = value
                }
            }
        }
        guard let title = found else { return }
        Task { @MainActor in
            if self.nowPlaying != title {
                self.nowPlaying = title
                self.updateNowPlaying()
            }
        }
    }
}

extension Notification.Name {
    static let sleepTimerFired = Notification.Name("sleepTimerFired")
    static let stopAllVideos = Notification.Name("stopAllVideos")
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

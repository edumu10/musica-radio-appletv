import SwiftUI
import AVFoundation
import AVKit
import UIKit

@MainActor
final class Player: NSObject, ObservableObject, AVPlayerItemMetadataOutputPushDelegate {
    @Published var title = ""
    @Published var subtitle = ""
    @Published var nowPlaying = ""        // metadatos ICY de la radio
    @Published var isPlaying = false
    @Published var black = false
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
    private var av: AVPlayer?
    private var queue: [QueueItem] = []
    private var index = 0
    private var blackTask: Task<Void, Never>?
    private var timelineTask: Task<Void, Never>?
    // Precarga del siguiente de la cola: su AVPlayerItem se prepara
    // mientras suena el actual para que el cambio sea casi instantáneo.
    private var preloaded: (url: URL, item: AVPlayerItem)?
    var plex: Plex?

    // Tras restaurar la copia automática de ajustes al arrancar.
    func reloadPreferences() {
        repeatMode = RepeatMode(
            rawValue: UserDefaults.standard.string(forKey: "repeatMode") ?? "off") ?? .off
        shuffleOn = UserDefaults.standard.bool(forKey: "shuffleOn")
        let v = UserDefaults.standard.float(forKey: "podcastRate")
        rate = v == 0 ? 1 : v
    }
    func playQueue(_ items: [QueueItem], start: Int = 0) {
        queue = items; index = start
        originalOrder = items.map { $0.id }
        if shuffleOn { shuffleUpcoming() }
        syncQueue(); playCurrent()
    }
    private func syncQueue() { queueItems = queue; currentIndex = index }
    private func shuffleUpcoming() {
        guard index + 1 < queue.count else { return }
        let head = Array(queue[...index])
        queue = head + Array(queue[(index + 1)...]).shuffled()
    }
    func jump(to i: Int) {
        guard queue.indices.contains(i) else { return }
        index = i; syncQueue(); playCurrent()
    }
    func removeFromQueue(at i: Int) {
        guard queue.indices.contains(i) else { return }
        let wasCurrent = i == index
        queue.remove(at: i)
        if i < index { index -= 1 }
        if queue.isEmpty {
            av?.pause(); isPlaying = false; title = ""; currentArtworkURL = nil
            updateIdleTimer(); syncQueue(); return
        }
        if index >= queue.count { index = queue.count - 1 }
        syncQueue()
        if wasCurrent { playCurrent() }
    }
    func cycleRepeat() {
        repeatMode = repeatMode == .off ? .all : (repeatMode == .all ? .one : .off)
        UserDefaults.standard.set(repeatMode.rawValue, forKey: "repeatMode")
    }
    func toggleShuffle() {
        shuffleOn.toggle()
        UserDefaults.standard.set(shuffleOn, forKey: "shuffleOn")
        if shuffleOn {
            shuffleUpcoming()
        } else {
            let head = Array(queue[...index])
            let rest = Array(queue[(index + 1)...]).sorted {
                (originalOrder.firstIndex(of: $0.id) ?? 0) < (originalOrder.firstIndex(of: $1.id) ?? 0)
            }
            queue = head + rest
        }
        syncQueue()
    }
    func playRadio(_ s: Station) {
        guard let u = URL(string: s.url) else { return }
        UserDefaults.standard.set(s.url, forKey: "lastStationURL")
        queue = [QueueItem(title: s.name, subtitle: "Radio", url: u, isRadio: true)]
        index = 0; originalOrder = queue.map { $0.id }; syncQueue()
        History.record(HistoryItem(id: s.url, kind: "radio", title: s.name,
                                   subtitle: "Radio", url: s.url,
                                   date: Date().timeIntervalSince1970))
        playCurrent()
    }
    private func playCurrent() {
        guard queue.indices.contains(index) else { return }
        // Coordinador único: una sola fuente de sonido en toda la app.
        resumeTask?.cancel()
        pausedByVideo = false
        wasPlayingBeforeVideo = false
        NotificationCenter.default.post(name: .stopAllVideos, object: nil)
        reportTimeline(state: "stopped")
        let item = queue[index]
        title = item.title; subtitle = item.subtitle; nowPlaying = ""
        currentArtworkURL = item.artworkURL
        currentArtist = item.artist; currentAlbum = item.album
        syncQueue()
        if let key = item.ratingKey {
            History.record(HistoryItem(id: key, kind: "track", title: item.title,
                                       subtitle: item.subtitle, url: item.url.absoluteString,
                                       date: Date().timeIntervalSince1970))
        }
        currentRatingKey = item.ratingKey
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        try? AVAudioSession.sharedInstance().setActive(true)
        let avItem: AVPlayerItem
        if let preloaded, preloaded.url == item.url {
            avItem = preloaded.item
            self.preloaded = nil
        } else {
            avItem = AVPlayerItem(url: item.url)
        }
        avItem.preferredForwardBufferDuration = 30
        if item.isRadio {
            let output = AVPlayerItemMetadataOutput(identifiers: nil)
            output.setDelegate(self, queue: .main)
            avItem.add(output)
        }
        av = AVPlayer(playerItem: avItem)
        if item.startAt > 5 {
            av?.seek(to: CMTime(seconds: item.startAt, preferredTimescale: 600))
        }
        av?.play(); isPlaying = true; updateIdleTimer()
        if item.podcastKey != nil && rate != 1 { av?.rate = rate }
        NotificationCenter.default.removeObserver(self)
        NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime,
            object: avItem, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.finished() }
        }
        NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime,
            object: avItem, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                ClientLog.report(tab: "Reproductor", category: "reproduccion",
                                 message: "Fallo al reproducir: " + self.title)
            }
        }
        scheduleBlack()
        startTimeline()
        preloadNext()
    }
    // Prepara el siguiente elemento de la cola (canción o episodio).
    private func preloadNext() {
        let nextIndex = index + 1 < queue.count ? index + 1
            : (repeatMode == .all && !queue.isEmpty ? 0 : -1)
        guard nextIndex >= 0, let next = queue[safe: nextIndex],
              !next.isRadio else { return }
        if preloaded?.url == next.url { return }
        let item = AVPlayerItem(url: next.url)
        item.preferredForwardBufferDuration = 30
        item.asset.loadValuesAsynchronously(forKeys: ["playable", "duration"]) {}
        preloaded = (next.url, item)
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
        reportTimeline(state: "stopped")
        savePodcastPosition()
        av?.pause()
        av = nil
        preloaded = nil
        queue = []; queueItems = []; index = 0; currentIndex = 0
        title = ""; subtitle = ""; nowPlaying = ""
        currentArtworkURL = nil; currentRatingKey = nil
        currentArtist = ""; currentAlbum = ""
        isPlaying = false; black = false
        pausedByVideo = false; wasPlayingBeforeVideo = false
        timelineTask?.cancel()
        updateIdleTimer()
    }
    func seekTo(_ seconds: Double) {
        av?.seek(to: CMTime(seconds: max(0, seconds), preferredTimescale: 600))
        savePodcastPosition()
    }
    func savePodcastPosition() {
        guard let item = queue[safe: index], let key = item.podcastKey else { return }
        let t = av?.currentTime().seconds ?? 0
        if t.isFinite && t > 5 {
            UserDefaults.standard.set(t, forKey: "podpos:" + key)
        }
    }
    func seekBy(_ delta: Double) {
        guard let av else { return }
        let t = av.currentTime().seconds
        av.seek(to: CMTime(seconds: max(0, (t.isFinite ? t : 0) + delta),
                           preferredTimescale: 600))
        savePodcastPosition()
    }
    func cycleRate() {
        let rates: [Float] = [1, 1.25, 1.5, 2]
        rate = rates[((rates.firstIndex(of: rate) ?? 0) + 1) % rates.count]
        UserDefaults.standard.set(rate, forKey: "podcastRate")
        if isPlaying { av?.rate = rate }
    }
    var isPodcast: Bool { queue[safe: index]?.podcastKey != nil }
    private func finished() {
        if let item = queue[safe: index], let key = item.podcastKey {
            UserDefaults.standard.set(true, forKey: "podheard:" + key)
            UserDefaults.standard.removeObject(forKey: "podpos:" + key)
        }
        if let key = queue[safe: index]?.ratingKey { plex?.scrobble(ratingKey: key) }
        if repeatMode == .one { playCurrent(); return }
        if index + 1 < queue.count { next() }
        else if repeatMode == .all && !queue.isEmpty { index = 0; playCurrent() }
        else { isPlaying = false; black = false; updateIdleTimer() }
    }
    // Sin reposo de pantalla mientras suena música/radio/podcast;
    // al parar o pausar se devuelve el comportamiento normal de tvOS.
    func updateIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = isPlaying
    }
    var isRadio: Bool { queue[safe: index]?.isRadio ?? false }
    func elapsedSeconds() -> Double {
        let t = av?.currentTime().seconds ?? 0
        return t.isFinite ? max(0, t) : 0
    }
    func durationSeconds() -> Double {
        let d = av?.currentItem?.duration.seconds ?? 0
        if d.isFinite && d > 0 { return d }
        let ms = queue[safe: index]?.durationMs ?? 0
        return ms > 0 ? Double(ms) / 1000 : 0
    }
    func toggle() {
        if isPlaying {
            savePodcastPosition()
            av?.pause(); isPlaying = false; black = false; blackTask?.cancel()
            updateIdleTimer()
            reportTimeline(state: "paused")
        } else {
            av?.play(); isPlaying = true; scheduleBlack(); updateIdleTimer()
            reportTimeline(state: "playing")
        }
    }
    func next() {
        if index + 1 < queue.count { index += 1; playCurrent() }
        else if repeatMode == .all && !queue.isEmpty { index = 0; playCurrent() }
    }
    func previous() { if index > 0 { index -= 1; playCurrent() } }
    func wake() { black = false; scheduleBlack() }
    func setSleep(minutes: Int?) {
        sleepTask?.cancel(); sleepRemaining = nil
        guard let minutes, minutes > 0 else { return }
        sleepRemaining = minutes * 60
        sleepTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, let left = self.sleepRemaining else { return }
                if left <= 1 {
                    self.sleepRemaining = nil
                    if self.isPlaying { self.toggle() }
                    self.black = false
                    NotificationCenter.default.post(name: .sleepTimerFired, object: nil)
                    return
                }
                self.sleepRemaining = left - 1
            }
        }
    }
    private func scheduleBlack() {
        // Sin pantalla en negro automática en ningún sitio (Plex, Radio, Podcasts).
        // Petición expresa de Eduardo: nunca se programa el apagado.
        blackTask?.cancel()
        black = false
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
                guard let self, self.isPlaying else { continue }
                self.reportTimeline(state: "playing")
                self.savePodcastPosition()
            }
        }
    }
    private func reportTimeline(state: String) {
        guard let item = queue[safe: index], let key = item.ratingKey, let plex else { return }
        let seconds = av?.currentTime().seconds ?? 0
        let timeMs = seconds.isFinite ? Int(seconds * 1000) : 0
        plex.timeline(ratingKey: key, state: state, timeMs: timeMs, durationMs: item.durationMs)
    }
    // Metadatos ICY (título de la canción en la radio).
    nonisolated func metadataOutput(_ output: AVPlayerItemMetadataOutput,
                                    didOutputTimedMetadataGroups groups: [AVTimedMetadataGroup],
                                    from track: AVPlayerItemTrack?) {
        for group in groups {
            for meta in group.items {
                if let value = meta.stringValue, !value.isEmpty {
                    Task { @MainActor in self.nowPlaying = value }
                }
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

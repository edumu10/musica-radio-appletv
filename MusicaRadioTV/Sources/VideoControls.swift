import SwiftUI
import AVFoundation
import AVKit
import UIKit
import MediaPlayer

// Controles de vídeo compartidos (Vídeos del disco y YouTube), v0.6.
//
// Mando, con los controles ocultos (lo normal mientras se ve):
//   ◀ ▶        salta 10 s (pulsaciones seguidas se suman: +10, +20, +30…)
//   ▲ ▼        cambia los subtítulos (Desactivados → Español → Inglés…),
//              con una lista a la derecha que marca el elegido
//   OK (clic)  abre el panel de opciones (velocidad, saltar intro, etc.)
//   ⏯          pausa / sigue (en pausa la barra se queda visible)
//   Menu       cierra el panel si está abierto; si no, sale del vídeo
// La barra de progreso aparece sola al tocar cualquier cosa y se oculta
// a los 4 s, como en YouTube y Plex.

struct SubtitleOption: Hashable {
    let lang: String
    let label: String
}

struct VideoAction: Identifiable {
    let id: String
    let label: String
    let icon: String
    let run: () -> Void
}

@MainActor
final class VideoChromeModel: ObservableObject {
    @Published var elapsed: Double = 0
    @Published var duration: Double = 0
    @Published var paused = false
    @Published var buffering = false
    @Published var barVisible = true
    @Published var toast = ""
    @Published var subPickerVisible = false
    @Published var panelOpen = false
    // Scrubbing con el pad del mando: destino en vista previa mientras
    // se desliza el dedo; se confirma al soltar u OK, Menu cancela.
    @Published var scrubbing = false
    @Published var scrubTarget: Double = 0
    @Published var scrubFrom: Double = 0
    @Published var scrubThumb: UIImage?
    @Published var bufferedEnd: Double = 0
    @Published var chapters: [PureLogic.VideoChapter] = []
    private var scrubWasPaused = false
    private var thumbCache: [Int: UIImage] = [:]
    private var thumbTask: Task<Void, Never>?
    private var thumbGenerator: AVAssetImageGenerator?
    weak var player: AVPlayer?
    var rate: Float = 1
    private var hideTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var pickerTask: Task<Void, Never>?
    private var seekTotal: Double = 0
    private var lastSeekAt: Double?
    private var seekTarget: Double?
    private var remoteTargets: [Any] = []
    private var lastToggleAt: TimeInterval = 0
    private var nowPlayingTitle = ""

    func attach(_ p: AVPlayer, title: String = "") {
        player = p
        nowPlayingTitle = title
        seekTotal = 0; lastSeekAt = nil; seekTarget = nil
        elapsed = 0; duration = 0; paused = false
        scrubbing = false; scrubThumb = nil; bufferedEnd = 0
        chapters = []; thumbCache = [:]
        registerRemoteCommands()
        UIApplication.shared.isIdleTimerDisabled = true
        updateNowPlaying()
        showBar()
    }

    // El botón ⏯ del mando no puede depender del foco de SwiftUI: al
    // ocultarse los controles el foco puede perderse y la pulsación
    // dejaba de llegar (o la capturaba el reproductor de música).
    // Mientras hay vídeo, los comandos remotos del sistema mandan aquí.
    private func registerRemoteCommands() {
        removeRemoteCommands()
        let c = MPRemoteCommandCenter.shared()
        remoteTargets.append(c.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePause() }
            return .success
        })
        remoteTargets.append(c.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.setPaused(false) }
            return .success
        })
        remoteTargets.append(c.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.setPaused(true) }
            return .success
        })
        c.togglePlayPauseCommand.isEnabled = true
        c.playCommand.isEnabled = true
        c.pauseCommand.isEnabled = true
    }

    private func removeRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        for target in remoteTargets {
            c.togglePlayPauseCommand.removeTarget(target)
            c.playCommand.removeTarget(target)
            c.pauseCommand.removeTarget(target)
        }
        remoteTargets = []
    }

    func detach() {
        removeRemoteCommands()
        UIApplication.shared.isIdleTimerDisabled = false
        if MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyTitle] as? String == nowPlayingTitle {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        }
        player = nil
    }

    private func updateNowPlaying() {
        guard !nowPlayingTitle.isEmpty else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: nowPlayingTitle,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: paused ? 0.0 : Double(rate),
        ]
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    // Llamado por el observador periódico del AVPlayer.
    func tick(_ t: Double) {
        if t.isFinite, lastSeekAt == nil || Date().timeIntervalSince1970 - (lastSeekAt ?? 0) > 1.5 {
            elapsed = max(0, t)
        }
        if let d = player?.currentItem?.duration.seconds, d.isFinite, d > 0 { duration = d }
        if let ranges = player?.currentItem?.loadedTimeRanges,
           let last = ranges.last?.timeRangeValue {
            let end = last.start.seconds + last.duration.seconds
            if end.isFinite { bufferedEnd = max(0, end) }
        }
        if scrubbing { return }  // en pausa a propósito mientras se desliza
        let status = player?.timeControlStatus
        let nowPaused = status == .paused
        buffering = status == .waitingToPlayAtSpecifiedRate
        if nowPaused != paused {
            paused = nowPaused
            if paused { barVisible = true; hideTask?.cancel() } else { showBar() }
            updateNowPlaying()
        }
        UIApplication.shared.isIdleTimerDisabled = !paused
    }

    func showBar(seconds: Double = 4) {
        barVisible = true
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            if !self.paused && !self.panelOpen {
                withAnimation(.easeOut(duration: 0.3)) { self.barVisible = false }
            }
        }
    }

    func flash(_ text: String, seconds: Double = 1.6) {
        toast = text
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            withAnimation { self.toast = "" }
        }
    }

    // --- Scrubbing deslizando el dedo por el pad del mando ---
    func beginScrub() {
        guard !scrubbing, !panelOpen, player != nil else { return }
        scrubbing = true
        scrubFrom = elapsed
        scrubTarget = elapsed
        scrubThumb = nil
        scrubWasPaused = paused
        player?.pause()
        barVisible = true
        hideTask?.cancel()
        subPickerVisible = false
    }

    func updateScrub(fraction: Double) {
        if !scrubbing { beginScrub() }
        guard scrubbing else { return }
        scrubTarget = PureLogic.scrubTarget(
            from: scrubFrom, fraction: fraction, duration: duration,
            sensitivity: UserDefaults.standard.string(
                forKey: "scrubSensitivity") ?? "normal")
        requestScrubThumb()
    }

    // ◀ ▶ durante el scrubbing afinan el destino de 10 en 10 s.
    func nudgeScrub(_ delta: Double) {
        guard scrubbing else { return }
        scrubTarget = PureLogic.scrubTarget(
            from: scrubTarget,
            fraction: delta / PureLogic.scrubSpan(duration: duration),
            duration: duration)
        requestScrubThumb()
    }

    func confirmScrub() {
        guard scrubbing else { return }
        scrubbing = false
        thumbTask?.cancel()
        thumbGenerator?.cancelAllCGImageGeneration()
        scrubThumb = nil
        let target = scrubTarget
        let waiting = PureLogic.beyondBuffered(target: target,
                                               bufferedEnd: bufferedEnd)
        seek(to: target)
        seekTarget = target
        lastSeekAt = Date().timeIntervalSince1970
        if waiting {
            // HLS aún generándose: el salto vale, pero esa parte tarda.
            flash("Esa parte aún se está preparando. Espera un momento…",
                  seconds: 4)
        }
        resumeAfterScrub()
        showBar()
    }

    func cancelScrub() {
        guard scrubbing else { return }
        scrubbing = false
        thumbTask?.cancel()
        thumbGenerator?.cancelAllCGImageGeneration()
        scrubThumb = nil
        elapsed = scrubFrom
        resumeAfterScrub()
        showBar(seconds: 2)
    }

    private func resumeAfterScrub() {
        if scrubWasPaused {
            paused = true
            barVisible = true
        } else {
            paused = false
            player?.playImmediately(atRate: rate)
        }
        updateNowPlaying()
    }

    // Miniatura del destino, si el vídeo la da sin coste grande: se pide
    // con calma (300 ms sin mover) y se cancela la anterior. Si falla
    // (HLS aún sin ese trozo), simplemente no se pinta.
    private func requestScrubThumb() {
        guard let asset = player?.currentItem?.asset else { return }
        let target = scrubTarget
        // Fotograma ya pedido en este gesto: al instante, sin frenar.
        let key = PureLogic.scrubThumbKey(target: target)
        if let cached = thumbCache[key] {
            scrubThumb = cached
            return
        }
        // HLS progresivo: si ese trozo aún no está generado, no se pide
        // (quedaría esperando y frenaría el gesto); se queda el último.
        if PureLogic.beyondBuffered(target: target, bufferedEnd: bufferedEnd) {
            return
        }
        thumbTask?.cancel()
        thumbGenerator?.cancelAllCGImageGeneration()
        thumbTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard let self, !Task.isCancelled, self.scrubbing else { return }
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 480, height: 270)
            gen.requestedTimeToleranceBefore =
                CMTime(seconds: 2, preferredTimescale: 600)
            gen.requestedTimeToleranceAfter =
                CMTime(seconds: 2, preferredTimescale: 600)
            self.thumbGenerator = gen
            let time = CMTime(seconds: target, preferredTimescale: 600)
            gen.generateCGImagesAsynchronously(
                forTimes: [NSValue(time: time)]) { _, cg, _, result, _ in
                guard result == .succeeded, let cg else { return }
                Task { @MainActor [weak self] in
                    if self?.scrubbing == true {
                        let img = UIImage(cgImage: cg)
                        self?.thumbCache[key] = img
                        self?.scrubThumb = img
                    }
                }
            }
        }
    }

    func togglePause() {
        if scrubbing { confirmScrub(); return }
        // La misma pulsación puede llegar por SwiftUI y por el comando
        // remoto del sistema: sin este filtro se pausaría y reanudaría
        // al instante, como si el botón no hiciera nada.
        let now = Date().timeIntervalSince1970
        guard now - lastToggleAt > 0.4 else { return }
        lastToggleAt = now
        setPaused(player?.timeControlStatus != .paused)
    }

    func setPaused(_ wantPaused: Bool) {
        guard let p = player else { return }
        if wantPaused {
            p.pause()
            paused = true
            barVisible = true
            hideTask?.cancel()
            UIApplication.shared.isIdleTimerDisabled = false
        } else {
            p.playImmediately(atRate: rate)
            paused = false
            UIApplication.shared.isIdleTimerDisabled = true
            showBar(seconds: 2)
        }
        updateNowPlaying()
    }

    func setRate(_ r: Float) {
        rate = r
        if let p = player, p.timeControlStatus != .paused { p.rate = r }
    }

    // Salto con ◀ ▶: acumulado y sobre el objetivo pendiente, para que
    // tres pulsaciones rápidas sean +30 s aunque el seek aún no terminó.
    func step(_ delta: Double) {
        let now = Date().timeIntervalSince1970
        let chained = lastSeekAt.map { now - $0 < 1.2 } ?? false
        seekTotal = PureLogic.accumulateSeek(previous: seekTotal, lastAt: lastSeekAt,
                                             now: now, step: delta)
        let base = chained ? (seekTarget ?? elapsed) : elapsed
        var target = max(0, base + delta)
        if duration > 0 { target = min(target, max(0, duration - 1)) }
        seekTarget = target
        lastSeekAt = now
        seek(to: target)
        flash(PureLogic.seekLabel(seekTotal))
        showBar()
    }

    func seek(to t: Double) {
        elapsed = max(0, t)
        player?.seek(to: CMTime(seconds: max(0, t), preferredTimescale: 600),
                     toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func showPicker() {
        subPickerVisible = true
        pickerTask?.cancel()
        pickerTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard let self, !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) { self.subPickerVisible = false }
        }
    }

    func openPanel() {
        panelOpen = true
        barVisible = true
        subPickerVisible = false
        hideTask?.cancel()
    }

    func closePanel() {
        panelOpen = false
        showBar(seconds: 2)
    }

    func stopTimers() {
        hideTask?.cancel(); toastTask?.cancel(); pickerTask?.cancel()
        thumbTask?.cancel()
        thumbGenerator?.cancelAllCGImageGeneration()
        scrubbing = false
        detach()
    }
}

// Capa visual: título, barra de progreso, aviso central, lista de
// subtítulos y panel de opciones. No gestiona el AVPlayer: solo pinta y
// llama a las acciones.
struct VideoChromeView: View {
    @ObservedObject var model: VideoChromeModel
    let title: String
    let subtitle: String
    let subChoices: [SubtitleOption]       // sin "off"; se añade aquí
    let subSelected: String
    let cueText: String
    let subFontSize: Double
    let actions: [VideoAction]
    let onPickSubtitle: (String) -> Void
    @FocusState private var focusedAction: String?

    private var allSubChoices: [SubtitleOption] {
        [SubtitleOption(lang: "off", label: "Desactivados")] + subChoices
    }

    var body: some View {
        ZStack {
            // Subtítulos: suben si la barra está a la vista para no taparse.
            VStack {
                Spacer()
                if !cueText.isEmpty {
                    Text(cueText)
                        .font(.system(size: subFontSize, weight: .semibold))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white)
                        .shadow(color: .black, radius: 3)
                        .padding(.horizontal, 18).padding(.vertical, 10)
                        .background(Color.black.opacity(0.6))
                        .cornerRadius(10)
                        .frame(maxWidth: 1500)
                }
            }
            .padding(.bottom, model.barVisible ? (model.panelOpen ? 330 : 190) : 70)
            .animation(.easeInOut(duration: 0.25), value: model.barVisible)

            if model.scrubbing {
                scrubPreview
            } else if model.paused && !model.panelOpen {
                Image(systemName: "pause.fill")
                    .font(.system(size: 90, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(44)
                    .background(Circle().fill(Color.black.opacity(0.45)))
                    .transition(.opacity)
            } else if model.buffering {
                WaitingView(label: "Cargando vídeo…").foregroundStyle(.white).padding(20).background(Color.black.opacity(0.45), in: Capsule())
            }

            if !model.toast.isEmpty {
                VStack {
                    Text(model.toast)
                        .font(.title2.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 30).padding(.vertical, 14)
                        .background(Capsule().fill(Color.black.opacity(0.7)))
                        .padding(.top, 60)
                    Spacer()
                }
                .transition(.opacity)
            }

            if model.subPickerVisible {
                HStack {
                    Spacer()
                    subtitlePicker
                }
                .padding(.trailing, 70)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }

            if model.barVisible {
                VStack(spacing: 0) {
                    topBar
                    Spacer()
                    bottomBar
                }
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: model.subPickerVisible)
        .animation(.easeInOut(duration: 0.2), value: model.panelOpen)
        .onChange(of: model.panelOpen) { _, open in
            if open {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                    focusedAction = actions.first?.id
                }
            } else {
                focusedAction = nil
            }
        }
    }

    // Vista previa mientras se desliza el dedo por el pad: miniatura si
    // la hay, tiempo destino grande y cuánto se mueve.
    private var scrubPreview: some View {
        VStack(spacing: 16) {
            if let thumb = model.scrubThumb {
                Image(uiImage: thumb)
                    .resizable().scaledToFill()
                    .frame(width: 480, height: 270)
                    .clipped().cornerRadius(16)
                    .overlay(RoundedRectangle(cornerRadius: 16)
                        .stroke(Color.white.opacity(0.6), lineWidth: 3))
            } else {
                // Hueco fijo: la vista previa no salta cuando llega
                // el fotograma.
                ZStack {
                    Color.white.opacity(0.12)
                    Image(systemName: "film")
                        .font(.system(size: 64))
                        .foregroundStyle(.white.opacity(0.6))
                }
                .frame(width: 480, height: 270)
                .cornerRadius(16)
            }
            Text(PureLogic.clock(model.scrubTarget)
                 + (model.duration > 0
                    ? "  /  " + PureLogic.clock(model.duration) : ""))
                .font(.system(size: 64, weight: .bold).monospacedDigit())
                .foregroundStyle(.white)
            Text(PureLogic.scrubDeltaLabel(from: model.scrubFrom,
                                           target: model.scrubTarget))
                .font(.title2.bold()).foregroundStyle(.white.opacity(0.9))
            if PureLogic.beyondBuffered(target: model.scrubTarget,
                                        bufferedEnd: model.bufferedEnd) {
                Text("Esa parte aún se está preparando…")
                    .font(.headline).foregroundStyle(.yellow)
            }
            Text("Suelta u OK para ir ahí · Menu cancela")
                .font(.headline).foregroundStyle(.white.opacity(0.75))
        }
        .padding(36)
        .background(RoundedRectangle(cornerRadius: 24)
            .fill(Color.black.opacity(0.72)))
        .transition(.opacity)
    }

    private var topBar: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.title2.bold()).foregroundStyle(.white).lineLimit(2)
                if !subtitle.isEmpty {
                    Text(subtitle).font(.headline).foregroundStyle(.white.opacity(0.8))
                        .lineLimit(1)
                }
            }
            Spacer()
            if subSelected != "off" {
                Label(PureLogic.subtitleLabel(subSelected), systemImage: "captions.bubble.fill")
                    .font(.headline).foregroundStyle(.white.opacity(0.9))
            }
        }
        .padding(.horizontal, 70).padding(.top, 50).padding(.bottom, 40)
        .background(LinearGradient(colors: [.black.opacity(0.75), .clear],
                                   startPoint: .top, endPoint: .bottom))
    }

    private var bottomBar: some View {
        VStack(alignment: .leading, spacing: 18) {
            if model.panelOpen { panel }
            progressBar
            HStack {
                Text(PureLogic.clock(displayElapsed))
                if !currentChapterTitle.isEmpty {
                    Text("· " + currentChapterTitle).lineLimit(1)
                }
                Spacer()
                if model.duration > 0 {
                    Text("−" + PureLogic.clock(max(0, model.duration - displayElapsed))
                         + " · termina a las " + endTime)
                }
            }
            .font(.headline.monospacedDigit())
            .foregroundStyle(.white.opacity(0.9))
            if !model.panelOpen {
                Text("Desliza el dedo para avanzar   ·   ◀ ▶ 10 s   ·   ▲ ▼ subtítulos   ·   OK opciones   ·   ⏯ pausa")
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.6))
            }
        }
        .padding(.horizontal, 70).padding(.bottom, 50).padding(.top, 60)
        .background(LinearGradient(colors: [.clear, .black.opacity(0.85)],
                                   startPoint: .top, endPoint: .bottom))
    }

    private var displayElapsed: Double {
        model.scrubbing ? model.scrubTarget : model.elapsed
    }

    private var progressBar: some View {
        GeometryReader { geo in
            let fraction = model.duration > 0 ? min(1, displayElapsed / model.duration) : 0
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.25))
                Capsule().fill(Color.red)
                    .frame(width: max(8, geo.size.width * fraction))
                Circle().fill(Color.white)
                    .frame(width: 22, height: 22)
                    .offset(x: max(0, geo.size.width * fraction - 11))
            }
        }
        .frame(height: 10)
    }

    private var endTime: String {
        let left = max(0, model.duration - model.elapsed) / Double(max(model.rate, 0.25))
        let f = DateFormatter()
        f.locale = Locale(identifier: "es_ES")
        f.dateFormat = "HH:mm"
        return f.string(from: Date().addingTimeInterval(left))
    }

    private var subtitlePicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Subtítulos  ▲ ▼", systemImage: "captions.bubble")
                .font(.headline).foregroundStyle(.white.opacity(0.75))
            ForEach(allSubChoices, id: \.lang) { opt in
                let selected = opt.lang == subSelected
                HStack(spacing: 12) {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    Text(opt.label)
                }
                .font(selected ? .title3.bold() : .title3)
                .foregroundStyle(selected ? Color.black : Color.white)
                .padding(.horizontal, 22).padding(.vertical, 10)
                .frame(minWidth: 320, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12)
                    .fill(selected ? Color.white : Color.white.opacity(0.12)))
            }
            if subChoices.isEmpty {
                Text("Este vídeo no trae subtítulos")
                    .font(.callout).foregroundStyle(.white.opacity(0.7))
            }
        }
        .padding(26)
        .background(RoundedRectangle(cornerRadius: 22).fill(Color.black.opacity(0.75)))
    }

    private var currentChapterTitle: String {
        let i = PureLogic.currentChapterIndex(chapters: model.chapters,
                                              elapsed: displayElapsed)
        return i >= 0 ? model.chapters[i].title : ""
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 18) {
            if !model.chapters.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Label("Capítulos", systemImage: "list.bullet")
                        .font(.headline).foregroundStyle(.white.opacity(0.8))
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 18) {
                            ForEach(Array(model.chapters.enumerated()),
                                    id: \.offset) { idx, ch in
                                let current = idx == PureLogic
                                    .currentChapterIndex(
                                        chapters: model.chapters,
                                        elapsed: displayElapsed)
                                Button {
                                    model.seek(to: ch.start)
                                    model.closePanel()
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text((current ? "▶ " : "")
                                             + PureLogic.clock(ch.start))
                                            .font(.headline.monospacedDigit())
                                        Text(ch.title)
                                            .font(.headline).lineLimit(2)
                                    }
                                    .frame(width: 300, alignment: .leading)
                                }
                                .focused($focusedAction,
                                         equals: "chapter:\(Int(ch.start))")
                            }
                        }
                        .padding(.vertical, 8)
                    }
                }
            }
            HStack(spacing: 22) {
                ForEach(actions) { a in
                    Button(action: a.run) {
                        Label(a.label, systemImage: a.icon).font(.headline)
                    }
                    .focused($focusedAction, equals: a.id)
                }
            }
            HStack(spacing: 18) {
                Text("Subtítulos").font(.headline).foregroundStyle(.white.opacity(0.8))
                ForEach(allSubChoices, id: \.lang) { opt in
                    Button {
                        onPickSubtitle(opt.lang)
                    } label: {
                        Text((opt.lang == subSelected ? "✓ " : "") + opt.label)
                            .font(.headline)
                    }
                    .focused($focusedAction, equals: "sub:" + opt.lang)
                }
            }
        }
        .focusSection()
    }
}

// Subtítulos que vienen DENTRO del vídeo (pista de texto del MP4 o
// subtítulos opcionales que tvOS activa solo si están puestos en Ajustes).
// Antes AVPlayer los pintaba por su cuenta y «Desactivados» no los quitaba.
// Ahora la app decide: con «Desactivados» no se muestra ninguna pista; con
// un idioma se usa el .srt de al lado y, si no hay, la pista interna.
@MainActor
enum EmbeddedSubtitles {
    // Idiomas de las pistas internas (es, en…), sin repetir.
    static func languages(of item: AVPlayerItem) async -> [String] {
        guard let group = try? await item.asset.loadMediaSelectionGroup(for: .legible)
        else { return [] }
        var seen: [String] = []
        for option in group.options {
            let code = option.locale?.language.languageCode?.identifier
                ?? option.extendedLanguageTag ?? "und"
            if !seen.contains(code) { seen.append(code) }
        }
        return seen
    }

    // useEmbedded: true solo si el usuario eligió un idioma y no hay .srt.
    static func apply(to item: AVPlayerItem, lang: String, useEmbedded: Bool) async {
        guard let group = try? await item.asset.loadMediaSelectionGroup(for: .legible)
        else { return }
        if useEmbedded && lang != "off" {
            let match = group.options.first {
                ($0.locale?.language.languageCode?.identifier ?? $0.extendedLanguageTag) == lang
            }
            if let match {
                item.select(match, in: group)
                return
            }
        }
        item.select(nil, in: group)
    }
}


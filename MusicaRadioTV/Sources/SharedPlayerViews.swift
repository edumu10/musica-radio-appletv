import SwiftUI
import AVFoundation
import AVKit
import UIKit


// Reproductor limpio: sin controles nativos permanentes.
// Los controles propios se muestran al pulsar y se ocultan solos.
struct CleanPlayerView: UIViewRepresentable {
    let player: AVPlayer
    // Si viene modelo, deslizar el dedo por el pad del mando hace
    // scrubbing. En tvOS no hay DragGesture: la vía es un
    // UIPanGestureRecognizer de toques indirectos sobre la vista
    // enfocada, como hacen las apps comerciales.
    var scrubModel: VideoChromeModel?
    func makeCoordinator() -> ScrubCoordinator { ScrubCoordinator() }
    func makeUIView(context: Context) -> PlayerLayerUIView {
        let v = PlayerLayerUIView()
        v.playerLayer.player = player
        v.playerLayer.videoGravity = .resizeAspect
        v.backgroundColor = .black
        if scrubModel != nil {
            let pan = UIPanGestureRecognizer(
                target: context.coordinator,
                action: #selector(ScrubCoordinator.handlePan(_:)))
            pan.allowedTouchTypes =
                [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
            v.addGestureRecognizer(pan)
        }
        context.coordinator.model = scrubModel
        return v
    }
    func updateUIView(_ uiView: PlayerLayerUIView, context: Context) {
        if uiView.playerLayer.player !== player { uiView.playerLayer.player = player }
        context.coordinator.model = scrubModel
    }
}

final class ScrubCoordinator: NSObject {
    weak var model: VideoChromeModel?
    // Puntos de deslizamiento que cuentan como gesto completo del pad.
    private let fullSwipe: Double = 700
    @objc func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard let model else { return }
        let t = gesture.translation(in: gesture.view)
        let fraction = Double(t.x) / fullSwipe
        MainActor.assumeIsolated {
            switch gesture.state {
            case .began, .changed:
                guard !model.panelOpen else { return }
                if model.scrubbing
                    || PureLogic.isHorizontalScrub(width: Double(t.x),
                                                   height: Double(t.y)) {
                    model.updateScrub(fraction: fraction)
                }
            case .ended:
                if model.scrubbing {
                    model.updateScrub(fraction: fraction)
                    model.confirmScrub()
                }
            case .cancelled, .failed:
                model.cancelScrub()
            default:
                break
            }
        }
    }
}
final class PlayerLayerUIView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

// Música y Radio para Apple TV: FrameAmp (Plex) + Radio Frame + Vídeos YouTube.
// Se compila en GitHub Actions sin firma y se instala/firma con atvloadly.

// onMoveCommand solo cuando está activo: con el menú CC abierto las
// flechas deben mover el foco entre opciones, no saltar segundos.
struct ConditionalMoveCommand: ViewModifier {
    let active: Bool
    let action: (MoveCommandDirection) -> Void
    func body(content: Content) -> some View {
        if active { content.onMoveCommand { action($0) } } else { content }
    }
}

// Selector de salida de audio del sistema (TV / HomePod / AirPlay).
// AVRoutePickerView de AVKit está disponible en tvOS; abre el selector
// nativo sin salir de la app.
struct RoutePickerView: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.tintColor = .white
        v.activeTintColor = .systemBlue
        v.prioritizesVideoDevices = false
        return v
    }
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

struct ExitBackModifier: ViewModifier {
    let active: Bool
    let action: () -> Void
    func body(content: Content) -> some View {
        if active { content.onExitCommand { action() } } else { content }
    }
}

struct EqualizerView: View {
    let playing: Bool
    var body: some View {
        TimelineView(.animation(minimumInterval: 0.12, paused: !playing)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: 4) {
                ForEach(0..<7, id: \.self) { i in
                    let h = playing
                        ? 10 + 22 * abs(sin(t * 2.2 + Double(i) * 0.9))
                        : 6.0
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color.accentColor)
                        .frame(width: 6, height: h)
                }
            }.frame(height: 36)
        }
    }
}

// Cola editable, reutilizada desde la barra y desde el reproductor.
struct QueueView: View {
    @EnvironmentObject var player: Player
    let onClose: () -> Void
    var body: some View {
        VStack(spacing: 16) {
            Text("Cola de reproducción").font(.title)
            if player.queueItems.isEmpty {
                Text("La cola está vacía.").foregroundStyle(.secondary)
            }
            List {
                ForEach(Array(player.queueItems.enumerated()), id: \.element.id) { i, item in
                    HStack {
                        Button {
                            player.jump(to: i); onClose()
                        } label: {
                            HStack {
                                Text(i == player.currentIndex ? "▶" : "\(i + 1).")
                                VStack(alignment: .leading) {
                                    Text(item.title)
                                    if !item.subtitle.isEmpty {
                                        Text(item.subtitle).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        Spacer()
                        Button("Quitar") { player.removeFromQueue(at: i) }
                    }
                    .listRowBackground(i == player.currentIndex
                        ? Color.accentColor.opacity(0.35)
                        : Color.primary.opacity(0.07))
                }
            }
            Button("Cerrar") { onClose() }
        }
        .padding(60)
        .onExitCommand { onClose() }
    }
}

// Letra de la pista actual: sincronizada tipo karaoke si LRCLIB (vía
// servicio) o Plex la tienen con marcas de tiempo; si no, letra plana.
struct LyricsView: View {
    @EnvironmentObject var player: Player
    @EnvironmentObject var plex: Plex
    let onClose: () -> Void
    @State var lines: [LyricLine] = []
    @State var plain: String?
    @State var loading = true
    var body: some View {
        VStack(spacing: 24) {
            Text(player.title).font(.title)
            if loading {
                WaitingView(label: "Buscando letra…").foregroundStyle(.secondary)
            } else if !lines.isEmpty {
                karaoke
            } else if let plain {
                ScrollView {
                    Text(plain)
                        .font(.title2)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 1100)
                }
            } else {
                Text("No se encontró la letra de esta canción.")
                    .foregroundStyle(.secondary)
            }
            Button("Cerrar") { onClose() }
        }
        .padding(60)
        .onExitCommand { onClose() }
        .task { await load() }
    }
    var karaoke: some View {
        TimelineView(.periodic(from: .now, by: 0.4)) { _ in
            let current = PureLogic.currentLyricIndex(
                lines: lines, elapsed: player.elapsedSeconds())
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 18) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                            Button(line.text.isEmpty ? "♪" : line.text) {
                                player.seekTo(line.time)
                            }
                            .font(i == current ? .largeTitle.bold() : .title2)
                            .foregroundStyle(i == current
                                ? Color.primary : Color.secondary.opacity(0.65))
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 1200)
                            .id(i)
                        }
                    }
                    .padding(.vertical, 220)
                }
                .onChange(of: current) { _, i in
                    if i >= 0 {
                        withAnimation(.easeInOut(duration: 0.35)) {
                            proxy.scrollTo(i, anchor: .center)
                        }
                    }
                }
            }
        }
    }
    func load() async {
        // 1) LRCLIB a través del servicio de casa.
        var comps = URLComponents(string: CleanupAPI.base + "/api/lyrics")
        comps?.queryItems = [
            URLQueryItem(name: "artist", value: player.currentArtist),
            URLQueryItem(name: "title", value: player.title),
            URLQueryItem(name: "album", value: player.currentAlbum),
            URLQueryItem(name: "duration",
                         value: String(Int(player.durationSeconds()))),
        ]
        if let url = comps?.url {
            var req = URLRequest(url: url); req.timeoutInterval = 20
            if let (data, resp) = try? await URLSession.shared.data(for: req),
               (resp as? HTTPURLResponse)?.statusCode == 200,
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if let rows = obj["lines"] as? [[String: Any]] {
                    lines = rows.compactMap { r in
                        guard let t = r["time"] as? Double else { return nil }
                        return LyricLine(time: t, text: r["text"] as? String ?? "")
                    }
                }
                if let p = obj["plain"] as? String, !p.isEmpty { plain = p }
            }
        }
        // 2) Reserva: letra de Plex (plana o LRC si viniera con marcas).
        if lines.isEmpty, plain == nil, let key = player.currentRatingKey,
           let text = await plex.lyrics(ratingKey: key) {
            plain = text
        }
        loading = false
    }
}

// Reproductor a pantalla completa estilo Plexamp (§5.1): carátula grande,
// controles mínimos enfocables y cola accesible. Nunca se apaga solo:
// Player mantiene isIdleTimerDisabled mientras suena.
struct NowPlayingView: View {
    @EnvironmentObject var player: Player
    @Environment(\.dismiss) var dismiss
    @State var showQueue = false
    @State var showLyrics = false
    @FocusState var playFocused: Bool
    var body: some View {
        Group {
            if player.title.isEmpty {
                VStack(spacing: 30) {
                    Text("Nada sonando").font(.largeTitle.bold()).foregroundStyle(.white)
                    Text("Elige música, radio o un podcast y vuelve aquí.")
                        .foregroundStyle(.white.opacity(0.8))
                    Button("Cerrar") { dismiss() }
                }
            } else {
                // En dos columnas: apilado no cabía en la tele y se cortaban
                // la carátula por arriba y los botones por abajo.
                HStack(spacing: 80) {
                    VStack(spacing: 30) {
                        artwork
                        EqualizerView(playing: player.isPlaying)
                    }
                    controls.frame(maxWidth: 1000)
                }
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Con la letra «muy grande» los controles volverían a no caber.
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .background { backdrop }
        .defaultFocus($playFocused, true)
        .onPlayPauseCommand { player.toggle() }
        .onExitCommand { dismiss() }
        .fullScreenCover(isPresented: $showQueue) {
            QueueView { showQueue = false }
        }
        .fullScreenCover(isPresented: $showLyrics) {
            LyricsView { showLyrics = false }
        }
    }
    var controls: some View {
        VStack(alignment: .leading, spacing: 30) {
            VStack(alignment: .leading, spacing: 8) {
                Text(player.title).font(.largeTitle.bold())
                    .foregroundStyle(.white).lineLimit(2)
                    .minimumScaleFactor(0.7)
                Text(player.detailLine)
                    .font(.title2).foregroundStyle(.white.opacity(0.85))
                    .lineLimit(2).minimumScaleFactor(0.7)
                if player.isRadio {
                    Text("📻 Radio en directo").foregroundStyle(.white.opacity(0.8))
                }
            }
            if !player.isRadio {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    let elapsed = player.elapsedSeconds()
                    let duration = player.durationSeconds()
                    VStack(spacing: 8) {
                        if duration > 0 {
                            ProgressView(value: min(elapsed / duration, 1))
                                .tint(.white)
                        }
                        HStack {
                            Text(timeLabel(elapsed))
                            Spacer()
                            if duration > 0 { Text("-" + timeLabel(max(duration - elapsed, 0))) }
                        }
                        .foregroundStyle(.white.opacity(0.85))
                    }
                }
            }
            HStack(spacing: 36) {
                if !player.isRadio {
                    Button { player.toggleShuffle() } label: {
                        Image(systemName: "shuffle")
                    }
                    .font(.title).opacity(player.shuffleOn ? 1 : 0.5)
                    Button { player.previous() } label: { Image(systemName: "backward.fill") }
                        .font(.largeTitle)
                }
                Button { player.toggle() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                }
                .font(.system(size: 60))
                .focused($playFocused)
                if !player.isRadio {
                    Button { player.next() } label: { Image(systemName: "forward.fill") }
                        .font(.largeTitle)
                        // Atenuado, no desactivado: el foco saltaría solo.
                        .opacity(player.hasNext ? 1 : 0.4)
                    Button { player.cycleRepeat() } label: {
                        Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat")
                    }
                    .font(.title).opacity(player.repeatMode == .off ? 0.5 : 1)
                }
            }
            if !player.errorMessage.isEmpty {
                Text(player.errorMessage).foregroundStyle(.white.opacity(0.85))
            } else if player.buffering && player.isPlaying {
                Text("Cargando…").foregroundStyle(.white.opacity(0.85))
            }
            HStack(spacing: 20) {
                RoutePickerView().frame(width: 72, height: 72)
                if !player.isRadio { Button("Cola") { showQueue = true } }
                if player.currentRatingKey != nil || !player.currentArtist.isEmpty {
                    Button("Letra") { showLyrics = true }
                }
                if player.isPodcast {
                    Button("−30 s") { player.seekBy(-30) }
                    Button("+30 s") { player.seekBy(30) }
                    Button("Velocidad \(player.rate == 1 ? "1×" : String(format: "%g×", player.rate))") {
                        player.cycleRate()
                    }
                }
            }
            HStack(spacing: 20) {
                Button("Cerrar") { dismiss() }
                Button("⏹ Parar") { player.stop(); dismiss() }
            }
        }
    }
    // Fondo difuminado de la carátula SOLO en el reproductor.
    var backdrop: some View {
        Color.black
            .overlay {
                if let url = player.currentArtworkURL {
                    CachedAsyncImage(url: url) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFill()
                        } else { Color.black }
                    }
                    .blur(radius: 60)
                    .overlay(Color.black.opacity(0.55))
                }
            }
            .clipped()
            .ignoresSafeArea()
    }
    @ViewBuilder var artwork: some View {
        if let url = player.currentArtworkURL {
            CachedAsyncImage(url: url) { phase in
                // Entera aunque no sea cuadrada: rellenando se cortaban
                // los bordes y el texto de las carátulas.
                if let image = phase.image {
                    image.resizable().scaledToFit().cornerRadius(24)
                } else {
                    artworkPlaceholder.cornerRadius(24)
                }
            }
            .frame(width: 520, height: 520)
            .shadow(radius: 30)
        } else {
            artworkPlaceholder
                .frame(width: 520, height: 520)
                .cornerRadius(24)
        }
    }
    @ViewBuilder var artworkPlaceholder: some View {
        ZStack {
            Color.secondary.opacity(0.35)
            Text(player.isRadio ? "📻" : "🎵").font(.system(size: 180))
        }
    }
    func timeLabel(_ seconds: Double) -> String {
        let s = Int(seconds)
        return "\(s / 60):\(String(format: "%02d", s % 60))"
    }
}

extension View {
    // En tvOS no hay scrollContentBackground; fondo liso del sistema según tema.
    func scrollContentBackgroundHiddenIfAvailable() -> some View { self }

    // Cabecera propia de cada pestaña (título + botón opcional) en lugar
    // del título grande y la barra del sistema: en tvOS 18+ esos flotaban
    // encima de la lista al hacer scroll y se solapaban con el contenido.
    func tabHeader(_ title: String, buttonLabel: String = "Recargar",
                   action: (() -> Void)? = nil) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.title2.bold()).lineLimit(1)
                Spacer()
                if let action {
                    Button(buttonLabel, action: action)
                }
            }
            .padding(.horizontal, 80)
            .padding(.top, 40)
            .focusSection()
            self
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .clipped()
        }
        .toolbar(.hidden, for: .navigationBar)
    }
}

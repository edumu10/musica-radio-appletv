import SwiftUI
import AVFoundation
import AVKit
import UIKit


// Reproductor limpio: sin controles nativos permanentes.
// Los controles propios se muestran al pulsar y se ocultan solos.
struct CleanPlayerView: UIViewRepresentable {
    let player: AVPlayer
    func makeUIView(context: Context) -> PlayerLayerUIView {
        let v = PlayerLayerUIView()
        v.playerLayer.player = player
        v.playerLayer.videoGravity = .resizeAspect
        v.backgroundColor = .black
        return v
    }
    func updateUIView(_ uiView: PlayerLayerUIView, context: Context) {
        if uiView.playerLayer.player !== player { uiView.playerLayer.player = player }
    }
}
final class PlayerLayerUIView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

// Música y Radio para Apple TV: FrameAmp (Plex) + Radio Frame + Vídeos YouTube.
// Se compila en GitHub Actions sin firma y se instala/firma con atvloadly.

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

// Letra de la pista actual si el servidor la tiene.
struct LyricsView: View {
    @EnvironmentObject var player: Player
    @EnvironmentObject var plex: Plex
    let onClose: () -> Void
    @State var text: String?
    @State var loading = true
    var body: some View {
        VStack(spacing: 24) {
            Text(player.title).font(.title)
            if loading {
                Text("Buscando letra…").foregroundStyle(.secondary)
            } else if let text {
                ScrollView {
                    Text(text)
                        .font(.title2)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 1100)
                }
            } else {
                Text("Tu servidor no tiene la letra de esta canción.")
                    .foregroundStyle(.secondary)
            }
            Button("Cerrar") { onClose() }
        }
        .padding(60)
        .onExitCommand { onClose() }
        .task {
            if let key = player.currentRatingKey {
                text = await plex.lyrics(ratingKey: key)
            }
            loading = false
        }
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
    var body: some View {
        ZStack {
            // Fondo difuminado de la carátula SOLO en el reproductor.
            if let url = player.currentArtworkURL {
                CachedAsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else { Color.black }
                }
                .ignoresSafeArea()
                .blur(radius: 60)
                .overlay(Color.black.opacity(0.55).ignoresSafeArea())
            } else {
                Color.black.ignoresSafeArea()
            }
            VStack(spacing: 30) {
                if player.title.isEmpty {
                    Text("Nada sonando").font(.largeTitle.bold()).foregroundStyle(.white)
                    Text("Elige música, radio o un podcast y vuelve aquí.")
                        .foregroundStyle(.white.opacity(0.8))
                } else {
                    artwork
                    VStack(spacing: 8) {
                        Text(player.title).font(.largeTitle.bold())
                            .foregroundStyle(.white).lineLimit(2)
                            .multilineTextAlignment(.center)
                        Text(player.nowPlaying.isEmpty ? player.subtitle : player.nowPlaying)
                            .font(.title2).foregroundStyle(.white.opacity(0.85))
                            .lineLimit(2).multilineTextAlignment(.center)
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
                            .frame(maxWidth: 900)
                        }
                    }
                    HStack(spacing: 36) {
                        Button(player.shuffleOn ? "🔀" : "🔀") { player.toggleShuffle() }
                            .font(.title).opacity(player.shuffleOn ? 1 : 0.55)
                        Button("⏮") { player.previous() }.font(.largeTitle)
                        Button(player.isPlaying ? "⏸" : "▶") { player.toggle() }
                            .font(.system(size: 72))
                        Button("⏭") { player.next() }.font(.largeTitle)
                        Button(player.repeatMode == .one ? "🔂" : "🔁") { player.cycleRepeat() }
                            .font(.title).opacity(player.repeatMode == .off ? 0.55 : 1)
                    }
                    HStack(spacing: 20) {
                        Button("Cola") { showQueue = true }
                        if player.currentRatingKey != nil {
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
                    EqualizerView(playing: player.isPlaying)
                }
                Button("Cerrar") { dismiss() }
            }
            .padding(60)
        }
        .onPlayPauseCommand { player.toggle() }
        .onExitCommand { dismiss() }
        .fullScreenCover(isPresented: $showQueue) {
            QueueView { showQueue = false }
        }
        .fullScreenCover(isPresented: $showLyrics) {
            LyricsView { showLyrics = false }
        }
    }
    @ViewBuilder var artwork: some View {
        if let url = player.currentArtworkURL {
            CachedAsyncImage(url: url) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill()
                } else {
                    artworkPlaceholder
                }
            }
            .frame(width: 520, height: 520)
            .clipped()
            .cornerRadius(24)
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
}

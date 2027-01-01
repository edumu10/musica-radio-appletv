import SwiftUI

// Lo que acompaña a cualquier pantalla de Música y Radio y al lanzador:
// barra de reproducción, temporizador, Deshacer y reproductor completo.
// La barra va EN el layout, debajo del contenido, no superpuesta:
// superpuesta el foco del mando no bajaba hasta ella y «Reproductor»
// era inalcanzable.
struct WithPlayerBar<Content: View>: View {
    @AppStorage("fontScale") var fontScale = "normal"
    @EnvironmentObject var player: Player
    @State var showLyrics = false
    @State var showQueue = false
    @State var showNowPlaying = false
    @ViewBuilder var content: Content

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
                if !player.title.isEmpty {
                    PlayerBar(showLyrics: $showLyrics, showQueue: $showQueue,
                              showNowPlaying: $showNowPlaying)
                        .transition(.move(edge: .bottom)
                            .combined(with: .opacity))
                }
            }
            if let left = player.sleepRemaining {
                VStack {
                    HStack {
                        Spacer()
                        Text("💤 Se para en \(left / 60):\(String(format: "%02d", left % 60))")
                            .font(.headline)
                            .padding(.horizontal, 22).padding(.vertical, 10)
                            .background(Color.black.opacity(0.55), in: Capsule())
                            .foregroundStyle(.white)
                    }
                    Spacer()
                }
                .padding(36)
                .allowsHitTesting(false)
            }
            VStack {
                Spacer()
                UndoBanner()
                    .padding(.bottom, player.title.isEmpty
                             ? 48 : PlayerBar.height + 48)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: player.title.isEmpty)
        .dynamicTypeSize(fontScale == "xlarge" ? .accessibility1 : (fontScale == "large" ? .xxLarge : .xLarge))
        .onPlayPauseCommand { if !player.pausedByVideo { player.toggle() } }
        .fullScreenCover(isPresented: $showNowPlaying) { NowPlayingView() }
        .fullScreenCover(isPresented: $showQueue) {
            QueueView { showQueue = false }
        }
        .fullScreenCover(isPresented: $showLyrics) {
            LyricsView { showLyrics = false }
        }
    }
}

struct PlayerBar: View {
    @EnvironmentObject var player: Player
    @Binding var showLyrics: Bool
    @Binding var showQueue: Bool
    @Binding var showNowPlaying: Bool

    // Una línea: miniatura, título/artista truncados y controles.
    // Altura fija; el resto de acciones vive en el reproductor completo.
    var body: some View {
        HStack(spacing: 20) {
            if let url = player.currentArtworkURL {
                CachedAsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else { Color.secondary.opacity(0.3) }
                }
                .frame(width: 64, height: 64)
                .clipped().cornerRadius(10)
            } else {
                ZStack {
                    Color.secondary.opacity(0.3)
                    Text(player.isRadio ? "📻" : "🎵").font(.title2)
                }
                .frame(width: 64, height: 64).cornerRadius(10)
            }
            Button { showNowPlaying = true } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(player.title)
                        .font(.headline)
                        .lineLimit(1).truncationMode(.tail)
                    Text(barSubtitle)
                        .font(.subheadline).opacity(0.75)
                        .lineLimit(1).truncationMode(.tail)
                }
                .frame(minWidth: 280, maxWidth: 460, alignment: .leading)
            }
            EqualizerView(playing: player.isPlaying)
                .frame(width: 52)
            if let left = player.sleepRemaining {
                Text("💤 \(left / 60):\(String(format: "%02d", left % 60))")
                    .foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 12)
            if !player.isRadio {
                Button { player.previous() } label: { Image(systemName: "backward.fill") }
            }
            Button { player.toggle() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
            }
            .font(.title2)
            .accessibilityLabel(player.isPlaying ? "Pausar" : "Reproducir")
            if !player.isRadio {
                Button { player.next() } label: { Image(systemName: "forward.fill") }
                    .opacity(player.hasNext ? 1 : 0.4)
            }
            if !player.isRadio { Button("Cola") { showQueue = true } }
            if player.currentRatingKey != nil || !player.currentArtist.isEmpty {
                Button("Letra") { showLyrics = true }
            }
            Button("Reproductor") { showNowPlaying = true }
            RoutePickerView().frame(width: 64, height: 64)
            Button("⏹ Parar") { player.stop() }
        }
        .padding(.horizontal, 32)
        .frame(height: PlayerBar.height)
        .background(.ultraThinMaterial)
        .shadow(radius: 18, y: -4)
        .focusSection()
    }
    static let height: CGFloat = 104
    var barSubtitle: String {
        if !player.errorMessage.isEmpty { return "⚠️ " + player.errorMessage }
        if player.buffering && player.isPlaying { return "Cargando…" }
        let base = player.detailLine
        if player.pausedByVideo && !player.isPlaying {
            return base.isEmpty ? "Pausado por el vídeo"
                                : "Pausado por el vídeo · " + base
        }
        return base
    }
}

// La barra de reproducción ya ocupa su sitio en el layout (WithPlayerBar),
// así que no hace falta reservar hueco: queda como modificador vacío por
// compatibilidad con las secciones que lo usan.
struct PlayerBarSpace: ViewModifier {
    func body(content: Content) -> some View { content }
}

extension View {
    func playerBarSpace() -> some View { modifier(PlayerBarSpace()) }
}

import SwiftUI
import AVFoundation
import AVKit
import UIKit

struct ContentView: View {
    @AppStorage("themeMode") var themeMode = "dark"
    @AppStorage("fontScale") var fontScale = "normal"
    @AppStorage("focusMode") var focusMode = false
    @EnvironmentObject var player: Player
    @EnvironmentObject var plex: Plex
    @FocusState private var blackFocused: Bool
    @State var showLyrics = false
    @State var showQueue = false
    @State var showNowPlaying = false
    @State var backupSynced = false
    @Environment(\.scenePhase) var scenePhase
    var body: some View {
        Group {
            if backupSynced {
                mainBody
            } else {
                // Breve espera al arrancar: restaurar la copia de ajustes
                // (tras reinstalación) antes de crear las pestañas.
                VStack(spacing: 24) {
                    ProgressView()
                    Text("Cargando…").foregroundStyle(.secondary)
                }
            }
        }
        .task {
            let result = await SettingsBackup.syncOnLaunch()
            if case .restored = result { player.reloadPreferences() }
            backupSynced = true
            // Subir cambios de ajustes mientras la app está abierta.
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                await SettingsBackup.uploadIfChanged()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background || phase == .inactive {
                Task { await SettingsBackup.uploadIfChanged() }
            }
        }
    }
    var mainBody: some View {
        ZStack {
            LinearGradient(colors: [Color.accentColor.opacity(0.14),
                                    Color.clear, Color.accentColor.opacity(0.06)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .ignoresSafeArea()
            TabView {
                HomeView().tabItem { Label("Inicio", systemImage: "house") }
                // Buscador global: desaparece con el modo sin distracciones.
                if !focusMode {
                    GlobalSearchView().tabItem { Label("Buscar", systemImage: "magnifyingglass") }
                }
                PlexView().tabItem { Label("Música Plex", systemImage: "music.note.list") }
                RadioView().tabItem { Label("Radio", systemImage: "radio") }
                VideosView().tabItem { Label("Vídeos", systemImage: "play.rectangle") }
                YouTubeView().tabItem { Label("YouTube", systemImage: "play.tv") }
                PodcastsView().tabItem { Label("Podcasts", systemImage: "mic") }
                TVView().tabItem { Label("TV", systemImage: "tv") }
                DownloadsView().tabItem { Label("Descargas", systemImage: "arrow.down.circle") }
                SettingsView().tabItem { Label("Ajustes", systemImage: "gearshape") }
            }
            // Barra compacta de altura fija: reserva su espacio abajo
            // (safeAreaInset) y no tapa el contenido de ninguna pestaña.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !player.black && !player.title.isEmpty {
                    playerBar
                }
            }
            if player.black {
                // Pantalla en negro: ◀ ▶ anterior/siguiente sin encender;
                // cualquier otra tecla (OK, menú…) despierta.
                Color.black.ignoresSafeArea()
                    .focusable(true)
                    .focused($blackFocused)
                    .onMoveCommand { direction in
                        switch direction {
                        case .left:
                            if player.isPodcast { player.seekBy(-30) } else { player.previous() }
                        case .right:
                            if player.isPodcast { player.seekBy(30) } else { player.next() }
                        default: player.wake()
                        }
                    }
                    .onTapGesture { player.wake() }
                    .onExitCommand { player.wake() }
                    .onAppear { blackFocused = true }
            }
        }
        .preferredColorScheme(themeMode == "light" ? .light : (themeMode == "dark" ? .dark : nil))
        .dynamicTypeSize(fontScale == "xlarge" ? .xxLarge : (fontScale == "large" ? .xLarge : .large))
        .onPlayPauseCommand { if !player.pausedByVideo { player.toggle() } }
        .fullScreenCover(isPresented: $showNowPlaying) { NowPlayingView() }
        .fullScreenCover(isPresented: $showQueue) {
            QueueView { showQueue = false }
        }
        .fullScreenCover(isPresented: $showLyrics) {
            LyricsView { showLyrics = false }
        }
    }

    // Una línea: miniatura, título/artista truncados y controles.
    // Altura fija; el resto de acciones vive en el reproductor completo.
    var playerBar: some View {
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
                        .font(.subheadline).foregroundStyle(.secondary)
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
            Button("⏮") { player.previous() }
            Button(player.isPlaying ? "⏸" : "▶") { player.toggle() }
                .font(.title2)
            Button("⏭") { player.next() }
            Button("Cola") { showQueue = true }
            if player.currentRatingKey != nil || !player.currentArtist.isEmpty {
                Button("Letra") { showLyrics = true }
            }
            Button("Reproductor") { showNowPlaying = true }
            RoutePickerView().frame(width: 64, height: 64)
            Button("⏹ Parar") { player.stop() }
        }
        .padding(.horizontal, 32)
        .frame(height: 104)
        .background(.ultraThinMaterial)
        .shadow(radius: 18, y: -4)
    }
    var barSubtitle: String {
        let base = player.nowPlaying.isEmpty ? player.subtitle : player.nowPlaying
        if player.pausedByVideo && !player.isPlaying {
            return base.isEmpty ? "Pausado por el vídeo"
                                : "Pausado por el vídeo · " + base
        }
        return base
    }
}

@main
struct MusicaRadioTVApp: App {
    @StateObject var player = Player()
    @StateObject var plex = Plex()
    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(player)
                .environmentObject(plex)
                .onAppear { player.plex = plex }
        }
    }
}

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
            .padding(.bottom, (!player.black && !player.title.isEmpty) ? 120 : 0)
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
            } else if !player.title.isEmpty {
                VStack { Spacer()
                    HStack {
                        EqualizerView(playing: player.isPlaying)
                        Button { showNowPlaying = true } label: {
                            VStack(alignment: .leading) {
                                Text(player.title).font(.headline)
                                Text(player.nowPlaying.isEmpty ? player.subtitle : player.nowPlaying)
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                        if let left = player.sleepRemaining {
                            Text("💤 \(left / 60):\(String(format: "%02d", left % 60))")
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Reproductor") { showNowPlaying = true }
                        if player.currentRatingKey != nil {
                            Button("Letra") { showLyrics = true }
                        }
                        Button(player.repeatMode.label) { player.cycleRepeat() }
                        Button(player.shuffleOn ? "🔀 Sí" : "🔀 No") { player.toggleShuffle() }
                        Button("Cola") { showQueue = true }
                        if player.isPodcast {
                            Button("−30 s") { player.seekBy(-30) }
                            Button("+30 s") { player.seekBy(30) }
                            Button("Velocidad \(player.rate == 1 ? "1×" : String(format: "%g×", player.rate))") {
                                player.cycleRate()
                            }
                        }
                        Button("⏮") { player.previous() }
                        Button(player.isPlaying ? "⏸" : "▶") { player.toggle() }
                        Button("⏭") { player.next() }
                    }.padding().background(.ultraThinMaterial).shadow(radius: 18, y: -4)
                }
            }
        }
        .preferredColorScheme(themeMode == "light" ? .light : (themeMode == "dark" ? .dark : nil))
        .dynamicTypeSize(fontScale == "xlarge" ? .xxLarge : (fontScale == "large" ? .xLarge : .large))
        .onPlayPauseCommand { player.toggle() }
        .fullScreenCover(isPresented: $showNowPlaying) { NowPlayingView() }
        .fullScreenCover(isPresented: $showQueue) {
            QueueView { showQueue = false }
        }
        .fullScreenCover(isPresented: $showLyrics) {
            LyricsView { showLyrics = false }
        }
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

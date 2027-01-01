import SwiftUI
import AVFoundation
import AVKit
import UIKit

struct ContentView: View {
    @AppStorage("themeMode") var themeMode = "dark"
    @AppStorage("fontScale") var fontScale = "normal"
    @AppStorage("focusMode") var focusMode = false
    @AppStorage("groupTabs") var groupTabs = true
    @AppStorage("pinnedTabs") var pinnedTabs = ""
    @AppStorage("hiddenTabs") var hiddenTabs = ""
    @State var usageCounts: [String: Int] = [:]
    @State var moreTab = ""
    @EnvironmentObject var player: Player
    @EnvironmentObject var plex: Plex
    @State var showLyrics = false
    @State var showQueue = false
    @State var showNowPlaying = false
    @State var backupSynced = false
    @State var wasInBackground = false
    @State var newVersion = ""   // Release nueva esperando a que se cierre la app
    @State var selectedTab = "Inicio"
    @State var signingWarning = ""
    @State var panelDegraded = ""
    @State var panelWasDown = false   // ya se avisó de esta caída
    @Environment(\.scenePhase) var scenePhase
    var body: some View {
        Group {
            if backupSynced {
                mainBody
            } else {
                // Breve espera al arrancar: restaurar la copia de ajustes
                // (tras reinstalación) antes de crear las pestañas.
                WaitingView(label: "Cargando tus ajustes…")
                    .foregroundStyle(.secondary)
            }
        }
        .task {
            let result = await SettingsBackup.syncOnLaunch()
            if case .restored = result {
                player.reloadPreferences()
                PodcastLibrary.shared.reload()
            }
            backupSynced = true
            // Al abrir la app: pedir al descargador que busque versión nueva
            // (el panel del Mint la instala en 1-2 min si pasa los tests y no hay descargas).
            Task.detached {
                guard let u = URL(string: CleanupAPI.base + "/api/self-update") else { return }
                var req = URLRequest(url: u); req.httpMethod = "POST"; req.timeoutInterval = 5
                _ = try? await URLSession.shared.data(for: req)
            }
            await checkNewVersion()
            await checkPanelHealth()
            if let usage = await UsageReporter.fetch() {
                usageCounts = usage.tabCounts
            }
            UsageReporter.record(tab: selectedTab)
            // Subir cambios de ajustes mientras la app está abierta y
            // mirar de vez en cuando si ha salido una versión nueva.
            var minutes = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                await SettingsBackup.uploadIfChanged()
                minutes += 1
                if minutes % 5 == 0 { await checkPanelHealth() }
                if minutes % 30 == 0 { await checkNewVersion() }
            }
        }
        // Al cambiar el reparto (uso, Ajustes o copia restaurada), la
        // pestaña abierta puede pasar a «Más» o dejar de existir.
        .onChange(of: [visibleTabs, groupedTabs]) { _, _ in
            let tab = PureLogic.selectedTab(selectedTab, visible: visibleTabs,
                                            grouped: groupedTabs)
            guard tab != selectedTab else { return }
            if tab == "Más" { moreTab = selectedTab }
            selectedTab = tab
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                wasInBackground = true
                player.saveQueueNow()
            }
            if phase == .active, wasInBackground {
                wasInBackground = false
                // Al volver a la app: si al instalarla el panel no respondía,
                // se restaura ahora la copia y se rehacen las pestañas.
                if SettingsBackup.pendingRestore, backupSynced {
                    Task {
                        if case .restored = await SettingsBackup.syncOnLaunch() {
                            backupSynced = false
                            player.reloadPreferences()
                            PodcastLibrary.shared.reload()
                            try? await Task.sleep(nanoseconds: 100_000_000)
                            backupSynced = true
                        }
                    }
                }
            }
            if phase == .background || phase == .inactive {
                Task { await SettingsBackup.uploadIfChanged() }
                // Al cerrarse, el panel reintenta instalar la versión
                // nueva (un solo intento, sin instalaciones en paralelo).
                if !newVersion.isEmpty {
                    Task.detached {
                        guard let u = URL(string: CleanupAPI.base + "/api/app-closed")
                        else { return }
                        var req = URLRequest(url: u)
                        req.httpMethod = "POST"; req.timeoutInterval = 5
                        _ = try? await URLSession.shared.data(for: req)
                    }
                }
            }
        }
    }
    var mainBody: some View {
        ZStack(alignment: .bottom) {
            LinearGradient(colors: [Color.accentColor.opacity(0.14),
                                    Color.clear, Color.accentColor.opacity(0.06)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .ignoresSafeArea()
            // La barra de reproducción va EN el layout, debajo de las
            // pestañas, no superpuesta: superpuesta el foco del mando
            // no bajaba hasta ella y «Reproductor» era inalcanzable.
            // En un VStack, bajar desde cualquier pestaña llega a la
            // barra y subir vuelve al contenido.
            VStack(spacing: 0) {
                TabView(selection: $selectedTab) {
                    ForEach(visibleTabs, id: \.self) { tab in
                        tabContent(tab).tag(tab)
                            .tabItem { Label(tab, systemImage: tabIcon(tab)) }
                    }
                    if !groupedTabs.isEmpty {
                        moreView.tag("Más")
                            .tabItem { Label("Más", systemImage: "ellipsis.circle") }
                    }
                }
                if !player.title.isEmpty {
                    playerBar
                        .transition(.move(edge: .bottom)
                            .combined(with: .opacity))
                }
            }
            // Barra compacta de altura fija encima de todo; cada pestaña
            // deja libre ese hueco abajo (playerBarSpace) para que la barra
            // no tape listas ni fichas.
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
            if !signingWarning.isEmpty || !panelDegraded.isEmpty {
                VStack(spacing: 10) {
                    if !signingWarning.isEmpty {
                        Text(signingWarning)
                            .font(.headline)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28).padding(.vertical, 14)
                            .background(Color.orange.opacity(0.85), in: Capsule())
                            .foregroundStyle(.white)
                    }
                    if !panelDegraded.isEmpty {
                        Text(panelDegraded)
                            .font(.headline)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28).padding(.vertical, 14)
                            .background(Color.red.opacity(0.85), in: Capsule())
                            .foregroundStyle(.white)
                    }
                }
                .frame(maxWidth: 1500)
                .shadow(radius: 12, y: 4)
                .frame(maxHeight: .infinity, alignment: .top)
                .padding(.top, newVersion.isEmpty ? 90 : 170)
                .allowsHitTesting(false)
            }
            if !newVersion.isEmpty {
                // Aviso no enfocable: no roba el mando a la pestaña.
                Text("⬆️ Hay versión nueva (\(newVersion)): cierra la app para instalarla")
                    .font(.headline)
                    .padding(.horizontal, 28).padding(.vertical, 14)
                    .background(.ultraThinMaterial, in: Capsule())
                    .shadow(radius: 12, y: 4)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, 90)
                    .allowsHitTesting(false)
            }
            VStack {
                Spacer()
                UndoBanner()
                    .padding(.bottom, player.title.isEmpty
                             ? 48 : ContentView.playerBarHeight + 48)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: player.title.isEmpty)
        .onChange(of: selectedTab) { _, tab in
            if tab != "Más" { UsageReporter.record(tab: tab) }
        }
        .preferredColorScheme(themeMode == "light" ? .light : (themeMode == "dark" ? .dark : nil))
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


    // Pestañas: las poco usadas se agrupan bajo «Más» según las
    // estadísticas locales; en Ajustes se fijan o se ocultan.
    var allTabs: [String] {
        var tabs = ["Inicio"]
        if !focusMode { tabs.append("Buscar") }
        tabs += ["Música", "Radio", "Vídeos", "YouTube", "TV",
                 "Podcasts", "Descargas", "Ajustes", "Ayuda"]
        return tabs
    }
    var tabGrouping: (visible: [String], grouped: [String]) {
        PureLogic.groupedTabs(all: allTabs, counts: usageCounts,
                              enabled: groupTabs,
                              pinned: pinnedTabs, hidden: hiddenTabs)
    }
    var visibleTabs: [String] { tabGrouping.visible }
    var groupedTabs: [String] { tabGrouping.grouped }
    func tabIcon(_ tab: String) -> String {
        switch tab {
        case "Inicio": return "house"
        case "Buscar": return "magnifyingglass"
        case "Música": return "music.note.list"
        case "Radio": return "radio"
        case "Vídeos": return "play.rectangle"
        case "YouTube": return "play.tv"
        case "TV": return "tv"
        case "Podcasts": return "mic"
        case "Descargas": return "arrow.down.circle"
        case "Ajustes": return "gearshape"
        case "Ayuda": return "questionmark.circle"
        default: return "ellipsis.circle"
        }
    }
    @ViewBuilder func tabContent(_ tab: String) -> some View {
        switch tab {
        case "Buscar": GlobalSearchView()
        case "Música": PlexView()
        case "Radio": RadioView()
        case "Vídeos": VideosView()
        case "YouTube": YouTubeView()
        case "TV": TVView()
        case "Podcasts": PodcastsView()
        case "Descargas": DownloadsView()
        case "Ajustes": SettingsView()
        case "Ayuda": HelpView()
        default: HomeView()
        }
    }
    // «Más»: botones de las pestañas agrupadas y su contenido debajo.
    var moreView: some View {
        VStack(spacing: 0) {
            HStack(spacing: 24) {
                ForEach(groupedTabs, id: \.self) { tab in
                    Button {
                        moreTab = tab
                        UsageReporter.record(tab: tab)
                    } label: {
                        Label(tab, systemImage: tabIcon(tab)).font(.headline)
                    }
                }
                Spacer()
            }
            .padding(.horizontal, 60).padding(.top, 36).padding(.bottom, 8)
            .focusSection()
            tabContent(groupedTabs.contains(moreTab)
                       ? moreTab : (groupedTabs.first ?? "Inicio"))
        }
    }

    // Firma y modo degradado al abrir y cada 5 min: aviso claro si la
    // firma caduca en <48 h sin renovación automática que conste, y si
    // el panel del Mint no responde (radio/TV siguen directas).
    func checkPanelHealth() async {
        let report = await HealthAPI.fetch(plex: nil)
        signingWarning = HealthAPI.signingWarning(
            expiresAt: report.signingExpiresAt,
            autoRenew: report.signingAutoRenew) ?? ""
        guard let error = report.panelError else {
            panelWasDown = false; panelDegraded = ""
            return
        }
        // Un aviso breve por caída: fijo en pantalla molestaba. El estado
        // se puede mirar siempre en Ajustes › Estado de servicios.
        guard !panelWasDown else { return }
        panelWasDown = true
        panelDegraded = PureLogic.panelDegradedMessage(error: error)
        Task {
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            panelDegraded = ""
        }
    }

    // Pregunta al panel si atvloadly ve una Release más nueva que la
    // instalada; si la hay, aviso en pantalla en vez de esperar en
    // silencio a que la instalación se quede colgada con la app abierta.
    func checkNewVersion() async {
        guard let u = URL(string: CleanupAPI.base + "/api/app-update") else { return }
        var req = URLRequest(url: u); req.timeoutInterval = 15
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              obj["update_available"] as? Bool == true,
              let latest = obj["latest"] as? String, !latest.isEmpty
        else { newVersion = ""; return }
        let current = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        newVersion = PureLogic.isNewerVersion(latest: latest, current: current)
            ? latest : ""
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
        .frame(height: ContentView.playerBarHeight)
        .background(.ultraThinMaterial)
        .shadow(radius: 18, y: -4)
        .focusSection()
    }
    static let playerBarHeight: CGFloat = 104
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

// La barra de reproducción ya ocupa su sitio en el layout (VStack en
// ContentView), así que no hace falta reservar hueco: queda como
// modificador vacío por compatibilidad con las pestañas que lo usan.
struct PlayerBarSpace: ViewModifier {
    func body(content: Content) -> some View { content }
}

extension View {
    func playerBarSpace() -> some View { modifier(PlayerBarSpace()) }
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

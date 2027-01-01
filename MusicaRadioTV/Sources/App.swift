import SwiftUI
import AVFoundation
import AVKit
import UIKit

struct ContentView: View {
    @State var openCard: LauncherCard?
    @EnvironmentObject var player: Player
    @State var backupSynced = false
    @State var wasInBackground = false
    @State var newVersion = ""   // Release nueva esperando a que se cierre la app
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
                // (tras reinstalación) antes de crear las secciones.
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
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                wasInBackground = true
                player.saveQueueNow()
            }
            if phase == .active, wasInBackground {
                wasInBackground = false
                // Al volver a la app: si al instalarla el panel no respondía,
                // se restaura ahora la copia y se rehace el lanzador.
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
        ZStack {
            WithPlayerBar { LauncherView(openCard: $openCard) }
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
        }
        // El lanzador es siempre oscuro; cada sección sigue el tema elegido.
        .preferredColorScheme(.dark)
        // A pantalla completa: Atrás navega dentro de la sección y, desde su
        // pantalla principal, la cierra y vuelve a las tarjetas.
        .fullScreenCover(item: $openCard) { card in
            CardContent(card: card)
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

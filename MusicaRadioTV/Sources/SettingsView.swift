import SwiftUI
import AVFoundation
import AVKit
import UIKit

// Ajustes: salud, autoprueba diaria, copia del panel y errores (1.0).
struct SettingsView: View {
    @AppStorage("focusMode") var focusMode = false
    @AppStorage("themeMode") var themeMode = "dark"
    @AppStorage("fontScale") var fontScale = "normal"
    @State var diskText = ""
    @State var backupText = ""
    @State var backupRemoteAt: Double?
    @State var health: [HealthComponent] = []
    @State var healthLoading = false
    @State var signingExpiresAt: Date?
    @State var signingAutoRenew: Bool?
    @State var usage = UsageStats()
    @State var usageText = ""
    @AppStorage("scrubSensitivity") var scrubSensitivity = "normal"
    @AppStorage("pinnedTabs") var pinnedTabs = ""
    @AppStorage("hiddenTabs") var hiddenTabs = ""
    @State var healthCheckedAt: Date?
    @State var panelBackupText = ""
    @State var clientErrors: [String] = []
    @State var autopruebaText = ""
    @State var autopruebaRunning = false
    @EnvironmentObject var plex: Plex
    @EnvironmentObject var player: Player
    @State var server = ""
    @State var token = ""
    @State var ytdlBase = UserDefaults.standard.string(forKey: "ytdlBase") ?? ""
    @State var panelUser = UserDefaults.standard.string(forKey: "panelUser") ?? ""
    @State var panelPass = UserDefaults.standard.string(forKey: "panelPass") ?? ""
    @State var davBase = UserDefaults.standard.string(forKey: "davBase") ?? ""
    @State var davUser = UserDefaults.standard.string(forKey: "davUser") ?? ""
    @State var davPass = UserDefaults.standard.string(forKey: "davPass") ?? ""
    @State var iptvList = UserDefaults.standard.string(forKey: "iptvListURL") ?? ""
    @State var updateRequested = false
    @State var updateInfo = ""
    // El panel del Mint busca versión nueva en GitHub y se actualiza en 1-2 min
    // (mismos pasos que la automática: tests antes de instalar).
    func requestServiceUpdate() async {
        guard let u = URL(string: CleanupAPI.base + "/api/self-update") else { return }
        var req = URLRequest(url: u); req.httpMethod = "POST"; req.timeoutInterval = 10
        guard (try? await URLSession.shared.data(for: req)) != nil else {
            updateInfo = "El descargador no responde."; return
        }
        updateRequested = true
        for _ in 0..<24 {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard let (d, _) = try? await URLSession.shared.data(from: u),
                  let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { continue }
            let log = (o["log"] as? [String] ?? []).last ?? ""
            updateInfo = log
            if (o["requested"] as? Bool) == false && !log.contains("Probando")
                && !log.contains("Buscando") { break }
        }
        updateRequested = false
        if updateInfo.isEmpty {
            updateInfo = "Sin respuesta del panel del Mint: ¿está encendido?"
        }
    }
    // Lo guardado por las tres apps, que comparten un único almacén.
    static func settingsBytes() -> Int {
        guard let id = Bundle.main.bundleIdentifier,
              let all = UserDefaults.standard.persistentDomain(forName: id),
              let data = try? PropertyListSerialization.data(fromPropertyList: all, format: .binary, options: 0)
        else { return 0 }
        return data.count
    }
    var versionText: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "Salón \(v) (\(b))"
    }
    var body: some View {
        NavigationStack {
            Form {
                Section("Versión") {
                    Text(versionText)
                }
                Section("Descargador") {
                    Button(updateRequested ? "Comprobando… (1-2 min)" : "Buscar actualización del descargador") {
                        Task { await requestServiceUpdate() }
                    }
                    if !updateInfo.isEmpty {
                        Text(updateInfo).font(.callout).foregroundStyle(.secondary)
                    }
                }
                Section("Reproducción") {
                    Picker("Velocidad al deslizar el dedo", selection: $scrubSensitivity) {
                        Text("Lenta").tag("slow")
                        Text("Normal").tag("normal")
                        Text("Rápida").tag("fast")
                    }
                    Text("Cuánto avanza el vídeo al deslizar el dedo por el pad del mando.")
                        .foregroundStyle(.secondary)
                }
                Section("Tarjetas del lanzador") {
                    ForEach(PureLogic.configurableTabs, id: \.self) { tab in
                        Toggle(tab, isOn: cardShownBinding(tab))
                    }
                    Text("Apaga las que no uses y dejan de salir en el lanzador y en «Más». Apagar YouTube la quita también de Buscar y de las Novedades de Inicio. No se borra nada, y los canales con descarga automática se siguen descargando.")
                        .foregroundStyle(.secondary)
                }
                Section("Modo sin distracciones") {
                    Toggle("Ocultar buscadores", isOn: $focusMode)
                    Text("Oculta la tarjeta Buscar y los buscadores de cada sección. Se quita con este mismo interruptor.")
                        .foregroundStyle(.secondary)
                }
                Section("Aspecto") {
                    Picker("Tema", selection: $themeMode) {
                        Text("Oscuro").tag("dark")
                        Text("Claro").tag("light")
                        Text("Sistema").tag("system")
                    }
                    Picker("Tamaño de letra", selection: $fontScale) {
                        Text("Normal").tag("normal")
                        Text("Grande").tag("large")
                        Text("Muy grande").tag("xlarge")
                    }
                }
                Section("Estado de servicios") {
                    Button(healthLoading ? "Comprobando…" : "Comprobar ahora") {
                        Task { await checkHealth() }
                    }
                    .disabled(healthLoading)
                    if health.isEmpty && !healthLoading {
                        Text("Semáforo del panel del Mint, Plex, discos, copia, caché, autoprueba diaria y yt-dlp.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(health) { component in
                        HStack(spacing: 16) {
                            Circle()
                                .fill(component.state == .ok ? Color.green
                                      : (component.state == .error ? Color.red : Color.gray))
                                .frame(width: 22, height: 22)
                            Text(component.label).layoutPriority(1)
                            Spacer()
                            Text(component.detail)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.trailing)
                                .lineLimit(3)
                        }
                    }
                    if let signingExpiresAt {
                        let days = Int(signingExpiresAt.timeIntervalSinceNow / 86_400)
                        Text("Firma de la app: caduca el "
                             + signingExpiresAt.formatted(
                                date: .abbreviated, time: .shortened)
                             + " (quedan \(max(days, 0)) días, "
                             + (signingAutoRenew == true
                                ? "renovación automática)"
                                : "renovación automática no consta)"))
                            .foregroundStyle(days <= 1 && signingAutoRenew != true
                                             ? Color.red : Color.secondary)
                        if let warning = HealthAPI.signingWarning(
                            expiresAt: signingExpiresAt,
                            autoRenew: signingAutoRenew) {
                            Text(warning).foregroundStyle(.orange)
                        }
                    }
                    if let healthCheckedAt {
                        Text("Comprobado a las " + healthCheckedAt.formatted(
                            date: .omitted, time: .shortened))
                            .foregroundStyle(.secondary)
                    }
                }
                Section("Estadísticas de uso") {
                    Text("El registro se guarda solo en el panel del Mint, en casa; no se envía fuera. Sirve para ver qué secciones usas más.")
                        .foregroundStyle(.secondary)
                    Button("Actualizar estadísticas") {
                        Task { await loadUsage() }
                    }
                    if usage.total == 0 {
                        Text(usageText.isEmpty
                             ? "Todavía no hay uso registrado."
                             : usageText)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Secciones más usadas").font(.headline)
                        ForEach(usage.tabs.prefix(10)) { row in
                            HStack {
                                Text(row.name)
                                Spacer()
                                Text("\(row.count)").foregroundStyle(.secondary)
                            }
                        }
                        if !usage.channels.isEmpty {
                            Text("Canales más usados").font(.headline)
                            ForEach(usage.channels.prefix(10)) { row in
                                HStack {
                                    Text(row.name).lineLimit(1)
                                    Spacer()
                                    Text("\(row.count)").foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                Section("Copia del panel del Mint") {
                    Button("Hacer copia ahora") { Task { await makePanelBackup() } }
                    if !panelBackupText.isEmpty {
                        Text(panelBackupText).foregroundStyle(.secondary)
                    }
                    Text("Copia diaria de ajustes y configuración en el disco del router, fuera del Mint. Sin contraseñas ni token de Real-Debrid: al restaurar se conservan los del panel.")
                        .foregroundStyle(.secondary)
                }
                Section("Autoprueba diaria") {
                    Button(autopruebaRunning ? "Autoprueba en marcha…"
                           : "Ejecutar autoprueba ahora") {
                        Task { await runAutoprueba() }
                    }
                    .disabled(autopruebaRunning)
                    if !autopruebaText.isEmpty {
                        Text(autopruebaText).foregroundStyle(.secondary)
                    }
                    Text("Cada día el panel se prueba solo con un vídeo corto: búsqueda, reproducción y descarga pequeña. Lo de prueba se borra; si algo falla, sale en el semáforo y en Últimos errores.")
                        .foregroundStyle(.secondary)
                }
                Section("Últimos errores de la app") {
                    Button("Actualizar errores") { Task { await loadClientErrors() } }
                    if clientErrors.isEmpty {
                        Text("Sin errores registrados.").foregroundStyle(.secondary)
                    }
                    ForEach(clientErrors, id: \.self) { line in
                        Text(line).font(.callout)
                    }
                }
                Section("Disco del router") {
                    Button("Ver espacio y tamaño de vídeos") { Task { await loadDiskStats() } }
                    if !diskText.isEmpty { Text(diskText) }
                }
                Section("Limpiar disco") {
                    NavigationLink("Limpiar vistos") { WatchedCleanupView() }
                    NavigationLink("Buscar duplicados") { DuplicatesView() }
                    Text("Primero ves la lista y eliges; el borrado pide confirmación y solo toca la carpeta de vídeos.")
                        .foregroundStyle(.secondary)
                }
                Section("Espacio de ajustes") {
                    let size = PureLogic.settingsSizeText(bytes: Self.settingsBytes())
                    Label(size.text, systemImage: size.isWarning ? "exclamationmark.triangle.fill" : "internaldrive")
                        .foregroundStyle(size.isWarning ? Color.orange : Color.primary)
                    Text("Lo que ocupan juntos los ajustes y listas de FooTube, Butaca, Música y Radio.")
                        .foregroundStyle(.secondary)
                }
                Section("Copia de configuración") {
                    Button("Guardar copia en el descargador") { Task { await saveBackup() } }
                    Button("Restaurar copia") { Task { await restoreBackup() } }
                    if !backupText.isEmpty { Text(backupText).foregroundStyle(.secondary) }
                    if let backupRemoteAt {
                        Text("Copia en el descargador: " + Self.dateText(backupRemoteAt))
                            .foregroundStyle(.secondary)
                    }
                    if let ts = UserDefaults.standard.object(
                        forKey: SettingsBackup.lastUploadedKey) as? Double {
                        Text("Última copia automática subida: " + Self.dateText(ts))
                            .foregroundStyle(.secondary)
                    }
                    if let ts = UserDefaults.standard.object(
                        forKey: SettingsBackup.lastRestoredKey) as? Double {
                        Text("Restaurada automáticamente: " + Self.dateText(ts))
                            .foregroundStyle(.secondary)
                    }
                    Text("La copia se sube sola al abrir y al cambiar ajustes, y se restaura sola tras reinstalar. Guarda favoritas, ver después, historial, por dónde ibas en cada vídeo y podcast, y ajustes. No incluye contraseñas ni el token de Plex.")
                        .foregroundStyle(.secondary)
                }
                Section("Temporizador de apagado") {
                    HStack {
                        Button("No") { player.setSleep(minutes: nil) }
                        Button("15 min") { player.setSleep(minutes: 15) }
                        Button("30 min") { player.setSleep(minutes: 30) }
                        Button("60 min") { player.setSleep(minutes: 60) }
                    }
                    if let left = player.sleepRemaining {
                        Text("Se parará en \(left / 60):\(String(format: "%02d", left % 60))")
                            .foregroundStyle(.secondary)
                    }
                }
                Section("Descargador (panel del Mint)") {
                    TextField(PureLogic.defaultServiceBase, text: $ytdlBase)
                    TextField("Usuario del panel (si tiene)", text: $panelUser)
                    SecureField("Clave del panel (si tiene)", text: $panelPass)
                    Button("Guardar descargador") {
                        UserDefaults.standard.set(ytdlBase, forKey: "ytdlBase")
                        UserDefaults.standard.set(panelUser, forKey: "panelUser")
                        UserDefaults.standard.set(panelPass, forKey: "panelPass")
                    }
                    Text("El usuario y la clave solo hacen falta para borrar vídeos, si el panel tiene clave puesta.")
                        .foregroundStyle(.secondary)
                }
                Section("Vídeos WebDAV (disco del router)") {
                    TextField("http://192.168.8.1:6008/disk1_part1/Videos/Youtube/", text: $davBase)
                    TextField("Usuario (si pide)", text: $davUser)
                    SecureField("Contraseña (si pide)", text: $davPass)
                    Button("Guardar WebDAV") {
                        UserDefaults.standard.set(davBase, forKey: "davBase")
                        UserDefaults.standard.set(davUser, forKey: "davUser")
                        UserDefaults.standard.set(davPass, forKey: "davPass")
                    }
                }
                Section("TV TDT (lista M3U)") {
                    TextField("https://www.tdtchannels.com/lists/tv.m3u8", text: $iptvList)
                    Button("Guardar lista TV") {
                        UserDefaults.standard.set(iptvList, forKey: "iptvListURL")
                    }
                    Text("Vacío = lista TDTChannels de siempre. Los favoritos y el último canal se guardan en la app.")
                        .foregroundStyle(.secondary)
                }
                Section("Plex manual") {
                    TextField("IP del servidor, ej. 192.168.8.50", text: $server)
                    TextField("Token (solo si no enlazaste con código)", text: $token)
                    Button("Guardar conexión") { plex.saveManual(server: server, token: token) }
                    if plex.connected { Text("Conectado: \(plex.serverURL)") }
                }
            }
            .tabHeader("Ajustes")
            .task {
                await checkHealth()
                await loadUsage()
                await loadPanelBackup()
                await loadAutoprueba()
                await loadClientErrors()
                let remote = await SettingsBackup.fetchRemote()
                backupRemoteAt = remote?["saved_at"] as? Double
            }
        }
    }
    func loadUsage() async {
        if let fresh = await UsageReporter.fetch() {
            usage = fresh
            usageText = ""
        } else {
            usageText = "El panel del Mint no responde: sin estadísticas ahora."
        }
    }
    func loadPanelBackup() async {
        guard let u = URL(string: CleanupAPI.base + "/api/panel-backup"),
              let (d, _) = try? await URLSession.shared.data(from: u),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
        else { panelBackupText = "El panel no responde."; return }
        if (o["ok"] as? Bool) == true {
            panelBackupText = "Última copia: " + ((o["fecha"] as? String) ?? "?")
                + " · \(o["copias"] as? Int ?? 0) guardadas en el disco del router."
        } else {
            panelBackupText = (o["error"] as? String) ?? "Sin copia todavía."
        }
    }
    func makePanelBackup() async {
        panelBackupText = "Haciendo copia…"
        guard let u = URL(string: CleanupAPI.base + "/api/panel-backup") else { return }
        var req = URLRequest(url: u); req.httpMethod = "POST"; req.timeoutInterval = 30
        if let (d, _) = try? await URLSession.shared.data(for: req),
           let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
           (o["ok"] as? Bool) == true {
            panelBackupText = "Copia hecha: " + ((o["archivo"] as? String) ?? "")
        } else {
            panelBackupText = "No se pudo hacer la copia. Mira el semáforo de arriba."
            ClientLog.report(tab: "Ajustes", category: "red",
                             message: "No se pudo hacer la copia del panel")
        }
        await checkHealth()
    }
    func loadAutoprueba() async {
        guard let u = URL(string: CleanupAPI.base + "/api/autoprueba"),
              let (d, _) = try? await URLSession.shared.data(from: u),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
        else { autopruebaText = "El panel no responde."; return }
        autopruebaRunning = (o["running"] as? Bool) ?? false
        autopruebaText = (o["detail"] as? String) ?? ""
    }
    func runAutoprueba() async {
        autopruebaRunning = true
        autopruebaText = "Autoprueba en marcha: búsqueda, reproducción y descarga…"
        guard let u = URL(string: CleanupAPI.base + "/api/autoprueba") else {
            autopruebaRunning = false; return
        }
        var req = URLRequest(url: u); req.httpMethod = "POST"
        req.timeoutInterval = 15
        _ = try? await URLSession.shared.data(for: req)
        for _ in 0..<60 {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            await loadAutoprueba()
            if !autopruebaRunning { break }
        }
        autopruebaRunning = false
        await checkHealth()
        await loadClientErrors()
    }
    func loadClientErrors() async {
        guard let u = URL(string: CleanupAPI.base + "/api/client-log?limit=8"),
              let (d, _) = try? await URLSession.shared.data(from: u),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let rows = o["entries"] as? [[String: Any]] else { return }
        clientErrors = rows.map { e in
            let when = ((e["received_at"] as? String) ?? "").prefix(16)
                .replacingOccurrences(of: "T", with: " ")
            return "\(when) · \(e["tab"] as? String ?? "") · \(e["message"] as? String ?? "")"
        }
    }
    func checkHealth() async {
        healthLoading = true
        let report = await HealthAPI.fetch(plex: plex)
        health = report.components
        signingExpiresAt = report.signingExpiresAt
        signingAutoRenew = report.signingAutoRenew
        healthCheckedAt = report.checkedAt
        healthLoading = false
    }
    var ytdl: String {
        PureLogic.serviceBase(raw: UserDefaults.standard.string(forKey: "ytdlBase"),
                              fallback: PureLogic.defaultServiceBase)
    }
    func gb(_ bytes: Double) -> String {
        String(format: "%.1f GB", bytes / 1_000_000_000).replacingOccurrences(of: ".", with: ",")
    }
    func loadDiskStats() async {
        diskText = "Consultando el disco…"
        guard let u = URL(string: ytdl + "/api/diskstats"),
              let (data, _) = try? await URLSession.shared.data(from: u),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            diskText = "El ordenador de casa no responde. Inténtalo otra vez."
            return
        }
        if let e = o["error"] as? String, o["videos_files"] == nil {
            diskText = e; return
        }
        var lines: [String] = []
        if let free = o["free_bytes"] as? Double {
            lines.append("Libre: \(gb(free))")
            if let total = o["total_bytes"] as? Double {
                lines.append("Total: \(gb(total))")
            }
        }
        if let files = o["videos_files"] as? Int, let size = o["videos_bytes"] as? Double {
            lines.append("Carpeta de vídeos: \(files) archivos, \(gb(size))")
        }
        if let note = o["note"] as? String { lines.append(note) }
        if let e = o["error"] as? String { lines.append(e) }
        diskText = lines.isEmpty ? "Sin datos del disco." : lines.joined(separator: "\n")
    }
    static func dateText(_ ts: Double) -> String {
        let f = DateFormatter(); f.dateStyle = .short; f.timeStyle = .short
        return f.string(from: Date(timeIntervalSince1970: ts))
    }
    func cardShownBinding(_ tab: String) -> Binding<Bool> {
        Binding(
            get: { PureLogic.tabMode(tab, pinned: pinnedTabs, hidden: hiddenTabs) != .hidden },
            set: { shown in
                let lists = PureLogic.settingTabMode(tab, to: shown ? .automatic : .hidden,
                                                     pinned: pinnedTabs, hidden: hiddenTabs)
                pinnedTabs = lists.pinned
                hiddenTabs = lists.hidden
            })
    }
    func saveBackup() async {
        backupText = "Guardando copia…"
        if let ts = await SettingsBackup.upload() {
            backupRemoteAt = ts
            backupText = "Copia guardada el " + Self.dateText(ts)
        } else {
            backupText = "No se pudo guardar. ¿Responde el descargador en \(ytdl)?"
            ClientLog.report(tab: "Ajustes", category: "red",
                             message: "No se pudo guardar la copia de configuración")
        }
    }
    func restoreBackup() async {
        backupText = "Buscando copia…"
        guard let o = await SettingsBackup.fetchRemote() else {
            backupText = "Todavía no hay copia guardada. Revisa el ordenador de casa."
            return
        }
        SettingsBackup.apply(o)
        focusMode = UserDefaults.standard.bool(forKey: "focusMode")
        themeMode = UserDefaults.standard.string(forKey: "themeMode") ?? themeMode
        fontScale = UserDefaults.standard.string(forKey: "fontScale") ?? fontScale
        var when = ""
        if let ts = o["saved_at"] as? Double {
            backupRemoteAt = ts
            when = " del " + Self.dateText(ts)
        }
        backupText = "Copia restaurada\(when). Cierra la app del todo y reábrela para verlo todo."
    }
}

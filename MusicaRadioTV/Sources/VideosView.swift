import SwiftUI
import AVFoundation
import AVKit
import UIKit

struct VideosView: View {
    @AppStorage("focusMode") var focusMode = false
    @State var path: [DavEntry] = []
    @State var entries: [DavEntry] = []
    @State var loading = false
    @State var playing: DavEntry?
    @State var siblings: [DavEntry] = []
    @State var query = ""
    @State var searchResults: [DavEntry] = []
    @State var searching = false
    @State var continueItems: [ContinueItem] = SharedStore.continueItems()
    @State var newVideos: [DavEntry] = []
    @State var serviceVideos: [DavEntry] = []
    @State var loadNote = ""
    @State var ytNew: [YTResult] = []
    @State var openChannel: String?
    @State var lastChannel: String?
    // Panel de detalle a la derecha: sigue al vídeo enfocado en la lista.
    @FocusState var focusedVideoID: String?
    @FocusState var focusedContinueID: String?
    @State var detailVideo: DavEntry?
    @State var descriptionText = ""
    @State var descriptionNote = ""
    @State var descriptionLoading = false
    @State var descriptionCache: [String: String] = [:]
    // Lectura de la descripción: ▶ entra en la ficha, ▲ ▼ la desplaza
    // por trozos y ◀ vuelve a la lista sin perder el vídeo.
    @FocusState var descriptionFocused: Bool
    @State var descChunkIndex = 0
    let videoExt = ["mp4", "m4v", "mov", "mkv", "webm", "avi"]
    var channels: [String] {
        Array(Set(serviceVideos.map { $0.channel })).sorted()
    }
    var currentURL: URL {
        if let last = path.last { return WebDAV.absolute(last) }
        return URL(string: WebDAV.base)!
    }
    func goBack() {
        if openChannel != nil {
            openChannel = nil
        } else if !path.isEmpty {
            path.removeLast()
            Task { await load() }
        }
    }
    var inFolder: Bool { openChannel != nil || !path.isEmpty }
    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 14) {
            // Cabecera propia (sin título grande del sistema): no se monta
            // sobre la lista ni queda debajo de la barra de pestañas.
            HStack(alignment: .firstTextBaseline, spacing: 24) {
                Text(openChannel ?? path.last?.name ?? "Vídeos")
                    .font(.title2.bold())
                    .lineLimit(1)
                if let openChannel {
                    Text("\(serviceVideos.filter { $0.channel == openChannel }.count) vídeos")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Recargar") { Task { await load() } }
            }
            .padding(.horizontal, 24)
            HStack(alignment: .top, spacing: 28) {
            List {
                if !newVideos.isEmpty && path.isEmpty && openChannel == nil {
                    Section("🆕 \(newVideos.count) vídeos nuevos") {
                        ForEach(newVideos) { e in entryRow(e) }
                    }
                }
                if !focusMode && openChannel == nil && path.isEmpty {
                Section("Buscar") {
                    TextField("Canal o título", text: $query)
                        .onSubmit { Task { await search() } }
                    if searching { WaitingView(label: "Buscando en tus vídeos…") }
                    if !searchResults.isEmpty {
                        Button("Limpiar búsqueda") { searchResults = []; query = "" }
                        ForEach(searchResults) { e in entryRow(e) }
                    }
                }
                }
                if path.isEmpty && openChannel == nil && !continueItems.isEmpty && searchResults.isEmpty {
                    Section("Continuar viendo") {
                        ForEach(continueItems) { item in
                            Button {
                                let entry = DavEntry(id: item.id, name: item.name, isDir: false,
                                                     relPath: item.id.hasPrefix("http") || item.id.hasPrefix("/") ? "" : item.id)
                                siblings = [entry]
                                playing = entry
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(PureLogic.cleanVideoTitle(name: item.name))
                                        .lineLimit(2)
                                    if item.duration > 0 {
                                        ProgressView(value: min(item.position / item.duration, 1))
                                    }
                                    Text("▶ seguir en \(Int(item.position) / 60) min")
                                        .opacity(0.7)
                                }
                            }
                            .focused($focusedContinueID, equals: item.id)
                        }
                    }
                }
                if !path.isEmpty {
                    Button("‹ Volver") { goBack() }
                }
                if loading { WaitingView(label: "Cargando tus vídeos…") }
                if !loadNote.isEmpty && path.isEmpty {
                    Text(loadNote).foregroundStyle(.secondary)
                }
                if path.isEmpty && !serviceVideos.isEmpty && searchResults.isEmpty {
                    if let openChannel {
                        Button("‹ Volver a canales") { goBack() }
                        Section(openChannel) {
                            ForEach(serviceVideos.filter { $0.channel == openChannel }) { e in
                                entryRow(e)
                            }
                        }
                    } else {
                        Section("Canales") {
                            ForEach(channels, id: \.self) { channel in
                                Button {
                                    lastChannel = channel
                                    openChannel = channel
                                } label: {
                                    HStack {
                                        Text("📁 \(channel)")
                                        Spacer()
                                        Text("\(serviceVideos.filter { $0.channel == channel }.count) vídeos")
                                            .opacity(0.7)
                                    }
                                }
                                .id("channel:" + channel)
                            }
                        }
                    }
                } else {
                    if entries.isEmpty && !loading && serviceVideos.isEmpty {
                        Text("Sin vídeos o sin acceso. Revisa que el descargador de casa "
                             + "responde y que el disco está configurado en su página.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(entries) { e in entryRow(e) }
                }
            }
            .frame(maxWidth: .infinity)
            .clipped()   // las filas no asoman por encima de la cabecera
            detailPanel
                .frame(width: 840)
                .frame(maxHeight: .infinity)
            }
            .padding(.horizontal, 24)
            }
            .padding(.top, 40)
            .toolbar(.hidden, for: .navigationBar)
            .modifier(ExitBackModifier(active: inFolder) { goBack() })
            .onChange(of: focusedVideoID) { _, id in
                guard let id else { return }
                let all = serviceVideos + searchResults + newVideos + entries
                if let e = all.first(where: { $0.id == id }) { detailVideo = e }
            }
            .onChange(of: focusedContinueID) { _, id in
                guard let id,
                      let item = continueItems.first(where: { $0.id == id })
                else { return }
                detailVideo = serviceVideos.first(where: { $0.id == id })
                    ?? DavEntry(id: item.id, name: item.name, isDir: false,
                                relPath: item.id.hasPrefix("http") || item.id.hasPrefix("/") ? "" : item.id,
                                servicePosition: item.position,
                                serviceDuration: item.duration)
            }
            .onChange(of: detailVideo?.id) { _, _ in
                descChunkIndex = 0
                if let e = detailVideo { Task { await loadDescription(e) } }
            }
            .onChange(of: openChannel) { _, v in
                if let v, let first = serviceVideos.first(where: { $0.channel == v }) {
                    detailVideo = first
                }
                if v == nil, let lastChannel {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        proxy.scrollTo("channel:" + lastChannel, anchor: .center)
                    }
                }
            }
            .task { await load() }
            .fullScreenCover(item: $playing) { video in
                VideoPlayerView(entry: video, siblings: siblings) { next in
                    playing = next
                }
                .id(video.id)
            }
            }
        }
    }

    // Panel a la derecha de la lista: miniatura, datos y descripción
    // completa del vídeo enfocado. Fondo liso, sin carátula de fondo.
    @ViewBuilder var detailPanel: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let e = detailVideo {
                // Miniatura pequeña con los datos al lado: deja casi todo
                // el alto del panel para la descripción.
                HStack(alignment: .top, spacing: 20) {
                    CachedAsyncImage(url: e.thumbnailURL) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFill()
                        } else {
                            ZStack {
                                Color.gray.opacity(0.25)
                                Image(systemName: "play.rectangle")
                                    .font(.system(size: 48))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .frame(width: 220, height: 124)
                    .clipped()
                    .cornerRadius(12)
                    VStack(alignment: .leading, spacing: 6) {
                        if !e.channel.isEmpty {
                            Text(e.channel).font(.headline)
                                .foregroundStyle(.primary.opacity(0.8))
                        }
                        if let date = Self.prettyDate(e.modified) {
                            Text(date).foregroundStyle(.secondary)
                        }
                        if e.serviceDuration > 0 {
                            Text(Self.prettyDuration(e.serviceDuration))
                                .foregroundStyle(.secondary)
                        }
                        if e.isWatched {
                            Text("✓ Visto").foregroundStyle(.secondary)
                        } else if let frac = e.progressFraction {
                            Text("▶ Vas por el \(Int(frac * 100)) %")
                                .foregroundStyle(.secondary)
                            ProgressView(value: frac)
                        }
                    }
                    .font(.headline)
                }
                Text(PureLogic.cleanVideoTitle(name: e.name, channel: e.channel))
                    .font(.title2.bold())
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .fixedSize(horizontal: false, vertical: true)
                Divider()
                if descriptionLoading {
                    WaitingView(label: "Cargando descripción…")
                        .foregroundStyle(.secondary)
                } else if !descriptionText.isEmpty {
                    descriptionReader
                } else {
                    Text(descriptionNote.isEmpty
                         ? "Sin descripción junto a este vídeo."
                         : descriptionNote)
                        .foregroundStyle(.secondary)
                }
            } else {
                Spacer()
                Image(systemName: "play.rectangle")
                    .font(.system(size: 72))
                    .foregroundStyle(.secondary)
                Text("Selecciona un vídeo y aquí verás su descripción.")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                Spacer()
            }
        }
        .padding(24)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(.ultraThinMaterial)
        .cornerRadius(20)
    }
    // Descripción desplazable de verdad: el contenedor es enfocable
    // (▶ desde la lista entra aquí), ▲ ▼ desplaza por trozos con
    // ScrollViewReader y ◀ devuelve el foco al vídeo de la lista.
    // Antes el ScrollView llevaba .focusable(true) pero el foco nunca
    // salía de la lista y las flechas no hacían nada.
    @ViewBuilder var descriptionReader: some View {
        let chunks = PureLogic.descriptionChunks(descriptionText)
        VStack(alignment: .leading, spacing: 10) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        ForEach(Array(chunks.enumerated()), id: \.offset) { i, chunk in
                            Text(chunk)
                                .font(.system(size: 36))
                                .lineSpacing(14)
                                .foregroundStyle(.primary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(i)
                        }
                    }
                    .padding(28)
                }
                .onChange(of: descChunkIndex) { _, i in
                    withAnimation(.easeInOut(duration: 0.3)) {
                        proxy.scrollTo(i, anchor: .top)
                    }
                }
                .onChange(of: descriptionText) { _, _ in
                    descChunkIndex = 0
                    proxy.scrollTo(0, anchor: .top)
                }
            }
            .frame(minHeight: 220, maxHeight: .infinity)
            .layoutPriority(1)
            .background(Color.primary.opacity(0.12))
            .cornerRadius(16)
            .overlay(
                RoundedRectangle(cornerRadius: 16)
                    .stroke(descriptionFocused
                            ? Color.accentColor : Color.clear,
                            lineWidth: 4))
            Text(descriptionFocused
                 ? "▲ ▼ para leerla entera · ◀ volver a la lista"
                 : "▶ para leer la descripción entera")
                .font(.headline)
                .foregroundStyle(descriptionFocused
                                 ? Color.primary : Color.secondary)
        }
        .focusable(true)
        .focused($descriptionFocused)
        .focusSection()
        .onMoveCommand { direction in
            switch direction {
            case .down:
                descChunkIndex = min(descChunkIndex + 1,
                                     max(0, chunks.count - 1))
            case .up:
                descChunkIndex = max(descChunkIndex - 1, 0)
            case .left:
                descriptionFocused = false
                if let id = detailVideo?.id { focusedVideoID = id }
            default:
                break
            }
        }
    }
    static func prettyDate(_ raw: String) -> String? {
        guard !raw.isEmpty else { return nil }
        let inFmt = DateFormatter()
        inFmt.locale = Locale(identifier: "en_US_POSIX")
        inFmt.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let date = inFmt.date(from: raw) else { return raw }
        let outFmt = DateFormatter()
        outFmt.locale = Locale(identifier: "es_ES")
        outFmt.dateStyle = .medium
        outFmt.timeStyle = .none
        return outFmt.string(from: date)
    }
    static func prettyDuration(_ seconds: Double) -> String {
        let total = Int(seconds)
        let h = total / 3600, m = (total % 3600) / 60, sec = total % 60
        return h > 0 ? "\(h) h \(m) min" : "\(m) min \(sec) s"
    }
    // Descripción del vídeo enfocado: del servicio de casa si viene de
    // ahí; si no, el .txt/.description junto al vídeo por WebDAV.
    func loadDescription(_ e: DavEntry) async {
        if let cached = descriptionCache[e.id] {
            descriptionText = cached
            descriptionNote = ""
            descriptionLoading = false
            return
        }
        descriptionText = ""
        descriptionNote = ""
        descriptionLoading = true
        // Pequeña espera: al recorrer la lista no se pide cada vídeo.
        try? await Task.sleep(nanoseconds: 250_000_000)
        guard detailVideo?.id == e.id else { return }
        var text = ""
        var note = ""
        if !e.relPath.isEmpty,
           var comps = URLComponents(string: CleanupAPI.base + "/api/videos/description") {
            comps.queryItems = [URLQueryItem(name: "path", value: e.relPath)]
            if let url = comps.url,
               let (data, resp) = try? await URLSession.shared.data(from: url) {
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                if code == 200 {
                    text = (obj?["description"] as? String) ?? ""
                } else if code != 404 {
                    note = (obj?["error"] as? String)
                        ?? "No se pudo cargar la descripción."
                }
            } else {
                note = "El descargador de casa no responde."
            }
        } else {
            let stem = (WebDAV.absolute(e).absoluteString as NSString)
                .deletingPathExtension
            for suffix in [".txt", ".description"] {
                guard let url = URL(string: stem + suffix) else { continue }
                let req = WebDAV.request(url, method: "GET")
                if let (data, resp) = try? await URLSession.shared.data(for: req),
                   (resp as? HTTPURLResponse)?.statusCode == 200,
                   let t = String(data: data, encoding: .utf8),
                   !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    text = t.trimmingCharacters(in: .whitespacesAndNewlines)
                    break
                }
            }
        }
        guard detailVideo?.id == e.id else { return }
        descriptionLoading = false
        if !text.isEmpty {
            descriptionCache[e.id] = text
            descriptionText = text
        } else {
            descriptionNote = note
        }
    }

    @ViewBuilder func entryRow(_ e: DavEntry) -> some View {
        if e.isDir {
            Button("📁 \(e.name)") {
                searchResults = []
                path.append(e)
                Task { await load() }
            }
        } else if videoExt.contains((e.name as NSString).pathExtension.lowercased()) {
            Button {
                if !e.relPath.isEmpty {
                    siblings = serviceVideos.filter { $0.channel == e.channel }
                } else {
                    siblings = entries.filter {
                        !$0.isDir && videoExt.contains(($0.name as NSString).pathExtension.lowercased())
                    }
                }
                if !siblings.contains(e) { siblings = [e] }
                playing = e
            } label: {
                HStack {
                    Text(PureLogic.cleanVideoTitle(name: e.name, channel: e.channel))
                        .lineLimit(2)
                    Spacer()
                    if e.isWatched {
                        Text("✓ visto").opacity(0.7)
                    } else if UserDefaults.standard.double(forKey: "pos:" + e.id) > 5 {
                        Text("▶ seguir").opacity(0.7)
                    }
                }
            }
            .focused($focusedVideoID, equals: e.id)
            // Mantener pulsado OK: acciones rápidas sin abrir el vídeo.
            .contextMenu {
                Button(e.isWatched ? "Marcar no visto" : "✓ Marcar visto") {
                    let was = UserDefaults.standard.bool(forKey: "watched:" + e.id)
                    UserDefaults.standard.set(!e.isWatched, forKey: "watched:" + e.id)
                    UndoCenter.shared.show(
                        PureLogic.undoMessage("marca de visto: " + PureLogic.cleanVideoTitle(name: e.name, channel: e.channel))) {
                        UserDefaults.standard.set(was, forKey: "watched:" + e.id)
                    }
                }
                if continueItems.contains(where: { $0.id == e.id }) {
                    Button("Quitar de Continuar viendo") {
                        let saved = continueItems.first { $0.id == e.id }
                        SharedStore.removeContinue(id: e.id)
                        continueItems = SharedStore.continueItems()
                        if let saved {
                            UndoCenter.shared.show(
                                PureLogic.undoMessage(PureLogic.cleanVideoTitle(name: e.name, channel: e.channel))) {
                                SharedStore.recordContinue(saved)
                                continueItems = SharedStore.continueItems()
                            }
                        }
                    }
                }
            }
        }
    }
    static func fold(_ text: String) -> String { PureLogic.fold(text) }
    // Búsqueda recursiva limitada (canales y sus vídeos), sin tildes.
    func search() async {
        let q = VideosView.fold(query.trimmingCharacters(in: .whitespaces))
        guard !q.isEmpty else { return }
        searching = true; defer { searching = false }
        if serviceVideos.isEmpty { serviceVideos = await WebDAV.serviceVideos() }
        if !serviceVideos.isEmpty {
            searchResults = Array(serviceVideos.filter {
                VideosView.fold($0.name).contains(q)
                    || VideosView.fold($0.channel).contains(q)
            }.prefix(100))
            detailVideo = searchResults.first
            return
        }
        let all = await WebDAV.allVideos()
        searchResults = Array(all.filter {
            VideosView.fold($0.name).contains(q) || VideosView.fold($0.id).contains(q)
        }.prefix(100))
        detailVideo = searchResults.first
    }
    func load() async {
        loading = true
        if path.isEmpty {
            // Caché primero (canales al instante), refresco detrás.
            var cacheSavedAt: Double?
            if serviceVideos.isEmpty,
               let cached = AppCache.load([DavEntry].self, key: "homeVideos"),
               !cached.value.isEmpty {
                serviceVideos = cached.value
                cacheSavedAt = cached.savedAt
                loadNote = "\(serviceVideos.count) vídeos en \(channels.count) canales"
            }
            let fresh = await WebDAV.serviceVideos()
            if fresh.isEmpty {
                if let cacheSavedAt {
                    loadNote = AppCache.staleNote(savedAt: cacheSavedAt)
                    entries = []
                } else {
                    loadNote = "El descargador no responde; probando el disco directo…"
                    entries = await WebDAV.list(currentURL)
                }
                ClientLog.report(tab: "Vídeos", category: "red",
                                 message: "El descargador no responde al listar vídeos")
            } else {
                serviceVideos = fresh
                AppCache.save(fresh, key: "homeVideos")
                loadNote = "\(serviceVideos.count) vídeos en \(channels.count) canales"
                entries = []
            }
            newVideos = await WebDAV.checkNews()
        } else {
            entries = await WebDAV.list(currentURL)
        }
        continueItems = SharedStore.continueItems()
        if detailVideo == nil {
            detailVideo = newVideos.first
                ?? continueItems.first.flatMap { item in
                    serviceVideos.first(where: { $0.id == item.id })
                }
        }
        loading = false
    }
}

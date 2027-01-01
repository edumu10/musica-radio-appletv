import ButacaKit
import FooTubeKit
import SwiftUI

// Lanzador de Salón: tarjetas grandes arriba (FooTube, Butaca, Música,
// Radio) y pequeñas abajo. «Más» abre otra pantalla con el resto de secciones.
// Qué tarjetas salen lo decide PureLogic.launcherCards.
struct LauncherCard: Identifiable, Hashable {
    let name: String
    // Lo elegido en «Seguir viendo», para abrir FooTube o Butaca por ahí.
    var resume: String?
    var id: String { name }

    var icon: String {
        switch name {
        case "FooTube": return "play.fill"
        case "Butaca": return "play.tv.fill"
        case "Música": return "music.note"
        case "Radio": return "radio.fill"
        case "TV": return "tv.fill"
        case "Podcasts": return "mic.fill"
        case "Vídeos": return "externaldrive.fill"
        case "Inicio": return "house.fill"
        case "Buscar": return "magnifyingglass"
        case "YouTube": return "play.rectangle.fill"
        case "Descargas": return "arrow.down.circle.fill"
        case "Ajustes": return "gearshape.fill"
        case "Ayuda": return "questionmark.circle.fill"
        default: return "ellipsis"
        }
    }
    // Dibujo propio, para las apps que ya tienen icono.
    var artwork: String? {
        switch name {
        case "FooTube": return "AppArtwork"
        case "Butaca": return "TarjetaButaca"
        default: return nil
        }
    }
    var color: Color {
        switch name {
        case "Música": return Color(red: 0.91, green: 0.45, blue: 0.16)
        case "Radio": return Color(red: 0.10, green: 0.55, blue: 0.56)
        case "TV": return Color(red: 0.23, green: 0.42, blue: 0.85)
        case "Podcasts": return Color(red: 0.55, green: 0.30, blue: 0.78)
        case "Vídeos": return Color(red: 0.20, green: 0.55, blue: 0.33)
        default: return Color(red: 0.36, green: 0.39, blue: 0.46)
        }
    }
}

struct LauncherView: View {
    @Binding var openCard: LauncherCard?
    @AppStorage("focusMode") var focusMode = false
    @AppStorage("pinnedTabs") var pinnedTabs = ""
    @AppStorage("hiddenTabs") var hiddenTabs = ""
    @AppStorage("lastCard") var lastCard = ""
    @FocusState var focused: String?
    @State var pending: [PendingItem] = []
    var cards: (main: [String], small: [String], more: [String]) {
        PureLogic.launcherCards(pinned: pinnedTabs, hidden: hiddenTabs, focusMode: focusMode)
    }
    static let columns = Array(repeating: GridItem(.fixed(400), spacing: 40), count: 4)

    var body: some View {
        VStack(alignment: .leading, spacing: pending.isEmpty ? 48 : 40) {
            // Con «Seguir viendo» no cabe el título cuando sale la barra de reproducción.
            if pending.isEmpty {
                Text("Salón").font(.title2.bold()).foregroundStyle(.secondary)
            }
            HStack(spacing: 40) {
                ForEach(cards.main, id: \.self) { button($0, big: true) }
            }
            .focusSection()
            HStack(spacing: 40) {
                ForEach(cards.small, id: \.self) { button($0, big: false) }
            }
            .focusSection()
            if !pending.isEmpty {
                PendingRow(items: pending) { openCard = LauncherCard(name: $0.app, resume: $0.itemID) }
                    onRemove: { $0.remove(); pending = PendingItem.load() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            LinearGradient(colors: [Color(red: 0.13, green: 0.12, blue: 0.20),
                                    Color(red: 0.04, green: 0.04, blue: 0.07)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
        }
        .defaultFocus($focused, PureLogic.firstFocus(last: lastCard, main: cards.main,
                                                     small: cards.small))
        .onAppear { pending = PendingItem.load() }
        // Al volver de FooTube o Butaca puede haber cambiado.
        .onChange(of: openCard) { _, card in if card == nil { pending = PendingItem.load() } }
    }
    func button(_ name: String, big: Bool) -> some View {
        CardButton(card: LauncherCard(name: name), big: big) {
            lastCard = name
            openCard = LauncherCard(name: name)
        }
        .focused($focused, equals: name)
    }
}

// «Más»: las secciones menos usadas, con el mismo aspecto.
struct MoreCardsView: View {
    @AppStorage("focusMode") var focusMode = false
    @AppStorage("pinnedTabs") var pinnedTabs = ""
    @AppStorage("hiddenTabs") var hiddenTabs = ""
    @State var openCard: LauncherCard?
    var names: [String] {
        PureLogic.launcherCards(pinned: pinnedTabs, hidden: hiddenTabs, focusMode: focusMode).more
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 48) {
            Text("Más").font(.title2.bold()).foregroundStyle(.secondary)
            LazyVGrid(columns: Array(LauncherView.columns.prefix(3)), alignment: .leading, spacing: 40) {
                ForEach(names, id: \.self) { name in
                    CardButton(card: LauncherCard(name: name), big: false) {
                        openCard = LauncherCard(name: name)
                    }
                }
            }
            .frame(width: 1280)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .fullScreenCover(item: $openCard) { CardContent(card: $0) }
    }
}

struct CardButton: View {
    let card: LauncherCard
    let big: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            if big { bigLabel } else { smallLabel }
        }
        .buttonStyle(.card)
        .accessibilityLabel(card.name)
        .accessibilityIdentifier("tarjeta-" + card.name)
    }
    var gradient: LinearGradient {
        LinearGradient(colors: [card.color, card.color.opacity(0.55)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
    var bigLabel: some View {
        VStack(spacing: 0) {
            ZStack {
                if let artwork = card.artwork {
                    Image(artwork).resizable().scaledToFill()
                } else {
                    gradient
                    Image(systemName: card.icon)
                        .font(.system(size: 110, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
            .frame(width: 400, height: 240)
            .clipped()
            Text(card.name).font(.title3.bold()).lineLimit(1)
                .frame(width: 400, height: 84)
                .background(Color(white: 0.16))
                .foregroundStyle(.white)
        }
    }
    var smallLabel: some View {
        HStack(spacing: 22) {
            Image(systemName: card.icon).font(.system(size: 44, weight: .semibold))
                .frame(width: 64)
            Text(card.name).font(.headline).lineLimit(1)
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 30)
        .frame(width: 400, height: 130)
        .background(gradient)
    }
}

// En tvOS lo que se abre a pantalla completa es transparente: sin un fondo
// opaco se verían las tarjetas por detrás.
struct ScreenBackground: View {
    var tinted = false
    @Environment(\.colorScheme) var scheme
    var body: some View {
        ZStack {
            // Butaca, en negro: su tarjeta de Netflix es casi negra y no se vería.
            scheme == .dark ? Color(white: tinted ? 0.07 : 0) : Color(white: 0.93)
            if tinted {
                LinearGradient(colors: [Color.accentColor.opacity(0.14),
                                        Color.clear, Color.accentColor.opacity(0.06)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        }
        .ignoresSafeArea()
    }
}

// Lo que abre cada tarjeta.
struct CardContent: View {
    let card: LauncherCard
    @AppStorage("themeMode") var themeMode = "dark"
    @EnvironmentObject var player: Player
    @Environment(\.dismiss) var dismiss

    var body: some View {
        Group {
            if card.name == "FooTube" || card.name == "Butaca" {
                // Sin barra de reproducción, para no quitarles sitio; play/pausa
                // sigue mandando en la música mientras no haya un vídeo.
                guestApp
                    .onPlayPauseCommand { if !player.pausedByVideo { player.toggle() } }
                    .background { ScreenBackground() }
                    .preferredColorScheme(.dark)
            } else {
                WithPlayerBar { section }
                    .background { ScreenBackground(tinted: true) }
                    .preferredColorScheme(themeMode == "light" ? .light : (themeMode == "dark" ? .dark : nil))
            }
        }
        .onAppear {
            if card.name != PureLogic.moreCard { UsageReporter.record(tab: card.name) }
        }
    }
    @ViewBuilder var guestApp: some View {
        if card.name == "FooTube" {
            FooTubeSection(resume: card.resume, onVideo: video) { dismiss() }
        } else {
            ButacaSection(resume: card.resume, onVideo: video)
        }
    }
    func video(_ playing: Bool) {
        if playing { player.pauseForVideo() } else { player.videoEnded() }
    }
    @ViewBuilder var section: some View {
        switch card.name {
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
        case PureLogic.moreCard: MoreCardsView()
        default: HomeView()
        }
    }
}

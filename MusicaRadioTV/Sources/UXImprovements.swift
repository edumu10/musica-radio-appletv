import SwiftUI

// Mejoras de auditoría de experiencia (1.0.2): deshacer, esperas con
// texto y segundos, y ayuda en pantalla. Todo local, sin red nueva.

// MARK: - Deshacer

// Aviso global con botón Deshacer durante unos segundos. Quien quita
// algo registra aquí cómo restaurarlo de verdad; si no se pulsa, el
// aviso se va solo y la acción queda hecha.
@MainActor
final class UndoCenter: ObservableObject {
    static let shared = UndoCenter()
    @Published private(set) var message = ""
    private var undoAction: (() -> Void)?
    private var token = 0

    func show(_ message: String, seconds: Double = 10,
              undo: @escaping () -> Void) {
        token += 1
        let mine = token
        self.message = message
        undoAction = undo
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if token == mine { dismiss() }
        }
    }

    func performUndo() {
        let action = undoAction
        dismiss()
        action?()
    }

    func dismiss() {
        message = ""
        undoAction = nil
        token += 1
    }
}

struct UndoBanner: View {
    @ObservedObject var center = UndoCenter.shared
    var body: some View {
        if !center.message.isEmpty {
            HStack(spacing: 24) {
                Text(center.message)
                    .font(.headline)
                    .lineLimit(2)
                Button("↩ Deshacer") { center.performUndo() }
                    .font(.headline.bold())
                Button("Vale") { center.dismiss() }
            }
            .padding(.horizontal, 32).padding(.vertical, 18)
            .background(.ultraThinMaterial, in: Capsule())
            .shadow(radius: 16, y: 6)
            .focusSection()
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

// MARK: - Esperas que hablan

// Ninguna espera muda: girador + qué se está haciendo + segundos que
// lleva. Si tarda, el texto lo dice en llano.
struct WaitingView: View {
    let label: String
    @State private var started = Date()
    var body: some View {
        TimelineView(.periodic(from: started, by: 1)) { context in
            HStack(spacing: 16) {
                ProgressView()
                Text(PureLogic.waitingLabel(
                    label,
                    elapsedSeconds: context.date.timeIntervalSince(started)))
                    .font(.headline)
            }
        }
        .onAppear { started = Date() }
    }
}

// MARK: - Ayuda en pantalla

struct HelpView: View {
    private let topics: [(String, String, [String])] = [
        ("square.grid.2x2", "Las tarjetas", [
            "Cada tarjeta abre una sección. Menu, desde su pantalla principal, vuelve a las tarjetas.",
            "La música y la radio siguen sonando al cambiar de tarjeta. Al empezar un vídeo se pausan, y play las reanuda.",
            "En Ajustes › Tarjetas del lanzador eliges cuáles se ven.",
        ]),
        ("play.rectangle", "Ver vídeos", [
            "OK reproduce. Mantén pulsado OK para más acciones: descargar, marcar visto o ver después.",
            "En el vídeo: desliza el dedo por el pad del mando para avanzar o retroceder; suelta para ir ahí y Menu para cancelar.",
            "Flechas para saltar 10 segundos, arriba y abajo para subtítulos, Menu para salir.",
            "Si quitas algo por error, pulsa Deshacer en el aviso de abajo.",
        ]),
        ("magnifyingglass", "Buscar", [
            "Escribe con el mando o mantén pulsado el micrófono y dicta.",
            "Cada resultado tiene Ver, Descargar y Después en la misma tarjeta.",
        ]),
        ("music.note.list", "Música y radio", [
            "OK pone la canción o la emisora. Solo suena una cosa a la vez.",
            "Mantén pulsado OK en una emisora para favorita o borrarla.",
            "La barra de abajo para, pausa y cambia de canción sin salir de donde estás.",
        ]),
        ("arrow.down.circle", "Descargas", [
            "Descargar guarda el vídeo en el disco de casa, por canal.",
            "Para bajar un vídeo suelto, pega su enlace en Descargas › YouTube.",
            "Si ya está en el disco, la app avisa antes de bajarlo otra vez.",
            "Si una descarga se corta, sigue sola donde iba.",
        ]),
        ("house", "Inicio simple", [
            "Inicio solo trae lo de siempre, continuar viendo, novedades y añadidos recientes.",
            "«Lo de siempre» pone tu radio y tu último vídeo a un toque.",
            "El resto está en su tarjeta: favoritas en Radio, álbumes en Música y canales en Vídeos.",
        ]),
        ("gearshape", "Si algo falla", [
            "Mira Ajustes: ahí se ve si todo está en verde y el último error en llano.",
            "Cierra la app del todo y vuelve a abrirla: así entra la versión nueva.",
            "La firma se renueva sola de madrugada si la tele y el ordenador están encendidos.",
        ]),
    ]
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 36) {
                    Text("¿Cómo se hace?")
                        .font(.largeTitle.bold())
                    Text("Lo básico, en frases cortas.")
                        .font(.title3).foregroundStyle(.secondary)
                    ForEach(topics, id: \.1) { topic in
                        VStack(alignment: .leading, spacing: 14) {
                            Label(topic.1, systemImage: topic.0)
                                .font(.title2.bold())
                            ForEach(topic.2, id: \.self) { line in
                                Text("•  " + line)
                                    .font(.title3)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(28)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.07))
                        .cornerRadius(18)
                    }
                }
                .padding(.horizontal, 80)
                .padding(.vertical, 50)
            }
        }
    }
}

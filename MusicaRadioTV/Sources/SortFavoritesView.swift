import SwiftUI

// Ordenar los favoritos de TV: se coge un canal y se lleva con ▲▼ hasta su
// sitio, sin abrir el menú a cada paso. Solo el botón tiene el foco, así que
// las flechas mueven el canal y no el mando. Se guarda al pulsar OK; Atrás
// lo deja como estaba.
struct SortFavoritesView: View {
    let channels: [TVChannel]
    let moving: TVChannel
    let onDone: ([String]) -> Void
    @State private var order: [String]
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    init(channels: [TVChannel], moving: TVChannel, onDone: @escaping ([String]) -> Void) {
        self.channels = channels
        self.moving = moving
        self.onDone = onDone
        _order = State(initialValue: channels.map { $0.id })
    }
    var place: Int { order.firstIndex(of: moving.id) ?? 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 30) {
            Text("Mover «\(moving.name)»").font(.title2.bold())
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(order, id: \.self) { id in row(id).id(id) }
                    }
                    .padding(.vertical, 10)
                }
                .onAppear { proxy.scrollTo(moving.id, anchor: .center) }
                .onChange(of: order) { _, _ in
                    withAnimation(.easeOut(duration: 0.15)) {
                        proxy.scrollTo(moving.id, anchor: .center)
                    }
                }
            }
            HStack(spacing: 40) {
                Button("Dejar aquí") {
                    onDone(order)
                    dismiss()
                }
                .focused($focused)
                .onMoveCommand { direction in
                    switch direction {
                    case .up: move(by: -1)
                    case .down: move(by: 1)
                    case .left: move(by: -5)
                    case .right: move(by: 5)
                    @unknown default: break
                    }
                }
                Text("▲▼ de uno en uno · ◀▶ de cinco en cinco · Atrás cancela")
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 240)
        .padding(.vertical, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { ScreenBackground(tinted: true) }
        .defaultFocus($focused, true)
    }
    func move(by steps: Int) {
        order = PureLogic.moved(order, id: moving.id, to: place + steps)
    }
    func row(_ id: String) -> some View {
        let held = id == moving.id
        return HStack(spacing: 24) {
            Text("\((order.firstIndex(of: id) ?? 0) + 1)").monospacedDigit()
                .frame(width: 60, alignment: .trailing)
                .opacity(0.6)
            Text(channels.first { $0.id == id }?.name ?? "").lineLimit(1)
            Spacer(minLength: 0)
            if held { Image(systemName: "arrow.up.arrow.down") }
        }
        .font(held ? .headline : .body)
        .foregroundStyle(held ? Color.black : Color.primary)
        .padding(.horizontal, 24).padding(.vertical, 14)
        .background(RoundedRectangle(cornerRadius: 14)
            .fill(held ? Color.white : Color.primary.opacity(0.06)))
    }
}

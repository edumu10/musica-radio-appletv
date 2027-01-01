import ButacaKit
import FooTubeKit
import SwiftUI

// «Seguir viendo» del lanzador: lo que quedó a medias en FooTube y Butaca.
// No guarda nada suyo: lee lo que cada app ya tiene guardado.
struct PendingItem: Identifiable {
    let app: String
    let itemID: String
    let title: String
    let image: URL?
    let fraction: Double
    let updated: Date
    var id: String { app + ":" + itemID }

    @MainActor static func load() -> [PendingItem] {
        let videos = FooTubeContinue.items().map {
            PendingItem(app: "FooTube", itemID: $0.id, title: $0.title, image: $0.image,
                        fraction: $0.fraction, updated: $0.updated)
        }
        let films = ButacaContinue.items().map {
            PendingItem(app: "Butaca", itemID: $0.id, title: $0.title, image: $0.image,
                        fraction: $0.fraction, updated: $0.updated)
        }
        return PureLogic.newestFirst(videos + films) { $0.updated }
    }
    @MainActor func remove() {
        if app == "FooTube" { FooTubeContinue.remove(itemID) } else { ButacaContinue.remove(itemID) }
    }
}

struct PendingRow: View {
    let items: [PendingItem]
    let onOpen: (PendingItem) -> Void
    let onRemove: (PendingItem) -> Void
    static let width: CGFloat = 300
    static let height: CGFloat = 169

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Seguir viendo").font(.headline).foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 40) {
                    ForEach(items) { card($0) }
                }
            }
            .scrollClipDisabled()
        }
        .frame(width: 1720, alignment: .leading)
        .focusSection()
    }
    func card(_ item: PendingItem) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Button { onOpen(item) } label: { picture(item) }
                .buttonStyle(.card)
                .contextMenu {
                    Button("Quitar de Seguir viendo", role: .destructive) { onRemove(item) }
                }
                .accessibilityLabel("\(item.title), \(item.app)")
                .accessibilityIdentifier("seguir-" + item.id)
            Text(item.title).font(.caption).lineLimit(1)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .frame(width: Self.width)
    }
    func picture(_ item: PendingItem) -> some View {
        ZStack {
            Color(white: 0.2)
            CachedAsyncImage(url: item.image) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill()
                } else {
                    Image(systemName: LauncherCard(name: item.app).icon)
                        .font(.system(size: 50)).foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: Self.width, height: Self.height)
        .clipped()
        .overlay(alignment: .topLeading) {
            Text(item.app).font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12).padding(.vertical, 5)
                .background(.black.opacity(0.7), in: Capsule())
                .padding(10)
        }
        .overlay(alignment: .bottom) {
            ProgressView(value: min(max(item.fraction, 0), 1)).tint(.red).padding(12)
        }
    }
}

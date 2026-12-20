import SwiftUI
import AVFoundation
import AVKit
import UIKit

struct CleanupItem: Identifiable {
    let id: String          // href guardado al verlo
    var name: String
    var path: String = ""
    var size: Double?
    var exists: Bool = true
    var selected: Bool = true
}

struct WatchedCleanupView: View {
    @State var items: [CleanupItem] = []
    @State var loading = false
    @State var deleting = false
    @State var status = ""
    @State var confirm = false
    @State var pendingDelete: Task<Void, Never>?
    var selected: [CleanupItem] { items.filter { $0.selected } }
    var selectedSize: Double { selected.compactMap { $0.size }.reduce(0, +) }
    var body: some View {
        List {
            Section {
                Text("Vídeos marcados como vistos en esta app. Desmarca los que quieras conservar; no se borra nada hasta que confirmes. Al borrar se quitan también su miniatura, descripción y subtítulos.")
                    .foregroundStyle(.secondary)
                if loading { WaitingView(label: "Buscando vistos y tamaños…") }
                if !status.isEmpty { Text(status) }
                if items.isEmpty && !loading {
                    Text("No hay vídeos marcados como vistos.").foregroundStyle(.secondary)
                }
                HStack {
                    Button("Marcar todos") { for i in items.indices { items[i].selected = true } }
                    Button("Desmarcar todos") { for i in items.indices { items[i].selected = false } }
                    Button("Recargar") { Task { await load() } }
                }
            }
            ForEach(items.indices, id: \.self) { i in
                Button {
                    items[i].selected.toggle()
                } label: {
                    HStack(alignment: .top) {
                        Text(items[i].selected ? "☑" : "☐").font(.title3)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(items[i].name)
                            Text((items[i].path.isEmpty ? items[i].id : items[i].path)
                                 + " · " + CleanupAPI.fmtSize(items[i].size)
                                 + (items[i].exists ? "" : " · ya no está en el disco"))
                                .foregroundStyle(.secondary).font(.callout)
                        }
                        Spacer()
                    }
                }
            }
            if !items.isEmpty {
                Section {
                    Button(role: .destructive) {
                        confirm = true
                    } label: {
                        Text(deleting ? "Borrando…"
                             : "Borrar seleccionados (\(selected.count) · \(CleanupAPI.fmtSize(selectedSize)))")
                    }
                    .disabled(selected.isEmpty || deleting)
                }
            }
        }
        .navigationTitle("Limpiar vistos")
        .task { await load() }
        .alert("¿Borrar \(selected.count) vídeos vistos?", isPresented: $confirm) {
            Button("Borrar", role: .destructive) {
                scheduleDelete()
            }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Se borrarán del disco del router (\(CleanupAPI.fmtSize(selectedSize)) aprox.), con su miniatura, descripción y subtítulos. Tendrás 10 segundos para deshacerlo.")
        }
    }
    func load() async {
        loading = true; defer { loading = false }
        let ids = UserDefaults.standard.dictionaryRepresentation().keys
            .filter { $0.hasPrefix("watched:") }
            .map { String($0.dropFirst("watched:".count)) }
            .filter { UserDefaults.standard.bool(forKey: "watched:" + $0) }
        items = ids.map { id in
            let decoded = id.removingPercentEncoding ?? id
            let name = decoded.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                .split(separator: "/").last.map(String.init) ?? decoded
            return CleanupItem(id: id, name: name)
        }.sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
        guard !items.isEmpty else { status = ""; return }
        guard let o = await CleanupAPI.post("/api/videos/info",
                                            ["paths": items.map { $0.id }]) else {
            status = "El ordenador de casa no responde. Inténtalo otra vez. sin tamaños."
            return
        }
        if let e = o["error"] as? String {
            status = e
            return
        }
        status = ""
        for v in (o["videos"] as? [[String: Any]]) ?? [] {
            guard let input = v["input"] as? String,
                  let i = items.firstIndex(where: { $0.id == input }) else { continue }
            items[i].path = v["path"] as? String ?? ""
            items[i].size = v["size"] as? Double
            items[i].exists = v["exists"] as? Bool ?? true
            if !items[i].exists { items[i].selected = false }
        }
    }
    // Borrado diferido: 10 s de Deshacer antes de tocar el disco.
    func scheduleDelete() {
        pendingDelete?.cancel()
        let count = selected.count
        status = "Se borrarán \(count) vídeos en 10 segundos…"
        pendingDelete = Task {
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            if !Task.isCancelled { await deleteSelected() }
        }
        UndoCenter.shared.show(
            PureLogic.undoMessage("\(count) vídeos vistos")) {
            pendingDelete?.cancel()
            pendingDelete = nil
            status = "Borrado cancelado. No se ha borrado nada."
        }
    }
    func deleteSelected() async {
        deleting = true; defer { deleting = false }
        let paths = selected.map { $0.id }
        let (deleted, freed, error, failed) = await CleanupAPI.delete(paths: paths)
        if let error { status = error; return }
        CleanupAPI.cleanLocal(ids: deleted)
        items.removeAll { deleted.contains($0.id) }
        status = "Borrados \(deleted.count) vídeos, liberados \(CleanupAPI.fmtSize(freed))."
            + (failed > 0 ? " \(failed) no se pudieron borrar." : "")
    }
}

struct DupFile {
    var name: String
    var path: String
    var size: Double
    var modified: String
    var keep: Bool
    var selected: Bool
}

struct DupGroup {
    var title: String
    var reason: String
    var files: [DupFile]
}

struct DuplicatesView: View {
    @State var groups: [DupGroup] = []
    @State var loading = false
    @State var deleting = false
    @State var status = ""
    @State var criterion = ""
    @State var confirm = false
    @State var pendingDelete: Task<Void, Never>?
    var selectedFiles: [DupFile] { groups.flatMap { $0.files }.filter { $0.selected } }
    var selectedSize: Double { selectedFiles.map { $0.size }.reduce(0, +) }
    var leavesNone: Bool {
        groups.contains { g in !g.files.isEmpty && g.files.allSatisfy { $0.selected } }
    }
    var body: some View {
        List {
            Section {
                Text("Duplicados por mismo título (sin el prefijo S01E…) o mismo tamaño exacto. Se propone conservar uno y borrar el resto; puedes cambiar la selección. Nada se borra hasta que confirmes.")
                    .foregroundStyle(.secondary)
                if !criterion.isEmpty {
                    Text(criterion).foregroundStyle(.secondary).font(.callout)
                }
                if loading { WaitingView(label: "Escaneando la carpeta de vídeos…") }
                if !status.isEmpty { Text(status) }
                if groups.isEmpty && !loading && status.isEmpty {
                    Text("Sin duplicados.").foregroundStyle(.secondary)
                }
                Button("Volver a escanear") { Task { await load() } }
            }
            ForEach(groups.indices, id: \.self) { gi in
                Section("\(groups[gi].title) · \(groups[gi].reason)") {
                    ForEach(groups[gi].files.indices, id: \.self) { fi in
                        Button {
                            groups[gi].files[fi].selected.toggle()
                        } label: {
                            HStack(alignment: .top) {
                                Text(groups[gi].files[fi].selected ? "☑" : "☐").font(.title3)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(groups[gi].files[fi].name)
                                    Text(groups[gi].files[fi].path + " · "
                                         + CleanupAPI.fmtSize(groups[gi].files[fi].size)
                                         + (groups[gi].files[fi].modified.isEmpty
                                            ? "" : " · " + groups[gi].files[fi].modified))
                                        .foregroundStyle(.secondary).font(.callout)
                                }
                                Spacer()
                                if groups[gi].files[fi].keep {
                                    Text("Conservar").foregroundStyle(.green)
                                } else if groups[gi].files[fi].selected {
                                    Text("Borrar").foregroundStyle(.red)
                                }
                            }
                        }
                    }
                }
            }
            if !groups.isEmpty {
                Section {
                    if leavesNone {
                        Text("En algún grupo están marcados todos: deja al menos uno sin marcar.")
                            .foregroundStyle(.red)
                    }
                    Button(role: .destructive) {
                        confirm = true
                    } label: {
                        Text(deleting ? "Borrando…"
                             : "Borrar seleccionados (\(selectedFiles.count) · \(CleanupAPI.fmtSize(selectedSize)))")
                    }
                    .disabled(selectedFiles.isEmpty || deleting || leavesNone)
                }
            }
        }
        .navigationTitle("Duplicados")
        .task { await load() }
        .alert("¿Borrar \(selectedFiles.count) duplicados?", isPresented: $confirm) {
            Button("Borrar", role: .destructive) {
                scheduleDelete()
            }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Se borrarán del disco del router (\(CleanupAPI.fmtSize(selectedSize)) aprox.), con su miniatura, descripción y subtítulos. Quedará al menos una copia de cada grupo. Tendrás 10 segundos para deshacerlo.")
        }
    }
    func load() async {
        loading = true; defer { loading = false }
        guard let o = await CleanupAPI.get("/api/duplicates") else {
            status = "El ordenador de casa no responde. Inténtalo otra vez."
            groups = []
            return
        }
        if let e = o["error"] as? String {
            status = e
            groups = []
            return
        }
        criterion = o["criterion"] as? String ?? ""
        groups = ((o["groups"] as? [[String: Any]]) ?? []).map { g in
            let keep = g["keep"] as? String ?? ""
            let files = ((g["files"] as? [[String: Any]]) ?? []).map { f in
                let path = f["path"] as? String ?? ""
                return DupFile(name: f["name"] as? String ?? path,
                               path: path,
                               size: f["size"] as? Double ?? 0,
                               modified: f["modified"] as? String ?? "",
                               keep: path == keep,
                               selected: path != keep)
            }
            return DupGroup(title: g["title"] as? String ?? "Duplicado",
                            reason: g["reason"] as? String ?? "", files: files)
        }
        let scanned = o["scanned"] as? Int ?? 0
        status = groups.isEmpty
            ? "Sin duplicados entre \(scanned) vídeos escaneados."
            : "\(groups.count) grupos entre \(scanned) vídeos. Liberarías \(CleanupAPI.fmtSize(selectedSize))."
        if o["truncated"] as? Bool == true {
            status += " Escaneo recortado por tamaño de la carpeta."
        }
    }
    func scheduleDelete() {
        pendingDelete?.cancel()
        let count = selectedFiles.count
        status = "Se borrarán \(count) duplicados en 10 segundos…"
        pendingDelete = Task {
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            if !Task.isCancelled { await deleteSelected() }
        }
        UndoCenter.shared.show(
            PureLogic.undoMessage("\(count) duplicados")) {
            pendingDelete?.cancel()
            pendingDelete = nil
            status = "Borrado cancelado. No se ha borrado nada."
        }
    }
    func deleteSelected() async {
        deleting = true; defer { deleting = false }
        let paths = selectedFiles.map { $0.path }
        let (deleted, freed, error, failed) = await CleanupAPI.delete(paths: paths)
        if let error { status = error; return }
        // Limpiar estado local de los borrados (por ruta o href que la contenga).
        let localIDs = UserDefaults.standard.dictionaryRepresentation().keys
            .filter { $0.hasPrefix("watched:") || $0.hasPrefix("pos:") }
            .map { String($0.drop(while: { $0 != ":" }).dropFirst()) }
            .filter { id in deleted.contains { (id.removingPercentEncoding ?? id).hasSuffix($0) } }
        CleanupAPI.cleanLocal(ids: Set(localIDs))
        for gi in groups.indices {
            groups[gi].files.removeAll { deleted.contains($0.path) }
        }
        groups.removeAll { $0.files.count < 2 }
        status = "Borrados \(deleted.count) duplicados, liberados \(CleanupAPI.fmtSize(freed))."
            + (failed > 0 ? " \(failed) no se pudieron borrar." : "")
    }
}

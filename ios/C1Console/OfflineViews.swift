import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

let c1TagNames = ["", "Rosso", "Arancione", "Giallo", "Verde", "Blu", "Rosa", "Viola"]
let c1TagColors: [Color] = [.clear, Color(red: 0.90, green: 0.28, blue: 0.30), Color(red: 0.95, green: 0.60, blue: 0.29),
                            Color(red: 0.95, green: 0.85, blue: 0.31), Color(red: 0.27, green: 0.71, blue: 0.36),
                            Color(red: 0.23, green: 0.51, blue: 0.96), Color(red: 0.91, green: 0.44, blue: 0.71), Color(red: 0.61, green: 0.42, blue: 0.94)]

// MARK: - Sezione «Sessioni locali» della schermata iniziale

struct OfflineSection: View {
    @ObservedObject var store = OfflineStore.shared
    @ObservedObject var sync = OfflineSync.shared
    /// Mac a cui mandare le foto: (indirizzo in rete o nil per il collegamento diretto, nome)
    let target: (URL?, String)?
    @State private var creating = false
    @State private var opened: OfflineSession?
    @State private var confirmSync: OfflineSession?
    @State private var confirmDelete: OfflineSession?
    @State private var pickMac = false
    @State private var confirmContinue = false
    @State private var chosenMac: MacSessionItem?
    @State private var continueError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("SESSIONI LOCALI").font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.leading, 6)
            if !cleanable.isEmpty {
                HStack(spacing: 12) {
                    Image(systemName: "externaldrive.badge.checkmark").font(.title2).foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Puoi liberare \(size(cleanable.reduce(0) { $0 + store.bytes($1) })) sull'iPad").font(.body.weight(.semibold))
                        Text(cleanable.count == 1 ? "«\(cleanable[0].name)» è già tutta in Capture One: il Mac ha controllato ogni file."
                             : "\(cleanable.count) sessioni sono già tutte in Capture One: il Mac ha controllato ogni file.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(14).background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            VStack(spacing: 0) {
                ForEach(store.sessions) { s in sessionRow(s); Divider().padding(.leading, 60) }
                Button { creating = true } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "plus.rectangle.on.folder").font(.title3).foregroundStyle(.tint).frame(width: 30)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Nuova sessione offline").font(.body.weight(.medium))
                            Text("Scatta e importa sull'iPad senza Mac: la mandi a Capture One dopo").font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }.padding(.horizontal, 16).padding(.vertical, 13).contentShape(Rectangle())
                }.buttonStyle(.plain)
                Divider().padding(.leading, 60)
                Button { pickMac = true } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "arrow.triangle.branch").font(.title3).foregroundStyle(.tint).frame(width: 30)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Prosegui una sessione del Mac").font(.body.weight(.medium))
                            Text(target?.0 == nil ? "Collega il Mac in rete Wi‑Fi o col cavo per scegliere la sessione"
                                 : "Continua sull'iPad una sessione di Capture One: al rientro le foto entrano lì, con i nomi in sequenza")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }.padding(.horizontal, 16).padding(.vertical, 13).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(target?.0 == nil).opacity(target?.0 == nil ? 0.5 : 1)
            }
            .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            if let t = target, t.0?.port == 8789 {
                Label("Collegato al Mac col cavo: il sync passa dal cavo", systemImage: "cable.connector").font(.footnote).foregroundStyle(.green).padding(.horizontal, 6)
            }
            if let e = sync.lastError { Text(e).font(.footnote).foregroundStyle(.red).padding(.horizontal, 6) }
        }
        .sheet(isPresented: $creating) { NewOfflineSessionView { s in let c = store.create(s); DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { opened = c } } }
        .fullScreenCover(item: $opened) { s in OfflineSessionView(id: s.id, target: target) }
        .sheet(isPresented: $pickMac) {
            if let base = target?.0 {
                MacSessionPicker(base: base, showCurrent: true) { item in
                    chosenMac = item
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { confirmContinue = true }
                }
            }
        }
        .alert(chosenMac.map { $0.db.isEmpty ? "Proseguire sull'iPad la sessione aperta?" : "Proseguire sull'iPad «\($0.name)»?" } ?? "",
               isPresented: $confirmContinue) {
            Button("Prosegui sull'iPad") {
                guard let base = target?.0, let item = chosenMac else { return }
                Task { @MainActor in
                    do {
                        let s = try await sync.continueOnIPad(base: base, macName: target?.1 ?? "Mac", db: item.db.isEmpty ? nil : item.db)
                        try? await Task.sleep(nanoseconds: 300_000_000)
                        opened = s
                    } catch { continueError = error.localizedDescription }
                }
            }
            Button("Annulla", role: .cancel) {}
        } message: {
            Text((chosenMac?.db.isEmpty == false ? "Capture One non la apre adesso: i nomi sull'iPad sono provvisori. " : "")
                 + "Gli scatti restano sull'iPad anche lontano dal Mac. Al rientro, «Sincronizza» apre questa stessa sessione in Capture One e ci aggiunge le foto dopo l'ultima, con i nomi in sequenza e controllati su tutte le cartelle della sessione. Nessun file già presente sul Mac viene sostituito o cancellato.")
        }
        .alert("Non posso proseguire la sessione", isPresented: Binding(get: { continueError != nil }, set: { if !$0 { continueError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(continueError ?? "") }
        .alert("Sincronizzare «\(confirmSync?.name ?? "")»?", isPresented: Binding(get: { confirmSync != nil }, set: { if !$0 { confirmSync = nil } })) {
            Button("Sincronizza") { if let s = confirmSync, let t = target { Task { await sync.sync(s.id, url: t.0, macName: t.1) } } }
            Button("Annulla", role: .cancel) {}
        } message: {
            Text(confirmSync?.cont != nil
                 ? "Le foto entrano nella sessione «\(confirmSync?.macDoc ?? "")» già esistente su \(target?.1 ?? "Mac"), dopo l'ultima e con i nomi in sequenza. Se non è aperta, Capture One la riapre. Nessun file già presente viene sostituito."
                 : "Capture One (\(target?.1 ?? "Mac")) aprirà questa sessione al posto di quella aperta adesso, poi riceverà le foto con stelle e colori.")
        }
        .alert("Eliminare «\(confirmDelete?.name ?? "")» dall'iPad?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
            Button("Elimina", role: .destructive) { if let s = confirmDelete { store.delete(s.id) } }
            Button("Annulla", role: .cancel) {}
        } message: {
            Text(confirmDelete?.verified != nil && confirmDelete?.fullySynced == true
                 ? "Il Mac ha controllato che tutte le foto ci siano: si libera spazio sull'iPad."
                 : confirmDelete?.fullySynced == true ? "Le foto risultano inviate ma il Mac non le ha ancora verificate: meglio premere «Verifica» prima."
                 : "Attenzione: \(confirmDelete?.pending ?? 0) foto non sono ancora sul Mac e andranno perse.")
        }
    }

    private var cleanable: [OfflineSession] { store.sessions.filter { $0.fullySynced && $0.verified != nil } }
    private func size(_ b: Int64) -> String {
        let mb = Double(b) / 1_048_576
        return mb > 1024 ? String(format: "%.1f GB", mb / 1024) : String(format: "%.0f MB", mb)
    }

    private func sessionRow(_ s: OfflineSession) -> some View {
        HStack(spacing: 14) {
            Button { opened = s } label: {
                HStack(spacing: 14) {
                    Image(systemName: s.fullySynced ? "checkmark.icloud" : "ipad.and.arrow.forward").font(.title3)
                        .foregroundStyle(s.fullySynced ? .green : .orange).frame(width: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.name).font(.body.weight(.medium))
                        Text(subtitle(s)).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer()
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if sync.active == s.id {
                Button("Ferma") { sync.cancel() }.buttonStyle(.bordered)
            } else if s.fullySynced && s.verified != nil {
                Button(role: .destructive) { confirmDelete = s } label: { Label("Libera \(size(store.bytes(s)))", systemImage: "trash") }
                    .buttonStyle(.borderedProminent).tint(.green)
            } else if s.fullySynced {
                Button("Verifica") { if let t = target { Task { await sync.verifyOnly(s.id, url: t.0, macName: t.1) } } }
                    .buttonStyle(.bordered).disabled(target == nil || sync.active != nil)
            } else {
                Button("Sincronizza") { confirmSync = s }
                    .buttonStyle(.borderedProminent).disabled(target == nil || sync.active != nil || s.photos.isEmpty)
            }
            // eliminabile sempre, anche se non è mai stata sincronizzata (es. sessioni di prova)
            if sync.active != s.id && !(s.fullySynced && s.verified != nil) {
                Button(role: .destructive) { confirmDelete = s } label: { Image(systemName: "trash") }
                    .buttonStyle(.bordered).accessibilityLabel("Elimina dall'iPad")
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .contextMenu {
            if s.macPath != nil, let t = target {
                Button("Verifica di nuovo sul Mac", systemImage: "checkmark.shield") { Task { await sync.verifyOnly(s.id, url: t.0, macName: t.1) } }
            }
            if s.macPath != nil && s.cont == nil {
                Button("Sincronizza di nuovo da capo (prova velocità)", systemImage: "arrow.counterclockwise") { sync.resetForResync(s.id) }
            }
            Button("Elimina dall'iPad", systemImage: "trash", role: .destructive) { confirmDelete = s }
        }
    }

    private func subtitle(_ s: OfflineSession) -> String {
        if sync.active == s.id { return sync.progress }
        let mb = Double(store.bytes(s)) / 1_048_576
        let size = mb > 1024 ? String(format: "%.1f GB", mb / 1024) : String(format: "%.0f MB", mb)
        if s.fullySynced && s.verified != nil, let r = s.lastReport { return "Verificata · " + r }
        if s.fullySynced && s.verified != nil { return "\(s.photos.count) foto · verificate su \(s.macName ?? "Mac") il \(s.verified!.formatted(date: .abbreviated, time: .shortened)) · \(size) sull'iPad" }
        if s.fullySynced { return "\(s.photos.count) foto inviate a \(s.macName ?? "Mac") · da verificare · \(size) sull'iPad" }
        if target == nil && !s.photos.isEmpty { return "\(s.photos.count) foto · \(size) · accendi il Mac per sincronizzare" }
        let tail = s.photos.isEmpty ? "Nessuna foto" : "\(s.photos.count) foto, \(s.pending) da mandare · \(size)"
        return s.cont != nil ? "Prosegue la sessione del Mac · " + tail : tail
    }
}

// MARK: - Nuova sessione offline (stessi campi della «Nuova sessione» della console)

struct NewOfflineSessionView: View {
    var created: (OfflineSession) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name: String = {        // come la "Nuova sessione" della console: data + "_"
        let f = DateFormatter(); f.dateFormat = "yyyy.MM.dd"; return f.string(from: Date()) + "_"
    }()
    @State private var sub = ""
    @State private var captureName = ""
    @State private var captureSubs = ""
    @State private var captureInto = ""
    @State private var selectsSubs = ""

    private func list(_ s: String) -> [String] {
        s.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Nome della sessione", text: $name)
                    TextField("Nome acquisizione (facoltativo)", text: $captureName)
                } footer: { Text("Il nome acquisizione rinomina gli scatti come in Capture One, quando arrivano sul Mac.") }
                Section("Cartelle") {
                    TextField("Dentro Immagini, sul Mac (facoltativo, es. Clienti/2026)", text: $sub)
                    TextField("Sottocartelle di Capture (separate da virgola)", text: $captureSubs)
                    if !list(captureSubs).isEmpty {
                        Picker("Scatti in", selection: $captureInto) {
                            Text("Capture").tag("")
                            ForEach(list(captureSubs), id: \.self) { Text("Capture/\($0)").tag($0) }
                        }
                    }
                    TextField("Sottocartelle di Selects (separate da virgola)", text: $selectsSubs)
                }
            }
            .navigationTitle("Nuova sessione offline").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Crea") {
                        created(OfflineSession(name: name.trimmingCharacters(in: .whitespaces), sub: sub, captureName: captureName,
                                               captureSubs: list(captureSubs), selectsSubs: list(selectsSubs), captureInto: captureInto))
                        dismiss()
                    }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}

// MARK: - La sessione offline: camera, import, griglia con stelle e colori

private struct PickedFile: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { rec in
            let d = FileManager.default.temporaryDirectory.appendingPathComponent("import-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            let dst = d.appendingPathComponent(rec.file.lastPathComponent)
            try FileManager.default.copyItem(at: rec.file, to: dst)
            return PickedFile(url: dst)
        }
    }
}

struct OfflineSessionView: View {
    let id: UUID
    let target: (URL?, String)?
    @ObservedObject var store = OfflineStore.shared
    @StateObject private var tether = TetherManager()
    @Environment(\.dismiss) private var dismiss
    @State private var showTether = false
    @State private var picks: [PhotosPickerItem] = []
    @State private var importingFiles = false
    @State private var pickingPhotos = false
    @State private var importing = 0
    private struct Viewing: Identifiable { let id: String }
    @State private var viewing: Viewing?
    @State private var backpack = false
    @AppStorage("offlineTile") private var tile = 1   // anteprime: 0 S, 1 M, 2 L
    @State private var confirmDelete = false
    // selezione trascinando il dito, come in Foto
    @State private var tileFrames: [String: CGRect] = [:]
    @State private var dragAnchor: Int?
    @State private var dragBase: Set<String> = []
    @State private var dragAdding = true

    private func dragSelect(_ start: CGPoint, _ now: CGPoint, _ phase: DragSelect.Phase) {
        let files = shown.map(\.file)
        func index(at pt: CGPoint) -> Int? { tileFrames.first { $0.value.contains(pt) }.flatMap { files.firstIndex(of: $0.key) } }
        switch phase {
        case .began:
            guard let i = index(at: start) else { return }
            dragAnchor = i; dragBase = selected; dragAdding = !selected.contains(files[i])
            fallthrough
        case .changed:
            guard let a = dragAnchor, let i = index(at: now) ?? index(at: start) else { return }
            var s = dragBase
            for k in min(a, i)...max(a, i) where k < files.count { if dragAdding { s.insert(files[k]) } else { s.remove(files[k]) } }
            if s != selected { selected = s; UISelectionFeedbackGenerator().selectionChanged() }
        case .ended:
            dragAnchor = nil
        }
    }
    private var selectedNotSynced: Int { (session?.photos ?? []).filter { selected.contains($0.file) && !$0.synced }.count }
    @State private var filter = 0      // 0 tutte, n = almeno n stelle
    @State private var tagFilter = -1  // -1 tutte, 0 senza etichetta, 1…7 colore
    @AppStorage("offlineSort") private var sort = 0   // 0 più recenti, 1 più vecchie, 2 A‑Z, 3 Z‑A
    @State private var selecting = false
    @State private var selected = Set<String>()

    private var session: OfflineSession? { store.session(id) }
    private var shown: [OfflinePhoto] {
        items.compactMap(\.photo)
    }
    /// Foto già sull'iPad e scatti in arrivo, filtrati e in ordine: gli stessi della griglia e del visore
    private var items: [SessionItem] { SessionItem.list(session, tether, sort: sort) { _, m in matches(m) } }
    private func matches(_ m: TetherManager.EarlyMeta) -> Bool { m.rating >= filter && (tagFilter < 0 || m.tag == tagFilter) }
    private var filtering: Bool { filter > 0 || tagFilter >= 0 }

    var body: some View {
        NavigationStack {
            ScrollView {
                if let s = session {
                    header(s)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: [110, 160, 340][tile]), spacing: 6)], spacing: 6) {
                        ForEach(items) { it in
                            if let p = it.photo { photoTile(s, p, key: it.id) }
                            else if let sh = it.shot {
                                IncomingTile(shot: sh, preview: tether.earlyPreview[sh.id], meta: tether.earlyMeta[sh.id])
                                    .onTapGesture { if !selecting && tether.earlyPreview[sh.id] != nil { viewing = Viewing(id: it.id) } }
                            }
                        }
                    }
                    .coordinateSpace(name: "grid")
                    .onPreferenceChange(TileFrames.self) { tileFrames = $0 }
                    .modifier(DragSelect(enabled: selecting) { start, now, phase in dragSelect(start, now, phase) })
                    .padding(.horizontal, 10)
                    if s.photos.isEmpty && tether.incoming.isEmpty {
                        Text("Nessuna foto: collega la camera o importa da Foto / File").foregroundStyle(.secondary).padding(.top, 80)
                    }
                }
            }
            .background(Color.black)
            .navigationTitle(session?.name ?? "").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if selecting { Button("Annulla") { selecting = false; selected.removeAll() } }
                    else { Button("Fine") { tether.stop(); dismiss() } }
                }
                ToolbarItem(placement: .principal) {
                    HStack(spacing: 10) {
                        Text(session?.name ?? "").font(.headline).lineLimit(1)
                        CamPill(state: tether.camState, wifi: tether.wifiMode).fixedSize().onTapGesture { showTether = true }
                    }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                  if selecting {
                    Button(selected.count == shown.count && !shown.isEmpty ? "Nessuna" : "Tutte") {
                        selected = selected.count == shown.count ? [] : Set(shown.map(\.file))
                    }
                    Button(role: .destructive) { confirmDelete = true } label: { Label("Elimina", systemImage: "trash") }
                        .disabled(selected.isEmpty)
                    if let s = session { ExportButton(session: s, photos: shown.filter { selected.contains($0.file) }) }
                  } else {
                    Button { backpack = true } label: { Label("Modalità zaino", systemImage: "backpack") }
                    Button { selecting = true } label: { Label("Seleziona", systemImage: "checkmark.circle") }
                    Button { showTether = true } label: { Label("Impostazioni camera", systemImage: "camera.badge.ellipsis") }
                    Menu {
                        Button("Da Foto", systemImage: "photo.on.rectangle") { pickingPhotos = true }
                        Button("Da File", systemImage: "folder") { importingFiles = true }
                    } label: { Label("Importa", systemImage: "square.and.arrow.down") }
                  }
                }
            }
        }
        .sheet(isPresented: $showTether) { TetherView(tether: tether) }
        .alert(selected.count == 1 ? "Eliminare 1 foto dall'iPad?" : "Eliminare \(selected.count) foto dall'iPad?", isPresented: $confirmDelete) {
            Button("Elimina", role: .destructive) {
                for p in (session?.photos ?? []) where selected.contains(p.file) { store.removePhoto(p, from: id) }
                selected.removeAll(); selecting = false
            }
            Button("Annulla", role: .cancel) {}
        } message: {
            Text(selectedNotSynced > 0
                 ? (selectedNotSynced == 1
                    ? "Non si può annullare. Attenzione: 1 foto non è ancora stata mandata al Mac e andrà persa."
                    : "Non si può annullare. Attenzione: \(selectedNotSynced) foto non sono ancora state mandate al Mac e andranno perse.")
                 : "Non si può annullare. Sono già tutte in Capture One.")
        }
        .modifier(AskMissing(tether: tether, enabled: !showTether && viewing == nil && !backpack))
        .fullScreenCover(item: $viewing) { v in SessionViewer(start: v.id, sessionID: id, tether: tether, sort: sort, matches: matches) }
        .fullScreenCover(isPresented: $backpack) { BackpackView(tether: tether, sessionID: id) }
        .photosPicker(isPresented: $pickingPhotos, selection: $picks, matching: .images)
        .fileImporter(isPresented: $importingFiles, allowedContentTypes: [.image, .rawImage], allowsMultipleSelection: true) { r in
            guard case let .success(urls) = r else { return }
            for u in urls {
                let ok = u.startAccessingSecurityScopedResource()
                store.importFile(u, into: id, move: false)
                if ok { u.stopAccessingSecurityScopedResource() }
            }
        }
        .onChange(of: picks) { _, items in
            guard !items.isEmpty else { return }
            importing += items.count
            for it in items {
                Task {
                    if let f = try? await it.loadTransferable(type: PickedFile.self) {
                        store.importFile(f.url, into: id, move: true)
                        try? FileManager.default.removeItem(at: f.url.deletingLastPathComponent())
                    }
                    importing -= 1
                }
            }
            picks = []
        }
        .onAppear {
            guard let s = session else { return }
            tether.offlineDir = store.photosDir(s)
            tether.localSession = (id, s.created)
            tether.previewHere = false
            tether.onOfflineSaved = { [weak tether] url, shot in
                let store = OfflineStore.shared
                store.registerFile(url, in: id, shot: tether?.shotTime[shot])
                // stelle ed etichetta già scelte sull'anteprima: passano alla foto vera
                if let m = tether?.earlyMeta[shot], m != .init() {
                    store.update(id) { s in
                        if let i = s.photos.firstIndex(where: { $0.file == url.lastPathComponent }) { s.photos[i].rating = m.rating; s.photos[i].tag = m.tag }
                    }
                }
            }
            tether.start()          // la camera si collega da sola: basta attaccarla
        }
        .onDisappear { tether.stop() }
        .preferredColorScheme(.dark)
    }

    private func photoTile(_ s: OfflineSession, _ p: OfflinePhoto, key: String) -> some View {
        Thumb(session: s, photo: p, large: tile == 2)
            .overlay(alignment: .topTrailing) {
                if selecting {
                    Image(systemName: selected.contains(p.file) ? "checkmark.circle.fill" : "circle")
                        .font(.title2).symbolRenderingMode(.palette)
                        .foregroundStyle(.white, selected.contains(p.file) ? Color.orange : Color.black.opacity(0.35))
                        .padding(6)
                }
            }
            .overlay { if selecting && selected.contains(p.file) { RoundedRectangle(cornerRadius: 6).stroke(.orange, lineWidth: 3) } }
            .background { if selecting { GeometryReader { g in Color.clear.preference(key: TileFrames.self, value: [p.file: g.frame(in: .named("grid"))]) } } }
            .onTapGesture {
                if selecting { if selected.contains(p.file) { selected.remove(p.file) } else { selected.insert(p.file) } }
                else { viewing = Viewing(id: key) }
            }
            .contextMenu { Button("Elimina", systemImage: "trash", role: .destructive) { store.removePhoto(p, from: id) } }
    }

    private func header(_ s: OfflineSession) -> some View {
        HStack(spacing: 14) {
            Label(filtering ? "\(shown.count) di \(s.photos.count) foto" : "\(s.photos.count) foto", systemImage: "photo.stack")
            if selecting { Text("\(selected.count) selezionate").foregroundStyle(.orange) }
            if s.pending > 0 && s.macPath != nil { Text("\(s.pending) da mandare").foregroundStyle(.orange) }
            if importing > 0 { ProgressView(); Text("importo \(importing)…") }
            Spacer()
            Picker("Grandezza anteprime", selection: $tile) {
                Text("S").tag(0); Text("M").tag(1); Text("L").tag(2)
            }.pickerStyle(.segmented).frame(width: 120)
            Menu {
                Picker("Stelle", selection: $filter) {
                    Text("Tutte le stelle").tag(0)
                    ForEach(1...5, id: \.self) { Text(String(repeating: "★", count: $0) + " e più").tag($0) }
                }
                Picker("Etichetta", selection: $tagFilter) {
                    Text("Tutte le etichette").tag(-1)
                    Text("Senza etichetta").tag(0)
                    ForEach(1...7, id: \.self) { t in
                        Label(c1TagNames[t], systemImage: "circle.fill").tint(c1TagColors[t]).tag(t)
                    }
                }
                if filtering { Button("Togli i filtri", systemImage: "xmark") { filter = 0; tagFilter = -1 } }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: filtering ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    if filter > 0 { Text("\(filter)★+") }
                    if tagFilter > 0 { Circle().fill(c1TagColors[tagFilter]).frame(width: 10, height: 10) }
                    if tagFilter == 0 { Text("senza etichetta") }
                    if !filtering { Text("Filtra") }
                }
            }
            Menu {
                Picker("Ordine", selection: $sort) {
                    Text("Più recenti prima").tag(0)
                    Text("Più vecchie prima").tag(1)
                    Text("Nome A‑Z").tag(2)
                    Text("Nome Z‑A").tag(3)
                }
            } label: { Label(["Recenti", "Vecchie", "A‑Z", "Z‑A"][sort], systemImage: "arrow.up.arrow.down") }
            Label("~\(tether.freeShots) scatti", systemImage: "internaldrive").accessibilityLabel("Spazio per circa \(tether.freeShots) scatti")
                .foregroundStyle(tether.freeShots < 300 ? .orange : .secondary)
        }
        .lineLimit(1).fixedSize(horizontal: false, vertical: true)
        .font(.callout).padding(.horizontal, 16).padding(.vertical, 10)
        .onAppear { tether.refreshSpace() }
    }
}

/// Pallino di stato della camera, come nella console.
struct CamPill: View {
    let state: String
    var wifi = false
    private var info: (String, Color) {
        switch state {
        case "ready": return ("Pronta", .green)
        case "busy": return ("Ricevo scatto", .blue)
        case "error": return ("Errore", .red)
        case "prep": return ("Preparo la camera", .orange)
        case "wait": return (wifi ? "Cerco la camera in Wi‑Fi" : "Collega la camera", .orange)
        default: return ("Camera spenta", .gray)
        }
    }
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(info.1).frame(width: 9, height: 9)
                .shadow(color: info.1.opacity(0.8), radius: state == "ready" ? 4 : 0)
            Text(info.0).font(.footnote.weight(.semibold))
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(info.1.opacity(0.18), in: Capsule())
        .foregroundStyle(info.1 == .gray ? .secondary : .primary)
        .animation(.easeInOut(duration: 0.2), value: state)
    }
}

/// Riquadro di uno scatto che sta arrivando dalla camera.
private struct IncomingTile: View {
    let shot: TetherManager.Shot
    var preview: UIImage?
    var meta: TetherManager.EarlyMeta?
    var body: some View {
        Color(white: 0.12).aspectRatio(1, contentMode: .fit)
            .overlay {
                if let preview {
                    // l'anteprima arriva subito, il RAW intero continua sotto
                    Image(uiImage: preview).resizable().scaledToFit()
                        .overlay(alignment: .bottomLeading) {
                            HStack(spacing: 5) {
                                if shot.failed { Image(systemName: "exclamationmark.triangle.fill").font(.caption2).foregroundStyle(.orange) }
                                else { ProgressView().controlSize(.mini) }
                                Text(shot.rawBadge).font(.caption2.weight(.semibold).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
                            }
                            .padding(.horizontal, 7).padding(.vertical, 4)
                            .background(.black.opacity(0.6), in: Capsule()).padding(6)
                        }
                        .overlay(alignment: .topTrailing) {
                            if let m = meta, m.rating > 0 || m.tag > 0 {
                                HStack(spacing: 4) {
                                    if m.rating > 0 { Text(String(repeating: "★", count: m.rating)).font(.caption2).foregroundStyle(.yellow) }
                                    if m.tag > 0 { Circle().fill(c1TagColors[m.tag]).frame(width: 9, height: 9) }
                                }
                                .padding(.horizontal, 7).padding(.vertical, 4)
                                .background(.black.opacity(0.6), in: Capsule()).padding(6)
                            }
                        }
                } else {
                    VStack(spacing: 8) {
                        ProgressView()
                        Text(shot.name).font(.caption.monospaced()).foregroundStyle(.secondary)
                        Text(shot.rawBadge).font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

private struct Thumb: View {
    let session: OfflineSession
    let photo: OfflinePhoto
    var large = false
    @State private var img: UIImage?

    var body: some View {
        Color(white: 0.12)
            .aspectRatio(1, contentMode: .fit)
            .overlay { if let img { Image(uiImage: img).resizable().scaledToFit() } else { ProgressView() } }
            .overlay(alignment: .bottom) {
                HStack(spacing: 4) {
                    if photo.rating > 0 { Text(String(repeating: "★", count: photo.rating)).font(.caption2) }
                    Spacer()
                    if photo.synced { Image(systemName: "checkmark.circle.fill").font(.caption2).foregroundStyle(.green) }
                    if photo.tag > 0 { Circle().fill(c1TagColors[photo.tag]).frame(width: 10, height: 10) }
                }.padding(5).foregroundStyle(.yellow)
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .task(id: photo.file + (large ? "L" : "")) { if let i = await OfflineStore.shared.thumbnail(session, photo, large: large) { img = i } }
    }
}

// MARK: - Selezione trascinando

struct TileFrames: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) { value.merge(nextValue()) { $1 } }
}

/// Trascinando il dito in orizzontale si selezionano più foto; in verticale la griglia scorre come sempre.
struct DragSelect: ViewModifier {
    enum Phase { case began, changed, ended }
    let enabled: Bool
    let onDrag: (CGPoint, CGPoint, Phase) -> Void
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) { content.gesture(DragSelectRecognizer(enabled: enabled, onDrag: onDrag)) } else { content }
    }
}

@available(iOS 18.0, *)
struct DragSelectRecognizer: UIGestureRecognizerRepresentable {
    let enabled: Bool
    let onDrag: (CGPoint, CGPoint, DragSelect.Phase) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }
    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let g = UIPanGestureRecognizer(); g.delegate = context.coordinator; g.maximumNumberOfTouches = 1; return g
    }
    func updateUIGestureRecognizer(_ g: UIPanGestureRecognizer, context: Context) { context.coordinator.enabled = enabled }
    func handleUIGestureRecognizerAction(_ g: UIPanGestureRecognizer, context: Context) {
        let now = context.converter.localLocation
        let t = context.converter.localTranslation ?? .zero
        let start = CGPoint(x: now.x - t.x, y: now.y - t.y)
        switch g.state {
        case .began: context.coordinator.start = start; onDrag(start, now, .began)
        case .changed: onDrag(context.coordinator.start, now, .changed)
        default: onDrag(context.coordinator.start, now, .ended)
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var enabled = false
        var start: CGPoint = .zero
        /// parte solo se il dito si muove più in orizzontale che in verticale
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard enabled, let p = g as? UIPanGestureRecognizer else { return false }
            let v = p.velocity(in: p.view)
            return abs(v.x) > abs(v.y)
        }
    }
}

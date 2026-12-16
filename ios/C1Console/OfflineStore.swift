import SwiftUI
import ImageIO
import WebKit
import UniformTypeIdentifiers
import UserNotifications

// MARK: - Sessioni offline
// Una sessione creata sull'iPad senza Mac: le foto (dal tether o importate) restano qui con stelle e colori,
// e con «Sincronizza» il bridge crea la sessione vera in Capture One e le riceve.
// Su disco: Documents/Offline/<id>/session.json + Documents/Offline/<id>/Foto/<file>

struct OfflinePhoto: Codable, Identifiable, Hashable {
    var id: String { file }
    var file: String
    var rating = 0
    var tag = 0            // colori di Capture One: 1 rosso … 7 viola
    var synced = false
    var added = Date()
    var macFile: String?         // nome con cui è arrivata in Capture One
    var size: Int?
    var shot: Date?              // quando è stata scattata (dal tether), sull'ora dell'iPad
}

/// Sessione del Mac proseguita sull'iPad: come Capture One chiama le foto e quali nomi ci sono già.
struct MacSessionItem: Identifiable, Hashable { var id: String { db }; let name: String; let db: String; let loc: String; let date: Date? }
struct MacContinuation: Codable, Hashable {
    var format: String
    var counter: Int             // prossimo valore del contatore sul Mac
    var step: Int
    var names: [String]          // nomi (senza estensione) già presenti nella sessione sul Mac
}

struct OfflineSession: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var sub = ""                 // sottocartella dentro Immagini sul Mac
    var captureName = ""
    var captureSubs: [String] = []
    var selectsSubs: [String] = []
    var captureInto = ""
    var created = Date()
    var photos: [OfflinePhoto] = []
    var macPath: String?         // dove l'ha creata il bridge (per riprendere un sync interrotto)
    var macDoc: String?
    var macName: String?
    var verified: Date?
    var lastReport: String?      // tempo e velocità dell'ultimo sync
    var cont: MacContinuation?   // non nil: prosegue una sessione già esistente sul Mac (mai crearne una nuova)          // il Mac ha confermato che tutte le foto ci sono (nome e dimensione)

    var pending: Int { photos.filter { !$0.synced }.count }
    // una sessione proseguita conosce già la cartella sul Mac: è "fatta" solo quando ha foto e sono tutte arrivate
    var fullySynced: Bool { macPath != nil && pending == 0 && (cont == nil || !photos.isEmpty) }
}

@MainActor
final class OfflineStore: ObservableObject {
    static let shared = OfflineStore()
    @Published private(set) var sessions: [OfflineSession] = []

    nonisolated let root: URL = {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Offline", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    init() { load() }

    func dir(_ s: OfflineSession) -> URL { root.appendingPathComponent(s.id.uuidString, isDirectory: true) }
    func photosDir(_ s: OfflineSession) -> URL {
        let d = dir(s).appendingPathComponent("Foto", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    func url(_ s: OfflineSession, _ p: OfflinePhoto) -> URL { photosDir(s).appendingPathComponent(p.file) }
    func session(_ id: UUID) -> OfflineSession? { sessions.first { $0.id == id } }

    private func load() {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        sessions = dirs.compactMap { d in
            (try? Data(contentsOf: d.appendingPathComponent("session.json"))).flatMap { try? JSONDecoder().decode(OfflineSession.self, from: $0) }
        }.sorted { $0.created > $1.created }
    }

    private func save(_ s: OfflineSession) {
        try? FileManager.default.createDirectory(at: dir(s), withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(s) { try? d.write(to: dir(s).appendingPathComponent("session.json"), options: .atomic) }
    }

    func update(_ id: UUID, _ change: (inout OfflineSession) -> Void) {
        guard let i = sessions.firstIndex(where: { $0.id == id }) else { return }
        change(&sessions[i]); save(sessions[i])
    }

    @discardableResult
    func create(_ s: OfflineSession) -> OfflineSession {
        sessions.insert(s, at: 0); save(s); _ = photosDir(s); return s
    }

    func delete(_ id: UUID) {
        guard let s = session(id) else { return }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["cleanup-\(id)"])
        try? FileManager.default.removeItem(at: dir(s))
        sessions.removeAll { $0.id == id }
    }

    /// Un file già nella cartella Foto della sessione (scatto dal tether).
    /// Le foto restano in ordine di scatto: uno scatto recuperato dopo prende il suo posto tra gli altri,
    /// e così anche i numeri che avrà sul Mac.
    func registerFile(_ url: URL, in id: UUID, shot: Date? = nil) {
        update(id) { s in
            let file = url.lastPathComponent
            guard !s.photos.contains(where: { $0.file == file }) else { return }
            var p = OfflinePhoto(file: file); p.shot = shot
            guard let t = shot else { s.photos.append(p); return }
            let before = s.photos.lastIndex { q in
                let u = q.shot ?? q.added
                // stessa raffica (stesso secondo): vale il nome
                return abs(u.timeIntervalSince(t)) < 0.5 ? q.file.localizedStandardCompare(file) == .orderedAscending : u < t
            }
            s.photos.insert(p, at: before.map { $0 + 1 } ?? 0)
        }
    }

    /// Copia (o sposta) un file importato da Foto o da File.
    func importFile(_ src: URL, into id: UUID, move: Bool) {
        guard let s = session(id) else { return }
        let dest = TetherManager.unique(photosDir(s), src.lastPathComponent)
        do {
            if move { try FileManager.default.moveItem(at: src, to: dest) } else { try FileManager.default.copyItem(at: src, to: dest) }
            registerFile(dest, in: id)
        } catch {}
    }

    func removePhoto(_ p: OfflinePhoto, from id: UUID) {
        guard let s = session(id) else { return }
        try? FileManager.default.removeItem(at: url(s, p))
        try? FileManager.default.removeItem(at: thumbURL(s, p))
        try? FileManager.default.removeItem(at: thumbURL(s, p, large: true))
        update(id) { $0.photos.removeAll { $0.file == p.file } }
    }

    nonisolated func bytesSync(_ s: OfflineSession) -> Int64 {
        let d = root.appendingPathComponent(s.id.uuidString).appendingPathComponent("Foto")
        let files = (try? FileManager.default.contentsOfDirectory(at: d, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }
    func bytes(_ s: OfflineSession) -> Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(at: photosDir(s), includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    // MARK: miniature (anche dei NEF: ImageIO usa il JPEG incorporato)

    func thumbURL(_ s: OfflineSession, _ p: OfflinePhoto, large: Bool = false) -> URL {
        let d = dir(s).appendingPathComponent("Miniature", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d.appendingPathComponent(p.file + (large ? "@L.jpg" : ".jpg"))
    }

    nonisolated static func image(at url: URL, maxPixel: Int) -> UIImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                // dei RAW si usa il JPEG incorporato; degli altri no: spesso è una miniatura di 160 px
                (isRaw(url) ? kCGImageSourceCreateThumbnailFromImageIfAbsent : kCGImageSourceCreateThumbnailFromImageAlways): true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel] as CFDictionary)
        else { return embedded(url, maxPixel: maxPixel) }          // RAW che iPadOS non conosce
        return UIImage(cgImage: cg)
    }

    nonisolated static func isRaw(_ u: URL) -> Bool { UTType(filenameExtension: u.pathExtension)?.conforms(to: .rawImage) ?? false }

    nonisolated static func decode(_ jpeg: Data, orient: Int, maxPixel: Int) -> UIImage? {
        guard let src = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                    kCGImageSourceThumbnailMaxPixelSize: maxPixel] as CFDictionary) else { return nil }
        return UIImage(cgImage: cg, scale: 1, orientation: [3: .down, 6: .right, 8: .left][orient] ?? .up)
    }

    /// Il JPEG dentro un RAW (Z8: a piena risoluzione, nei primi MB del file)
    nonisolated static func embedded(_ url: URL, maxPixel: Int) -> UIImage? {
        guard isRaw(url), let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        guard let head = try? h.read(upToCount: 16 << 20), let (jpeg, o) = TetherManager.embeddedPreview(head) else { return nil }
        return decode(jpeg, orient: o, maxPixel: maxPixel)
    }

    /// Piena risoluzione per lo zoom: dei RAW il JPEG incorporato, non lo sviluppo
    nonisolated static func fullImage(at url: URL) -> UIImage? {
        if let img = embedded(url, maxPixel: 12_000), max(img.size.width, img.size.height) >= 2400 { return img }
        return image(at: url, maxPixel: 12_000)
    }

    func thumbnail(_ s: OfflineSession, _ p: OfflinePhoto, large: Bool = false) async -> UIImage? {
        let t = thumbURL(s, p, large: large), src = url(s, p)
        return await Task.detached(priority: .userInitiated) {
            if let d = try? Data(contentsOf: t), let i = UIImage(data: d), max(i.size.width, i.size.height) > 300 { return i }
            guard let i = Self.image(at: src, maxPixel: large ? 900 : 480) else { return nil }
            try? i.jpegData(compressionQuality: 0.8)?.write(to: t)
            return i
        }.value
    }
}

// MARK: - Sync verso il Mac

@MainActor
final class OfflineSync: ObservableObject {
    static let shared = OfflineSync()
    @Published private(set) var active: UUID?
    @Published private(set) var progress = ""
    @Published private(set) var done = 0
    @Published private(set) var total = 0
    @Published var lastError: String?
    private var cancelled = false
    private var link: PeerLink?

    func cancel() { cancelled = true }

    /// mac: indirizzo in rete, oppure nil + nome per il collegamento diretto
    func sync(_ id: UUID, url: URL?, macName: String) async {
        let store = OfflineStore.shared
        guard active == nil, var s = store.session(id) else { return }
        active = id; cancelled = false; lastError = nil
        done = 0; total = s.pending
        // con lo schermo bloccato iOS ferma l'app e l'invio si interrompe
        KeepAwake.on("sync")
        defer { active = nil; link?.stop(); link = nil; KeepAwake.off("sync") }

        var base = url
        if base == nil {
            progress = "Apro il collegamento diretto con \(macName)…"
            let l = PeerLink(macName: macName)
            do { try l.start(); link = l; base = PeerLink.localURL } catch { lastError = "Collegamento diretto non riuscito: \(error.localizedDescription)"; return }
        }
        guard let base else { return }
        let pin = await WKWebsiteDataStore.default().httpCookieStore.allCookies().first { $0.name == "c1pin" }?.value

        // 1. la sessione in Capture One
        progress = s.macPath == nil ? "Creo la sessione in Capture One…" : "Riapro la sessione in Capture One…"
        var req = URLRequest(url: base.appendingPathComponent("sync/session"))
        req.httpMethod = "POST"; req.timeoutInterval = 60
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let pin { req.setValue("c1pin=\(pin)", forHTTPHeaderField: "Cookie") }
        var body: [String: Any] = ["name": s.name, "sub": s.sub, "captureName": s.captureName,
                                   "captureSubs": s.captureSubs, "selectsSubs": s.selectsSubs, "captureInto": s.captureInto]
        if let p = s.macPath { body["resumePath"] = p }
        if s.cont != nil { body["mustResume"] = true }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            guard (resp as? HTTPURLResponse)?.statusCode == 200, obj?["ok"] as? Bool == true,
                  let path = obj?["path"] as? String, let doc = obj?["doc"] as? String else {
                lastError = obj?["err"] as? String ?? "Il Mac non ha creato la sessione (\((resp as? HTTPURLResponse)?.statusCode ?? 0))"; return
            }
            store.update(id) { ss in
                ss.macPath = path; ss.macDoc = doc; ss.macName = macName
                // sessione proseguita: il contatore può essere andato avanti sul Mac nel frattempo
                if ss.cont != nil, let n = obj?["counter"] as? Int { ss.cont!.counter = n; if let f = obj?["nameFormat"] as? String { ss.cont!.format = f } }
            }
            // formato dei nomi di Capture One, per i provini fatti prima di mandare le foto
            if let f = obj?["nameFormat"] as? String {
                C1Naming.learn(format: f, newSessionCounter: s.macPath == nil ? obj?["counter"] as? Int : nil)
            }
            s = store.session(id) ?? s
        } catch { lastError = "Mac non raggiungibile: \(error.localizedDescription)"; return }

        // 2. le foto: tre in viaggio insieme, e mentre viaggiano il Mac mette in sessione quelle già arrivate.
        // Entrano sempre nell'ordine di scatto, così i numeri dati da Capture One restano in sequenza.
        let t0 = Date(); var sentBytes: Int64 = 0
        let queue = s.photos.filter { !$0.synced }
        let uploadURL = base.appendingPathComponent("tether/upload"), commitURL = base.appendingPathComponent("sync/commit"), doc = s.macDoc ?? ""
        var arrived: [Int: String] = [:]        // posizione → gettone della foto messa da parte sul Mac ("" = niente da mettere in sessione)
        var sizes: [Int: Int] = [:]
        var nextUp = 0, nextIn = 0, flying = 0, committing = false
        var failure: String?
        func markSynced(_ i: Int, as macFile: String) {
            let file = queue[i].file
            store.update(id) { ss in
                if let k = ss.photos.firstIndex(where: { $0.file == file }) { ss.photos[k].synced = true; ss.photos[k].macFile = macFile; ss.photos[k].size = sizes[i] ?? -1 }
            }
            done += 1
            let mb = Double(sentBytes) / 1_048_576
            progress = String(format: "Invio: %d di %d · %.0f MB/s", done, total, mb / max(Date().timeIntervalSince(t0), 0.01))
        }
        progress = "Invio: 0 di \(total)"
        await withTaskGroup(of: SyncEvent.self) { group in
            @MainActor func fill() {
                while flying < 3, nextUp < queue.count, failure == nil, !cancelled {
                    let i = nextUp, p = queue[i]; nextUp += 1
                    guard store.session(id)?.photos.contains(where: { $0.file == p.file }) == true else { arrived[i] = ""; continue }   // tolta nel frattempo
                    let file = store.url(s, p)
                    flying += 1
                    group.addTask { await Self.upload(i, file: file, name: p.file, rating: p.rating, tag: p.tag, doc: doc, to: uploadURL, pin: pin) }
                }
            }
            @MainActor func commitReady() {
                guard !committing else { return }
                var batch: [(i: Int, file: [String: Any])] = []
                while let token = arrived[nextIn], batch.count < 20 {
                    let i = nextIn; nextIn += 1; arrived[i] = nil
                    // stelle e colori letti adesso: possono essere cambiati durante l'invio
                    guard !token.isEmpty, let p = store.session(id)?.photos.first(where: { $0.file == queue[i].file }) else { continue }
                    batch.append((i, ["token": token, "name": p.file, "rating": p.rating, "tag": p.tag]))
                }
                guard !batch.isEmpty, let body = try? JSONSerialization.data(withJSONObject: ["doc": doc, "files": batch.map(\.file)]) else { return }
                committing = true
                let idx = batch.map(\.i)
                group.addTask { await Self.commit(idx, body: body, to: commitURL, pin: pin) }
            }
            fill(); commitReady()
            for await e in group {
                switch e {
                case let .uploaded(i, token, name, size):
                    flying -= 1; sizes[i] = size; sentBytes += Int64(max(size, 0))
                    if let token { arrived[i] = token }
                    else { arrived[i] = ""; markSynced(i, as: name ?? queue[i].file) }     // bridge precedente: l'ha già messa in sessione
                case let .uploadFailed(err):
                    flying -= 1; if failure == nil { failure = err }
                case let .committed(idx, names, err):
                    committing = false
                    for (i, n) in zip(idx, names) { markSynced(i, as: n) }
                    if let err { if failure == nil { failure = err }; nextIn = queue.count }     // non mettere le successive: si perderebbe l'ordine
                }
                fill(); commitReady()
            }
        }
        if let failure { lastError = failure; return }
        if cancelled && nextUp < queue.count { progress = "Interrotto"; return }
        let secs = Date().timeIntervalSince(t0), mb = Double(sentBytes) / 1_048_576
        let how = url == nil ? "collegamento diretto" : base.port == 8789 ? "cavo USB" : "Wi‑Fi (\(base.host() ?? "rete"))"
        let report = String(format: "%d foto, %.0f MB in %.1f s (%.1f MB/s) via %@", done, mb, secs, mb / max(secs, 0.01), how)
        store.update(id) { $0.lastReport = report }
        await verify(id, base: base, pin: pin, report: report)
        if lastError == nil { progress = "Verificata · " + report }
    }

    private enum SyncEvent: Sendable {
        case uploaded(Int, token: String?, name: String?, size: Int)
        case uploadFailed(String)
        case committed([Int], names: [String], err: String?)
    }

    private nonisolated static func upload(_ i: Int, file: URL, name: String, rating: Int, tag: Int, doc: String, to url: URL, pin: String?) async -> SyncEvent {
        var c = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        c.queryItems = [.init(name: "name", value: name), .init(name: "sync", value: "1"), .init(name: "stage", value: "1"), .init(name: "doc", value: doc),
                        .init(name: "rating", value: String(rating)), .init(name: "tag", value: String(tag))]
        var r = URLRequest(url: c.url!)
        r.httpMethod = "POST"; r.timeoutInterval = 300
        r.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        if let pin { r.setValue("c1pin=\(pin)", forHTTPHeaderField: "Cookie") }
        do {
            let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
            let (data, resp) = try await URLSession.shared.upload(for: r, fromFile: file)
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            guard (resp as? HTTPURLResponse)?.statusCode == 200, obj?["ok"] as? Bool == true else {
                return .uploadFailed(obj?["err"] as? String ?? "Invio di \(name) non riuscito")
            }
            return .uploaded(i, token: obj?["token"] as? String, name: obj?["name"] as? String, size: size)
        } catch { return .uploadFailed("Invio interrotto: \(error.localizedDescription). Premi di nuovo «Sincronizza» per continuare.") }
    }

    private nonisolated static func commit(_ idx: [Int], body: Data, to url: URL, pin: String?) async -> SyncEvent {
        var r = URLRequest(url: url)
        r.httpMethod = "POST"; r.timeoutInterval = 120
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let pin { r.setValue("c1pin=\(pin)", forHTTPHeaderField: "Cookie") }
        r.httpBody = body
        do {
            let (data, _) = try await URLSession.shared.data(for: r)
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let names = obj?["names"] as? [String] ?? []
            return .committed(idx, names: names, err: obj?["ok"] as? Bool == true ? nil : obj?["err"] as? String ?? "Il Mac non ha messo le foto in sessione")
        } catch { return .committed(idx, names: [], err: "Invio interrotto: \(error.localizedDescription). Premi di nuovo «Sincronizza» per continuare.") }
    }

    /// «Prosegui sull'iPad»: crea una sessione locale legata a quella aperta adesso in Capture One.
    /// Al rientro il sync riapre quella stessa sessione sul Mac e aggiunge le foto dopo l'ultima, con i nomi in sequenza.
    /// Sessioni presenti sul Mac (anche chiuse), per sceglierne una da proseguire.
    func macSessions(base: URL) async throws -> [MacSessionItem] {
        let pin = await WKWebsiteDataStore.default().httpCookieStore.allCookies().first { $0.name == "c1pin" }?.value
        var req = URLRequest(url: base.appendingPathComponent("sync/sessions")); req.timeoutInterval = 30
        if let pin { req.setValue("c1pin=\(pin)", forHTTPHeaderField: "Cookie") }
        let (data, resp) = try await URLSession.shared.data(for: req)
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard (resp as? HTTPURLResponse)?.statusCode == 200, let items = obj?["items"] as? [[String: Any]] else {
            throw NSError(domain: "C1", code: 1, userInfo: [NSLocalizedDescriptionKey: obj?["err"] as? String ?? "Il Mac non ha risposto"])
        }
        let iso = ISO8601DateFormatter()
        return items.compactMap { it in
            guard let db = it["db"] as? String, !db.isEmpty else { return nil }
            return MacSessionItem(name: it["name"] as? String ?? "", db: db, loc: it["loc"] as? String ?? "",
                                  date: (it["date"] as? String).flatMap { iso.date(from: $0) })
        }
    }

    /// db nil: la sessione aperta adesso in Capture One; altrimenti quella scelta dall'elenco, letta senza aprirla.
    func continueOnIPad(base: URL, macName: String, db: String? = nil) async throws -> OfflineSession {
        let pin = await WKWebsiteDataStore.default().httpCookieStore.allCookies().first { $0.name == "c1pin" }?.value
        var u = URLComponents(url: base.appendingPathComponent(db == nil ? "sync/current" : "sync/peek"), resolvingAgainstBaseURL: false)!
        if let db { u.queryItems = [.init(name: "db", value: db)] }
        var req = URLRequest(url: u.url!); req.timeoutInterval = 20
        if let pin { req.setValue("c1pin=\(pin)", forHTTPHeaderField: "Cookie") }
        let (data, resp) = try await URLSession.shared.data(for: req)
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard (resp as? HTTPURLResponse)?.statusCode == 200, obj?["ok"] as? Bool == true,
              let path = obj?["path"] as? String, let doc = obj?["doc"] as? String else {
            throw NSError(domain: "C1", code: 1, userInfo: [NSLocalizedDescriptionKey: obj?["err"] as? String ?? "Il Mac non ha risposto"])
        }
        let store = OfflineStore.shared
        // la stessa sessione del Mac già proseguita e non ancora sincronizzata: si riprende quella, niente doppioni
        if let old = store.sessions.first(where: { $0.cont != nil && $0.macPath == path && !$0.fullySynced }) { return old }
        var s = OfflineSession(name: doc)
        s.captureName = obj?["captureName"] as? String ?? ""
        s.macPath = path; s.macDoc = doc; s.macName = macName
        s.cont = MacContinuation(format: obj?["nameFormat"] as? String ?? "", counter: obj?["counter"] as? Int ?? 1,
                                 step: max(1, obj?["step"] as? Int ?? 1), names: obj?["names"] as? [String] ?? [])
        return store.create(s)
    }

    /// Per le prove di velocità: dimentica il sync fatto e alla prossima «Sincronizza» crea una sessione nuova sul Mac.
    func resetForResync(_ id: UUID) {
        let store = OfflineStore.shared
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["cleanup-\(id)"])
        store.update(id) { s in
            s.macPath = nil; s.macDoc = nil; s.verified = nil
            for i in s.photos.indices { s.photos[i].synced = false; s.photos[i].macFile = nil }
        }
    }

    /// Verifica da sola (dal menu della sessione): stesso collegamento del sync.
    func verifyOnly(_ id: UUID, url: URL?, macName: String) async {
        guard active == nil else { return }
        active = id; lastError = nil
        KeepAwake.on("sync")
        defer { active = nil; link?.stop(); link = nil; KeepAwake.off("sync") }
        var base = url
        if base == nil {
            let l = PeerLink(macName: macName)
            do { try l.start(); link = l; base = PeerLink.localURL } catch { lastError = "Collegamento diretto non riuscito"; return }
        }
        let pin = await WKWebsiteDataStore.default().httpCookieStore.allCookies().first { $0.name == "c1pin" }?.value
        if let base { await verify(id, base: base, pin: pin) }
    }

    /// Chiede al Mac di controllare file per file (nome e dimensione). Solo se ci sono tutti la sessione è "verificata":
    /// allora l'app propone di eliminarla e mette un promemoria per il giorno dopo.
    private func verify(_ id: UUID, base: URL, pin: String?, report: String? = nil) async {
        let store = OfflineStore.shared
        guard let s = store.session(id), let path = s.macPath else { return }
        progress = "Controllo che sul Mac ci siano tutte le foto…"
        var req = URLRequest(url: base.appendingPathComponent("sync/verify"))
        req.httpMethod = "POST"; req.timeoutInterval = 120
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let pin { req.setValue("c1pin=\(pin)", forHTTPHeaderField: "Cookie") }
        let files: [[String: Any]] = s.photos.map { ["id": $0.file, "name": $0.macFile ?? $0.file, "size": $0.size ?? -1] }
        var body: [String: Any] = ["path": path, "files": files]
        if let report { body["report"] = report }       // finisce nel registro del bridge
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], obj["ok"] as? Bool == true,
                  let missing = obj["missing"] as? [String] else { lastError = "Il Mac non ha risposto alla verifica"; return }
            if missing.isEmpty {
                store.update(id) { $0.verified = Date() }
                progress = "Verificata: tutte le \(s.photos.count) foto sono sul Mac"
                scheduleReminder(store.session(id) ?? s)
            } else {
                let miss = Set(missing)
                store.update(id) { ss in
                    ss.verified = nil
                    for i in ss.photos.indices where miss.contains(ss.photos[i].file) { ss.photos[i].synced = false }
                }
                lastError = "Sul Mac mancano \(missing.count) foto di «\(s.name)»: premi «Sincronizza» per rimandarle."
            }
        } catch { lastError = "Verifica non riuscita: \(error.localizedDescription)" }
    }

    private func scheduleReminder(_ s: OfflineSession) {
        let c = UNUserNotificationCenter.current()
        c.requestAuthorization(options: [.alert, .sound]) { ok, _ in
            guard ok else { return }
            let gb = Double(OfflineStore.shared.bytesSync(s)) / 1_073_741_824
            let n = UNMutableNotificationContent()
            n.title = "Puoi liberare spazio sull'iPad"
            n.body = String(format: "«%@» è già tutta in Capture One (verificata). Eliminala dall'iPad per recuperare %.1f GB.", s.name, gb)
            n.sound = .default
            let t = UNTimeIntervalNotificationTrigger(timeInterval: 24 * 3600, repeats: false)
            c.add(UNNotificationRequest(identifier: "cleanup-\(s.id)", content: n, trigger: t))
        }
    }
}

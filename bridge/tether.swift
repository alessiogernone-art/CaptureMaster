import Foundation
import Network

// MARK: - Tether dall'iPad: la camera è collegata all'iPad, i file arrivano qui
// L'app per iPad manda ogni scatto con POST /tether/upload?name=<file>. Il bridge lo salva nella cartella
// Capture della sessione aperta: Capture One lo vede da solo (come col tether vero) e noi lo selezioniamo.

private let tetherQ = DispatchQueue(label: "tether")
private let incomingDir: URL = {
    let d = supportDir.appendingPathComponent("incoming", isDirectory: true)
    try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
}()

private func httpReply(_ c: NWConnection, _ status: String, _ obj: [String: Any]) {
    let body = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data()
    let head = "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
    c.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in c.cancel() })
}

/// Riceve il corpo della richiesta direttamente su file (un NEF pesa decine di MB).
func receiveTetherUpload(_ c: NWConnection, head: String, initial: Data) {
    let lines = head.components(separatedBy: "\r\n")
    let target = lines.first?.split(separator: " ").dropFirst().first.map(String.init) ?? ""
    let len = lines.first { $0.lowercased().hasPrefix("content-length:") }
        .flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) } ?? -1
    let rawName = URLComponents(string: target)?.queryItems?.first { $0.name == "name" }?.value ?? ""
    let name = (rawName as NSString).lastPathComponent.replacingOccurrences(of: ":", with: "_")
    guard len > 0, len < 1 << 31, !name.isEmpty, !name.hasPrefix(".") else {
        httpReply(c, "400 Bad Request", ["ok": false, "err": "richiesta non valida"]); return
    }
    let tmp = incomingDir.appendingPathComponent(UUID().uuidString)
    FileManager.default.createFile(atPath: tmp.path, contents: nil)
    guard let fh = try? FileHandle(forWritingTo: tmp) else { httpReply(c, "500 Internal Server Error", ["ok": false, "err": "disco"]); return }
    var got = 0
    let t0 = Date()
    func write(_ d: Data) { let n = min(d.count, len - got); if n > 0 { fh.write(d.prefix(n)); got += n } }
    func finish() {
        try? fh.close()
        guard got == len else { try? FileManager.default.removeItem(at: tmp); log("tether: \(name) arrivato a metà"); c.cancel(); return }
        let secs = Date().timeIntervalSince(t0)
        if name == "instantpreview.jpg" {     // anteprima immediata da mostrare sopra Capture One
            let q = URLComponents(string: target)?.queryItems ?? []
            let raw = q.first { $0.name == "raw" }?.value ?? ""
            let o = Int(q.first { $0.name == "o" }?.value ?? "1") ?? 1
            let jpeg = (try? Data(contentsOf: tmp)) ?? Data()
            try? FileManager.default.removeItem(at: tmp)
            httpReply(c, "200 OK", ["ok": true])
            tetherQ.async { showInstantOnMac(jpeg: jpeg, rawName: raw, orientation: o) }
            return
        }
        if name == "camlog.txt" {       // registro della camera mandato dall'app: lo scriviamo qui
            let text = (try? String(contentsOf: tmp, encoding: .utf8)) ?? ""
            try? FileManager.default.removeItem(at: tmp)
            for line in text.split(separator: "\n") { log("[iPad camera] " + line) }
            httpReply(c, "200 OK", ["ok": true]); return
        }
        let q = URLComponents(string: target)?.queryItems ?? []
        func qv(_ k: String) -> String { q.first { $0.name == k }?.value ?? "" }
        if qv("sync") == "1" {        // foto di una sessione offline dell'iPad: niente selezione né regolazioni, solo stelle e colore
            let speed = String(format: "%.1f MB in %.2f s, %.0f MB/s", Double(len) / 1_048_576, secs, Double(len) / 1_048_576 / max(secs, 0.001))
            if qv("stage") == "1" {       // solo messa da parte: il nome in sessione lo prende con /sync/commit, nell'ordine di scatto
                let token = UUID().uuidString
                do {
                    try FileManager.default.moveItem(at: tmp, to: stagedURL(token))
                    log("sync: ricevuta \(name) (\(speed))")
                    httpReply(c, "200 OK", ["ok": true, "token": token])
                } catch {
                    try? FileManager.default.removeItem(at: tmp)
                    httpReply(c, "500 Internal Server Error", ["ok": false, "err": error.localizedDescription])
                }
                return
            }
            let doc = qv("doc"), item = SyncItem(tmp: tmp, name: name, rating: Int(qv("rating")) ?? 0, tag: Int(qv("tag")) ?? 0)
            tetherQ.async {
                let (names, err) = syncIngest([item], doc: doc)
                if let n = names.first {
                    log("sync: \(n) (\(speed))")
                    httpReply(c, "200 OK", ["ok": true, "name": n])
                } else {
                    try? FileManager.default.removeItem(at: tmp)
                    httpReply(c, "409 Conflict", ["ok": false, "err": err ?? "errore"])
                }
            }
            return
        }
        tetherQ.async {
            do {
                let dest = try tetherIngest(tmp, name: name)
                log(String(format: "tether: %@ (%.1f MB in %.1f s)", dest.lastPathComponent, Double(len) / 1_048_576, secs))
                httpReply(c, "200 OK", ["ok": true, "name": dest.lastPathComponent, "secs": secs])
                broadcast(["t": "tetherIn", "name": dest.lastPathComponent, "mb": Double(len) / 1_048_576, "secs": secs])
                selectWhenReady(dest.deletingPathExtension().lastPathComponent, tries: 100, adj: nextCaptureAdjustSource(), original: name)
            } catch {
                try? FileManager.default.removeItem(at: tmp)
                httpReply(c, "500 Internal Server Error", ["ok": false, "err": error.localizedDescription])
            }
        }
    }
    write(initial)
    func more() {
        if got >= len { finish(); return }
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, done, err in
            if let data { write(data) }
            if got >= len || done || err != nil { finish() } else { more() }
        }
    }
    more()
}

/// Cartella Capture della sessione aperta (da chiamare sul main). Una sessione riaperta può darla relativa
/// alla cartella della sessione ("file :Capture", senza percorso completo): la risolviamo a partire da lì.
func currentCaptureFolder() -> URL? {
    guard let d = try? get(prop("COcf", of: prop("Cudo"))) else { return nil }
    if let u = d.fileURLValue, u.isFileURL, u.path.hasPrefix("/") { return u }
    let raw = d.stringValue ?? ""
    if raw.hasPrefix("/") { return URL(fileURLWithPath: raw) }
    // relativa: dentro la cartella della sessione (cartella del documento + nome della sessione)
    guard let parent = NSAppleScript(source: "tell application id \"\(bundleID)\" to set p to path of current document\nreturn POSIX path of p")?
            .executeAndReturnError(nil).stringValue, parent.hasPrefix("/") else { return nil }
    var u = URL(fileURLWithPath: parent, isDirectory: true).appendingPathComponent(currentDocBase(), isDirectory: true)
    let parts = (raw.isEmpty ? (d.fileURLValue?.relativeString ?? "") : raw).split(whereSeparator: { $0 == ":" || $0 == "/" })
    for part in parts where part != "." && part != ".." { u.appendPathComponent(String(part), isDirectory: true) }
    return u
}

/// Contatore di Capture One nei formati dei nomi: "[Contatore]", "[Contatore a 4 Numeri]", "[Counter 4 Digits]"…
/// Restituisce le cifre minime (4 se non indicate), nil se il segnaposto non è il contatore delle acquisizioni.
func counterDigits(_ token: String) -> Int? {
    let t = token.lowercased()
    guard t.hasPrefix("contatore") || t.hasPrefix("counter") || t.hasPrefix("capture counter") else { return nil }
    for w in ["fotocamera", "camera", "importazione", "import", "output", "uscita", "esportazione", "export"] where t.contains(w) { return nil }
    return Int(t.filter(\.isNumber)).map { max(1, min($0, 9)) } ?? 4
}

/// Sposta il file nella cartella Capture della sessione aperta, senza sovrascrivere niente.
private func tetherIngest(_ tmp: URL, name: String) throws -> URL {
    guard let folder = DispatchQueue.main.sync(execute: { currentCaptureFolder() }) else {
        throw AEError(code: 0, msg: "Cartella Capture della sessione non trovata")
    }
    let fm = FileManager.default
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    let ext = (name as NSString).pathExtension
    let dot = ext.isEmpty ? "" : "." + ext
    let base = captureBaseName(original: (name as NSString).deletingPathExtension)
    var dest = folder.appendingPathComponent(base + dot)
    var i = 1
    while fm.fileExists(atPath: dest.path) { dest = folder.appendingPathComponent("\(base)-\(i).\(ext)"); i += 1 }
    try fm.moveItem(at: tmp, to: dest)
    return dest
}

/// Cartella della sessione: quella che contiene il file .cosessiondb, risalendo dalla cartella Capture.
func sessionRoot(from folder: URL) -> URL? {
    var u = folder
    for _ in 0..<6 {
        if let list = try? FileManager.default.contentsOfDirectory(atPath: u.path), list.contains(where: { $0.hasSuffix(".cosessiondb") }) { return u }
        let up = u.deletingLastPathComponent(); if up.path == u.path { break }; u = up
    }
    return nil
}

/// Tutti i file della sessione (nome in minuscolo → percorso e dimensione), senza le cartelle interne di Capture One.
func sessionFiles(_ root: URL) -> [String: (url: URL, size: Int)] {
    var out: [String: (url: URL, size: Int)] = [:]
    let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey, .isDirectoryKey], options: [.skipsHiddenFiles])
    while let u = e?.nextObject() as? URL {
        let v = try? u.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isDirectoryKey])
        if u.lastPathComponent == "CaptureOne" || u.pathExtension == "cosessiondb" {
            // solo sulle cartelle: chiamato su un file, l'enumeratore salterebbe la cartella successiva (es. Selects)
            if v?.isDirectory == true { e?.skipDescendants() }
            continue
        }
        if v?.isRegularFile == true { out[u.lastPathComponent.lowercased()] = (u, v?.fileSize ?? -1) }
    }
    return out
}

struct SyncItem { let tmp: URL; let name: String; let rating: Int; let tag: Int }

private func stagedURL(_ token: String) -> URL { incomingDir.appendingPathComponent("staged-" + token) }

/// Foto messe da parte da un sync interrotto: sull'iPad risultano ancora da mandare, quindi dopo un giorno si tolgono.
func cleanStaged() {
    let files = (try? FileManager.default.contentsOfDirectory(at: incomingDir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
    for f in files where f.lastPathComponent.hasPrefix("staged-") {
        let d = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
        if Date().timeIntervalSince(d) > 86400 { try? FileManager.default.removeItem(at: f) }
    }
}

/// Mette in sessione un gruppo di foto dell'iPad, nell'ordine dato. Cartella, formato dei nomi e contatore si chiedono
/// a Capture One una volta per gruppo, non per ogni foto. Si ferma al primo errore: restituisce i nomi dati fin lì.
/// (da chiamare su tetherQ)
private func syncIngest(_ items: [SyncItem], doc: String) -> (names: [String], err: String?) {
    let fm = FileManager.default
    var names: [String] = []
    do {
        let (folder, start): (URL, CaptureNaming) = try DispatchQueue.main.sync {
            if currentDocBase() != docBase(doc) {
                throw AEError(code: 0, msg: "In Capture One è aperta un'altra sessione: riapri “\(docBase(doc))” e riprova")
            }
            guard let u = currentCaptureFolder() else { throw AEError(code: 0, msg: "Cartella Capture della sessione non trovata") }
            return (u, CaptureNaming.current())
        }
        var naming = start
        // il contatore avanza in Capture One anche se ci fermiamo a metà
        defer { if naming.counter != start.counter { let n = naming.counter; DispatchQueue.main.sync { CaptureNaming.setCounter(n) } } }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        // Il nome non deve esistere in NESSUNA cartella della sessione (Capture, Selects, sottocartelle…),
        // altrimenti due file diversi avrebbero lo stesso nome.
        var existing = sessionFiles(sessionRoot(from: folder) ?? folder)
        for it in items {
            let ext = (it.name as NSString).pathExtension, dot = ext.isEmpty ? "" : "." + ext
            let original = (it.name as NSString).deletingPathExtension
            let size = ((try? fm.attributesOfItem(atPath: it.tmp.path)[.size]) as? NSNumber)?.intValue ?? -1
            guard size > 0 else { throw AEError(code: 0, msg: "\(it.name) non è più sul Mac: premi di nuovo «Sincronizza»") }
            var placed: URL?
            // Stessa foto già arrivata, anche con un altro nome (il Mac l'aveva salvata ma la risposta all'iPad si è persa):
            // la riconosciamo dal contenuto identico e non ne facciamo un doppione né consumiamo un numero del contatore.
            if let same = existing.values.first(where: {
                $0.size == size && $0.url.pathExtension.lowercased() == ext.lowercased() && fm.contentsEqual(atPath: $0.url.path, andPath: it.tmp.path)
            }) {
                try? fm.removeItem(at: it.tmp)
                log("sync: \(it.name) è già nella sessione come \(same.url.lastPathComponent), non lo copio di nuovo")
                placed = same.url
            }
            var tries = 0
            while placed == nil {
                tries += 1
                if tries > 500 { throw AEError(code: 0, msg: "Non trovo un nome libero per \(it.name)") }
                let (base, usedCounter) = naming.next(original: original)
                var file = base + dot
                if existing[file.lowercased()] != nil {
                    if usedCounter { log("sync: \(file) esiste già nella sessione, passo al numero successivo"); continue }
                    var i = 1          // senza contatore il nome si ripeterebbe: numero in coda, come Capture One
                    repeat { file = "\(base)-\(i)\(dot)"; i += 1 }
                    while existing[file.lowercased()] != nil || fm.fileExists(atPath: folder.appendingPathComponent(file).path)
                }
                let dest = folder.appendingPathComponent(file)
                try fm.moveItem(at: it.tmp, to: dest)     // moveItem non sovrascrive mai: se nel frattempo è comparso, dà errore
                existing[file.lowercased()] = (dest, size)
                placed = dest
            }
            let n = placed!.lastPathComponent
            names.append(n)
            if it.rating > 0 || it.tag > 0 { queueMeta((n as NSString).deletingPathExtension, rating: it.rating, tag: it.tag) }
        }
        return (names, nil)
    } catch { return (names, error.localizedDescription) }
}

/// Secondo passo del sync: le foto messe da parte entrano in sessione, nell'ordine mandato dall'iPad.
func syncCommit(_ c: NWConnection, request: String) {
    let body = request.range(of: "\r\n\r\n").map { String(request[$0.upperBound...]) } ?? ""
    guard let m = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any],
          let doc = m["doc"] as? String, !doc.isEmpty, let files = m["files"] as? [[String: Any]] else {
        httpReply(c, "400 Bad Request", ["ok": false, "err": "richiesta non valida"]); return
    }
    var items: [SyncItem] = []
    for f in files {
        let name = ((f["name"] as? String ?? "") as NSString).lastPathComponent.replacingOccurrences(of: ":", with: "_")
        guard let t = f["token"] as? String, UUID(uuidString: t) != nil, !name.isEmpty, !name.hasPrefix(".") else {
            httpReply(c, "400 Bad Request", ["ok": false, "err": "richiesta non valida"]); return
        }
        items.append(SyncItem(tmp: stagedURL(t), name: name, rating: f["rating"] as? Int ?? 0, tag: f["tag"] as? Int ?? 0))
    }
    tetherQ.async {
        let t0 = Date()
        let (names, err) = syncIngest(items, doc: doc)
        if let a = names.first, let b = names.last {
            log(String(format: "sync: in sessione %d foto, %@ → %@ (%.2f s)", names.count, a, b, Date().timeIntervalSince(t0)))
        }
        var r: [String: Any] = ["ok": err == nil, "names": names]
        if let err { r["err"] = err; log("sync: \(err)") }
        httpReply(c, "200 OK", r)
    }
}

/// Sessioni presenti sul Mac (anche non aperte), per proseguirne una sull'iPad senza aprirla in Capture One.
func syncSessions(_ c: NWConnection) {
    libraryQ.async {
        let items: [[String: Any]] = (libraryList()["items"] as? [[String: Any]] ?? [])
            .filter { $0["kind"] as? String == "session" && $0["online"] as? Bool == true }
            .map { it in
                let db = it["path"] as? String ?? ""
                return ["name": it["name"] ?? "", "db": db, "path": (db as NSString).deletingLastPathComponent,
                        "loc": it["loc"] ?? "", "date": it["date"] ?? ""]
            }
        httpReply(c, "200 OK", ["ok": true, "items": items])
    }
}

/// Legge una sessione senza aprirla: nomi dei file già presenti, contatore e formato dei nomi (dal database, in sola lettura).
/// Sono solo una previsione per l'iPad: al sync i nomi veri li dà Capture One, con tutti i controlli di tetherIngest.
func syncPeek(_ c: NWConnection, request: String) {
    let target = request.split(separator: " ").dropFirst().first.map(String.init) ?? ""
    let db = URLComponents(string: target)?.queryItems?.first { $0.name == "db" }?.value ?? ""
    tetherQ.async {
        let fm = FileManager.default
        guard db.hasSuffix(".cosessiondb"), fm.fileExists(atPath: db) else {
            httpReply(c, "404 Not Found", ["ok": false, "err": "Non trovo più questa sessione sul Mac (spostata, rinominata o su un disco scollegato)"]); return
        }
        let root = (db as NSString).deletingLastPathComponent
        let doc = docBase((db as NSString).lastPathComponent)
        // è proprio quella aperta adesso: valori veri da Capture One
        if DispatchQueue.main.sync(execute: { currentDocBase() }) == doc { syncCurrent(c); return }
        var r: [String: Any] = ["ok": true, "path": root, "doc": doc, "nameFormat": "", "captureName": doc, "counter": 0, "step": 1, "live": false]
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        let uri = "file:" + (db.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? db) + "?immutable=1"
        p.arguments = ["-readonly", "-json", uri, "select ZCAPTURECOUNTER as c, ZCAPTURECOUNTERINCREMENT as i, ZCAPTURENAMINGNAME as n, ZCAPTURENAMINGTOKENBASEDFORMAT as f from ZCOLLECTION where ZCAPTURENAMINGTOKENBASEDFORMAT is not null order by Z_PK limit 1"]
        let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice
        if (try? p.run()) != nil {
            let data = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
            if let row = ((try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]])?.first {
                if let n = row["c"] as? Int { r["counter"] = n }
                if let n = row["i"] as? Int, n > 0 { r["step"] = n }
                if let n = row["n"] as? String, !n.isEmpty { r["captureName"] = n }
                r["nameFormat"] = c1TokenFormat(row["f"] as? String ?? "")
            }
        }
        r["names"] = sessionFiles(URL(fileURLWithPath: root)).values.map { ($0.url.lastPathComponent as NSString).deletingPathExtension }
        log("sync: “\(doc)” (non aperta) prosegue sull'iPad")
        httpReply(c, "200 OK", r)
    }
}

/// Formato dei nomi salvato da Capture One (XML a gettoni) → "[Nome]_[Contatore]". Gettone sconosciuto: "" (l'iPad mostra i nomi della camera).
func c1TokenFormat(_ xml: String) -> String {
    guard let re = try? NSRegularExpression(pattern: #"<Token Type="(\d+)"[^>]*?(?:/>|>(.*?)</Token>)"#, options: [.dotMatchesLineSeparators]) else { return "" }
    let ns = xml as NSString
    var out = ""
    for m in re.matches(in: xml, range: NSRange(location: 0, length: ns.length)) {
        let type = ns.substring(with: m.range(at: 1))
        let body = m.range(at: 2).location == NSNotFound ? "" : ns.substring(with: m.range(at: 2))
        switch type {
        case "5": out += "[Nome]"
        case "13":
            let n = body.range(of: "<DigitsCount>").flatMap { a in body.range(of: "</DigitsCount>").map { Int(body[a.upperBound..<$0.lowerBound]) } } ?? nil
            out += n.map { "[Contatore a \($0) \($0 == 1 ? "Numero" : "Numeri")]" } ?? "[Contatore]"
        case "12":
            var v = body.range(of: "<Value>").flatMap { a in body.range(of: "</Value>").map { String(body[a.upperBound..<$0.lowerBound]) } } ?? ""
            for (e, ch) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&apos;", "'"), ("&amp;", "&")] { v = v.replacingOccurrences(of: e, with: ch) }
            out += v
        default: return ""
        }
    }
    return out
}

/// Quale sessione (o catalogo) è aperta adesso: l'app tiene per ognuna il registro degli scatti già arrivati.
func syncDoc(_ c: NWConnection) {
    tetherQ.async {
        let path: String = DispatchQueue.main.sync {
            let name = currentDocBase()
            if name.isEmpty { return "" }
            let folder = currentCaptureFolder()
            return folder.flatMap { sessionRoot(from: $0) }?.path ?? name
        }
        httpReply(c, "200 OK", ["ok": !path.isEmpty, "path": path])
    }
}

/// Per proseguire sull'iPad la sessione aperta adesso: dove sta, come chiama le foto e quali nomi sono già usati.
func syncCurrent(_ c: NWConnection) {
    tetherQ.async {
        let info: [String: Any]? = DispatchQueue.main.sync {
            let d = prop("Cudo")
            guard let folder = currentCaptureFolder(), let root = sessionRoot(from: folder) else { return nil }
            return ["path": root.path, "doc": currentDocBase(),
                    "nameFormat": (try? get(prop("COCF", of: d)).stringValue) ?? "",
                    "captureName": (try? get(prop("COCn", of: d)).stringValue) ?? "",
                    "counter": Int((try? get(prop("COCc", of: d)).int32Value) ?? 0),
                    "step": max(1, Int((try? get(prop("COCi", of: d)).int32Value) ?? 1))]
        }
        guard var r = info, let p = r["path"] as? String, !(r["doc"] as? String ?? "").isEmpty else {
            httpReply(c, "409 Conflict", ["ok": false, "err": "In Capture One non è aperta una sessione (un catalogo non si può proseguire sull'iPad)"]); return
        }
        r["names"] = sessionFiles(URL(fileURLWithPath: p)).values.map { ($0.url.lastPathComponent as NSString).deletingPathExtension }
        r["ok"] = true
        log("sync: “\(r["doc"] ?? "")” prosegue sull'iPad (contatore \(r["counter"] ?? 0))")
        httpReply(c, "200 OK", r)
    }
}

/// Nome come col tether di Capture One: formato e nome del "prossimo scatto" della sessione,
/// es. "[Nome][Contatore Fotocamera]" → "Matrimonio_Rossi1234". Se il formato è vuoto resta il nome della camera.
private func captureBaseName(original: String) -> String {
    var n = DispatchQueue.main.sync { CaptureNaming.current() }
    let (base, used) = n.next(original: original)
    if used { let v = n.counter; DispatchQueue.main.async { CaptureNaming.setCounter(v) } }
    return base
}

private struct CaptureNaming {
    let format: String, capName: String, step: Int
    var counter: Int

    /// Valori della sessione aperta (sul main).
    static func current() -> CaptureNaming {
        let doc = prop("Cudo")
        return CaptureNaming(format: (try? get(prop("COCF", of: doc)).stringValue) ?? "",
                             capName: (try? get(prop("COCn", of: doc)).stringValue) ?? "",
                             step: max(1, Int((try? get(prop("COCi", of: doc)).int32Value) ?? 1)),
                             counter: Int((try? get(prop("COCc", of: doc)).int32Value) ?? 0))
    }
    static func setCounter(_ n: Int) { try? set(prop("COCc", of: prop("Cudo")), .init(int32: Int32(n))) }

    /// Nome del prossimo scatto; se il formato usa il contatore lo fa avanzare.
    mutating func next(original: String) -> (base: String, usedCounter: Bool) {
        guard !format.isEmpty else { return (original, false) }
        let camDigits = String(original.reversed().prefix { $0.isNumber }.reversed())
        var usedCounter = false
        var out = ""
        var rest = Substring(format)
        while let open = rest.firstIndex(of: "[") {
            out += rest[..<open]
            guard let close = rest[open...].firstIndex(of: "]") else { out += rest[open...]; rest = ""; break }
            let token = rest[rest.index(after: open)..<close].lowercased()
            switch token {
            case "nome", "name", "capture name", "nome acquisizione": out += capName
            case "contatore fotocamera", "camera counter": out += camDigits
            case "nome file", "image name", "original name", "nome originale": out += original
            default:
                if let n = counterDigits(String(token)) { out += String(format: "%0\(n)d", counter); usedCounter = true }
                // altri segnaposto non gestiti (data, valutazione…): li saltiamo
            }
            rest = rest[rest.index(after: close)...]
        }
        out += rest
        if usedCounter { counter += step }
        let clean = out.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-").trimmingCharacters(in: .whitespaces)
        return (clean.isEmpty ? original : clean, usedCounter)
    }
}

/// Capture One aggiunge il file dopo qualche istante: quando compare, lo selezioniamo (solo lui), come col tether.
/// "Regolazioni da applicare" del prossimo scatto: Capture One le applica solo agli scatti fatti col suo tether,
/// quindi per quelli che arrivano dall'iPad lo facciamo noi. CNcl = dall'ultima, CNcp = dalla selezionata, CNcc = dagli appunti.
private var lastTetherShot = ""
private func nextCaptureAdjustSource() -> String {
    DispatchQueue.main.sync { (try? get(prop("Noth", of: prop("Cncs", of: prop("Cudo"))))).map { fccString($0.enumCodeValue) } ?? "" }
}

private func selectWhenReady(_ base: String, tries: Int, adj: String = "", original: String = "") {
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {     // Capture One vede il file nuovo in ~0,2 s
        func q(_ x: String) -> String { x.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") }
        let safe = q(base)
        // da dove copiare le regolazioni (nessuna fonte per "Predefinite")
        let copyStep: String
        switch adj {
        case "CNcl" where !lastTetherShot.isEmpty:
            copyStep = """
            	set src to (variants of current collection whose name is "\(q(lastTetherShot))")
            	if (count of src) > 0 then
            		copy adjustments (item 1 of src)
            		repeat with v in vs
            			apply adjustments v
            		end repeat
            	end if
            """
        case "CNcl", "CNcp":
            copyStep = """
            	set src to (variants of current collection whose selected is true)
            	if (count of src) > 0 then
            		copy adjustments (item 1 of src)
            		repeat with v in vs
            			apply adjustments v
            		end repeat
            	end if
            """
        case "CNcc":
            copyStep = """
            	repeat with v in vs
            		apply adjustments v
            	end repeat
            """
        default: copyStep = ""
        }
        let src = """
        tell application id "\(bundleID)" to tell current document
        	try
        		get name of current collection
        	on error
        		set current collection to collection 1
        	end try
        	set vs to (variants of current collection whose name is "\(safe)")
        	if (count of vs) is 0 then return 0
        \(copyStep)
        	set old to (variants of current collection whose selected is true)
        	if (count of old) > 0 then deselect it variants old
        	select it variants vs
        	return 1
        end tell
        """
        let r = NSAppleScript(source: src)?.executeAndReturnError(nil)
        if r?.int32Value == 1 {
            if !adj.isEmpty && adj != "CNmd" { log("tether: regolazioni applicate a \(base) (\(adj))") }
            lastTetherShot = base; pollState(force: true); instantRawSelected(original); return
        }
        if tries > 0 { selectWhenReady(base, tries: tries - 1, adj: adj, original: original) } else { instantRawSelected(original) }
    }
}

// MARK: - Nuova sessione (come File › Nuova sessione di Capture One)

private let picturesDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures", isDirectory: true)
private let templatesDir = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/Capture One/Templates", isDirectory: true)

func sessionTemplates() -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: templatesDir.path)) ?? [])
        .filter { !$0.hasPrefix(".") }.map { ($0 as NSString).deletingPathExtension }.sorted()
}

private func cleanName(_ s: String) -> String {
    s.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
}

/// name, sub (sottocartella dentro Immagini, facoltativa), template, capture/selects/output/trash (nomi cartelle)
func createSession(_ m: [String: Any]) throws -> [String: Any] {
    let name = cleanName(m["name"] as? String ?? "")
    guard !name.isEmpty, !name.hasPrefix(".") else { throw AEError(code: 0, msg: "Scrivi il nome della sessione") }
    var loc = picturesDir
    for part in (m["sub"] as? String ?? "").split(separator: "/") {
        let p = cleanName(String(part)); if !p.isEmpty && p != ".." && p != "." { loc.appendPathComponent(p, isDirectory: true) }
    }
    let fm = FileManager.default
    if fm.fileExists(atPath: loc.appendingPathComponent(name).path) { throw AEError(code: 0, msg: "In quella posizione esiste già una cartella “\(name)”") }
    try fm.createDirectory(at: loc, withIntermediateDirectories: true)
    func esc(_ s: String) -> String { s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") }
    let template = (m["template"] as? String ?? "").trimmingCharacters(in: .whitespaces)
    let tpl = template.isEmpty || !sessionTemplates().contains(template) ? "" : ", template:\"\(esc(template))\""
    let src = """
    tell application id "\(bundleID)"
    	set d to make new document with properties {name:"\(esc(name))", path:POSIX file "\(esc(loc.path))", kind:session\(tpl)}
    	return name of d
    end tell
    """
    var err: NSDictionary?
    let r = NSAppleScript(source: src)?.executeAndReturnError(&err)
    if r == nil { throw AEError(code: 0, msg: (err?[NSAppleScript.errorMessage] as? String) ?? "Capture One non ha creato la sessione") }
    let root = loc.appendingPathComponent(name, isDirectory: true)
    // cartelle con nome diverso da quello standard: le creiamo e le indichiamo alla sessione
    let defaults = [("capture", "Capture", "COcf"), ("selects", "Selects", "COsf"), ("output", "Output", "COof"), ("trash", "Trash", "COtf")]
    for (key, def, code) in defaults {
        let want = cleanName(m[key] as? String ?? def)
        guard !want.isEmpty, want != def else { continue }
        let u = root.appendingPathComponent(want, isDirectory: true)
        try? fm.createDirectory(at: u, withIntermediateDirectories: true)
        let prop = ["COcf": "captures", "COsf": "selects", "COof": "output", "COtf": "trash"][code]!
        _ = NSAppleScript(source: "tell application id \"\(bundleID)\" to set \(prop) of document \"\(esc(name)).cosessiondb\" to POSIX file \"\(esc(u.path))\"")?.executeAndReturnError(nil)
        let old = root.appendingPathComponent(def, isDirectory: true)
        if (try? fm.contentsOfDirectory(atPath: old.path))?.isEmpty == true { try? fm.removeItem(at: old) }
    }
    // sottocartelle dentro Capture e Selects; eventuale sottocartella dove far finire gli scatti
    func subs(_ key: String) -> [String] {
        ((m[key] as? [String]) ?? (m[key] as? String ?? "").components(separatedBy: ","))
            .map(cleanName).filter { !$0.isEmpty && $0 != "." && $0 != ".." }
    }
    let capDir = root.appendingPathComponent(cleanName(m["capture"] as? String ?? "Capture").isEmpty ? "Capture" : cleanName(m["capture"] as? String ?? "Capture"), isDirectory: true)
    let selDir = root.appendingPathComponent(cleanName(m["selects"] as? String ?? "Selects").isEmpty ? "Selects" : cleanName(m["selects"] as? String ?? "Selects"), isDirectory: true)
    for sub in subs("captureSubs") { try? fm.createDirectory(at: capDir.appendingPathComponent(sub, isDirectory: true), withIntermediateDirectories: true) }
    for sub in subs("selectsSubs") { try? fm.createDirectory(at: selDir.appendingPathComponent(sub, isDirectory: true), withIntermediateDirectories: true) }
    let into = cleanName(m["captureInto"] as? String ?? "")
    if !into.isEmpty, subs("captureSubs").contains(into) {
        let u = capDir.appendingPathComponent(into, isDirectory: true)
        _ = NSAppleScript(source: "tell application id \"\(bundleID)\" to set captures of document \"\(esc(name)).cosessiondb\" to POSIX file \"\(esc(u.path))\"")?.executeAndReturnError(nil)
    }
    // nome dell'acquisizione ("prossimo scatto")
    let capName = (m["captureName"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    if !capName.isEmpty {
        _ = NSAppleScript(source: "tell application id \"\(bundleID)\" to set capture name of document \"\(esc(name)).cosessiondb\" to \"\(esc(capName))\"")?.executeAndReturnError(nil)
    }
    // una sessione nuova si apre senza cartella scelta: mostriamo quella delle acquisizioni, come il tether
    _ = NSAppleScript(source: "tell application id \"\(bundleID)\" to tell document \"\(esc(name)).cosessiondb\" to set current collection to collection 1")?.executeAndReturnError(nil)
    lastStateJSON = ""; lastLayersJSON = ""; lastFilmJSON = ""
    pollState(force: true)
    log("nuova sessione: \(root.path)")
    return ["t": "sessionCreated", "name": name, "path": root.path.replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~")]
}


// MARK: - Sync delle sessioni offline dell'iPad
// L'iPad crea la sessione (POST /sync/session) e poi manda le foto con /tether/upload?sync=1&doc=…&rating=…&tag=…

private func docBase(_ s: String) -> String { s.hasSuffix(".cosessiondb") ? String(s.dropLast(12)) : s }
private func currentDocBase() -> String {
    let r = NSAppleScript(source: "tell application id \"\(bundleID)\" to get name of current document")?.executeAndReturnError(nil)
    return docBase(r?.stringValue ?? "")
}

/// Crea la sessione come la "Nuova sessione" della console; se l'iPad l'aveva già creata (sync interrotto) la riapre.
func syncSession(_ c: NWConnection, request: String) {
    let body = request.range(of: "\r\n\r\n").map { String(request[$0.upperBound...]) } ?? ""
    guard let m = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any] else {
        httpReply(c, "400 Bad Request", ["ok": false, "err": "richiesta non valida"]); return
    }
    tetherQ.async {
        do {
            let r: [String: Any] = try DispatchQueue.main.sync {
                let fm = FileManager.default
                if let p = m["resumePath"] as? String, !p.isEmpty,
                   let db = (try? fm.contentsOfDirectory(atPath: p))?.first(where: { $0.hasSuffix(".cosessiondb") }) {
                    let name = docBase(db)
                    if currentDocBase() != name { try libraryOpen((p as NSString).appendingPathComponent(db)) }
                    return ["ok": true, "path": p, "doc": name]
                }
                if m["mustResume"] as? Bool == true {
                    throw AEError(code: 0, msg: "Non trovo più sul Mac la sessione da proseguire (\((m["resumePath"] as? String) ?? "")): è stata spostata o rinominata? Non creo una sessione nuova")
                }
                // nome già usato sul Mac: aggiungiamo un numero invece di fallire
                var mm = m
                let want = (m["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                var loc = picturesDir
                for part in (m["sub"] as? String ?? "").split(separator: "/") {
                    let p = cleanName(String(part)); if !p.isEmpty && p != ".." && p != "." { loc.appendPathComponent(p) }
                }
                var name = cleanName(want), i = 2
                while fm.fileExists(atPath: loc.appendingPathComponent(name).path) { name = cleanName(want) + " \(i)"; i += 1 }
                mm["name"] = name
                let res = try createSession(mm)
                broadcast(res)
                return ["ok": true, "path": loc.appendingPathComponent(name).path, "doc": res["name"] as? String ?? name]
            }
            // aspettiamo che Capture One abbia davvero aperto la sessione prima di mandare le foto
            let doc = r["doc"] as? String ?? ""
            for _ in 0..<60 where DispatchQueue.main.sync(execute: { currentDocBase() }) != doc { Thread.sleep(forTimeInterval: 0.25) }
            log("sync: sessione “\(doc)” pronta")
            // formato dei nomi e contatore: l'iPad li usa per scrivere sui provini il nome che le foto avranno qui
            var rr = r
            DispatchQueue.main.sync {
                let d = prop("Cudo")
                rr["nameFormat"] = (try? get(prop("COCF", of: d)).stringValue) ?? ""
                rr["counter"] = Int((try? get(prop("COCc", of: d)).int32Value) ?? 0)
            }
            httpReply(c, "200 OK", rr)
        } catch {
            httpReply(c, "500 Internal Server Error", ["ok": false, "err": error.localizedDescription])
        }
    }
}

/// Stelle e colore appena Capture One vede il file. Una coda sola: con tante foto insieme, un controllo per ognuna
/// terrebbe occupato Capture One proprio mentre le sta importando. (solo sul main)
private var metaQueue: [(base: String, rating: Int, tag: Int, until: Date)] = []
private var metaRunning = false

private func queueMeta(_ base: String, rating: Int, tag: Int) {
    DispatchQueue.main.async {
        metaQueue.append((base, rating, tag, Date().addingTimeInterval(90)))
        if !metaRunning { metaRunning = true; DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { metaTick() } }
    }
}

private func metaTick() {
    var waiting: [(base: String, rating: Int, tag: Int, until: Date)] = []
    var done = 0, missing = 0
    while !metaQueue.isEmpty, done < 10, missing < 3 {
        let m = metaQueue.removeFirst()
        if applyMeta(m.base, rating: m.rating, tag: m.tag) { done += 1 }
        else if Date() > m.until { log("sync: stelle/colore non applicati a \(m.base) (non trovato nella cartella mostrata)") }
        else { missing += 1; waiting.append(m) }
    }
    metaQueue += waiting       // chi manca torna in fondo: non blocca gli altri
    if metaQueue.isEmpty { metaRunning = false }
    else { DispatchQueue.main.asyncAfter(deadline: .now() + (done > 0 ? 0.1 : 0.4)) { metaTick() } }
}

private func applyMeta(_ base: String, rating: Int, tag: Int) -> Bool {
    let safe = base.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    let src = """
    tell application id "\(bundleID)" to tell current document
    	try
    		get name of current collection
    	on error
    		set current collection to collection 1
    	end try
    	set vs to (variants of current collection whose name is "\(safe)")
    	if (count of vs) is 0 then return 0
    	repeat with v in vs
    		\(rating > 0 ? "set rating of v to \(rating)" : "")
    		\(tag > 0 ? "set color tag of v to \(tag)" : "")
    	end repeat
    	return 1
    end tell
    """
    return NSAppleScript(source: src)?.executeAndReturnError(nil).int32Value == 1
}

/// Controllo dopo il sync: ogni foto dell'iPad c'è nella sessione sul Mac, con la stessa dimensione?
/// Cerca in tutta la cartella della sessione (anche se nel frattempo le foto sono state spostate in Selects).
func syncVerify(_ c: NWConnection, request: String) {
    let body = request.range(of: "\r\n\r\n").map { String(request[$0.upperBound...]) } ?? ""
    guard let m = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any],
          let root = m["path"] as? String, let files = m["files"] as? [[String: Any]] else {
        httpReply(c, "400 Bad Request", ["ok": false, "err": "richiesta non valida"]); return
    }
    if let r = m["report"] as? String { log("sync: \(r)") }
    tetherQ.async {
        var found: [String: Int] = [:]
        let e = FileManager.default.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey])
        while let u = e?.nextObject() as? URL {
            if u.lastPathComponent == "CaptureOne" { e?.skipDescendants(); continue }     // cache e impostazioni
            let v = try? u.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if v?.isRegularFile == true { found[u.lastPathComponent] = v?.fileSize ?? -1 }
        }
        let missing = files.compactMap { f -> String? in
            let n = f["name"] as? String ?? "", size = f["size"] as? Int ?? -1
            return found[n] == size ? nil : (f["id"] as? String ?? n)
        }
        log("sync: verifica di \((root as NSString).lastPathComponent): \(files.count - missing.count)/\(files.count) presenti")
        httpReply(c, "200 OK", ["ok": true, "missing": missing, "checked": files.count])
    }
}

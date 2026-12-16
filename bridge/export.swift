// C1 Console — esportazione con ricette di Capture One e copia JPEG per l'iPad.
import Foundation

let ipadRecipe = "C1 Console iPad"
let exportDir: URL = {
    let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("C1Console/export")
    try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
}()

/// Crea (se manca) e configura la ricetta dedicata all'iPad. Disattivata, così non entra negli export normali.
/// Nota: la cartella va impostata prima del tipo "custom location", altrimenti Capture One la ignora.
func setupIPadRecipe(longEdge: Int) throws {
    let src = """
    tell application id "\(bundleID)"
    \tset d to current document
    \tif not (exists recipe "\(ipadRecipe)" of d) then make new recipe at d with properties {name:"\(ipadRecipe)"}
    \tset rc to recipe "\(ipadRecipe)" of d
    \tset enabled of rc to false
    \tset output format of rc to JPEG
    \tset JPEG quality of rc to 90
    \ttry
    \t\tset color profile of rc to "sRGB Color Space Profile"
    \tend try
    \tset scaling method of rc to Long_Edge
    \tset scaling unit of rc to pixels
    \tset primary scaling value of rc to \(longEdge)
    \tset upscale of rc to false
    \tset output sub folder of rc to ""
    \tset existing files of rc to overwrite
    \tset root folder location of rc to (POSIX file "\(exportDir.path)" as alias)
    \tset root folder type of rc to custom location
    end tell
    """
    var err: NSDictionary?
    NSAppleScript(source: src)?.executeAndReturnError(&err)
    if let err { throw AEError(code: -1, msg: "ricetta iPad: \((err[NSAppleScript.errorMessage] as? String) ?? "\(err)")") }
}

func jobIDs() -> Set<String> {
    let every = element("CQjb", index: nil, of: prop("Cudo"))
    return Set(listItems((try? get(prop("ID  ", of: every))) ?? .list()).compactMap { $0.stringValue })
}

func processVariant(_ v: NSAppleEventDescriptor, recipe: String) throws -> String {
    let r = try send("Cap1", "proc", v, ["prRe": .init(string: recipe)], timeout: 30).stringValue ?? ""
    if r.hasPrefix("ERROR") { throw AEError(code: 0, msg: r) }
    return r
}

/// Attende (senza bloccare) che i job finiscano, poi chiama done. Gira sulla main queue.
func waitForJobs(_ ids: Set<String>, started: Date, timeout: TimeInterval = 300,
                 progress: ((Int) -> Void)? = nil, done: @escaping (Bool) -> Void) {
    var last = -1
    Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { t in
        let left = jobIDs().intersection(ids).count
        if left != last { last = left; progress?(left) }
        if left == 0 { t.invalidate(); done(true) }
        else if Date().timeIntervalSince(started) > timeout { t.invalidate(); done(false) }
    }
}

func readRecipes() -> [[String: Any]] {
    let every = element("COrp", index: nil, of: prop("Cudo"))
    let names = listItems((try? get(prop("pnam", of: every))) ?? .list()).map { $0.stringValue ?? "" }
    let enabled = listItems((try? get(prop("CRen", of: every))) ?? .list()).map { $0.booleanValue }
    return names.enumerated().compactMap { i, n in
        n == ipadRecipe ? nil : ["name": n, "enabled": i < enabled.count ? enabled[i] : false]
    }
}

func cleanExportDir() {
    let fm = FileManager.default
    // la cartella è nella cache: una pulizia del Mac può cancellarla mentre il bridge è aperto
    try? fm.createDirectory(at: exportDir, withIntermediateDirectories: true)
    for f in (try? fm.contentsOfDirectory(at: exportDir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
        let m = (try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        if Date().timeIntervalSince(m) > 24 * 3600 { try? fm.removeItem(at: f) }
    }
}

/// Copia JPEG per l'iPad della foto corrente.
/// Copie JPEG per l'iPad: la foto corrente o quelle scelte nel browser dell'Esporta.
/// `then` ("photos"/"files") torna indietro così la pagina salva da sola (pressione lunga sull'immagine).
func exportForIPad(longEdge: Int, ids: [String] = [], then: String = "") throws {
    cleanExportDir()
    try setupIPadRecipe(longEdge: longEdge)
    // foto scelte nell'Esporta dell'iPad; altrimenti le foto selezionate in Capture One (se più d'una); altrimenti la corrente
    // solo le foto scelte nel pannello Esporta; senza scelte, la foto corrente (la selezione della pellicola non conta)
    let variants = !ids.isEmpty ? ids.map(variantByID) : [pv]
    log("copie per l'iPad (\(longEdge) px): \(variants.count) foto, " + (!ids.isEmpty ? "scelte nell'Esporta" : "foto corrente") + (then.isEmpty ? "" : " → \(then)"))
    let started = Date()
    var jobs = Set<String>()
    for v in variants { jobs.insert(try processVariant(v, recipe: ipadRecipe)) }
    let total = jobs.count
    broadcast(["t": "exportStatus", "kind": "ipad", "msg": total == 1 ? "Elaborazione in corso…" : "Elaborazione di \(total) foto…"])
    waitForJobs(jobs, started: started, timeout: 120 + 30 * Double(total), progress: { left in
        if total > 1 { broadcast(["t": "exportStatus", "kind": "ipad", "msg": "Elaborazione: \(total - left) di \(total)"]) }
    }) { ok in
        let fm = FileManager.default
        let files = ((try? fm.contentsOfDirectory(at: exportDir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .filter { $0.pathExtension.lowercased() == "jpg" }
            .filter { ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) >= started.addingTimeInterval(-1) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        guard !files.isEmpty else {
            broadcast(["t": "exportStatus", "kind": "ipad", "msg": "Elaborazione non riuscita o troppo lunga", "error": true]); return
        }
        let list: [[String: Any]] = files.map { f in
            let name = f.lastPathComponent
            return ["name": name, "url": "/export/" + (name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name),
                    "bytes": ((try? fm.attributesOfItem(atPath: f.path)[.size]) as? Int) ?? 0]
        }
        log("copie per l'iPad pronte: \(files.count) di \(total)")
        var r: [String: Any] = ["t": "ipadReady", "files": list, "then": then, "partial": !ok || files.count < total]
        r["name"] = list[0]["name"]; r["url"] = list[0]["url"]; r["bytes"] = list[0]["bytes"]
        broadcast(r)
    }
}

/// Esportazione sul Mac con le ricette scelte, sulla foto corrente o su quelle selezionate.
func exportOnMac(recipes: [String], selected: Bool, ids: [String] = []) throws {
    guard !recipes.isEmpty else { throw AEError(code: 0, msg: "Scegli almeno una ricetta") }
    // foto scelte nel browser dell'iPad, altrimenti selezione di Capture One o foto corrente
    let variants = !ids.isEmpty ? ids.map(variantByID) : selected ? listItems(try get(prop("csev"))) : [pv]
    log("esportazione sul Mac: \(variants.count) foto × \(recipes.count) ricette")
    guard !variants.isEmpty else { throw AEError(code: 0, msg: "Nessuna foto selezionata") }
    let started = Date()
    var jobs = Set<String>()
    for v in variants { for r in recipes { jobs.insert(try processVariant(v, recipe: r)) } }
    let total = jobs.count
    waitForJobs(jobs, started: started, timeout: 3600, progress: { left in
        broadcast(["t": "exportStatus", "kind": "mac", "msg": "Esportazione: \(total - left) di \(total)"])
    }) { ok in
        broadcast(["t": "exportStatus", "kind": "mac", "done": true,
                   "msg": ok ? "Esportate \(total) immagini" : "Esportazione ancora in corso in Capture One", "error": !ok])
    }
}

func exportCommand(_ c: String, _ msg: [String: Any]) throws -> Bool {
    switch c {
    case "recipes": broadcast(["t": "recipes", "list": readRecipes()])
    case "exportIPad": try exportForIPad(longEdge: Int(msg["v"] as? Double ?? 3000), ids: (msg["ids"] as? [Any] ?? []).map { "\($0)" },
                                         then: msg["then"] as? String ?? "")
    case "exportMac": try exportOnMac(recipes: msg["recipes"] as? [String] ?? [], selected: msg["selected"] as? Bool ?? false,
                                      ids: (msg["ids"] as? [Any] ?? []).map { "\($0)" })
    default: return false
    }
    return true
}

/// File esportati per l'iPad, serviti via HTTP (?dl=1 per scaricarli come allegato).
func exportedFile(_ rawPath: String) -> (Data, String)? {
    let parts = rawPath.dropFirst("/export/".count).split(separator: "?", maxSplits: 1).map(String.init)
    guard let name = parts.first?.removingPercentEncoding, !name.contains("/"), !name.hasPrefix(".") else { return nil }
    guard let d = try? Data(contentsOf: exportDir.appendingPathComponent(name)) else { return nil }
    let dl = parts.count > 1 && parts[1].contains("dl=1")
    let ascii = name.unicodeScalars.map { $0.isASCII && $0 != "\"" ? String($0) : "_" }.joined()
    let disp = dl ? "attachment; filename=\"\(ascii)\"; filename*=UTF-8''\(name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ascii)" : "inline"
    return (d, disp)
}

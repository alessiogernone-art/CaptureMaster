import Foundation
import AppKit

// MARK: - Libreria: cataloghi e sessioni presenti sul Mac (e sui dischi esterni)

let libraryQ = DispatchQueue(label: "library")
let c1BundleID = "com.captureone.captureone16"

private func run(_ exe: String, _ args: [String]) -> String {
    let p = Process(); p.executableURL = URL(fileURLWithPath: exe); p.arguments = args
    let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return "" }
    let data = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
    return String(data: data, encoding: .utf8) ?? ""
}

/// Data dell'ultimo uso: per un catalogo conta il database dentro il pacchetto, non il pacchetto.
private func lastUsed(_ path: String, kind: String) -> Date? {
    let fm = FileManager.default
    var probe = path
    if kind == "catalog" {
        let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        let db = (path as NSString).appendingPathComponent(name + ".cocatalogdb")
        if fm.fileExists(atPath: db) { probe = db }
    }
    return (try? fm.attributesOfItem(atPath: probe))?[.modificationDate] as? Date
}

private func location(_ path: String) -> String {
    let home = NSHomeDirectory()
    if path.hasPrefix(home + "/Pictures/") { return "Immagini" }
    if path.hasPrefix(home + "/Desktop/") { return "Scrivania" }
    if path.hasPrefix(home + "/Documents/") { return "Documenti" }
    if path.hasPrefix(home + "/") { return "Inizio" }
    if path.hasPrefix("/Volumes/") { return path.split(separator: "/").dropFirst().first.map(String.init) ?? "Disco esterno" }
    return "Mac"
}

private func keep(_ path: String) -> Bool {
    // niente copie di sicurezza, cestino, o cataloghi annidati dentro altri pacchetti
    if path.contains("/.Trash") || path.contains("_claude_backup") || path.contains("/Backups/") { return false }
    let inner = path.components(separatedBy: "/").dropLast()
    return !inner.contains { $0.hasSuffix(".cocatalog") }
}

func libraryList() -> [String: Any] {
    var paths = Set<String>()
    let q = "kMDItemFSName == '*.cocatalog' || kMDItemFSName == '*.cosessiondb'"
    var scopes = [NSHomeDirectory()]
    let vols = ((try? FileManager.default.contentsOfDirectory(atPath: "/Volumes")) ?? [])
        .filter { $0 != "Macintosh HD" && $0 != "Recovery" && !$0.hasPrefix(".") }
    scopes += vols.map { "/Volumes/" + $0 }
    for s in scopes {
        for l in run("/usr/bin/mdfind", ["-onlyin", s, q]).split(separator: "\n") { paths.insert(String(l)) }
    }
    // percorsi ricordati da Capture One (anche su dischi non collegati)
    var remembered = Set<String>()
    if let d = UserDefaults(suiteName: c1BundleID)?.dictionaryRepresentation() {
        let re = try! NSRegularExpression(pattern: #"(/[^"\n]*?\.cocatalog)(?=/|$)"#)
        for v in d.values {
            for s in ((v as? [Any])?.compactMap { $0 as? String } ?? [v as? String].compactMap { $0 }) {
                let ns = s.replacingOccurrences(of: "file://", with: "") as NSString
                for m in re.matches(in: ns as String, range: NSRange(location: 0, length: ns.length)) {
                    remembered.insert(ns.substring(with: m.range(at: 1)))
                }
            }
        }
    }
    paths.formUnion(remembered)

    let fm = FileManager.default
    let iso = ISO8601DateFormatter()
    var items: [[String: Any]] = []
    for p in paths where keep(p) {
        let kind = p.hasSuffix(".cocatalog") ? "catalog" : "session"
        let online = fm.fileExists(atPath: p)
        var name = ((p as NSString).lastPathComponent as NSString).deletingPathExtension
        if name.isEmpty { name = (p as NSString).lastPathComponent }
        var it: [String: Any] = ["name": name, "path": p, "kind": kind, "loc": location(p), "online": online]
        if online, let d = lastUsed(p, kind: kind) { it["date"] = iso.string(from: d) }
        items.append(it)
    }
    items.sort { ($0["date"] as? String ?? "") > ($1["date"] as? String ?? "") }

    var current: [String: Any] = [:]
    // a programma chiuso non lo interroga (lo aprirebbe)
    let cur = NSRunningApplication.runningApplications(withBundleIdentifier: c1BundleID).isEmpty ? [] : run("/usr/bin/osascript", ["-e", "tell application id \"\(c1BundleID)\" to get {name, kind} of current document"])
        .trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: ", ")
    if cur.count == 2 { current = ["name": cur[0], "kind": cur[1]] }
    return ["t": "library", "items": items, "current": current, "volumes": vols]
}

/// Apre Capture One (senza documento) e avvisa le pagine quando è pronto.
func openCaptureOne() {
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: c1BundleID) else {
        broadcast(["t": "error", "msg": "Capture One non è installato su questo Mac"]); return }
    broadcast(["t": "toast", "msg": "Apro Capture One sul Mac…"])
    NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, err in
        DispatchQueue.main.async {
            if let err = err { broadcast(["t": "error", "msg": "Capture One non si è aperto: " + err.localizedDescription]) }
            else { broadcast(["t": "status", "c1": true]) }
        }
    }
}

/// Esegue uno script in Capture One: risultato oppure messaggio di errore.
func c1Script(_ body: String) -> (ok: Bool, text: String) {
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    p.arguments = ["-e", "with timeout of 60 seconds\ntell application id \"\(c1BundleID)\"\n\(body)\nend tell\nend timeout"]
    let out = Pipe(), err = Pipe(); p.standardOutput = out; p.standardError = err
    guard (try? p.run()) != nil else { return (false, "osascript non parte") }
    let o = out.fileHandleForReading.readDataToEndOfFile(), e = err.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    let ok = p.terminationStatus == 0
    return (ok, (String(data: ok ? o : e, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
}

func quoted(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }

/// Apre un catalogo o una sessione in Capture One (dopo conferma sull'iPad) e chiude quella che era aperta.
func libraryOpen(_ path: String) throws {
    guard path.hasSuffix(".cocatalog") || path.hasSuffix(".cosessiondb") else { throw NSError(domain: "C1", code: 1, userInfo: [NSLocalizedDescriptionKey: "Non è un catalogo o una sessione"]) }
    guard FileManager.default.fileExists(atPath: path) else { throw NSError(domain: "C1", code: 2, userInfo: [NSLocalizedDescriptionKey: "Il disco con questo file non è collegato"]) }
    // a programma chiuso non c'è niente da chiudere (e chiederlo lo avvierebbe)
    let running = !NSRunningApplication.runningApplications(withBundleIdentifier: c1BundleID).isEmpty
    let before = running ? c1Script("if (count of documents) is 0 then return \"\"\nget id of current document") : (ok: false, text: "")
    let r = c1Script("open POSIX file \(quoted(path))")
    if !r.ok { throw NSError(domain: "C1", code: 3, userInfo: [NSLocalizedDescriptionKey: "Capture One non ha aperto il file: " + r.text]) }
    // l'id di una sessione è la sua cartella: se è già quella aperta non c'è niente da chiudere
    if before.ok, !before.text.isEmpty, before.text != path, before.text != (path as NSString).deletingLastPathComponent { libraryQ.async { closePrevious(before.text, opening: path) } }
}

/// Chiude il documento di prima, ma solo quando quello nuovo è davvero aperto: se l'apertura fallisce non si resta senza.
private func closePrevious(_ id: String, opening path: String) {
    // se era già aperto in un'altra finestra, "open" non lo porta davanti: lo facciamo noi
    let target = path.hasSuffix(".cosessiondb") ? "id is " + quoted((path as NSString).deletingLastPathComponent)
                                                : "name is " + quoted((path as NSString).lastPathComponent)
    var now = ""
    for _ in 0..<80 {
        let r = c1Script("""
        try
            set d to first document whose \(target)
            set cur to ""
            try
                set cur to id of current document
            end try
            if id of d is not cur then set current document to d
        end try
        get id of current document
        """)
        if r.ok, !r.text.isEmpty, r.text != id { now = r.text; break }
        Thread.sleep(forTimeInterval: 0.25)
    }
    guard !now.isEmpty else { log("libreria: il documento aperto non è cambiato, non chiudo niente"); return }
    let r = c1Script("""
    set d to first document whose id is \(quoted(id))
    if (count of (jobs of d)) > 0 then return "lavori"
    close d
    return "chiusa"
    """)
    // chiusa la finestra davanti, Capture One in secondo piano può restare senza documento corrente
    _ = c1Script("set current document to (first document whose id is \(quoted(now)))")
    if r.ok, r.text == "lavori" {
        log("libreria: la sessione precedente sta ancora esportando, resta aperta")
        broadcast(["t": "toast", "msg": "La sessione precedente sta ancora esportando: resta aperta"])
    } else if r.ok { log("libreria: chiusa la sessione precedente") }
    else {
        log("libreria: sessione precedente non chiusa: \(r.text)")
        broadcast(["t": "toast", "msg": "La sessione precedente è rimasta aperta in Capture One"])
    }
}

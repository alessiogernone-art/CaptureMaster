// C1 Console — scorciatoie, stili a cartelle, stile su livello, curve, tether.
import Foundation
import Carbon
import AppKit

// MARK: - Scorciatoie da tastiera (lette dal set attivo di Capture One)

/// Formato di Capture One: prefissi @ = cmd, $ = shift, ~ = opzione, ^ = ctrl, poi il tasto.
func userShortcut(_ action: String) -> String? {
    let set = (UserDefaults(suiteName: bundleID)?.string(forKey: "KeyboardShortcutSet")) ?? ""
    guard !set.isEmpty else { return nil }
    let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Capture One/KeyboardShortcuts/\(set).plist")
    guard let root = NSDictionary(contentsOf: url) else { return nil }
    func find(_ o: Any) -> String? {
        if let d = o as? [String: Any] {
            if let s = d[action] as? String { return s }
            for v in d.values { if let r = find(v) { return r } }
        } else if let a = o as? [Any] { for v in a { if let r = find(v) { return r } } }
        return nil
    }
    return find(root)
}

func pressShortcut(_ action: String, fallback: String) throws {
    var spec = userShortcut(action) ?? fallback
    if spec.isEmpty { spec = fallback }
    var c = false, s = false, o = false, t = false
    while let f = spec.first, "@$~^".contains(f), spec.count > 1 {
        switch f { case "@": c = true; case "$": s = true; case "~": o = true; default: t = true }
        spec.removeFirst()
    }
    var mods: [String] = []
    if c { mods.append("command down") }; if s { mods.append("shift down") }
    if o { mods.append("option down") }; if t { mods.append("control down") }
    let key = spec.lowercased().replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    let src = "tell application id \"\(bundleID)\" to activate\ntell application \"System Events\" to keystroke \"\(key)\" using {\(mods.joined(separator: ", "))}"
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript"); p.arguments = ["-e", src]
    let errPipe = Pipe(); p.standardError = errPipe; p.standardOutput = FileHandle.nullDevice
    try p.run(); p.waitUntilExit()
    if p.terminationStatus != 0 {
        let msg = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        throw AEError(code: -1, msg: msg.contains("1002") || msg.contains("consentito") ? "Serve il permesso Accessibilità per Terminale (Impostazioni di Sistema › Privacy › Accessibilità)" : msg)
    }
}

// MARK: - Menu di Capture One (prima/dopo)

func compareEnabled() -> Bool { (try? get(prop("BAen")))?.booleanValue ?? false }
var compareOn = false        // Prima/Dopo acceso in Capture One
var cropBorderOn = false     // strumento Ritaglio attivo: il visualizzatore mostra la foto intera con la cornice

/// Porta Capture One davanti, aspetta che il menu sia attivo e preme la voce (nomi in italiano o inglese).
/// Più affidabile del tasto: non dipende dalla tastiera né dal campo di testo che ha il focus.
func clickMenu(_ menus: [String], _ items: [String], sub: [String] = []) throws {
    func list(_ a: [String]) -> String { "{" + a.map { "\"\($0)\"" }.joined(separator: ", ") + "}" }
    let src = """
    tell application id "\(bundleID)" to activate
    tell application "System Events" to tell (first process whose bundle identifier is "\(bundleID)")
    	repeat 40 times
    		if frontmost then exit repeat
    		delay 0.03
    	end repeat
    	set mi to missing value
    	repeat with mn in \(list(menus))
    		repeat with nm in \(list(items))
    			try
    				set mi to menu item (nm as text) of menu 1 of menu bar item (mn as text) of menu bar 1
    				exit repeat
    			end try
    		end repeat
    		if mi is not missing value then exit repeat
    	end repeat
    	if mi is missing value then error "voce di menu non trovata"
    	if \(sub.isEmpty ? "false" : "true") then
    		repeat with nm in \(list(sub.isEmpty ? ["-"] : sub))
    			try
    				set mi to menu item (nm as text) of menu 1 of mi
    				exit repeat
    			end try
    		end repeat
    	end if
    	repeat 40 times
    		if enabled of mi then exit repeat
    		delay 0.03
    	end repeat
    	click mi
    end tell
    """
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript"); p.arguments = ["-e", src]
    let errPipe = Pipe(); p.standardError = errPipe; p.standardOutput = FileHandle.nullDevice
    try p.run(); p.waitUntilExit()
    if p.terminationStatus != 0 {
        let msg = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        throw AEError(code: -1, msg: msg.contains("1002") || msg.contains("consentito") || msg.contains("1743") ? "Serve il permesso Accessibilità per Terminale" : msg)
    }
}

// MARK: - Stili organizzati a cartelle (come in Capture One)

/// nome stile → file trovati. Capture One applica gli stili solo per nome: con nomi ripetuti (RNI ne ha centinaia,
/// es. "negative" e "negative (grainy)") sceglie lui quale, spesso quello sbagliato.
var styleFiles: [String: [URL]] = [:]
let userStylesDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Capture One/Styles")

func styleTree() -> [[String: Any]] {
    let fm = FileManager.default
    styleFiles = [:]
    func scan(_ dir: URL) -> [String: Any] {
        var folders: [[String: Any]] = [], styles: [String] = []
        let items = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        for u in items.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
            if (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                let sub = scan(u)
                if !((sub["folders"] as? [Any])?.isEmpty ?? true) || !((sub["styles"] as? [Any])?.isEmpty ?? true) {
                    var s = sub; s["name"] = u.lastPathComponent; folders.append(s)
                }
            } else if u.pathExtension.lowercased() == "costyle" {
                let n = u.deletingPathExtension().lastPathComponent
                styles.append(n); styleFiles[n, default: []].append(u)
            }
        }
        return ["folders": folders, "styles": styles]
    }
    let user = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Capture One/Styles")
    let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
    var out: [[String: Any]] = []
    var u = scan(user); u["name"] = "Stili utente"; out.append(u)
    if let appURL {
        var b = scan(appURL.appendingPathComponent("Contents/Resources/Styles")); b["name"] = "Stili integrati"; out.append(b)
    }
    return out
}

/// Applica uno stile su un nuovo livello a maschera piena: si accende/spegne e se ne regola l'intensità col livello.
func applyStyleAsLayer(_ name: String) throws {
    let props = NSAppleEventDescriptor.record()
    props.setDescriptor(.init(string: "Stile: " + name), forKeyword: fcc("pnam"))
    props.setDescriptor(.init(enumCode: fcc("CLnm")), forKeyword: fcc("COdk"))
    let layer = try send("core", "crel", nil, ["kocl": .init(typeCode: fcc("clyr")), "insh": pv, "prdt": props])
    try send("Cap1", "Lfil", layer)
    try send("Cap1", "Laps", layer, ["COTn": .init(string: name)], timeout: 30)
    try? set(curLayer, layer)
}

// MARK: - Curve

let curveCodes = ["rgb": "CVac", "luma": "CVlc", "red": "CVrc", "green": "CVgc", "blue": "CVbc"]
let curveStyle = ["rgb": "RGB", "luma": "Luma", "red": "Rosso", "green": "Verde", "blue": "Blu"]
var pendingCurve: [String: [Int: (Double, Double)]] = [:]
var curveFlushScheduled = false

func curveSpec(_ ch: String) -> NSAppleEventDescriptor {
    prop(curveCodes[ch] ?? "CVac", of: layerIsBackground ? prop("vset", of: pv) : prop("vset", of: curLayer))
}
func readCurves() -> [String: Any] {
    var out: [String: Any] = [:]
    for ch in curveCodes.keys {
        let every = element("Cpcv", index: nil, of: curveSpec(ch))
        let xs = listItems((try? get(prop("CVbr", of: every))) ?? .list()).map { $0.doubleValue }
        let ys = listItems((try? get(prop("COfa", of: every))) ?? .list()).map { $0.doubleValue }
        out[ch] = zip(xs, ys).map { [$0, $1] }
    }
    return ["t": "curves", "data": out]
}
func scheduleCurveFlush() {
    guard !curveFlushScheduled else { return }
    curveFlushScheduled = true
    DispatchQueue.main.async {
        curveFlushScheduled = false
        let batch = pendingCurve; pendingCurve.removeAll()
        var errs: [String] = []
        for (ch, pts) in batch {
            for (i, p) in pts {
                let rec = NSAppleEventDescriptor.record()
                rec.setDescriptor(.init(double: p.0), forKeyword: fcc("CVbr"))
                rec.setDescriptor(.init(double: p.1), forKeyword: fcc("COfa"))
                do { try set(prop("pALL", of: element("Cpcv", index: i, of: curveSpec(ch))), rec) }
                catch { errs.append("curva \(ch): \(error.localizedDescription)") }
            }
        }
        if !errs.isEmpty { broadcast(["t": "error", "msg": errs.joined(separator: "; ")]) }
        if !pendingCurve.isEmpty { scheduleCurveFlush() }
    }
}

// MARK: - Tether

let camProps: [(key: String, code: String, avail: String)] = [
    ("iso", "CCis", "CCAi"), ("shutter", "CCsh", "CCAs"), ("aperture", "CCat", "CCAp"), ("ev", "CCev", "CCAV"),
    ("wb", "CCwb", "CCAw"), ("program", "CCpr", "CCAP"), ("format", "CCfm", "CCAf"), ("metering", "CCme", "CCAm"),
    ("flash", "CCfl", "CCAF"),
]
func readCamera() -> [String: Any] {
    let doc = prop("Cudo"), cam = prop("COco", of: doc)
    var out: [String: Any] = ["t": "camera"]
    let ncs = prop("Cncs", of: doc)
    out["nameFormat"] = (try? get(prop("COCF", of: doc)).stringValue) ?? ""
    out["counter"] = Int((try? get(prop("COCc", of: doc)).int32Value) ?? 0)
    out["orientation"] = Int((try? get(prop("Nori", of: ncs)).int32Value) ?? -1)
    out["adjSource"] = (try? get(prop("Noth", of: ncs))).map { fccString($0.enumCodeValue) } ?? ""
    out["autoSelect"] = (try? get(prop("Casn", of: doc)).booleanValue) ?? true
    out["lastFile"] = (try? get(prop("COCp", of: doc)).stringValue) ?? ""
    guard let name = try? get(prop("pnam", of: cam)).stringValue else { out["connected"] = false; return out }
    out["connected"] = true; out["name"] = name
    var props: [String: Any] = [:]
    for p in camProps {
        let v = (try? get(prop(p.code, of: cam)).stringValue) ?? nil
        let a = ((try? get(prop(p.avail, of: cam)).stringValue) ?? nil)?.split(separator: "|").map(String.init) ?? []
        if v != nil || !a.isEmpty { props[p.key] = ["value": v ?? "", "options": a] }
    }
    out["props"] = props
    out["meter"] = (try? get(prop("CCmv", of: cam)).stringValue) ?? ""
    // attributi in sola lettura (batteria, scatti rimanenti…)
    let every = element("CCPr", index: nil, of: cam)
    let names = listItems((try? get(prop("pnam", of: every))) ?? .list()).map { $0.stringValue ?? "" }
    let values = listItems((try? get(prop("CPva", of: every))) ?? .list()).map { $0.stringValue ?? "" }
    out["attributes"] = zip(names, values).map { ["name": $0, "value": $1] }
    return out
}

// MARK: - Comandi

func extrasCommand(_ c: String, _ msg: [String: Any]) throws -> Bool {
    let s = msg["s"] as? String ?? ""
    let doc = prop("Cudo")
    switch c {
    case "undo": try pressShortcut("undo:", fallback: "@z")
    case "redo": try pressShortcut("redo:", fallback: "$@z")
    case "beforeafter":
        // Capture One 16.x+ espone lo stato vero: lo impostiamo direttamente, resta finché non lo si spegne
        let want = msg["b"] as? Bool ?? !compareEnabled()
        try set(prop("BAen"), NSAppleEventDescriptor(boolean: want))
        compareOn = compareEnabled(); previewModeChanged()
        broadcast(["t": "compare", "on": compareEnabled()])
    case "beforeafterMode":   // vista intera / cursore diviso
        try set(prop("COba"), NSAppleEventDescriptor(enumCode: fcc(s == "split" ? "CObf" : "COaf")))
    case "compareState": broadcast(["t": "compare", "on": compareEnabled()])
    case "sessionDefaults":
        broadcast(["t": "sessionDefaults", "templates": sessionTemplates(), "base": "~/Pictures"])
    case "newSession":
        broadcast(try createSession(msg))
    case "zoom":
        requestZoom(msg["s"] as? Double ?? 1, msg["fx"] as? Double ?? 0.5, msg["fy"] as? Double ?? 0.5, pct: (msg["pct"] as? Double).map { Int($0) },
                    view: (msg["vw"] as? Double).flatMap { w in (msg["vh"] as? Double).map { CGSize(width: w, height: $0) } })
    case "libraryList":   // cataloghi e sessioni (Spotlight può metterci qualche secondo)
        libraryQ.async { broadcast(libraryList()) }
    case "libraryOpen":
        let path = msg["p"] as? String ?? ""
        libraryQ.async {
            do { try libraryOpen(path); broadcast(["t": "libraryOpened", "path": path]) }
            catch { broadcast(["t": "error", "msg": "libraryOpen: " + error.localizedDescription]) }
        }
    case "cropBorder":
        let on = msg["b"] as? Bool ?? false
        try pressShortcut(on ? "Crop" : "Select", fallback: on ? "c" : "v")
        cropBorderOn = on
        livePreview.reprobe(); previewModeChanged()
        broadcast(["t": "cropBorder", "on": on])
    case "wbShot": try set(prop("CVwb", of: adjTarget(global: false)), .init(string: "Shot"))
    case "styleTree":
        broadcast(["t": "styleTree", "tree": styleTree()])
        broadcast(["t": "appliedStyles", "list": listItems((try? get(prop("vsty", of: pv))) ?? .list()).compactMap { $0.stringValue }])
    case "styleLayer": try applyStyleAsLayer(s)
    case "curves": broadcast(readCurves())
    case "curvePoints":
        guard let ch = msg["ch"] as? String, curveStyle[ch] != nil else { break }
        // forma attuale del canale, da conservare dopo aver aggiunto i punti
        let old = ((readCurves()["data"] as? [String: Any])?[ch] as? [[Double]] ?? []).sorted { $0[0] < $1[0] }
        let n = (msg["n"] as? Double).map { Int($0) } == 4 ? 4 : 9
        // togli dalla lista un eventuale stile punti dello stesso canale, così non si accumulano
        let tag = "C1 Console - Curva \(curveStyle[ch]!) "
        if layerIsBackground { try? setVariantStyles(variantStyles().filter { !$0.hasPrefix(tag) }) }
        do { try send("Cap1", "Laps", curLayer, ["COTn": .init(string: tag + "\(n) punti")], timeout: 30) }
        catch { throw AEError(code: 0, msg: "Lo stile per i punti curva sarà disponibile dopo aver riavviato Capture One") }
        let identity = old.count == 2 && old[0] == [0, 0] && old[1] == [100, 100]
        if old.count >= 2 && !identity {
            func yAt(_ x: Double) -> Double {
                if x <= old[0][0] { return old[0][1] }
                for k in 1..<old.count where x <= old[k][0] {
                    let a = old[k - 1], b = old[k], t = b[0] > a[0] ? (x - a[0]) / (b[0] - a[0]) : 0
                    return a[1] + (b[1] - a[1]) * t
                }
                return old.last![1]
            }
            let now = ((readCurves()["data"] as? [String: Any])?[ch] as? [[Double]] ?? [])
            for (i, p) in now.enumerated() {
                let x = p[0], y = yAt(x)
                let rec = NSAppleEventDescriptor.record()
                rec.setDescriptor(.init(double: x), forKeyword: fcc("CVbr"))
                rec.setDescriptor(.init(double: y), forKeyword: fcc("COfa"))
                try? set(prop("pALL", of: element("Cpcv", index: i + 1, of: curveSpec(ch))), rec)
            }
        }
        broadcast(readCurves()); broadcastActiveStyles()
    case "curveAdd":
        // tocco sulla curva dove non c'è un punto: come un clic sullo strumento Curva di Capture One
        guard let ch = msg["ch"] as? String, curveStyle[ch] != nil, let x = msg["x"] as? Double, let y = msg["y"] as? Double else { break }
        let old = ((readCurves()["data"] as? [String: Any])?[ch] as? [[Double]] ?? []).sorted { $0[0] < $1[0] }
        defer { broadcast(readCurves()); broadcastActiveStyles() }
        guard old.count < curveMaxPoints else { throw AEError(code: 0, msg: "Al massimo \(curveMaxPoints) punti per curva") }
        let nx = min(99.5, max(0.5, x)), ny = min(100, max(0, y))
        guard !old.contains(where: { abs($0[0] - nx) < 1 }) else { break }
        try setCurvePoints(ch, (old + [[nx, ny]]).sorted { $0[0] < $1[0] })
    case "curveDel":
        // doppio tocco tenuto su un punto interno: lo toglie
        guard let ch = msg["ch"] as? String, curveStyle[ch] != nil, let i = (msg["i"] as? Double).map({ Int($0) }) else { break }
        let pts = ((readCurves()["data"] as? [String: Any])?[ch] as? [[Double]] ?? [])
        defer { broadcast(readCurves()) }
        guard i > 0, i < pts.count - 1, pts.count > 2 else { break }
        try send("core", "delo", element("Cpcv", index: i + 1, of: curveSpec(ch)))
    case "camera": broadcast(readCamera())
    case "capture": try send("Cap1", "capt", doc)
    case "autofocus": try set(prop("CCfo", of: prop("COco", of: doc)), .init(boolean: true))
    case "camSet":
        guard let k = msg["k"] as? String, let p = camProps.first(where: { $0.key == k }) else { break }
        try set(prop(p.code, of: prop("COco", of: doc)), .init(string: s))
        broadcast(readCamera())
    case "captureSet":
        switch msg["k"] as? String {
        case "nameFormat": try set(prop("COCF", of: doc), .init(string: s))
        case "counter": try set(prop("COCc", of: doc), .init(int32: Int32(msg["v"] as? Double ?? 0)))
        case "orientation": try set(prop("Nori", of: prop("Cncs", of: doc)), .init(int32: Int32(msg["v"] as? Double ?? -1)))
        case "adjSource": try set(prop("Noth", of: prop("Cncs", of: doc)), .init(enumCode: fcc(s)))
        case "autoSelect": try set(prop("Casn", of: doc), .init(boolean: msg["b"] as? Bool ?? true))
        default: break
        }
        broadcast(readCamera())
    default: return false
    }
    return true
}


// MARK: - Punti curva aggiunti col tocco
// Capture One non permette di creare punti curva via AppleScript: si applica uno stile con un punto in più
// ("C1 Console - Curva RGB 5 punti"…), poi si rimettono tutti i punti al loro posto più quello nuovo.
let curveStyleKey = ["rgb": "GradationCurve", "luma": "GradationCurveY", "red": "GradationCurveRed", "green": "GradationCurveGreen", "blue": "GradationCurveBlue"]
let curveMaxPoints = 16

/// Crea gli stili mancanti (da 3 a 16 punti per canale). Capture One li vede dopo il riavvio.
@discardableResult
func ensureCurveStyles() -> Int {
    let dir = userStylesDir.appendingPathComponent("C1 Console")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    var made = 0
    for (ch, it) in curveStyle {
        for n in 3...curveMaxPoints {
            let name = "C1 Console - Curva \(it) \(n) punti"
            let u = dir.appendingPathComponent(name + ".costyle")
            if FileManager.default.fileExists(atPath: u.path) { continue }
            let pts = (0..<n).map { i -> String in let v = String(format: "%.6g", Double(i) / Double(n - 1)); return v + "," + v }.joined(separator: ";")
            let xml = "<?xml version=\"1.0\"?>\n<SL Engine=\"1300\">\n\t<E K=\"\(curveStyleKey[ch]!)\" V=\"\(pts)\" />\n\t<E K=\"Name\" V=\"\(name)\" />\n\t<E K=\"UUID\" V=\"\(UUID().uuidString)\" />\n</SL>\n"
            if (try? xml.write(to: u, atomically: true, encoding: .utf8)) != nil { made += 1 }
        }
    }
    if made > 0 { log("Creati \(made) stili per i punti curva: Capture One li userà dopo il riavvio") }
    return made
}

/// Porta il canale ad avere esattamente questi punti (0…100), ordinati da sinistra a destra.
func setCurvePoints(_ ch: String, _ pts: [[Double]]) throws {
    let n = pts.count
    let tag = "C1 Console - Curva \(curveStyle[ch]!) "
    // Capture One conosce solo gli stili che c'erano al suo avvio: si usa il più piccolo con abbastanza punti
    // (subito disponibili quelli da 4 e 9) e si tolgono i punti in più, cosa che invece si può fare da script.
    let avail = Set(listItems((try? get(prop("COas"))) ?? .list()).compactMap { $0.stringValue })
    guard let k = (max(3, n)...curveMaxPoints).first(where: { avail.contains(tag + "\($0) punti") }) else {
        throw AEError(code: 0, msg: n > 9 ? "Oltre 9 punti serve riavviare Capture One una volta (deve caricare gli stili nuovi)" : "Stili dei punti curva non trovati in Capture One")
    }
    if layerIsBackground { try? setVariantStyles(variantStyles().filter { !$0.hasPrefix(tag) }) }
    try send("Cap1", "Laps", curLayer, ["COTn": .init(string: tag + "\(k) punti")], timeout: 30)
    var count = ((readCurves()["data"] as? [String: Any])?[ch] as? [[Double]] ?? []).count
    while count > n, n >= 2 {
        guard (try? send("core", "delo", element("Cpcv", index: 2, of: curveSpec(ch)))) != nil else { break }
        count -= 1
    }
    guard count == n else { throw AEError(code: 0, msg: "Capture One non ha aggiunto il punto") }
    for (i, p) in pts.enumerated() {
        let rec = NSAppleEventDescriptor.record()
        rec.setDescriptor(.init(double: p[0]), forKeyword: fcc("CVbr"))
        rec.setDescriptor(.init(double: p[1]), forKeyword: fcc("COfa"))
        try? set(prop("pALL", of: element("Cpcv", index: i + 1, of: curveSpec(ch))), rec)
    }
}

func handleCurveMessage(_ msg: [String: Any]) -> Bool {
    guard msg["t"] as? String == "curvePt", let ch = msg["ch"] as? String, let i = msg["i"] as? Int,
          let x = msg["x"] as? Double, let y = msg["y"] as? Double else { return false }
    DispatchQueue.main.async { lastInput = Date(); pendingCurve[ch, default: [:]][i] = (x, y); scheduleCurveFlush() }
    return true
}

// MARK: - Stili attivabili/disattivabili (tocco = attiva, secondo tocco = disattiva)
// Prima di applicare uno stile si salva un'istantanea di tutte le regolazioni (e delle curve);
// per spegnerlo si ripristina l'istantanea e si riapplicano gli stili attivati dopo di lui.

// Capture One ricalcola gli stili da sé: a ogni "apply style" parte dai valori originali e applica tutti gli
// stili nella lista della variante ("styles", vsty), mantenendo le regolazioni fatte a mano. Quindi per
// spegnere uno stile basta toglierlo dalla lista e far ricalcolare. Verificato su Capture One 16.8.

let neutralStyle = "C1 Console - Neutro"     // stile vuoto, serve a ricalcolare quando la lista resta vuota
let bgSet = prop("vset", of: pv)   // regolazioni del livello Sfondo
func bgCurve(_ ch: String) -> NSAppleEventDescriptor { prop(curveCodes[ch]!, of: bgSet) }
func variantID() -> String { (try? get(prop("ID  ", of: pv)).stringValue) ?? nil ?? "" }

// istantanea di riserva (prima del primo stile) se lo stile neutro non è ancora visibile a Capture One
var baseSnap: (variant: String, adj: NSAppleEventDescriptor, curves: [String: [(Double, Double)]])?

func snapshotCurves() -> [String: [(Double, Double)]] {
    var out: [String: [(Double, Double)]] = [:]
    for ch in curveCodes.keys {
        let every = element("Cpcv", index: nil, of: bgCurve(ch))
        let xs = listItems((try? get(prop("CVbr", of: every))) ?? .list()).map { $0.doubleValue }
        let ys = listItems((try? get(prop("COfa", of: every))) ?? .list()).map { $0.doubleValue }
        out[ch] = Array(zip(xs, ys))
    }
    return out
}

@discardableResult
func restoreCurves(_ snap: [String: [(Double, Double)]]) -> Bool {
    var complete = true
    for (ch, pts) in snap {
        let c = bgCurve(ch)
        var n = listItems((try? get(prop("CVbr", of: element("Cpcv", index: nil, of: c)))) ?? .list()).count
        while n > max(2, pts.count) {
            guard (try? send("core", "delo", element("Cpcv", index: 2, of: c))) != nil else { break }
            n -= 1
        }
        if n < pts.count { complete = false }
        let use: [(Double, Double)] = n >= pts.count ? pts : Array(pts.prefix(max(1, n - 1))) + [pts.last!]
        for (i, p) in use.enumerated() {
            let rec = NSAppleEventDescriptor.record()
            rec.setDescriptor(.init(double: p.0), forKeyword: fcc("CVbr"))
            rec.setDescriptor(.init(double: p.1), forKeyword: fcc("COfa"))
            try? set(prop("pALL", of: element("Cpcv", index: i + 1, of: c)), rec)
        }
    }
    return complete
}

/// Alcune proprietà sono in sola lettura e fanno fallire l'intero blocco: si scoprono una volta e si escludono.
var readOnlyAdjKeys: Set<FourCharCode> = []
func restoreRecord(_ snap: NSAppleEventDescriptor) throws {
    let r = NSAppleEventDescriptor.record()
    for i in stride(from: 1, through: snap.numberOfItems, by: 1) {
        let k = snap.keywordForDescriptor(at: i)
        if !readOnlyAdjKeys.contains(k), let d = snap.atIndex(i) { r.setDescriptor(d, forKeyword: k) }
    }
    if (try? set(prop("pALL", of: bgSet), r)) != nil { return }
    for i in stride(from: 1, through: snap.numberOfItems, by: 1) {
        let k = snap.keywordForDescriptor(at: i)
        guard !readOnlyAdjKeys.contains(k), let d = snap.atIndex(i) else { continue }
        do { try set(prop(fccString(k), of: bgSet), d) } catch { readOnlyAdjKeys.insert(k) }
    }
}

func variantStyles() -> [String] {
    listItems((try? get(prop("vsty", of: pv))) ?? .list()).compactMap { $0.stringValue }
}
func setVariantStyles(_ l: [String]) throws {
    let d = NSAppleEventDescriptor.list()
    for (i, n) in l.enumerated() { d.insert(.init(string: n), at: i + 1) }
    try set(prop("vsty", of: pv), d)
}
func applyStyleBG(_ name: String) throws {
    try send("Cap1", "Laps", element("clyr", index: 1, of: pv), ["COTn": .init(string: name)], timeout: 30)
}
func neutralAvailable() -> Bool {
    listItems((try? get(prop("COas"))) ?? .list()).contains { $0.stringValue == neutralStyle }
}

/// Imposta la lista degli stili attivi e fa ricalcolare Capture One.
func setActiveStyles(_ list: [String]) throws {
    if let last = list.last {
        try setVariantStyles(Array(list.dropLast()))
        try applyStyleBG(last)
    } else if neutralAvailable() {
        try setVariantStyles([]); try applyStyleBG(neutralStyle); try setVariantStyles([])
    } else if let b = baseSnap, b.variant == variantID() {
        try restoreRecord(b.adj); restoreCurves(b.curves); try setVariantStyles([])
    } else {
        throw AEError(code: 0, msg: "Per spegnere l'ultimo stile riavvia Capture One una volta (deve caricare lo stile “\(neutralStyle)”).")
    }
}

func broadcastActiveStyles() {
    // gli stili interni della console (neutro, punti curva) non sono "stili attivi" per l'utente
    broadcast(["t": "activeStyles", "list": variantStyles().filter { !$0.hasPrefix("C1 Console - ") }])
}

// Impostazioni riapplicate dal file esatto quando il nome dello stile è ambiguo.
// chiave del .costyle → (codice proprietà, conversione del valore)
let grainTypes = ["Cgtf", "Cgts", "Cgto", "Cgtc", "Cgtt", "Cgth"]   // fine, silver rich, soft, cubic, tabular, harsh
func styleKeyValues(_ url: URL) -> [String: String] {
    guard let xml = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
    var out: [String: String] = [:]
    let re = try! NSRegularExpression(pattern: #"<E\s+K="([^"]+)"\s+V="([^"]*)""#)
    for m in re.matches(in: xml, range: NSRange(xml.startIndex..., in: xml)) {
        out[String(xml[Range(m.range(at: 1), in: xml)!])] = String(xml[Range(m.range(at: 2), in: xml)!])
    }
    return out
}
func forcedValues(_ kv: [String: String]) -> [(String, NSAppleEventDescriptor)] {
    var r: [(String, NSAppleEventDescriptor)] = []
    func num(_ k: String, _ code: String) { if let v = kv[k].flatMap(Double.init) { r.append((code, .init(double: v))) } }
    // grana: se il file non la nomina, va spenta (era la versione "senza grana" a mancare di queste chiavi)
    r.append(("CVfi", .init(double: kv["FilmGrainAmount"].flatMap(Double.init) ?? 0)))
    num("FilmGrainGranularity", "CVfg")
    if let t = kv["FilmGrainType"].flatMap(Int.init), t >= 0, t < grainTypes.count { r.append(("CVft", .init(enumCode: fcc(grainTypes[t])))) }
    num("HighlightRecovery", "CVhi")
    num("UsmAmount", "Crsa")
    if let m = kv["Midtone"]?.split(separator: ";").compactMap({ Double($0) }), m.count == 4 {
        for (i, c) in ["CVmr", "CVmg", "CVmb", "CVmn"].enumerated() { r.append((c, .init(double: m[i]))) }
    }
    return r
}
var forcedPrev: [String: NSAppleEventDescriptor] = [:]   // valori prima dello stile, per spegnerlo pulito
var forcedVariant = ""

func restoreForced() {
    if forcedVariant == variantID() { for (c, v) in forcedPrev { try? set(prop(c, of: bgSet), v) } }
    forcedPrev = [:]; forcedVariant = ""
}

func resolveStyleFile(_ name: String, _ path: [String]) -> URL? {
    if styleFiles.isEmpty { _ = styleTree() }   // indice non ancora costruito (nessuno ha aperto la pagina Stili)
    let files = styleFiles[name] ?? []
    guard files.count > 1, let root = path.first else { return nil }   // nome univoco: Capture One sceglie già bene
    let base: URL? = root == "Stili integrati"
        ? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)?.appendingPathComponent("Contents/Resources/Styles")
        : userStylesDir
    guard var u = base else { return nil }
    for f in path.dropFirst() { u.appendPathComponent(f) }
    u.appendPathComponent(name + ".costyle")
    return FileManager.default.fileExists(atPath: u.path) ? u : nil
}

/// Un solo stile alla volta: toccarne uno nuovo sostituisce il precedente, toccare quello attivo lo spegne.
func toggleStyle(_ name: String, path: [String] = []) throws {
    let all = variantStyles()
    let internalStyles = all.filter { $0.hasPrefix("C1 Console - Curva") }
    let user = all.filter { !$0.hasPrefix("C1 Console - ") }
    let turningOff = user.contains(name)
    if turningOff {
        try setActiveStyles(internalStyles)
        restoreForced()
    } else {
        if user.isEmpty { baseSnap = (variantID(), try get(prop("pALL", of: bgSet)), snapshotCurves()) }
        restoreForced()
        let file = resolveStyleFile(name, path)
        let forced = file.map { forcedValues(styleKeyValues($0)) } ?? []
        // valori "senza stili" da ripristinare allo spegnimento: prima togli lo stile precedente
        if !forced.isEmpty && !user.isEmpty { try setActiveStyles(internalStyles) }
        var prev: [String: NSAppleEventDescriptor] = [:]
        for (c, _) in forced { if let v = try? get(prop(c, of: bgSet)) { prev[c] = v } }
        try setVariantStyles(internalStyles)    // toglie gli stili precedenti (e il neutro): Capture One ricalcola
        try applyStyleBG(name)
        if !forced.isEmpty {
            for (c, v) in forced { try? set(prop(c, of: bgSet), v) }
            forcedPrev = prev; forcedVariant = variantID()
        }
    }
    broadcastActiveStyles()
}

func styleToggleCommand(_ c: String, _ msg: [String: Any]) throws -> Bool {
    switch c {
    case "styleToggle": try toggleStyle(msg["s"] as? String ?? "", path: msg["p"] as? [String] ?? [])
    case "styleClearAll": try setActiveStyles(variantStyles().filter { $0.hasPrefix("C1 Console - Curva") }); restoreForced(); broadcastActiveStyles()
    case "activeStyles": broadcastActiveStyles()
    default: return false
    }
    return true
}

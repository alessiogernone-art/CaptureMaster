// C1 Console — bridge tra iPad (WebSocket) e Capture One (Apple Events diretti).
// Compila con:  ./run.sh   (oppure swiftc -O bridge/*.swift -o c1bridge)
import Foundation
import Network
import Carbon
import AppKit

// MARK: - Config

let bundleID = "com.captureone.captureone16"
let httpPort: NWEndpoint.Port = 8787
let wsPort: NWEndpoint.Port = 8788
let debug = ProcessInfo.processInfo.environment["C1_DEBUG"] != nil
let webDir: URL = {
    let exe = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
    let candidates = [Bundle.main.resourceURL?.appendingPathComponent("web"),      // dentro CaptureMaster Bridge.app
                      exe.deletingLastPathComponent().appendingPathComponent("web"),
                      URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("web")]
    .compactMap { $0 }
    return candidates.first { FileManager.default.fileExists(atPath: $0.path) } ?? candidates.last!
}()

// MARK: - Four-char codes

func fcc(_ s: String) -> FourCharCode { s.utf8.reduce(0) { ($0 << 8) | FourCharCode($1) } }
func fccString(_ c: FourCharCode) -> String {
    String(bytes: [24, 16, 8, 0].map { UInt8((c >> $0) & 0xFF) }, encoding: .macOSRoman) ?? "????"
}

enum Kind { case num, int, bool, enm }
/// Regolazioni: chiave JSON, codice Apple Event, tipo, globale (sempre sul livello immagine).
struct Adj { let key: String; let code: String; let kind: Kind; let global: Bool }
let adjTable: [Adj] = [
    .init(key: "exposure", code: "CVex", kind: .num, global: false),
    .init(key: "brightness", code: "CVbr", kind: .num, global: false),
    .init(key: "contrast", code: "CVco", kind: .num, global: false),
    .init(key: "saturation", code: "CVsa", kind: .num, global: false),
    .init(key: "temperature", code: "CVwk", kind: .num, global: false),
    .init(key: "tint", code: "CVwt", kind: .num, global: false),
    .init(key: "highlight", code: "CVha", kind: .num, global: false),
    .init(key: "shadow", code: "CVsh", kind: .num, global: false),
    .init(key: "white", code: "CVwh", kind: .num, global: false),
    .init(key: "black", code: "CVbl", kind: .num, global: false),
    .init(key: "levelHigh", code: "CVhn", kind: .num, global: false),
    .init(key: "levelShadow", code: "CVsn", kind: .num, global: false),
    .init(key: "levelMid", code: "CVmn", kind: .num, global: false),
    .init(key: "clarity", code: "CVde", kind: .num, global: false),
    .init(key: "structure", code: "CVst", kind: .num, global: false),
    .init(key: "clarityMethod", code: "CVcl", kind: .enm, global: false),
    .init(key: "dehaze", code: "CVda", kind: .num, global: false),
    .init(key: "vignetting", code: "CVvg", kind: .num, global: true),
    .init(key: "vignetteMethod", code: "CVvm", kind: .enm, global: true),
    .init(key: "cbMasterHue", code: "CBMh", kind: .num, global: false),
    .init(key: "cbMasterSat", code: "CBMs", kind: .num, global: false),
    .init(key: "cbShadowHue", code: "CBsh", kind: .num, global: false),
    .init(key: "cbShadowSat", code: "CBss", kind: .num, global: false),
    .init(key: "cbShadowLight", code: "CBsl", kind: .num, global: false),
    .init(key: "cbMidHue", code: "CBmh", kind: .num, global: false),
    .init(key: "cbMidSat", code: "CBms", kind: .num, global: false),
    .init(key: "cbMidLight", code: "CBml", kind: .num, global: false),
    .init(key: "cbHighHue", code: "CBhh", kind: .num, global: false),
    .init(key: "cbHighSat", code: "CBhs", kind: .num, global: false),
    .init(key: "cbHighLight", code: "CBhl", kind: .num, global: false),
    .init(key: "sharpAmount", code: "Crsa", kind: .num, global: false),
    .init(key: "sharpRadius", code: "Crss", kind: .num, global: false),
    .init(key: "sharpThreshold", code: "Crsr", kind: .num, global: false),
    .init(key: "sharpHalo", code: "CVhs", kind: .num, global: false),
    .init(key: "nrLum", code: "CVnl", kind: .num, global: false),
    .init(key: "nrDetails", code: "CVnd", kind: .int, global: false),
    .init(key: "nrColor", code: "CVnc", kind: .num, global: false),
    .init(key: "nrPixel", code: "CVns", kind: .num, global: false),
    .init(key: "moireAmount", code: "CVma", kind: .num, global: false),
    .init(key: "moirePattern", code: "CVmp", kind: .int, global: false),
    .init(key: "grainType", code: "CVft", kind: .enm, global: true),
    .init(key: "grainImpact", code: "CVfi", kind: .num, global: true),
    .init(key: "grainGran", code: "CVfg", kind: .num, global: true),
    .init(key: "bw", code: "CBWt", kind: .bool, global: true),
    .init(key: "bwRed", code: "CBWr", kind: .int, global: true),
    .init(key: "bwYellow", code: "CBWy", kind: .int, global: true),
    .init(key: "bwGreen", code: "CBWg", kind: .int, global: true),
    .init(key: "bwCyan", code: "CBWc", kind: .int, global: true),
    .init(key: "bwBlue", code: "CBWb", kind: .int, global: true),
    .init(key: "bwMagenta", code: "CBWm", kind: .int, global: true),
    .init(key: "splitHHue", code: "CShh", kind: .int, global: true),
    .init(key: "splitHSat", code: "CShs", kind: .int, global: true),
    .init(key: "splitSHue", code: "CSsh", kind: .int, global: true),
    .init(key: "splitSSat", code: "CSss", kind: .int, global: true),
    .init(key: "rotation", code: "CVro", kind: .num, global: true),
    .init(key: "flip", code: "CVfl", kind: .enm, global: true),
    .init(key: "keyAmount", code: "CKam", kind: .int, global: true),
    .init(key: "keyVert", code: "CKve", kind: .num, global: true),
    .init(key: "keyHorz", code: "CKho", kind: .num, global: true),
    .init(key: "keySkew", code: "CKsk", kind: .num, global: true),
    .init(key: "keyAspect", code: "CKas", kind: .num, global: true),
]
let adjByKey = Dictionary(uniqueKeysWithValues: adjTable.map { ($0.key, $0) })

// MARK: - Apple Events

struct AEError: Error, LocalizedError { let code: Int; let msg: String; var errorDescription: String? { msg } }

/// Object specifier: proprietà `code` di `container` (nil = application).
/// cambia a ogni avvio del bridge: le pagine aperte sull'iPad se ne accorgono e si ricaricano col codice nuovo
let bridgeBuild = String(Int(Date().timeIntervalSince1970))

func prop(_ code: String, of container: NSAppleEventDescriptor? = nil) -> NSAppleEventDescriptor {
    let r = NSAppleEventDescriptor.record()
    r.setDescriptor(NSAppleEventDescriptor(typeCode: fcc("prop")), forKeyword: AEKeyword(keyAEDesiredClass))
    r.setDescriptor(NSAppleEventDescriptor(enumCode: OSType(formPropertyID)), forKeyword: AEKeyword(keyAEKeyForm))
    r.setDescriptor(NSAppleEventDescriptor(typeCode: fcc(code)), forKeyword: AEKeyword(keyAEKeyData))
    r.setDescriptor(container ?? .null(), forKeyword: AEKeyword(keyAEContainer))
    return r.coerce(toDescriptorType: DescType(typeObjectSpecifier))!
}
/// Elemento per indice (1-based) o tutti (index = nil).
func element(_ cls: String, index: Int?, of container: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
    let r = NSAppleEventDescriptor.record()
    r.setDescriptor(NSAppleEventDescriptor(typeCode: fcc(cls)), forKeyword: AEKeyword(keyAEDesiredClass))
    r.setDescriptor(NSAppleEventDescriptor(enumCode: OSType(formAbsolutePosition)), forKeyword: AEKeyword(keyAEKeyForm))
    var all = fcc("all ")
    let key = index.map { NSAppleEventDescriptor(int32: Int32($0)) }
        ?? NSAppleEventDescriptor(descriptorType: DescType(typeAbsoluteOrdinal), bytes: &all, length: 4)!
    r.setDescriptor(key, forKeyword: AEKeyword(keyAEKeyData))
    r.setDescriptor(container, forKeyword: AEKeyword(keyAEContainer))
    return r.coerce(toDescriptorType: DescType(typeObjectSpecifier))!
}

let pv = prop("cprv")                         // primary variant
let curLayer = prop("cula", of: pv)          // current layer
func layerAt(_ i: Int) -> NSAppleEventDescriptor { element("clyr", index: i, of: pv) }
let allLayers = element("clyr", index: nil, of: pv)

@discardableResult
func send(_ cls: String, _ id: String, _ direct: NSAppleEventDescriptor? = nil,
          _ params: [String: NSAppleEventDescriptor] = [:], timeout: TimeInterval = 5) throws -> NSAppleEventDescriptor {
    let ev = NSAppleEventDescriptor.appleEvent(withEventClass: fcc(cls), eventID: fcc(id),
                                               targetDescriptor: NSAppleEventDescriptor(bundleIdentifier: bundleID),
                                               returnID: AEReturnID(kAutoGenerateReturnID),
                                               transactionID: AETransactionID(kAnyTransactionID))
    if let direct { ev.setParam(direct, forKeyword: AEKeyword(keyDirectObject)) }
    for (k, v) in params { ev.setParam(v, forKeyword: fcc(k)) }
    let reply: NSAppleEventDescriptor
    do { reply = try ev.sendEvent(options: [.waitForReply, .neverInteract], timeout: timeout) }
    catch let e as NSError {
        throw AEError(code: e.code, msg: (e.userInfo["NSAppleEventErrorString"] as? String) ?? e.localizedDescription)
    }
    if let n = reply.paramDescriptor(forKeyword: AEKeyword(keyErrorNumber))?.int32Value, n != 0 {
        throw AEError(code: Int(n), msg: reply.paramDescriptor(forKeyword: AEKeyword(keyErrorString))?.stringValue ?? "Errore \(n)")
    }
    return reply.paramDescriptor(forKeyword: AEKeyword(keyDirectObject)) ?? .null()
}
func get(_ spec: NSAppleEventDescriptor) throws -> NSAppleEventDescriptor { try send("core", "getd", spec) }
func set(_ spec: NSAppleEventDescriptor, _ value: NSAppleEventDescriptor) throws { try send("core", "setd", spec, ["data": value]) }

func listItems(_ d: NSAppleEventDescriptor) -> [NSAppleEventDescriptor] {
    guard d.numberOfItems > 0 else { return [] }
    return (1...d.numberOfItems).compactMap { d.atIndex($0) }
}
func recordDict(_ d: NSAppleEventDescriptor) -> [String: NSAppleEventDescriptor] {
    var out: [String: NSAppleEventDescriptor] = [:]
    guard let r = d.coerce(toDescriptorType: DescType(typeAERecord)), r.numberOfItems > 0 else { return out }
    for i in 1...r.numberOfItems { if let v = r.atIndex(i) { out[fccString(r.keywordForDescriptor(at: i))] = v } }
    return out
}
/// QuickDraw rect/point (Int16) -> numeri nell'ordine di AppleScript: rect {cx, cy, w, h}, point {w, h}.
func qdNumbers(_ d: NSAppleEventDescriptor?) -> [Double] {
    guard let d else { return [] }
    if d.numberOfItems > 0 { return listItems(d).map { $0.doubleValue } }
    let v: [Int16] = d.data.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
    switch v.count {
    case 4: return [v[1], v[0], v[3], v[2]].map(Double.init)
    case 2: return [v[1], v[0]].map(Double.init)
    default: return v.map(Double.init)
    }
}
func descriptor(for a: Adj, _ v: Any) -> NSAppleEventDescriptor? {
    switch a.kind {
    case .num: return (v as? Double).map { NSAppleEventDescriptor(double: $0) }
    case .int: return (v as? Double).map { NSAppleEventDescriptor(int32: Int32($0.rounded())) }
    case .bool: return (v as? Bool).map { NSAppleEventDescriptor(boolean: $0) }
    case .enm: return (v as? String).map { NSAppleEventDescriptor(enumCode: fcc($0)) }
    }
}
func jsonValue(for a: Adj, _ d: NSAppleEventDescriptor) -> Any {
    switch a.kind {
    case .num, .int: return d.doubleValue
    case .bool: return d.booleanValue
    case .enm: return fccString(d.enumCodeValue)
    }
}

// MARK: - Stato (tutto ciò che parla con Capture One gira sulla main queue)

var c1Up = false
var lastInput = Date.distantPast
var currentVariant = ""
var layerIsBackground = true
var pendingAdj: [String: Any] = [:]
var pendingCrop: [Double]? = nil
var flushScheduled = false
var lastStateJSON = ""
var tick = 0
var cachedRatios: [String] = []
var cachedDims: [Double] = []
var cachedInfo: [String: Any] = [:]
var lastCrop: [Double] = []        // [centroX, centroY, larghezza, altezza] in pixel, origine in basso a sinistra
var layerCache: [String: Any] = [:]
var layerCacheKey = ""
var layerCacheTick = 0

func isRunning() -> Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty }
func adjTarget(global: Bool) -> NSAppleEventDescriptor {
    (global || layerIsBackground) ? prop("vset", of: pv) : prop("vset", of: curLayer)
}

func scheduleFlush() {
    guard !flushScheduled else { return }
    flushScheduled = true
    DispatchQueue.main.async {
        flushScheduled = false
        guard isRunning() else { pendingAdj.removeAll(); pendingCrop = nil; return }
        let t0 = Date()
        var errs: [String] = []
        // regolazioni: un solo Apple Event per destinazione (livello immagine / livello corrente)
        if !pendingAdj.isEmpty {
            var batch = pendingAdj; pendingAdj.removeAll()
            // Color Editor: chiavi ce<n><h|s|l>, scritte a parte
            let ceBatch = batch.filter { ceKey($0.key) != nil }
            if !ceBatch.isEmpty { errs += flushColorEditor(ceBatch); for k in ceBatch.keys { batch[k] = nil } }
            var groups: [Bool: NSAppleEventDescriptor] = [:]
            for (k, v) in batch {
                guard let a = adjByKey[k], let d = descriptor(for: a, v) else { continue }
                let g = a.global || layerIsBackground
                let rec = groups[g] ?? NSAppleEventDescriptor.record()
                rec.setDescriptor(d, forKeyword: fcc(a.code))
                groups[g] = rec
            }
            for (g, rec) in groups {
                // su un livello di regolazione Capture One non accetta il blocco "properties": si va per singola proprietà
                do { if !g { throw AEError(code: 0, msg: "layer") }; try set(prop("pALL", of: adjTarget(global: g)), rec) }
                catch {
                    // un valore rifiutato fa fallire tutto il gruppo: riprova uno per uno
                    for i in 1...max(1, rec.numberOfItems) {
                        let code = rec.keywordForDescriptor(at: i)
                        guard let d = rec.atIndex(i) else { continue }
                        do { try set(prop(fccString(code), of: adjTarget(global: g)), d) }
                        catch { errs.append("\(adjTable.first { fcc($0.code) == code }?.key ?? "?"): \(error.localizedDescription)") }
                    }
                }
            }
            for (k, v) in batch where !(adjByKey[k]?.global ?? true) && !layerIsBackground { layerCache[k] = v }
            if debug { log("set \(batch)") }
        }
        if let c = pendingCrop {
            pendingCrop = nil
            let l = NSAppleEventDescriptor.list()
            for (i, x) in c.enumerated() { l.insert(NSAppleEventDescriptor(double: x), at: i + 1) }
            do { try set(prop("vcrp", of: pv), l) } catch { errs.append("ritaglio: \(error.localizedDescription)") }
        }
        let ms = Int(Date().timeIntervalSince(t0) * 1000)
        if debug { log("flush \(ms) ms") }
        if !errs.isEmpty { log("errori: \(errs)"); broadcast(["t": "error", "msg": errs.joined(separator: "; ")]) }
        broadcast(["t": "latency", "ms": ms]); liveFlow.nudge()
        if !pendingAdj.isEmpty || pendingCrop != nil { scheduleFlush() }
    }
}

func readState() throws -> [String: Any] {
    var vp: [String: NSAppleEventDescriptor] = [:]
    // Leggere "tutte le proprietà" della variante spegne il Prima/Dopo di Capture One:
    // mentre è acceso le leggiamo una per una (un po' più lento, ma lo lascia acceso).
    let ba = compareEnabled()
    if ba != compareOn { compareOn = ba; previewModeChanged() }
    if ba {
        for code in ["ID  ", "pnam", "vcrt", "vctg", "vcrp", "vcar", "vcor"] { if let d = try? get(prop(code, of: pv)) { vp[code] = d } }
        if vp["ID  "] == nil { return ["t": "state", "variant": NSNull()] }
    } else {
        do { vp = recordDict(try get(prop("pALL", of: pv))) }
        catch { return ["t": "state", "variant": NSNull()] }
    }
    guard let vid = vp["ID  "]?.stringValue else { return ["t": "state", "variant": NSNull()] }

    let lyrName = (try? get(prop("pnam", of: curLayer)).stringValue) ?? ""
    let lyrKind = (try? get(prop("COdk", of: curLayer)).enumCodeValue).map(fccString) ?? "CLbg"
    layerIsBackground = lyrKind == "CLbg"

    var adj: [String: Any] = [:]
    let main = recordDict(try get(prop("pALL", of: prop("vset", of: pv))))
    for a in adjTable where a.global || layerIsBackground {
        if let d = main[a.code] { adj[a.key] = jsonValue(for: a, d) }
    }
    if !layerIsBackground {
        // livello di regolazione: lettura proprietà per proprietà (lenta), solo al cambio livello o ogni ~4 s
        let key = vp["ID  "]?.stringValue.map { $0 + "/" + lyrName } ?? ""
        if key != layerCacheKey || tick - layerCacheTick >= 10 {
            layerCacheKey = key; layerCacheTick = tick
            for a in adjTable where !a.global {
                if let d = try? get(prop(a.code, of: prop("vset", of: curLayer))) { layerCache[a.key] = jsonValue(for: a, d) }
            }
        }
        for (k, v) in layerCache { adj[k] = v }
    }
    if vid != currentVariant {
        currentVariant = vid
        seenLock.lock(); variantSince = Date(); seenVariant = vid; seenLock.unlock()
        liveFlow.nudge()
        cachedRatios = listItems((try? get(prop("vcav", of: pv))) ?? .list()).compactMap { $0.stringValue }
        cachedInfo = readPhotoInfo()
    }
    cachedDims = qdNumbers(try? get(prop("idim", of: prop("vpar", of: pv))))     // cambiano raddrizzando o girando la foto
    lastCrop = qdNumbers(vp["vcrp"])
    return ["t": "state", "variant": vid,
            "name": vp["pnam"]?.stringValue ?? "",
            "layer": lyrName, "layerBg": layerIsBackground,
            "rating": Int(vp["vcrt"]?.int32Value ?? 0),
            "tag": Int(vp["vctg"]?.int32Value ?? 0),
            "crop": qdNumbers(vp["vcrp"]),
            "ratio": vp["vcar"]?.stringValue ?? "",
            "orient": vp["vcor"].map { fccString($0.enumCodeValue) } ?? "",
            "ratios": cachedRatios, "dims": cachedDims, "ba": ba, "info": cachedInfo, "cropBorder": cropBorderOn, "build": bridgeBuild,
            "adj": adj]
}

func readLayers() -> [String: Any] {
    let names = listItems((try? get(prop("pnam", of: allLayers))) ?? .list()).map { $0.stringValue ?? "" }
    let kinds = listItems((try? get(prop("COdk", of: allLayers))) ?? .list()).map { fccString($0.enumCodeValue) }
    let enabled = listItems((try? get(prop("CRen", of: allLayers))) ?? .list()).map { $0.booleanValue }
    let opacity = listItems((try? get(prop("CRwo", of: allLayers))) ?? .list()).map { Int($0.int32Value) }
    let cur = (try? get(prop("pnam", of: curLayer)).stringValue) ?? ""
    var list: [[String: Any]] = []
    for (i, n) in names.enumerated() {
        list.append(["name": n, "kind": i < kinds.count ? kinds[i] : "",
                     "enabled": i < enabled.count ? enabled[i] : true,
                     "opacity": i < opacity.count ? opacity[i] : 100])
    }
    return ["t": "layers", "list": list, "current": names.firstIndex(of: cur).map { $0 + 1 } ?? 1]
}

var lastLayersJSON = ""
var lastDocName = ""
var docSeen = false      // il primo documento visto all'avvio non conta come "cambiato"
func pollState(force: Bool = false) {
    if !force && Date().timeIntervalSince(lastInput) < 0.8 { return }
    let up = isRunning()
    if up != c1Up { c1Up = up; broadcast(["t": "status", "c1": up]); lastStateJSON = ""; lastLayersJSON = ""; lastFilmJSON = "" }
    guard up else { return }
    tick += 1
    // sessione cambiata (nuova, aperta dalla Libreria o cambiata sul Mac): l'anteprima segue quella giusta
    let docNow = (try? get(prop("pnam", of: prop("Cudo"))))?.stringValue
    if docNow == nil && !lastDocName.isEmpty {       // documento chiuso: le pagine propongono la Libreria
        lastDocName = ""; lastStateJSON = ""; lastLayersJSON = ""; lastFilmJSON = ""
        currentVariant = ""; layerCacheKey = ""; forgetMacFilter(); forgetPhotos(doc: "")
        log("nessun documento aperto in Capture One")
        broadcast(["t": "document", "name": ""])
    }
    if let doc = docNow, doc != lastDocName {
        let first = !docSeen
        docSeen = true
        lastDocName = doc
        currentVariant = ""; layerCacheKey = ""; forgetMacFilter(); forgetPhotos(doc: doc)
        if !first {
            log("sessione attuale: \(doc)")
            lastStateJSON = ""; lastLayersJSON = ""; lastFilmJSON = ""
            netQ.async { chosenWindowID = nil; updatePreview() }
            broadcast(["t": "document", "name": doc])
        }
    }
    do {
        let prev = currentVariant
        var st = try readState()
        if st["variant"] is NSNull { st["noDoc"] = docNow == nil }      // nessuna sessione né catalogo aperto
        // nessuna variante selezionata: l'anteprima non manda più fotogrammi (sarebbe la finestra intera del Mac)
        if st["variant"] is NSNull, !currentVariant.isEmpty {
            currentVariant = ""
            seenLock.lock(); seenVariant = ""; seenLock.unlock()
        }
        let data = try JSONSerialization.data(withJSONObject: st, options: [.sortedKeys])
        let s = String(data: data, encoding: .utf8) ?? ""
        if force || s != lastStateJSON { lastStateJSON = s; broadcast(st) }
        if force || prev != currentVariant || tick % 5 == 0 {
            let ly = readLayers()
            let ls = String(data: (try? JSONSerialization.data(withJSONObject: ly, options: [.sortedKeys])) ?? Data(), encoding: .utf8) ?? ""
            if force || ls != lastLayersJSON { lastLayersJSON = ls; broadcast(ly) }
        }
        if force || prev != currentVariant || tick % 6 == 0 { pollFilm(force: force) }
    } catch {
        let msg = error.localizedDescription
        if !lastStateJSON.hasPrefix("ERR") { log("lettura stato: \(msg)"); broadcast(["t": "error", "msg": msg]) }
        lastStateJSON = "ERR" + msg
    }
}

// Scorciatoie da tastiera (annulla, ripeti, prima/dopo): richiedono il permesso Accessibilità.
let keyScript: NSAppleScript = {
    let s = NSAppleScript(source: """
    on press(k, m)
    \ttell application id "\(bundleID)" to activate
    \ttell application "System Events"
    \t\tif m is "cmd" then
    \t\t\tkeystroke k using command down
    \t\telse if m is "cmdshift" then
    \t\t\tkeystroke k using {command down, shift down}
    \t\telse
    \t\t\tkeystroke k
    \t\tend if
    \tend tell
    end press
    """)!
    var e: NSDictionary?; s.compileAndReturnError(&e); return s
}()
func pressKey(_ k: String, _ m: String) throws {
    let ev = NSAppleEventDescriptor(eventClass: AEEventClass(kASAppleScriptSuite), eventID: AEEventID(kASSubroutineEvent),
                                    targetDescriptor: .currentProcess(), returnID: AEReturnID(kAutoGenerateReturnID),
                                    transactionID: AETransactionID(kAnyTransactionID))
    ev.setDescriptor(NSAppleEventDescriptor(string: "press"), forKeyword: AEKeyword(keyASSubroutineName))
    let l = NSAppleEventDescriptor.list()
    l.insert(.init(string: k), at: 1); l.insert(.init(string: m), at: 2)
    ev.setParam(l, forKeyword: AEKeyword(keyDirectObject))
    var err: NSDictionary?
    keyScript.executeAppleEvent(ev, error: &err)
    if let err { throw AEError(code: -1, msg: (err[NSAppleScript.errorMessage] as? String) ?? "keystroke non riuscito (serve il permesso Accessibilità)") }
}

func command(_ c: String, _ msg: [String: Any]) throws {
    let x = msg["v"] as? Double ?? 0
    let s = msg["s"] as? String ?? ""
    let doc = prop("Cudo")
    switch c {
    case "next": try send("Cap1", "CSel", doc, ["CtTy": .init(enumCode: fcc("SNVa"))])
    case "prev": try send("Cap1", "CSel", doc, ["CtTy": .init(enumCode: fcc("SPVa"))])
    case "rating": try set(prop("vcrt", of: pv), .init(int32: Int32(x)))
    case "tag": try set(prop("vctg", of: pv), .init(int32: Int32(x)))
    // pagina Review: stelle o etichetta a più foto insieme
    case "rateIds", "tagIds":
        let code = c == "rateIds" ? "vcrt" : "vctg"
        for id in (msg["ids"] as? [Any] ?? []).map({ "\($0)" }) { try? set(prop(code, of: variantByID(id)), .init(int32: Int32(x))) }
        pollFilm(force: true)
    case "reset": try send("Cap1", "Vrst", pv)
    case "auto": try send("Cap1", "Vaut", pv)
    case "copy": try send("Cap1", "Cadj", pv)
    case "colorEditor": broadcast(readColorEditor())
    case "copySel": try copySelected(msg)
    case "applySel": try applySelected()
    case "apply":
        for v in listItems(try get(prop("csev"))) { try send("Cap1", "Aadj", v) }
    case "rotl", "rotr":
        try send("Cap1", c == "rotl" ? "Vrol" : "Vror", pv)
        cachedDims = qdNumbers(try? get(prop("idim", of: prop("vpar", of: pv))))     // larghezza e altezza si scambiano
    case "maxcrop": try send("Cap1", "MxCp", pv)
    case "ratio": try set(prop("vcar", of: pv), .init(string: s))
    case "orient": try set(prop("vcor", of: pv), .init(enumCode: fcc(s)))
    case "style": try send("Cap1", "Laps", curLayer, ["COTn": .init(string: s)], timeout: 30)
    case "styles":
        let list = listItems(try get(prop("COas"))).compactMap { $0.stringValue }
        broadcast(["t": "styles", "list": list])
    case "layerSelect": try set(curLayer, layerAt(Int(x)))
    case "layerEnable": try set(prop("CRen", of: layerAt(Int(x))), .init(boolean: msg["b"] as? Bool ?? true))
    case "layerOpacity": try set(prop("CRwo", of: layerAt(Int(x))), .init(int32: Int32(msg["o"] as? Double ?? 100)))
    case "layerNew":
        let props = NSAppleEventDescriptor.record()
        props.setDescriptor(.init(string: s.isEmpty ? "Livello" : s), forKeyword: fcc("pnam"))
        props.setDescriptor(.init(enumCode: fcc("CLnm")), forKeyword: fcc("COdk"))
        let newLayer = try send("core", "crel", nil, ["kocl": .init(typeCode: fcc("clyr")), "insh": pv, "prdt": props])
        try? set(curLayer, newLayer)
    case "layerDelete": try send("core", "delo", layerAt(Int(x)))
    case "selectVariant": try selectVariant(s)
    default:
        if !filterCommand(c, msg), try !exportCommand(c, msg), try !extrasCommand(c, msg), try !styleToggleCommand(c, msg), try !browseCommand(c, msg), try !masksCommand(c, msg) { throw AEError(code: 0, msg: "comando sconosciuto: \(c)") }
    }
}

func handle(_ msg: [String: Any], from id: ObjectIdentifier) {
    if handlePreviewMessage(msg, from: id) { return }
    liveFlow.nudge()                         // ogni comando può cambiare la foto
    if ["set", "crop", "curvePt"].contains(msg["t"] as? String) || msg["c"] as? String == "layerOpacity" { liveFlow.dragging() }
    // cornice spenta: l'anteprima può ripartire subito dalla sorgente alternativa, senza aspettare che Capture One cambi strumento
    if msg["c"] as? String == "cropBorder", msg["b"] as? Bool == false { cropBorderOn = false }
    if handleCurveMessage(msg) { return }
    guard let t = msg["t"] as? String else { return }
    switch t {
    case "set":
        guard let k = msg["k"] as? String, let v = msg["v"] else { return }
        DispatchQueue.main.async { lastInput = Date(); pendingAdj[k] = v; scheduleFlush() }
    case "crop":
        guard let v = msg["v"] as? [Double], v.count == 4 else { return }
        DispatchQueue.main.async { lastInput = Date(); pendingCrop = v; scheduleFlush() }
    case "cmd":
        let c = msg["c"] as? String ?? ""
        DispatchQueue.main.async {
            // la libreria (cataloghi e sessioni) e l'apertura di Capture One funzionano anche a programma chiuso
            if c == "openC1" { openCaptureOne(); return }
            if c == "libraryList" || c == "libraryOpen" { do { try command(c, msg) } catch {}; return }
            guard isRunning() else { broadcast(["t": "error", "msg": "Capture One non è aperto"]); return }
            if c == "layerOpacity" { lastInput = Date() }
            if c.hasPrefix("layer") || c == "style" || c == "reset" || c == "auto" || c == "apply" { layerCacheKey = "" }
            do { try command(c, msg) } catch { broadcast(["t": "error", "msg": "\(c): \(error.localizedDescription)"]) }
            liveFlow.nudge()
            if !["styles", "layerOpacity", "recipes", "exportIPad", "exportMac", "camera", "curves", "styleTree", "colorEditor", "copySel", "camSet", "captureSet", "undo", "redo", "beforeafter", "beforeafterMode", "autofocus", "activeStyles", "collections", "luma", "lumaSet", "compareState", "zoom", "sessionDefaults", "cropBorder", "beforeafterMode", "libraryList", "macFilter"].contains(c) { pollState(force: true) }
        }
    case "hello":
        DispatchQueue.main.async { broadcast(["t": "status", "c1": isRunning()]); lastLayersJSON = ""; lastFilmJSON = ""; pollState(force: true) }
    default: break
    }
}

// MARK: - Rete

func log(_ s: String) {
    let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"
    print("[\(f.string(from: Date()))] \(s)"); fflush(stdout)
}
let netQ = DispatchQueue(label: "net")
var clients: [ObjectIdentifier: NWConnection] = [:]   // solo su netQ (solo client autorizzati)
var pendingAuth: [ObjectIdentifier: NWConnection] = [:]  // collegati, in attesa del PIN

func broadcast(_ obj: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: obj) else { return }
    netQ.async {
        let meta = NWProtocolWebSocket.Metadata(opcode: .text)
        let ctx = NWConnection.ContentContext(identifier: "msg", metadata: [meta])
        for c in clients.values { c.send(content: data, contentContext: ctx, isComplete: true, completion: .contentProcessed { _ in }) }
    }
}

func startWS() throws {
    let params = NWParameters.tcp
    let ws = NWProtocolWebSocket.Options()
    ws.autoReplyPing = true
    ws.maximumMessageSize = 16 << 20
    params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
    params.allowLocalEndpointReuse = true
    params.includePeerToPeer = true       // collegamento diretto Mac–iPad (come AirDrop), anche senza rete
    let l = try NWListener(using: params, on: wsPort)
    l.service = NWListener.Service(name: Host.current().localizedName ?? "Mac", type: "_c1consolews._tcp", domain: nil)
    l.newConnectionHandler = { c in
        let id = ObjectIdentifier(c)
        c.stateUpdateHandler = { s in
            switch s {
            case .ready:
                if isTrustedPeer(c.currentPath?.remoteEndpoint ?? c.endpoint) { clients[id] = c
                    if !isLocalPeer(c.currentPath?.remoteEndpoint ?? c.endpoint) { remoteClients.insert(id); updateRemoteWanted() }   // da fuori (Tailscale)
                    log("iPad connesso (\(clients.count))") }
                else { pendingAuth[id] = c; log("nuovo collegamento: attendo il PIN") }
            case .failed, .cancelled: clients[id] = nil; pendingAuth[id] = nil; clientGone(id); log("iPad disconnesso")
            default: break
            }
        }
        func receive() {
            c.receiveMessage { data, _, _, err in
                if let data, let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    if pendingAuth[id] != nil {
                        guard obj["t"] as? String == "hello" else { receive(); return }
                        if checkPIN(obj["pin"] as? String, from: c.currentPath?.remoteEndpoint ?? c.endpoint) == .ok {
                            pendingAuth[id] = nil; clients[id] = c
                            if !isLocalPeer(c.currentPath?.remoteEndpoint ?? c.endpoint) { remoteClients.insert(id); updateRemoteWanted() }
                            log("iPad connesso (\(clients.count))")
                            handle(obj, from: id)
                        } else { log("accesso rifiutato: PIN mancante o errato"); askPIN(c); return }
                    } else { handle(obj, from: id) }
                }
                if err == nil { receive() } else { c.cancel() }
            }
        }
        receive()
        c.start(queue: netQ)
    }
    l.start(queue: netQ)
}

let mime = ["html": "text/html; charset=utf-8", "js": "text/javascript", "css": "text/css", "json": "application/json",
            "png": "image/png", "svg": "image/svg+xml", "webmanifest": "application/manifest+json"]

/// Legge una richiesta HTTP intera: intestazioni e, se c'è, il corpo (Safari può mandarlo in un pacchetto separato).
func readRequest(_ c: NWConnection, _ acc: Data = Data(), done: @escaping (String) -> Void) {
    c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, err in
        var buf = acc; if let data { buf.append(data) }
        let sep = Data("\r\n\r\n".utf8)
        if let r = buf.range(of: sep) {
            let head = String(data: buf[..<r.lowerBound], encoding: .utf8) ?? ""
            // scatto in arrivo dall'iPad (decine di MB): va dritto su file, non in memoria
            if head.hasPrefix("POST /tether/upload") {
                if authorized(head, conn: c) { receiveTetherUpload(c, head: head, initial: Data(buf[r.upperBound...])) }
                return
            }
            let len = head.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix("content-length:") }
                .flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) } ?? 0
            if buf.count - r.upperBound >= min(len, 8 << 20) || isComplete || err != nil || buf.count > 8 << 20 {
                done(String(data: buf, encoding: .utf8) ?? ""); return
            }
        } else if isComplete || err != nil || buf.count > 8 << 20 { done(String(data: buf, encoding: .utf8) ?? ""); return }
        readRequest(c, buf, done: done)
    }
}

func startHTTP() throws {
    let params = NWParameters.tcp
    params.allowLocalEndpointReuse = true
    params.includePeerToPeer = true       // collegamento diretto Mac–iPad (come AirDrop), anche senza rete
    let l = try NWListener(using: params, on: httpPort)
    l.newConnectionHandler = { c in
        c.start(queue: netQ)
        readRequest(c) { req in
            var path = req.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
            guard authorized(req, conn: c) else { return }
            if req.hasPrefix("POST /sync/session") { syncSession(c, request: req); return }
            if req.hasPrefix("POST /sync/commit") { syncCommit(c, request: req); return }
            if req.hasPrefix("POST /sync/verify") { syncVerify(c, request: req); return }
            if req.hasPrefix("GET /sync/doc") { syncDoc(c); return }
            if req.hasPrefix("GET /sync/current") { syncCurrent(c); return }
            if req.hasPrefix("GET /sync/sessions") { syncSessions(c); return }
            if req.hasPrefix("GET /sync/peek") { syncPeek(c, request: req); return }
            if path.hasPrefix("/thumb/") {
                let id = String(path.dropFirst(7).prefix { $0 != "?" }).removingPercentEncoding ?? ""
                let size = path.range(of: "s=").map { Int(path[$0.upperBound...].prefix { $0.isNumber }) ?? 320 } ?? 320
                thumbQueue.addOperation {
                    let sz = min(2000, max(100, size))
                    // il browser può tenere la miniatura, ma deve chiedere ogni volta se è ancora quella giusta (ETag)
                    let etag = thumbKey(forVariant: id, size: sz).map { "\"\($0.key.prefix(32))\"" }
                    let ifNone = req.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix("if-none-match:") }
                    if let etag, let ifNone, ifNone.contains(etag) {
                        let head = "HTTP/1.1 304 Not Modified\r\nETag: \(etag)\r\nCache-Control: no-cache\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                        c.send(content: Data(head.utf8), completion: .contentProcessed { _ in c.cancel() })
                        return
                    }
                    let d = thumbnail(forVariant: id, size: sz)
                    let body = d ?? Data()
                    let head = "HTTP/1.1 \(d == nil ? "404 Not Found" : "200 OK")\r\nContent-Type: image/jpeg\r\nContent-Length: \(body.count)\r\n\(d != nil && etag != nil ? "ETag: \(etag!)\r\n" : "")Cache-Control: no-cache\r\nConnection: close\r\n\r\n"
                    c.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in c.cancel() })
                }
                return
            }
            if path.hasPrefix("/full/") {      // foto intera per lo strumento Ritaglio
                let id = String(path.dropFirst(6).prefix { $0 != "?" }).removingPercentEncoding ?? ""
                thumbQueue.addOperation {
                    let r = liveFlow.uncropped(id)
                    let d = r.moving ? nil : r.jpg ?? thumbnail(forVariant: id, size: 1600, original: true), body = d ?? Data()
                    let head = "HTTP/1.1 \(r.moving ? "503 Service Unavailable" : d == nil ? "404 Not Found" : "200 OK")\r\nContent-Type: image/jpeg\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
                    c.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in c.cancel() })
                }
                return
            }
            if path.hasPrefix("/export/") {
                let r = exportedFile(path)
                let body = r?.0 ?? Data("not found".utf8)
                let head = "HTTP/1.1 \(r == nil ? "404 Not Found" : "200 OK")\r\nContent-Type: \(r == nil ? "text/plain" : "image/jpeg")\r\nContent-Disposition: \(r?.1 ?? "inline")\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
                c.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in c.cancel() })
                return
            }
            path = path.components(separatedBy: "?")[0]
            if path == "/" { path = "/index.html" }
            let file = webDir.appendingPathComponent(path).standardized
            var status = "200 OK", body = Data(), type = "text/plain"
            if file.path.hasPrefix(webDir.standardized.path), let d = try? Data(contentsOf: file) {
                body = d; type = mime[file.pathExtension] ?? "application/octet-stream"
            } else { status = "404 Not Found"; body = Data("not found".utf8) }
            let head = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
            c.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in c.cancel() })
        }
    }
    // Bonjour: l'app per iPad trova il Mac da sola, senza scrivere l'indirizzo
    let txt = NWTXTRecord(["ws": "\(wsPort.rawValue)", "v": "1"])
    l.service = NWListener.Service(name: Host.current().localizedName ?? "Mac", type: "_c1console._tcp", domain: nil, txtRecord: txt)
    l.serviceRegistrationUpdateHandler = { ch in if case .add(let ep) = ch { log("Annunciato in rete come \(ep)") } }
    l.start(queue: netQ)
}

func lanAddresses() -> [String] {
    var out: [String] = []
    var ifaddr: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&ifaddr) == 0 else { return out }
    var p = ifaddr
    while let a = p {
        let ifname = String(cString: a.pointee.ifa_name)
        if a.pointee.ifa_addr.pointee.sa_family == UInt8(AF_INET), ifname.hasPrefix("en") || ifname.hasPrefix("utun") {
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            getnameinfo(a.pointee.ifa_addr, socklen_t(a.pointee.ifa_addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            let ip = String(cString: host)
            let parts = ip.split(separator: ".").compactMap { Int($0) }
            if ifname.hasPrefix("utun") { if parts.count == 4 && parts[0] == 100 && (64...127).contains(parts[1]) { out.append(ip + "   (Tailscale, da fuori casa)") } }
            else { out.append(ip) }
        }
        p = a.pointee.ifa_next
    }
    freeifaddrs(ifaddr)
    return out
}

// MARK: - Avvio

let app = NSApplication.shared          // connessione al window server (serve a ScreenCaptureKit)
app.setActivationPolicy(.accessory)     // niente icona nel Dock: solo quella nella barra dei menu
if runningAsApp { redirectLogToFile() }
if bridgeAlreadyRunning() { log("CaptureMaster Bridge è già in esecuzione: esco"); exit(0) }

do { try startHTTP(); try startWS() } catch { log("Impossibile aprire le porte: \(error)"); exit(1) }
startUSB()
cleanStaged()
log("C1 Console bridge avviato. Webapp in: \(webDir.path)")
for ip in lanAddresses() {
    let parts = ip.components(separatedBy: "   ")
    log("Apri sull'iPad:  http://\(parts[0]):\(httpPort)\(parts.count > 1 ? "   " + parts[1] : "")")
}
log(pinDisabled ? "Accesso senza PIN" : "PIN di accesso: \(runningAsApp ? "nel menu del bridge" : accessPIN)\(pinAlways ? "" : "  (in rete locale non richiesto)")")
log("Capture One \(isRunning() ? "aperto" : "non aperto")")
ensureCurveStyles()
Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { _ in pollState() }
MenuBar.shared.install()
app.run()

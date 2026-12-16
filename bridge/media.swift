// C1 Console — striscia di miniature e anteprima live della finestra di Capture One.
import Foundation
import Network
import ImageIO
import UniformTypeIdentifiers
import CryptoKit
import ScreenCaptureKit
import CoreImage
import AppKit

// MARK: - Elenco foto della collezione corrente

let thumbLock = NSLock()
var thumbPaths: [String: String] = [:]      // id variante -> percorso del file originale (protetto da thumbLock)
var lastFilmJSON = ""
var filmIDs: [String] = []                  // foto mostrate, in ordine (main)
/// Nome breve del file di una foto: va nell'indirizzo della miniatura, perché gli id si ripetono da una sessione all'altra.
func pathTag(_ path: String) -> String { SHA256.hash(data: Data(path.utf8)).prefix(5).map { String(format: "%02x", $0) }.joined() }

/// Variante per id univoco.
func variantByID(_ id: String) -> NSAppleEventDescriptor {
    let r = NSAppleEventDescriptor.record()
    r.setDescriptor(NSAppleEventDescriptor(typeCode: fcc("cvar")), forKeyword: AEKeyword(keyAEDesiredClass))
    r.setDescriptor(NSAppleEventDescriptor(enumCode: OSType(formUniqueID)), forKeyword: AEKeyword(keyAEKeyForm))
    r.setDescriptor(NSAppleEventDescriptor(string: id), forKeyword: AEKeyword(keyAEKeyData))
    r.setDescriptor(.null(), forKeyword: AEKeyword(keyAEContainer))
    return r.coerce(toDescriptorType: DescType(typeObjectSpecifier))!
}

let dayFmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX"); return f }()

func readFilm() -> [String: Any]? {
    let every = element("cvar", index: nil, of: .null())
    func list(_ code: String, of spec: NSAppleEventDescriptor = every) -> [NSAppleEventDescriptor] {
        listItems((try? get(prop(code, of: spec))) ?? .list())
    }
    // errore di lettura: si tiene l'elenco di prima. Sessione o cartella vuota: elenco vuoto, non quello della sessione precedente
    guard let idList = try? get(prop("ID  ", of: every)) else { return nil }
    let ids = listItems(idList).map { $0.stringValue ?? "" }
    guard !ids.isEmpty else {
        thumbLock.lock(); thumbPaths = [:]; thumbLock.unlock()
        return ["t": "film", "list": [[String: Any]](), "doc": lastDocName, "total": 0]
    }
    let names = list("pnam").map { $0.stringValue ?? "" }
    let ratings = list("vcrt").map { Int($0.int32Value) }
    let tags = list("vctg").map { Int($0.int32Value) }
    let visible = list("pvis").map { $0.booleanValue }
    let paths = list("ipth", of: prop("vpar", of: every)).map { $0.stringValue ?? "" }
    let dates = list("vxct", of: prop("vpar", of: every)).map { $0.dateValue.map { dayFmt.string(from: $0) } ?? "" }
    var out: [[String: Any]] = []
    var map: [String: String] = [:]
    for (i, id) in ids.enumerated() where i >= visible.count || visible[i] {
        out.append(["id": id, "name": i < names.count ? names[i] : "",
                    "rating": i < ratings.count ? ratings[i] : 0, "tag": i < tags.count ? tags[i] : 0,
                    "ext": i < paths.count ? (paths[i] as NSString).pathExtension.uppercased() : "",
                    "date": i < dates.count ? dates[i] : "", "k": i < paths.count ? pathTag(paths[i]) : ""])
        if i < paths.count { map[id] = paths[i] }
    }
    thumbLock.lock(); thumbPaths = map; thumbLock.unlock()
    // total: quante foto ha la cartella; se sono di più, le altre le nasconde un filtro di Capture One
    filmIDs = out.compactMap { $0["id"] as? String }
    checkMacFilter(ratings: ratings, tags: tags, visible: visible, ids: ids)
    var r: [String: Any] = ["t": "film", "list": out, "doc": lastDocName, "total": ids.count]
    if let f = macFilter { r["mac"] = f.json }          // voce accesa nello strumento Filtri di Capture One
    return r
}

func pollFilm(force: Bool) {
    guard let f = readFilm(),
          let data = try? JSONSerialization.data(withJSONObject: f, options: [.sortedKeys]),
          let s = String(data: data, encoding: .utf8) else { return }
    if force || s != lastFilmJSON { lastFilmJSON = s; broadcast(f) }
}

func selectVariant(_ id: String) throws {
    let doc = prop("Cudo")
    let selected = try get(prop("csev"))
    if selected.numberOfItems > 0 { try send("Cap1", "vdsl", doc, ["COvl": selected]) }
    try send("Cap1", "vsel", doc, ["COvr": variantByID(id)])
}

// MARK: - Miniature (anteprima incorporata nel RAW, con cache su disco)

let thumbQueue: OperationQueue = { let q = OperationQueue(); q.maxConcurrentOperationCount = 3; return q }()
let thumbCacheDir: URL = {
    let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("C1Console/thumbs")
    try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
}()

/// Chiave della miniatura: file originale, data di modifica e misura. Fa anche da ETag, perché gli id delle varianti
/// (1, 2, 3…) si ripetono da una sessione all'altra e lo stesso indirizzo /thumb/7 può indicare foto diverse.
func thumbKey(forVariant id: String, size: Int, original: Bool = false) -> (path: String, key: String)? {
    if !original, let d = seenThumb(id, size) { return ("", SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined()) }
    thumbLock.lock(); let path = thumbPaths[id]; thumbLock.unlock()
    guard let path else { return nil }
    let mtime = ((try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate]) as? Date)?.timeIntervalSince1970 ?? 0
    let key = SHA256.hash(data: Data("\(path)|\(mtime)|\(size)".utf8)).map { String(format: "%02x", $0) }.joined()
    return (path, key)
}

// Miniature "vere": quando una foto passa nell'anteprima dal vivo se ne tiene una copia elaborata da Capture One
// (con regolazioni, stili, bianco e nero, ritaglio). Il JPEG dentro il RAW invece è quello della fotocamera.
let seenLock = NSLock()
var seenThumbs: [String: (big: Data, small: Data, at: Date, sent: Date)] = [:]      // chiave: seenKey
var variantSince = Date.distantPast, seenVariant = "", seenDoc = ""                  // foto e sessione attuali (seenLock)
/// File + variante: l'id da solo non basta, la foto 7 di questa sessione non è la 7 di quella di prima.
func seenKey(_ id: String) -> String? { thumbLock.lock(); defer { thumbLock.unlock() }; return thumbPaths[id].map { $0 + "#" + id } }
func seenThumb(_ id: String, _ size: Int) -> Data? {
    guard let k = seenKey(id) else { return nil }
    seenLock.lock(); defer { seenLock.unlock() }; return seenThumbs[k].map { size > 480 ? $0.big : $0.small }
}
/// Sessione cambiata o chiusa: niente di quello che si sapeva sulle foto vale più, anche se la nuova ha lo stesso id.
func forgetPhotos(doc: String) {
    thumbLock.lock(); thumbPaths = [:]; thumbLock.unlock()
    seenLock.lock(); seenVariant = ""; seenDoc = doc; variantSince = Date(); seenLock.unlock()
    netQ.async { latestFrame = nil; latestFrameLite = nil }
}
/// `original`: il JPEG della fotocamera, mai ritagliato (per il Ritaglio, quando Capture One non dà la foto intera).
func thumbnail(forVariant id: String, size: Int = 320, original: Bool = false) -> Data? {
    if !original, let d = seenThumb(id, size) { return d }
    guard let (path, key) = thumbKey(forVariant: id, size: size, original: original) else { return nil }
    let cached = thumbCacheDir.appendingPathComponent(key + ".jpg")
    if let d = try? Data(contentsOf: cached) { return d }
    guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
    let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
                                 kCGImageSourceCreateThumbnailWithTransform: true,
                                 kCGImageSourceThumbnailMaxPixelSize: size]
    guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
    let out = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: 0.75] as CFDictionary)
    guard CGImageDestinationFinalize(dest) else { return nil }
    try? FileManager.default.createDirectory(at: thumbCacheDir, withIntermediateDirectories: true)   // la cache può essere stata svuotata
    try? (out as Data).write(to: cached)
    return out as Data
}

// MARK: - Anteprima live (ScreenCaptureKit)

// Stato dei client che guardano l'anteprima: tutto su netQ.
var previewClients = Set<ObjectIdentifier>()
var inFlight: [ObjectIdentifier: Int] = [:]      // fotogrammi inviati e non ancora confermati
var lastSentSeq: [ObjectIdentifier: Int] = [:]
var latestFrame: Data? = nil
var latestFrameFor = ""                              // di quale foto è: le pagine lo sanno prima di riceverlo
var lastSentFor: [ObjectIdentifier: String] = [:]
// Collegamenti da fuori casa (es. Tailscale): fotogrammi più piccoli e due in viaggio, per non pagare ogni volta l'attesa della rete.
var remoteClients = Set<ObjectIdentifier>()
var latestFrameLite: Data? = nil
private let remoteLock = NSLock()
private var _remoteWanted = false
var remoteWanted: Bool { remoteLock.lock(); defer { remoteLock.unlock() }; return _remoteWanted }
func updateRemoteWanted() { let v = !remoteClients.isDisjoint(with: previewClients); remoteLock.lock(); _remoteWanted = v; remoteLock.unlock() }
let remoteQuality = 0.5
// da remoto la misura del fotogramma si adatta alla rete: si misura quanto ci mette ad arrivare (fino alla conferma della pagina)
private var _remoteSide: CGFloat = 1200
var remoteMaxSide: CGFloat { remoteLock.lock(); defer { remoteLock.unlock() }; return _remoteSide }
var sentAt: [ObjectIdentifier: [Date]] = [:]
private var loggedSide: CGFloat = 1200
var frameMs: [ObjectIdentifier: Double] = [:]          // tempo medio di arrivo per client (ms)
func remoteFrameArrived(_ id: ObjectIdentifier) {
    guard var q = sentAt[id], !q.isEmpty else { return }
    let t = q.removeFirst(); sentAt[id] = q
    guard remoteClients.contains(id) else { return }
    let ms = Date().timeIntervalSince(t) * 1000
    let avg = (frameMs[id] ?? ms) * 0.7 + ms * 0.3; frameMs[id] = avg
    let worst = remoteClients.compactMap { frameMs[$0] }.max() ?? avg
    remoteLock.lock()
    let old = _remoteSide
    if worst > 650 { _remoteSide = max(640, _remoteSide * 0.85) } else if worst < 260 { _remoteSide = min(1600, _remoteSide * 1.06) }
    let now = _remoteSide
    remoteLock.unlock()
    if abs(now - loggedSide) > 200 || (now != old && (now == 640 || now == 1600) && loggedSide != now) { loggedSide = now; log(String(format: "Anteprima remota: %.0f ms a fotogramma, lato %.0f px", worst, now)) }
}
var frameSeq = 0
var chosenWindowID: CGWindowID? = nil

func sendBinary(_ c: NWConnection, _ data: Data) {
    let meta = NWProtocolWebSocket.Metadata(opcode: .binary)
    let ctx = NWConnection.ContentContext(identifier: "frame", metadata: [meta])
    c.send(content: data, contentContext: ctx, isComplete: true, completion: .contentProcessed { _ in })
}
/// Invia l'ultimo fotogramma ai client pronti (uno alla volta: il successivo parte dopo la conferma).
func pumpFrames() {
    guard !zoomPaused, let f = latestFrame else { return }
    for id in previewClients where (lastSentSeq[id] ?? -1) < frameSeq {
        let remote = remoteClients.contains(id)
        // da remoto due fotogrammi in viaggio solo se la rete è veloce: se è lenta l'ultimo non deve aspettare dietro a uno vecchio
        let depth = remote && (frameMs[id] ?? 300) < 350 ? 2 : 1
        guard let c = clients[id], (inFlight[id] ?? 0) < depth else { continue }
        if lastSentFor[id] != latestFrameFor, let d = try? JSONSerialization.data(withJSONObject: ["t": "frameFor", "id": latestFrameFor]) {
            lastSentFor[id] = latestFrameFor
            let ctx = NWConnection.ContentContext(identifier: "msg", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
            c.send(content: d, contentContext: ctx, isComplete: true, completion: .contentProcessed { _ in })
        }
        inFlight[id, default: 0] += 1; lastSentSeq[id] = frameSeq; sentAt[id, default: []].append(Date())
        sendBinary(c, remote ? (latestFrameLite ?? f) : f)
    }
}

// Lavorazioni comuni ai fotogrammi, da qualunque parte arrivino (registrazione della finestra o sorgente alternativa, flow.swift).
private let frameCI = CIContext(options: [.cacheIntermediates: false])
func CIImageFromJPEG(_ d: Data) -> CIImage? { CIImage(data: d, options: [.applyOrientationProperty: true]) }
private func shrunkJPEG(_ img: CIImage, _ side: CGFloat, _ q: Double) -> Data? {
    let k = min(1, side / max(1, max(img.extent.width, img.extent.height)))
    let im = k < 1 ? img.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: k, kCIInputAspectRatioKey: 1]) : img
    return frameCI.jpegRepresentation(of: im, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): q])
}
/// Versione leggera per chi guarda da fuori casa.
func liteJPEG(_ img: CIImage) -> Data? { shrunkJPEG(img, remoteMaxSide, remoteQuality) }
/// Tiene la copia elaborata per le miniature, al massimo una al secondo per foto.
func keepSeenThumb(_ img: CIImage, id: String) {
    guard let key = seenKey(id) else { return }
    seenLock.lock(); let ok = Date().timeIntervalSince(seenThumbs[key]?.at ?? .distantPast) > 1; seenLock.unlock()
    guard ok, let big = shrunkJPEG(img, 1600, 0.8), let small = shrunkJPEG(img, 480, 0.75) else { return }
    seenLock.lock()
    guard seenVariant == id else { seenLock.unlock(); return }      // nel frattempo è cambiata foto o sessione
    let prev = seenThumbs[key], now = Date()
    // le pagine ricaricano la miniatura: subito la prima volta, poi al massimo ogni 4 secondi mentre si regola
    let tell = prev == nil || (now.timeIntervalSince(prev!.sent) > 4 && prev!.small != small)
    seenThumbs[key] = (big, small, now, tell ? now : prev!.sent)
    if seenThumbs.count > 500, let old = seenThumbs.min(by: { $0.value.at < $1.value.at })?.key { seenThumbs[old] = nil }
    seenLock.unlock()
    if tell { broadcast(["t": "thumb", "id": id]) }
}

/// Impronta minuscola di un fotogramma, per capire se il visualizzatore mostra ancora la foto di prima.
private func frameSig(_ img: CIImage) -> [UInt8] {
    let e = img.extent, w = 16, h = 12
    guard e.width > 1, e.height > 1 else { return [] }
    let small = img.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY)).transformed(by: CGAffineTransform(scaleX: CGFloat(w) / e.width, y: CGFloat(h) / e.height))
    var px = [UInt8](repeating: 0, count: w * h * 4)
    frameCI.render(small, toBitmap: &px, rowBytes: w * 4, bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
    return px
}
private func sameSig(_ a: [UInt8], _ b: [UInt8]) -> Bool {
    guard a.count == b.count, !a.isEmpty else { return false }
    return zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) } < a.count      // in media meno di un livello di differenza
}

final class LivePreview: NSObject, SCStreamOutput, SCStreamDelegate {
    // foto che i fotogrammi mostrano davvero (frameQ): Capture One ci mette un po' a disegnare quella nuova
    private var shownID = "", shownSig: [UInt8] = [], lastSig: [UInt8] = [], jumpAt = Date.distantPast
    private var stream: SCStream?
    private let frameQ = DispatchQueue(label: "frames")
    private let ci = CIContext(options: [.cacheIntermediates: false])
    private var busy = false
    var running: Bool { stream != nil }
    private var win: SCWindow?
    private var cfg = SCStreamConfiguration()
    private var photoRect: CGRect?          // area della foto dentro la finestra (punti, origine in alto a sinistra)
    private var probe: DispatchSourceTimer?
    var photoOnly = true
    private var zoomLock: CGRect?           // con lo zoom attivo: cattura sempre il riquadro che la foto aveva in Adatta
    var zoomLocked: Bool { frameQ.sync { zoomLock != nil } }
    var windowOrigin: CGPoint? { frameQ.sync { win == nil ? nil : winFrame.origin } }
    // posizione e risoluzione attuali della finestra: seguono la finestra se la sposti su un altro monitor
    private var winFrame = CGRect.zero
    private var winScale: CGFloat = 2
    private static func screenScale(for f: CGRect) -> CGFloat {
        let primaryH = NSScreen.screens.first?.frame.height ?? 0
        let center = CGPoint(x: f.midX, y: primaryH - f.midY)     // NSScreen ha l'origine in basso a sinistra
        return (NSScreen.screens.first { $0.frame.contains(center) } ?? NSScreen.main)?.backingScaleFactor ?? 2
    }
    /// Rilegge dove sta la finestra (costa pochissimo). true se è cambiato qualcosa: posizione, dimensioni o monitor.
    private func refreshWindow() -> Bool {
        guard let w = win,
              let arr = CGWindowListCopyWindowInfo([.optionIncludingWindow], w.windowID) as? [[String: Any]],
              let d = arr.first?[kCGWindowBounds as String] as? NSDictionary,
              let f = CGRect(dictionaryRepresentation: d), f.width > 50 else { return false }
        let sc = LivePreview.screenScale(for: f)
        guard f != winFrame || sc != winScale else { return false }
        winFrame = f; winScale = sc
        return true
    }
    func setZoomLock(_ r: CGRect?) {
        frameQ.sync { zoomLock = r; applyGeometry() }
        if let s = stream { let c = cfg; Task { try? await s.updateConfiguration(c) } }
        if r == nil { DispatchQueue.global().async { self.probePhotoRect() } }
    }
    static let maxSide: CGFloat = 2800

    /// Dimensioni di uscita e area sorgente: solo la foto (se trovata) o tutta la finestra.
    private func applyGeometry() {
        guard win != nil else { return }
        let full = CGRect(origin: .zero, size: winFrame.size)
        let src = (zoomLock ?? (photoOnly ? photoRect : nil)).map { $0.intersection(full) }.flatMap { $0.width > 50 && $0.height > 50 ? $0 : nil } ?? full
        // risoluzione reale dello schermo su cui sta la finestra adesso (2× Retina, 1× monitor esterni normali)
        let px = winScale
        let scale = min(px, LivePreview.maxSide / max(src.width, src.height))
        cfg.scalesToFit = true
        cfg.sourceRect = src == full ? .zero : src
        cfg.width = Int(src.width * scale); cfg.height = Int(src.height * scale)
    }

    /// Chiede a Capture One (via Accessibilità) dove sta disegnando la foto nel visualizzatore.
    private func probePhotoRect() {
        guard win != nil else { return }
        // finestra spostata, ridimensionata o passata su un altro monitor: si ricalcola subito
        if refreshWindow() {
            applyGeometry()
            if let s = stream { let c = cfg; Task { try? await s.updateConfiguration(c) } }
        }
        guard photoOnly, !zoomLocked else { return }
        let wf = winFrame
        // Lettura diretta via Accessibilità (meno di 1 ms). Se per un attimo la foto non si trova
        // (cambio strumento, finestra in primo piano…) teniamo l'ultimo riquadro buono invece di mostrare tutta la finestra.
        guard let g = c1PhotoRectGlobal(near: wf, visible: !cropBorderOn) else { return }
        var r: CGRect? = g.offsetBy(dx: -wf.minX, dy: -wf.minY)
        // Con lo strumento Ritaglio il riquadro trovato è il ritaglio: allarga alla foto intera, più un margine
        if cropBorderOn, let cr = r, lastCrop.count == 4, cachedDims.count == 2, lastCrop[2] > 0 {
            let s = cr.width / lastCrop[2]
            let left = lastCrop[0] - lastCrop[2] / 2, top = cachedDims[1] - lastCrop[1] - lastCrop[3] / 2
            let full = CGRect(x: cr.minX - left * s, y: cr.minY - top * s, width: cachedDims[0] * s, height: cachedDims[1] * s)
            r = CGRect(x: full.minX - 24, y: full.minY - 24, width: full.width + 48, height: full.height + 24)
        }
        let changed: Bool = {
            switch (r, photoRect) {
            case (nil, nil): return false
            case let (a?, b?): return abs(a.minX - b.minX) + abs(a.minY - b.minY) + abs(a.width - b.width) + abs(a.height - b.height) > 3
            default: return true
            }
        }()
        guard changed else { return }
        photoRect = r
        applyGeometry()
        if let s = stream { Task { try? await s.updateConfiguration(cfg) } }
    }

    func reprobe() {
        // Capture One impiega un attimo a cambiare strumento: ricalcola il riquadro più volte
        frameQ.async { [self] in
            for d in [0.35, 0.8, 1.5, 2.5] { DispatchQueue.global().asyncAfter(deadline: .now() + d) { self.probePhotoRect() } }
        }
    }

    func setPhotoOnly(_ on: Bool) {
        frameQ.async { [self] in
            photoOnly = on
            if !on { photoRect = nil }
            applyGeometry()
            if let s = stream { Task { try? await s.updateConfiguration(cfg) } }
            if on { DispatchQueue.global().async { self.probePhotoRect() } }
        }
    }

    static func windows() async throws -> [SCWindow] {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        return content.windows.filter {
            $0.owningApplication?.bundleIdentifier == bundleID && $0.windowLayer == 0 && $0.frame.width > 300 && $0.frame.height > 200
        }
    }

    func start(windowID: CGWindowID?) async throws -> String {
        await stop()
        let wins = try await LivePreview.windows()
        guard !wins.isEmpty else { throw AEError(code: 0, msg: "Nessuna finestra di Capture One visibile") }
        // preferenza: finestra scelta, poi il Visualizzatore separato, poi la finestra più grande
        let viewer = wins.first { ($0.title ?? "").localizedCaseInsensitiveContains("viewer") || ($0.title ?? "").localizedCaseInsensitiveContains("visualizzatore") }
        // con più sessioni aperte: la finestra della sessione attuale (es. quella appena creata o aperta)
        let doc = (try? get(prop("pnam", of: prop("Cudo"))))?.stringValue ?? ""
        let docWin = doc.isEmpty ? nil : wins.first { ($0.title ?? "") == doc } ?? wins.first { ($0.title ?? "").hasPrefix((doc as NSString).deletingPathExtension) }
        let w = wins.first { $0.windowID == windowID } ?? viewer ?? docWin ?? wins.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }!
        cfg = SCStreamConfiguration()
        win = w; photoRect = nil; zoomLock = nil
        winFrame = w.frame; winScale = LivePreview.screenScale(for: w.frame); _ = refreshWindow()
        if photoOnly { probePhotoRect() }   // prima del via, così il primo fotogramma è già solo la foto
        applyGeometry()
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 15)
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
        cfg.showsCursor = false
        cfg.queueDepth = 4
        let s = SCStream(filter: SCContentFilter(desktopIndependentWindow: w), configuration: cfg, delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: frameQ)
        try await s.startCapture()
        stream = s
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        t.schedule(deadline: .now() + 0.5, repeating: 0.4)   // la lettura costa meno di 1 ms: controlliamo spesso
        t.setEventHandler { [weak self] in self?.probePhotoRect() }
        t.resume(); probe = t
        return w.title ?? "Capture One"
    }

    func stop() async {
        probe?.cancel(); probe = nil
        if let s = stream { stream = nil; try? await s.stopCapture() }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, !busy, let pb = sb.imageBuffer,
              let info = (CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete else { return }
        seenLock.lock(); let noVariant = seenVariant.isEmpty, nowID = seenVariant, since = variantSince; seenLock.unlock()
        if noVariant && zoomLock == nil { return }      // in Capture One non c'è una foto selezionata: le pagine scrivono «Seleziona una variante»
        busy = true
        let img = CIImage(cvPixelBuffer: pb)
        let jpg = ci.jpegRepresentation(of: img, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                                        options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.72])
        let sig = frameSig(img)
        if !sameSig(sig, lastSig) { jumpAt = Date() }
        lastSig = sig
        // Ancora l'immagine di prima: la foto nuova non è arrivata nel visualizzatore (dopo 2,5 s si accetta: scatti identici).
        // Se invece l'immagine è cambiata poco prima che il bridge leggesse il cambio di foto, quella nuova c'era già.
        if nowID == shownID || !sameSig(sig, shownSig) || jumpAt.timeIntervalSince(since) > -1 || Date().timeIntervalSince(since) > 2.5 { shownID = nowID; shownSig = sig }
        let frameID = shownID
        var lite: Data? = nil
        if jpg != nil && remoteWanted {
            lite = liteJPEG(img)
        }
        // copia per le miniature: solo foto intera (niente zoom, niente cornice di ritaglio), foto ferma da un attimo
        if jpg != nil, photoOnly, zoomLock == nil, !cropBorderOn, photoRect != nil {   // siamo già su frameQ: niente zoomLocked (farebbe sync su sé stessa)
            seenLock.lock(); let id = seenVariant, ok = !id.isEmpty && id == frameID && Date().timeIntervalSince(variantSince) > 1.2; seenLock.unlock()
            if ok { keepSeenThumb(img, id: id) }
        }
        busy = false
        guard let jpg else { return }
        netQ.async { latestFrame = jpg; latestFrameLite = lite; latestFrameFor = frameID; frameSeq += 1; pumpFrames() }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        log("anteprima interrotta: \(error.localizedDescription)")
        self.stream = nil
        broadcast(["t": "preview", "on": false, "msg": error.localizedDescription])
    }
}

let livePreview = LivePreview()

func previewErrorMessage(_ e: Error) -> String {
    let ns = e as NSError
    if ns.domain == SCStreamErrorDomain && ns.code == SCStreamError.userDeclined.rawValue {
        return "Serve il permesso Registrazione schermo: Impostazioni di Sistema › Privacy e sicurezza › Registrazione schermo, poi riavvia il bridge"
    }
    return e.localizedDescription
}

// Da dove arriva l'anteprima. Tutto su netQ.
var previewPending = 0                       // cambi di sorgente in corso (lo zoom aspetta che finiscano)
private var previewTask: Task<Void, Never>?
private var flowRetry = false
private var wantPhotoOnly = true
private var flowDoc = ""                     // solo dentro applyPreview, che gira una volta alla volta
/// La sorgente alternativa (flow.swift) mostra solo la foto finita: per finestra intera, finestra scelta a mano, cornice di ritaglio
/// e Prima/Dopo serve ancora vedere il visualizzatore di Capture One.
private func flowSuits() -> Bool { wantPhotoOnly && chosenWindowID == nil && !cropBorderOn && !compareOn }

/// Avvia/ferma l'anteprima in base a quanti client la stanno guardando, scegliendo la sorgente. Un cambio alla volta.
func updatePreview() {
    netQ.async {
        let prev = previewTask
        previewPending += 1
        previewTask = Task { await prev?.value; await applyPreview(); netQ.async { previewPending -= 1 } }
    }
}
/// Strumento Ritaglio, Prima/Dopo, finestra intera: cambia sorgente solo se serve.
func previewModeChanged() {
    netQ.async { if !previewClients.isEmpty, flowSuits() != liveFlow.active { updatePreview() } }
}
private func applyPreview() async {
    let (want, win, suits, blocked) = netQ.sync { (!previewClients.isEmpty, chosenWindowID, flowSuits(), Date() < flowBlockedUntil) }
    guard want else {
        if liveFlow.active { liveFlow.stop(); log("anteprima fermata") }
        if livePreview.running { await livePreview.stop(); log("anteprima fermata") }
        return
    }
    if suits && !blocked {
        let doc = DispatchQueue.main.sync { isRunning() ? ((try? get(prop("pnam", of: prop("Cudo"))))?.stringValue ?? "") : "" }
        if liveFlow.active && doc == flowDoc {
            liveFlow.nudge(resend: true)
            broadcast(["t": "preview", "on": true, "title": doc]); return
        }
        if liveFlow.start(doc: doc) {
            flowDoc = doc
            if livePreview.running { zoomResetIfNeeded(); await livePreview.stop() }
            log("anteprima avviata: \(doc) (sorgente alternativa)")
            broadcast(["t": "preview", "on": true, "title": doc]); return
        }
        netQ.sync { flowBlockedUntil = Date().addingTimeInterval(4) }
    }
    if liveFlow.active { liveFlow.stop(); broadcast(zoomFit) }
    do {
        let title = try await livePreview.start(windowID: win)
        log("anteprima avviata: \(title) (registrazione della finestra)")
        broadcast(["t": "preview", "on": true, "title": title])
    } catch {
        broadcast(["t": "preview", "on": false, "msg": previewErrorMessage(error)])
    }
    if suits { retryFlow() }
}
/// Server spento o foto non ancora pronta: si riprova ogni 5 secondi, senza toccare l'anteprima finché non risponde.
private func retryFlow() {
    netQ.async {
        guard !flowRetry else { return }
        flowRetry = true
        netQ.asyncAfter(deadline: .now() + 5) {
            flowRetry = false
            guard !previewClients.isEmpty, flowSuits(), !liveFlow.active else { return }
            DispatchQueue.global(qos: .utility).async {
                let doc = DispatchQueue.main.sync { lastDocName }
                seenLock.lock(); let id = seenVariant; seenLock.unlock()
                if !livePreview.zoomLocked, !doc.isEmpty, LiveFlow.reachable(doc: doc, variant: id) { updatePreview() } else { retryFlow() }
            }
        }
    }
}

func listPreviewWindows() {
    Task {
        do {
            let wins = try await LivePreview.windows()
            broadcast(["t": "windows", "list": wins.map { ["id": Int($0.windowID), "title": $0.title ?? "Finestra",
                                                            "w": Int($0.frame.width), "h": Int($0.frame.height)] }])
        } catch { broadcast(["t": "error", "msg": previewErrorMessage(error)]) }
    }
}

/// Messaggi dell'anteprima (girano su netQ).
func handlePreviewMessage(_ msg: [String: Any], from id: ObjectIdentifier) -> Bool {
    switch msg["t"] as? String {
    case "preview":
        let on = msg["on"] as? Bool ?? false
        if let w = msg["win"] as? Int { chosenWindowID = w == 0 ? nil : CGWindowID(w) }
        if on { previewClients.insert(id) } else { previewClients.remove(id) }
        inFlight[id] = nil; lastSentSeq[id] = nil; sentAt[id] = nil; lastSentFor[id] = nil; updateRemoteWanted()
        updatePreview()
        return true
    case "frameAck":
        inFlight[id] = max(0, (inFlight[id] ?? 0) - 1); remoteFrameArrived(id); pumpFrames(); liveFlow.clientReady()
        return true
    case "windows":
        listPreviewWindows()
        return true
    case "photoOnly":
        wantPhotoOnly = msg["on"] as? Bool ?? true
        livePreview.setPhotoOnly(wantPhotoOnly); previewModeChanged()
        return true
    default:
        return false
    }
}

func clientGone(_ id: ObjectIdentifier) {
    if previewClients.remove(id) != nil { updatePreview(); if previewClients.isEmpty { zoomResetIfNeeded() } }   // nessuno guarda più: Capture One torna ad Adatta
    inFlight[id] = nil; lastSentSeq[id] = nil; sentAt[id] = nil; lastSentFor[id] = nil; frameMs[id] = nil; remoteClients.remove(id); updateRemoteWanted()
}

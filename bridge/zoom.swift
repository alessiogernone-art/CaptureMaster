import Cocoa
import ApplicationServices

// MARK: - Zoom vero nel visualizzatore di Capture One
// L'iPad chiede "ingrandisci di s volte rispetto ad Adatta, centrato su (fx, fy)" (coordinate 0…1 della foto).
// Il bridge imposta lo zoom del visualizzatore, sposta la vista col trascinamento della mano (spazio + trascina)
// e cattura sempre lo stesso riquadro che la foto occupava in Adatta: così l'anteprima resta della stessa forma
// ma mostra il dettaglio vero, a piena risoluzione.

let zoomQ = DispatchQueue(label: "zoom")
var zoomPaused = false                  // netQ: niente fotogrammi mentre Capture One cambia zoom
private let zoomN = NSLock()
private var zoomSeq = 0
private var fitGlobal: CGRect?          // riquadro della foto in Adatta, coordinate globali dello schermo (punti)

private func axAttr(_ e: AXUIElement, _ a: String) -> AnyObject? {
    var v: AnyObject?
    return AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success ? v : nil
}
private func axFind(_ e: AXUIElement, _ depth: Int) -> AXUIElement? {
    if (axAttr(e, kAXDescriptionAttribute) as? String) == "VariantCropLayerRect" { return e }
    if depth > 14 { return nil }
    for c in (axAttr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] { if let f = axFind(c, depth + 1) { return f } }
    return nil
}
/// Dove Capture One disegna la foto adesso (anche fuori dallo schermo quando è ingrandita).
/// `near`: la finestra che stiamo catturando, per scegliere la foto giusta se ci sono più finestre (es. Visualizzatore separato).
/// `visible`: solo la parte di foto che si vede, tagliata al riquadro del visualizzatore che la contiene
/// (a volte Capture One la disegna più grande dell'area visibile, e sotto c'è la barra delle Etichette con EXIF e nome).
func c1PhotoRectGlobal(near frame: CGRect? = nil, visible: Bool = false) -> CGRect? {
    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else { return nil }
    let ax = AXUIElementCreateApplication(app.processIdentifier)
    var found: [CGRect] = []
    for w in (axAttr(ax, kAXWindowsAttribute) as? [AXUIElement]) ?? [] {
        guard let e = axFind(w, 0), let pv = axAttr(e, kAXPositionAttribute), let sv = axAttr(e, kAXSizeAttribute) else { continue }
        var p = CGPoint.zero, s = CGSize.zero
        AXValueGetValue(pv as! AXValue, .cgPoint, &p); AXValueGetValue(sv as! AXValue, .cgSize, &s)
        var r = CGRect(origin: p, size: s)
        if visible, let par = axAttr(e, kAXParentAttribute), let pr = axRect(par as! AXUIElement), pr.width > 20, pr.height > 20 { r = r.intersection(pr) }
        if r.width > 20 && r.height > 20 { found.append(r) }
    }
    guard let frame else { return found.first }
    return found.max { $0.intersection(frame).width * $0.intersection(frame).height < $1.intersection(frame).width * $1.intersection(frame).height }
        .flatMap { $0.intersects(frame) ? $0 : nil }
}

private func axRect(_ e: AXUIElement) -> CGRect? {
    guard let pv = axAttr(e, kAXPositionAttribute), let sv = axAttr(e, kAXSizeAttribute) else { return nil }
    var p = CGPoint.zero, s = CGSize.zero
    AXValueGetValue(pv as! AXValue, .cgPoint, &p); AXValueGetValue(sv as! AXValue, .cgSize, &s)
    return CGRect(origin: p, size: s)
}

/// Area del visualizzatore (coordinate globali), come la vede Capture One quando la foto è ingrandita.
/// Capture One non la espone: si ricava dai pannelli attorno alla foto in Adatta (la foto vi sta al centro).
/// La foto in Adatta tocca i bordi del visualizzatore nel verso che la limita; nell'altro verso si allarga fino ai pannelli.
private func c1ViewerRect(around F: CGRect) -> CGRect {
    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else { return F }
    let ax = AXUIElementCreateApplication(app.processIdentifier)
    guard let win = ((axAttr(ax, kAXWindowsAttribute) as? [AXUIElement]) ?? []).first(where: { axRect($0)?.contains(CGPoint(x: F.midX, y: F.midY)) ?? false }),
          let W = axRect(win) else { return F }
    var rects: [CGRect] = []
    func walk(_ e: AXUIElement, _ d: Int) {
        for c in (axAttr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
            if (axAttr(c, kAXDescriptionAttribute) as? String) == "VariantCropLayerRect" { continue }
            if let r = axRect(c), r.width > 2, r.height > 2, r.intersects(W), !r.contains(F) { rects.append(r) }
            if d < 5 { walk(c, d + 1) }
        }
    }
    walk(win, 0)
    let vOverlap = { (r: CGRect) in r.maxY > F.minY + 4 && r.minY < F.maxY - 4 }
    let L = rects.filter { $0.maxX <= F.minX + 1 && vOverlap($0) }.map(\.maxX).max() ?? W.minX
    let R = rects.filter { $0.minX >= F.maxX - 1 && vOverlap($0) }.map(\.minX).min() ?? W.maxX
    let half = max(F.width / 2, min(F.midX - L, R - F.midX))
    let H = CGRect(x: F.midX - half, y: F.minY, width: half * 2, height: F.height)
    if H.width > F.width + 40 { return H.intersection(W) }       // foto limitata in altezza (il caso tipico)
    // foto limitata in larghezza: si allarga in verticale fino a barre e pannelli sopra e sotto
    let hOverlap = { (r: CGRect) in r.maxX > F.minX + 4 && r.minX < F.maxX - 4 }
    let T = rects.filter { $0.maxY <= F.minY + 1 && hOverlap($0) }.map(\.maxY).max() ?? W.minY
    let B = rects.filter { $0.minY >= F.maxY - 1 && hOverlap($0) }.map(\.minY).min() ?? W.maxY
    let hv = max(F.height / 2, min(F.midY - T, B - F.midY))
    return CGRect(x: F.minX, y: F.midY - hv, width: F.width, height: hv * 2).intersection(W)
}
private var viewerGlobal: CGRect?

private func zoomSpec() -> NSAppleEventDescriptor { prop("COzm", of: prop("COVw", of: prop("Cudo"))) }
private func setViewerZoom(_ z: Int) { DispatchQueue.main.sync { try? set(zoomSpec(), NSAppleEventDescriptor(int32: Int32(z))) } }
private func viewerZoom() -> Int { DispatchQueue.main.sync { Int((try? get(zoomSpec()))?.int32Value ?? 0) } }

/// Trascina la vista di Capture One con lo strumento mano (spazio tenuto premuto), in più passate se serve.
private func panViewer(from p: CGPoint, dx: CGFloat, dy: CGFloat, maxStep: CGSize) {
    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else { return }
    // un programma da terminale non può portare avanti un'app da sé: lo chiede via AppleScript, come per i menu
    let front = DispatchQueue.main.sync { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    if front != app.processIdentifier {
        DispatchQueue.main.sync { _ = NSAppleScript(source: "tell application id \"\(bundleID)\" to activate")?.executeAndReturnError(nil) }
        Thread.sleep(forTimeInterval: 0.35)
    }
    let src = CGEventSource(stateID: .hidSystemState)
    let old = CGEvent(source: nil)?.location
    func post(_ e: CGEvent?) { e?.post(tap: .cghidEventTap); usleep(8000) }
    let n = max(1, Int(ceil(max(abs(dx) / maxStep.width, abs(dy) / maxStep.height))))
    let sx = dx / CGFloat(n), sy = dy / CGFloat(n)
    post(CGEvent(keyboardEventSource: src, virtualKey: 49, keyDown: true))
    for _ in 0..<n {
        post(CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left))
        post(CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: p, mouseButton: .left))
        for i in 1...8 {
            let q = CGPoint(x: p.x + sx * CGFloat(i) / 8, y: p.y + sy * CGFloat(i) / 8)
            post(CGEvent(mouseEventSource: src, mouseType: .leftMouseDragged, mouseCursorPosition: q, mouseButton: .left))
        }
        post(CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: CGPoint(x: p.x + sx, y: p.y + sy), mouseButton: .left))
    }
    post(CGEvent(keyboardEventSource: src, virtualKey: 49, keyDown: false))
    if let old { CGWarpMouseCursorPosition(old) }
}

let zoomFit: [String: Any] = ["t": "zoom", "s": 1, "x": 0, "y": 0, "w": 1, "h": 1]

private func doZoom(_ s: Double, _ fx: Double, _ fy: Double, pct: Int? = nil) -> [String: Any] {
    if s <= 1.03 && pct == nil {
        if viewerZoom() != 0 { setViewerZoom(0) }
        livePreview.setZoomLock(nil)
        return zoomFit
    }
    if viewerZoom() == 0 || fitGlobal == nil {
        if viewerZoom() != 0 { setViewerZoom(0); Thread.sleep(forTimeInterval: 0.25) }
        fitGlobal = c1PhotoRectGlobal()
        viewerGlobal = fitGlobal.map { c1ViewerRect(around: $0) }
    }
    guard let F = fitGlobal, F.width > 50, F.height > 50 else { return zoomFit.merging(["err": "foto non trovata nel visualizzatore"]) { $1 } }
    // ingrandita, la foto riempie tutto il visualizzatore (come in Capture One): si cattura quell'area
    let V = viewerGlobal ?? F
    // dimensioni della foto mostrata (ritagliata), nello stesso verso del riquadro
    let d = DispatchQueue.main.sync { () -> (Double, Double) in
        lastCrop.count == 4 && lastCrop[2] > 0 ? (lastCrop[2], lastCrop[3]) : cachedDims.count == 2 ? (cachedDims[0], cachedDims[1]) : (Double(F.width), Double(F.height))
    }
    var cw = d.0
    if (F.width > F.height) != (d.0 > d.1) { cw = d.1 }
    // pct: zoom esatto di Capture One (es. 100% per vedere grana e nitidezza pixel per pixel)
    let z = pct.map { max(1, min(1600, $0)) } ?? max(1, min(1600, Int((s * 100 * Double(F.width) / cw).rounded())))
    if let o = livePreview.windowOrigin { livePreview.setZoomLock(V.offsetBy(dx: -o.x, dy: -o.y)) }
    setViewerZoom(z)
    Thread.sleep(forTimeInterval: 0.2)
    guard var R = c1PhotoRectGlobal() else { return zoomFit }
    for _ in 0..<3 {
        // posizione voluta: il punto (fx, fy) al centro del visualizzatore, senza scoprire bordi vuoti
        var tx = V.midX - CGFloat(fx) * R.width, ty = V.midY - CGFloat(fy) * R.height
        tx = R.width >= V.width ? min(V.minX, max(V.maxX - R.width, tx)) : V.midX - R.width / 2
        ty = R.height >= V.height ? min(V.minY, max(V.maxY - R.height, ty)) : V.midY - R.height / 2
        let dx = tx - R.minX, dy = ty - R.minY
        if abs(dx) < 3 && abs(dy) < 3 { break }
        panViewer(from: CGPoint(x: V.midX, y: V.midY), dx: dx, dy: dy, maxStep: CGSize(width: V.width * 0.45, height: V.height * 0.45))
        Thread.sleep(forTimeInterval: 0.12)
        guard let R2 = c1PhotoRectGlobal() else { break }
        let stuck = abs(R2.minX - R.minX) + abs(R2.minY - R.minY) < 1
        R = R2
        if stuck { break }      // Capture One non va oltre il bordo
    }
    // parte di foto inquadrata (coordinate 0…1 della foto): è quella che l'iPad riceve nei fotogrammi
    return ["t": "zoom", "s": Double(R.width / F.width),
            "x": Double((V.minX - R.minX) / R.width), "y": Double((V.minY - R.minY) / R.height),
            "w": Double(V.width / R.width), "h": Double(V.height / R.height)]
}

/// Solo l'ultima richiesta conta: se ne arrivano altre mentre Capture One lavora, le intermedie si saltano.
/// `view`: misure dell'area della pagina che mostra la foto (solo per la sorgente alternativa).
func requestZoom(_ s: Double, _ fx: Double, _ fy: Double, pct: Int? = nil, view: CGSize? = nil) {
    zoomN.lock(); zoomSeq += 1; let my = zoomSeq; zoomN.unlock()
    zoomQ.async {
        zoomN.lock(); let latest = my == zoomSeq; zoomN.unlock()
        guard latest else { return }
        // anteprima appena accesa: prima si aspetta di sapere da dove arriva
        for _ in 0..<40 { if netQ.sync(execute: { previewPending == 0 }) { break }; Thread.sleep(forTimeInterval: 0.05) }
        // sorgente alternativa: ingrandisce da sé, il visualizzatore sul Mac resta fermo
        if liveFlow.active { liveFlow.setZoom(s, fx, fy, pct: pct, view: view); return }
        netQ.sync { zoomPaused = true; latestFrame = nil; latestFrameLite = nil }
        let r = doZoom(s, min(1, max(0, fx)), min(1, max(0, fy)), pct: pct)
        Thread.sleep(forTimeInterval: 0.25)
        netQ.async { zoomPaused = false; broadcast(r); pumpFrames() }
    }
}

/// Foto cambiata o strumento Ritaglio: torna ad Adatta senza far aspettare nessuno.
func zoomResetIfNeeded() { zoomQ.async { if livePreview.zoomLocked { _ = doZoom(1, 0.5, 0.5); netQ.async { broadcast(zoomFit) } } } }

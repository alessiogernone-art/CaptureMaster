import Cocoa
import CoreImage

// MARK: - Anteprima immediata anche sul Mac
// L'iPad manda il JPEG incorporato nel NEF (≈2 MB) appena la camera ha scattato. Il bridge lo mostra in una
// finestra senza bordi appoggiata sopra la foto di Capture One; quando il RAW è arrivato ed è stato selezionato,
// la finestra si dissolve e sotto resta la foto vera. Solo con la foto vista intera (niente zoom, prima/dopo, ritaglio).

private var overlay: NSWindow?
private var overlayFor = ""          // nome originale dello scatto (es. _NZ84530.NEF) mostrato adesso
private var overlayToken = 0

/// Chiamata quando arriva l'anteprima dall'iPad (fuori dal thread principale).
func showInstantOnMac(jpeg: Data, rawName: String, orientation: Int) {
    // prima le verifiche su Capture One (Apple Events: sul thread principale)
    let why: String? = DispatchQueue.main.sync {
        guard c1IsFrontmost() else { return "Capture One non è in primo piano" }   // non copriamo altre app
        if compareEnabled() { return "prima/dopo attivo" }
        if cropBorderOn { return "ritaglio attivo" }
        let zoom = (try? get(prop("COzm", of: prop("COVw", of: prop("Cudo")))))?.int32Value ?? 0
        return zoom == 0 ? nil : "foto ingrandita"
    }
    if let why { log("anteprima sul Mac saltata per \(rawName): \(why)"); return }
    guard let (prev, avail) = viewerGeometry(), prev.width > 100 else { log("anteprima sul Mac saltata per \(rawName): non trovo la foto nel visore"); return }
    guard let ci = CIImage(data: jpeg)?.oriented(forExifOrientation: Int32(max(1, min(8, orientation)))) else { return }
    // Dove la disegnerà Capture One: la foto precedente tocca il riquadro "Adatta" su un lato (quello che la limita);
    // la nuova occupa lo stesso riquadro, che sull'altro lato arriva fin dove c'è spazio nel visore.
    let iw = ci.extent.width, ih = ci.extent.height, ia = iw / ih
    let widthLimited = prev.width >= avail.width - 6
    let boxW = widthLimited ? prev.width : avail.width
    let boxH = widthLimited ? min(avail.height, max(prev.height, avail.height)) : prev.height
    let k = min(boxW / iw, boxH / ih)
    _ = ia
    let rect = CGRect(x: prev.midX - iw * k / 2, y: prev.midY - ih * k / 2, width: iw * k, height: ih * k)
    // la finestra copre tutto il riquadro "Adatta" (dove sta anche la foto precedente) col nero del visore:
    // così passando da orizzontale a verticale la foto vecchia non si vede ai lati
    let box = CGRect(x: prev.midX - boxW / 2, y: prev.midY - boxH / 2, width: boxW, height: boxH).union(prev).union(rect)
    let rep = NSCIImageRep(ciImage: ci)
    let img = NSImage(size: rep.size); img.addRepresentation(rep)

    DispatchQueue.main.async {
        // coordinate di Accessibilità (origine in alto a sinistra) → AppKit (origine in basso a sinistra)
        let mainH = NSScreen.screens.first?.frame.height ?? 0
        let frame = NSRect(x: box.minX, y: mainH - box.maxY, width: box.width, height: box.height)
        let inner = NSRect(x: rect.minX - box.minX, y: box.maxY - rect.maxY, width: rect.width, height: rect.height)
        let w = overlay ?? {
            let w = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.isOpaque = true; w.backgroundColor = .black; w.hasShadow = false     // sfondo del visore di Capture One
            w.ignoresMouseEvents = true                     // i clic passano a Capture One
            w.level = .floating
            w.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
            w.isReleasedWhenClosed = false
            let root = NSView(); root.wantsLayer = true; root.layer?.backgroundColor = NSColor.black.cgColor
            let v = NSImageView(); v.imageScaling = .scaleProportionallyUpOrDown
            root.addSubview(v)
            w.contentView = root
            overlay = w
            return w
        }()
        w.setFrame(frame, display: false)
        if let v = w.contentView?.subviews.first as? NSImageView { v.frame = inner; v.image = img }
        w.display()
        w.alphaValue = 1
        w.orderFrontRegardless()
        overlayFor = rawName; overlayToken += 1
        let t = overlayToken
        // per sicurezza non resta mai più di 10 s
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { if overlayToken == t { hideInstantOnMac() } }
        log("anteprima sul Mac: \(rawName)")
    }
}

/// Il RAW `rawName` è in Capture One ed è selezionato: lasciamo il tempo di disegnarlo, poi dissolviamo.
func instantRawSelected(_ rawName: String) {
    DispatchQueue.main.async {
        guard overlayFor == rawName else { return }
        let t = overlayToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { if overlayToken == t { hideInstantOnMac() } }
    }
}

func hideInstantOnMac() {
    guard let w = overlay, w.isVisible else { return }
    overlayFor = ""; overlayToken += 1
    NSAnimationContext.runAnimationGroup({ ctx in ctx.duration = 0.25; w.animator().alphaValue = 0 },
                                         completionHandler: { w.orderOut(nil) })
}

/// L'app in primo piano secondo il window server (NSWorkspace può restare indietro in un programma da terminale):
/// il proprietario della prima finestra normale sullo schermo.
func c1IsFrontmost() -> Bool {
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
          let pid = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.processIdentifier else { return false }
    let me = ProcessInfo.processInfo.processIdentifier
    for w in list where (w[kCGWindowLayer as String] as? Int) == 0 {
        guard let owner = w[kCGWindowOwnerPID as String] as? Int32, owner != me else { continue }
        return owner == pid
    }
    return false
}

// Geometria del visore di Capture One, dall'Accessibilità: la foto mostrata adesso e lo spazio che la foto
// può occupare (tra il pannello degli strumenti, le miniature, la barra in alto e le informazioni in basso).
private func ax(_ e: AXUIElement, _ a: String) -> AnyObject? { var v: AnyObject?; return AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success ? v : nil }
private func axFrame(_ e: AXUIElement) -> CGRect? {
    guard let pv = ax(e, kAXPositionAttribute), let sv = ax(e, kAXSizeAttribute) else { return nil }
    var p = CGPoint.zero, sz = CGSize.zero
    AXValueGetValue(pv as! AXValue, .cgPoint, &p); AXValueGetValue(sv as! AXValue, .cgSize, &sz)
    return CGRect(origin: p, size: sz)
}
func viewerGeometry() -> (photo: CGRect, avail: CGRect)? {
    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else { return nil }
    let root = AXUIElementCreateApplication(app.processIdentifier)
    for w in (ax(root, kAXWindowsAttribute) as? [AXUIElement]) ?? [] {
        let kids = (ax(w, kAXChildrenAttribute) as? [AXUIElement]) ?? []
        guard let photoEl = kids.first(where: { (ax($0, kAXDescriptionAttribute) as? String) == "VariantCropLayerRect" }),
              let photo = axFrame(photoEl), let win = axFrame(w) else { continue }
        var left = win.minX, right = win.maxX, top = win.minY, bottom = win.maxY
        for k in kids {
            guard let f = axFrame(k), f != photo else { continue }
            if f.height > win.height * 0.5 {                       // pannelli laterali (strumenti, miniature)
                if f.maxX <= photo.minX + 1 { left = max(left, f.maxX) }
                if f.minX >= photo.maxX - 1 { right = min(right, f.minX) }
            } else if f.width < win.width * 0.9, f.height < 60 {   // barre sopra e sotto la foto
                if f.maxY <= photo.minY + 1, f.minX < photo.maxX, f.maxX > photo.minX { top = max(top, f.maxY) }
                if f.minY >= photo.maxY - 1, f.minX < photo.maxX, f.maxX > photo.minX { bottom = min(bottom, f.minY) }
            }
        }
        // margine che Capture One lascia attorno alla foto: lo stesso che vediamo sul lato in cui la foto è più vicina al bordo
        let mx = min(photo.minX - left, right - photo.maxX), my = min(photo.minY - top, bottom - photo.maxY)
        let m = max(0, min(mx, my))
        return (photo, CGRect(x: left + m, y: top + m, width: right - left - 2 * m, height: bottom - top - 2 * m))
    }
    return nil
}

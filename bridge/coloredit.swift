// C1 Console — Color Editor (base), dati di scatto della foto e copia/applica di regolazioni scelte.
import Foundation

// MARK: - Dati di scatto e formato del file (letti una volta per foto)

func readPhotoInfo() -> [String: Any] {
    let img = prop("vpar", of: pv)
    func s(_ code: String) -> String { (try? get(prop(code, of: img)))?.stringValue ?? "" }
    let path = s("ipth")
    return ["ext": (path as NSString).pathExtension.uppercased(),
            "iso": s("vxei"), "shutter": s("vxes"), "aperture": s("vxea"), "focal": s("vxel")]
}

// MARK: - Color Editor base: 9 canali (rosso … rosa, tutti) × tonalità / saturazione / luminosità
// Chiavi per le pagine: ce<n><h|s|l>, n = 1…9 nell'ordine di Capture One.
// Verificato su Capture One 18: tonalità accetta ±30, saturazione circa ±80;
// la luminosità via AppleScript viene rifiutata (accetta solo 0), quindi le pagine non la offrono.
// Lo Skin Tone non è esposto ad AppleScript (lo dice il dizionario di Capture One).

let ceFieldCode = ["h": "Chuc", "s": "Csac", "l": "Clic"]
func ceSettings(_ target: NSAppleEventDescriptor) -> NSAppleEventDescriptor { prop("CCEs", of: target) }

/// "ce3h" → (3, "Chuc")
func ceKey(_ k: String) -> (Int, String)? {
    guard k.hasPrefix("ce"), k.count >= 4, let f = ceFieldCode[String(k.suffix(1))],
          let n = Int(k.dropFirst(2).dropLast()), (1...9).contains(n) else { return nil }
    return (n, f)
}

func readColorEditor() -> [String: Any] {
    let every = element("CCba", index: nil, of: ceSettings(adjTarget(global: false)))
    func nums(_ code: String) -> [Double] { listItems((try? get(prop(code, of: every))) ?? .list()).map { $0.doubleValue } }
    let names = listItems((try? get(prop("pnam", of: every))) ?? .list()).map { $0.stringValue ?? "" }
    let h = nums("Chuc"), s = nums("Csac"), l = nums("Clic")
    var adj: [String: Double] = [:]
    for i in 0..<names.count {
        if i < h.count { adj["ce\(i + 1)h"] = h[i] }
        if i < s.count { adj["ce\(i + 1)s"] = s[i] }
        if i < l.count { adj["ce\(i + 1)l"] = l[i] }
    }
    let adv = listItems((try? get(prop("pnam", of: element("CCad", index: nil, of: ceSettings(adjTarget(global: false)))))) ?? .list()).count
    return ["t": "colorEditor", "names": names, "adj": adj, "advanced": adv]
}

/// Scrive i valori del Color Editor arrivati dalle pagine; restituisce gli errori.
func flushColorEditor(_ batch: [String: Any]) -> [String] {
    var errs: [String] = []
    let ce = ceSettings(adjTarget(global: false))
    for (k, v) in batch {
        guard let (n, code) = ceKey(k), let x = (v as? NSNumber)?.doubleValue else { continue }
        do { try set(prop(code, of: element("CCba", index: n, of: ce)), .init(double: x)) }
        catch { errs.append("Color Editor: \(error.localizedDescription)") }
    }
    return errs
}

// MARK: - Copia e applica solo le regolazioni scelte
// Il comando "copy adjustments" di Capture One copia sempre tutto: per scegliere si leggono dal livello
// immagine della foto corrente solo le proprietà scelte, e si scrivono sulle foto selezionate.

var selClip: (rec: NSAppleEventDescriptor, ce: [(Int, Double, Double)]?, crop: NSAppleEventDescriptor?, ratio: String?,
              rating: Int?, tag: Int?, count: Int)? = nil

func copySelected(_ msg: [String: Any]) throws {
    let keys = Set(msg["keys"] as? [String] ?? [])
    let all = recordDict(try get(prop("pALL", of: prop("vset", of: pv))))
    let rec = NSAppleEventDescriptor.record()
    var n = 0
    for a in adjTable where keys.contains(a.key) {
        if let d = all[a.code] { rec.setDescriptor(d, forKeyword: fcc(a.code)); n += 1 }
    }
    var ce: [(Int, Double, Double)]? = nil
    if msg["ce"] as? Bool == true {
        let every = element("CCba", index: nil, of: ceSettings(prop("vset", of: pv)))
        let h = listItems((try? get(prop("Chuc", of: every))) ?? .list()).map { $0.doubleValue }
        let s = listItems((try? get(prop("Csac", of: every))) ?? .list()).map { $0.doubleValue }
        ce = (0..<min(h.count, s.count)).map { ($0 + 1, h[$0], s[$0]) }; n += 1
    }
    var crop: NSAppleEventDescriptor? = nil, ratio: String? = nil
    if msg["crop"] as? Bool == true {
        crop = try? get(prop("vcrp", of: pv)); ratio = (try? get(prop("vcar", of: pv)))?.stringValue; n += 1
    }
    let rating = msg["rating"] as? Bool == true ? Int((try? get(prop("vcrt", of: pv)))?.int32Value ?? 0) : nil
    let tag = msg["tag"] as? Bool == true ? Int((try? get(prop("vctg", of: pv)))?.int32Value ?? 0) : nil
    if rating != nil { n += 1 }; if tag != nil { n += 1 }
    selClip = (rec, ce, crop, ratio, rating, tag, n)
    broadcast(["t": "copySel", "count": n])
}

func applySelected() throws {
    guard let clip = selClip else { broadcast(["t": "error", "msg": "Prima copia delle regolazioni"]); return }
    let targets = listItems(try get(prop("csev")))
    var errs = 0
    for v in targets {
        let vs = prop("vset", of: v)
        if clip.rec.numberOfItems > 0, (try? set(prop("pALL", of: vs), clip.rec)) == nil {
            // un valore rifiutato fa fallire tutto il blocco: uno per uno
            for i in stride(from: 1, through: clip.rec.numberOfItems, by: 1) {
                if let d = clip.rec.atIndex(i), (try? set(prop(fccString(clip.rec.keywordForDescriptor(at: i)), of: vs), d)) == nil { errs += 1 }
            }
        }
        if let ce = clip.ce {
            for (i, h, s) in ce {
                let c = element("CCba", index: i, of: ceSettings(vs))
                if (try? set(prop("Chuc", of: c), .init(double: h))) == nil { errs += 1 }
                if (try? set(prop("Csac", of: c), .init(double: s))) == nil { errs += 1 }
            }
        }
        if let r = clip.ratio { try? set(prop("vcar", of: v), .init(string: r)) }
        if let c = clip.crop, (try? set(prop("vcrp", of: v), c)) == nil { errs += 1 }
        if let r = clip.rating { try? set(prop("vcrt", of: v), .init(int32: Int32(r))) }
        if let t = clip.tag { try? set(prop("vctg", of: v), .init(int32: Int32(t))) }
    }
    log("Applica regolazioni scelte: \(targets.count) foto, \(clip.count) voci, \(errs) valori rifiutati")
    broadcast(["t": "applySel", "photos": targets.count, "errors": errs])
}

// C1 Console — maschere: AI soggetto/sfondo/persone, piena/vuota, inverti, sfuma, rifinisci, intervallo luminosità.
import Foundation

let peopleAreas = ["skin": "PMbs", "face": "PMfs", "brows": "PMeb", "lips": "PMlp", "hair": "PMhr", "iris": "PMip", "sclera": "PMsc", "clothes": "PMcl"]
let lumaCodes = ["low": "LRrl", "high": "LRrh", "fLow": "LRfl", "fHigh": "LRfh", "invert": "LRnv", "radius": "LRra", "sens": "LRsn"]

func readLuma() -> [String: Any] {
    var out: [String: Any] = ["t": "luma"]
    let lr = prop("LuRa", of: curLayer)
    for (k, c) in lumaCodes {
        if let d = try? get(prop(c, of: lr)) { out[k] = k == "invert" ? d.booleanValue : d.doubleValue }
    }
    return out
}

func newMaskLayer(kind: String, name: String) throws -> NSAppleEventDescriptor {
    let props = NSAppleEventDescriptor.record()
    props.setDescriptor(.init(string: name), forKeyword: fcc("pnam"))
    props.setDescriptor(.init(enumCode: fcc(kind)), forKeyword: fcc("COdk"))
    return try send("core", "crel", nil, ["kocl": .init(typeCode: fcc("clyr")), "insh": pv, "prdt": props], timeout: 60)
}

func masksCommand(_ c: String, _ msg: [String: Any]) throws -> Bool {
    let v = msg["v"] as? Double ?? 0
    switch c {
    case "maskNew":
        let layer: NSAppleEventDescriptor
        switch msg["s"] as? String ?? "" {
        case "subject": layer = try newMaskLayer(kind: "CLsm", name: "Soggetto")
        case "background": layer = try newMaskLayer(kind: "CLbm", name: "Sfondo")
        case "full": layer = try newMaskLayer(kind: "CLnm", name: "Maschera piena"); try send("Cap1", "Lfil", layer)
        case "people":
            let areas = NSAppleEventDescriptor.list()
            for (i, a) in ((msg["areas"] as? [String]) ?? ["skin", "face"]).compactMap({ peopleAreas[$0] }).enumerated() {
                areas.insert(.init(enumCode: fcc(a)), at: i + 1)
            }
            let res = try send("Cap1", "Cpmk", pv, ["PMap": areas, "PMsl": .init(boolean: msg["b"] as? Bool ?? false)], timeout: 90)
            guard let first = listItems(res).first ?? (res.descriptorType == typeObjectSpecifier ? res : nil) else {
                throw AEError(code: 0, msg: "Nessuna persona trovata nella foto")
            }
            layer = first
        default: layer = try newMaskLayer(kind: "CLnm", name: "Livello")
        }
        try? set(curLayer, layer)
        broadcast(readLuma())
    case "maskOp":
        switch msg["s"] as? String ?? "" {
        case "invert": try send("Cap1", "Linv", curLayer)
        case "clear": try send("Cap1", "Lclr", curLayer)
        case "fill": try send("Cap1", "Lfil", curLayer)
        case "rasterize": try send("Cap1", "Lmra", curLayer)
        case "feather": try send("Cap1", "Lfth", curLayer, ["COfa": .init(double: min(100, max(0, v)))], timeout: 30)
        case "refine": try send("Cap1", "Lmrf", curLayer, ["COfa": .init(double: min(300, max(0, v)))], timeout: 60)
        default: break
        }
    case "luma": broadcast(readLuma())
    case "lumaSet":
        guard let k = msg["k"] as? String, let code = lumaCodes[k] else { break }
        let val: NSAppleEventDescriptor = k == "invert" ? .init(boolean: msg["b"] as? Bool ?? false) : .init(double: v)
        try set(prop(code, of: prop("LuRa", of: curLayer)), val)
    default: return false
    }
    return true
}

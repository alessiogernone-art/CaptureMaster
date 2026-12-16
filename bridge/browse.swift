// C1 Console — navigazione tra le collezioni (catalogo o sessione).
import Foundation

func elementByID(_ cls: String, _ id: String, of container: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
    let r = NSAppleEventDescriptor.record()
    r.setDescriptor(NSAppleEventDescriptor(typeCode: fcc(cls)), forKeyword: AEKeyword(keyAEDesiredClass))
    r.setDescriptor(NSAppleEventDescriptor(enumCode: OSType(formUniqueID)), forKeyword: AEKeyword(keyAEKeyForm))
    r.setDescriptor(NSAppleEventDescriptor(string: id), forKeyword: AEKeyword(keyAEKeyData))
    r.setDescriptor(container, forKeyword: AEKeyword(keyAEContainer))
    return r.coerce(toDescriptorType: DescType(typeObjectSpecifier))!
}

/// Collezione annidata: path = id dalla radice del documento.
func collectionSpec(_ path: [String]) -> NSAppleEventDescriptor {
    path.reduce(prop("Cudo")) { elementByID("COcl", $1, of: $0) }
}

let collKind = ["CCfv": "favorite", "CCff": "folder", "CCal": "album", "CCgp": "group", "CCpj": "project", "CCsm": "smart"]

func listCollections(_ path: [String]) -> [String: Any] {
    let every = element("COcl", index: nil, of: path.isEmpty ? prop("Cudo") : collectionSpec(path))
    func l(_ c: String) -> [NSAppleEventDescriptor] { listItems((try? get(prop(c, of: every))) ?? .list()) }
    let ids = l("ID  ").map { $0.stringValue ?? "" }
    let names = l("pnam").map { $0.stringValue ?? "" }
    let kinds = l("COdk").map { collKind[fccString($0.enumCodeValue)] ?? "album" }
    var items: [[String: Any]] = []
    for (i, id) in ids.enumerated() {
        items.append(["id": id, "name": i < names.count ? names[i] : "", "kind": i < kinds.count ? kinds[i] : "album"])
    }
    // nomi del percorso, per le "briciole"
    var crumbs: [String] = []
    for i in path.indices { crumbs.append((try? get(prop("pnam", of: collectionSpec(Array(path[...i])))).stringValue) ?? nil ?? "?") }
    let doc = prop("Cudo")
    return ["t": "collections", "path": path, "crumbs": crumbs, "list": items,
            "doc": (try? get(prop("pnam", of: doc)).stringValue) ?? nil ?? "",
            "docKind": (try? get(prop("COdk", of: doc))).map { fccString($0.enumCodeValue) } ?? "",
            "current": (try? get(prop("ID  ", of: prop("Cuco", of: doc))).stringValue) ?? nil ?? "",
            "currentName": (try? get(prop("pnam", of: prop("Cuco", of: doc))).stringValue) ?? nil ?? ""]
}

func browseCommand(_ c: String, _ msg: [String: Any]) throws -> Bool {
    let path = (msg["path"] as? [String]) ?? []
    switch c {
    case "collections": broadcast(listCollections(path))
    case "openCollection":
        guard !path.isEmpty else { break }
        try set(prop("Cuco", of: prop("Cudo")), collectionSpec(path))
        // Capture One cambia collezione con un po' di ritardo: rileggi le foto finché non è arrivata
        let target = path.last!, parent = Array(path.dropLast())
        for d in [0.6, 1.4, 2.5, 4.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + d) {
                pollFilm(force: true)
                let r = listCollections(parent)
                if r["current"] as? String == target || d == 4.0 { var x = r; if d == 4.0 || r["current"] as? String == target { x["opened"] = target }; broadcast(x) }
            }
        }
    default: return false
    }
    return true
}

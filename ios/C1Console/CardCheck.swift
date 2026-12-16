import Foundation

// MARK: - Controllo della scheda: quali scatti mancano alla sessione
// Solo logica, senza camera né interfaccia, così si può provare anche sul Mac.

/// Un file sulla scheda, letto con GetObjectInfo (0x1008).
struct CardItem: Identifiable, Hashable {
    let handle: UInt32
    let name: String
    let size: UInt32
    let format: UInt16
    let stamp: String            // data di scatto come la scrive la camera: "20261216T101530"

    var id: UInt32 { handle }
    /// Riconosce la foto anche se la camera rinumera gli oggetti o la numerazione dei file riparte da capo
    var ident: String { "\(name)|\(size)|\(stamp)" }
    /// Per i file già scaricati, di cui conosciamo solo nome e dimensione
    var short: String { "\(name)|\(size)" }
    var isFolder: Bool { format == 0x3001 || name.isEmpty }
    /// Data di scatto sull'orologio della camera, letta come se fosse UTC
    var cameraTime: Date? { CardCheck.parse(stamp) }

    init(handle: UInt32, name: String, size: UInt32, format: UInt16 = 0x3000, stamp: String) {
        self.handle = handle; self.name = name; self.size = size; self.format = format; self.stamp = stamp
    }

    init?(handle: UInt32, info: Data) {
        let b = [UInt8](info)
        guard b.count > 52 else { return nil }
        func u32(_ o: Int) -> UInt32 { (0..<4).reduce(UInt32(0)) { $0 | UInt32(b[o + $1]) << (8 * UInt32($1)) } }
        guard let (name, next) = CardCheck.string(b, 52) else { return nil }
        self.handle = handle; self.name = name
        size = u32(8); format = UInt16(b[4]) | UInt16(b[5]) << 8
        stamp = String((CardCheck.string(b, next)?.0 ?? "").prefix(15))
    }
}

/// Cosa è successo, per una sessione, agli scatti della camera. Salvato su disco a ogni scatto arrivato.
struct ShotLedger: Codable {
    /// Gli scatti fatti da qui in poi (ora dell'iPad) appartengono alla sessione
    var since: Date
    var lastUsed: Date
    var done = Set<String>()         // arrivati a destinazione
    var skipped = Set<String>()      // l'utente ha detto di non volerli
    var wanted = Set<String>()       // scelti a mano e non ancora arrivati

    init(since: Date) { self.since = since; lastUsed = since }
    func has(_ i: CardItem) -> Bool { done.contains(i.ident) || done.contains(i.short) }
}

enum CardCheck {
    struct Result { var missing: [CardItem] = []; var others: [CardItem] = [] }

    /// missing: fatti durante la sessione e mai arrivati (più quelli chiesti a mano). others: tutto il resto che la sessione non ha.
    /// clockOffset = ora della camera − ora dell'iPad: così non importa se la camera ha l'ora o il fuso sbagliati.
    /// present: file già sull'iPad (nome|dimensione). inHand: in lettura o in coda adesso. elsewhere: arrivati in altre sessioni.
    static func compare(_ items: [CardItem], ledger: ShotLedger, clockOffset: TimeInterval,
                        present: Set<String>, inHand: Set<String>, elsewhere: Set<String>) -> Result {
        var r = Result(), seen = Set<String>()
        // un secondo di margine: l'orologio della camera si legge al secondo
        let start = ledger.since.addingTimeInterval(clockOffset - 1)
        for i in items where !i.isFolder && !inHand.contains(i.ident) && !present.contains(i.short) {
            guard seen.insert(i.ident).inserted else { continue }          // la stessa foto sulle due schede
            if ledger.wanted.contains(i.ident) { r.missing.append(i); continue }
            let inSession = i.cameraTime.map { $0 >= start } ?? false
            if inSession && !ledger.has(i) && !ledger.skipped.contains(i.ident)
                && !elsewhere.contains(i.ident) && !elsewhere.contains(i.short) { r.missing.append(i) }
            else { r.others.append(i) }
        }
        r.missing.sort(by: inOrder); r.others.sort(by: inOrder)
        return r
    }

    /// Ordine di scatto; a parità di secondo (raffica) vale il nome
    static func inOrder(_ a: CardItem, _ b: CardItem) -> Bool { a.stamp != b.stamp ? a.stamp < b.stamp : a.name < b.name }

    /// Dopo una lunga pausa la scheda può contenere un altro lavoro: prima di scaricare si chiede
    static func mustAsk(_ l: ShotLedger, now: Date = Date()) -> Bool { now.timeIntervalSince(l.lastUsed) > 12 * 3600 }

    /// Stringa PTP: un byte con la lunghezza (zero finale compreso), poi UTF‑16. Restituisce anche dove finisce.
    static func string(_ b: [UInt8], _ o: Int) -> (String, Int)? {
        guard o < b.count else { return nil }
        let n = Int(b[o]), end = o + 1 + 2 * n
        guard end <= b.count else { return nil }
        let u = (0..<max(0, n - 1)).map { UInt16(b[o + 1 + 2 * $0]) | UInt16(b[o + 2 + 2 * $0]) << 8 }
        return (String(decoding: u, as: UTF16.self), end)
    }

    static func parse(_ s: String) -> Date? {
        guard s.count >= 15 else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "yyyyMMdd'T'HHmmss"
        return f.date(from: String(s.prefix(15)))
    }
}

/// I registri su disco, uno per sessione (Application Support: iOS non la svuota).
enum LedgerStore {
    static var dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("tether-ledger", isDirectory: true)

    static func file(_ key: String) -> URL {
        // le barre e i due punti non possono stare in un nome di file
        let safe = key.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? key
        return dir.appendingPathComponent(String(safe.prefix(200)) + ".json")
    }
    static func load(_ key: String) -> ShotLedger? {
        (try? Data(contentsOf: file(key))).flatMap { try? JSONDecoder().decode(ShotLedger.self, from: $0) }
    }
    @discardableResult
    static func save(_ l: ShotLedger, _ key: String) -> Bool {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let d = try? JSONEncoder().encode(l) else { return false }
        return (try? d.write(to: file(key), options: .atomic)) != nil
    }
    /// Scatti già arrivati in altre sessioni. Butta i registri fermi da due mesi.
    static func elsewhere(except key: String) -> Set<String> {
        var out = Set<String>()
        let mine = file(key).lastPathComponent
        for u in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] where u.lastPathComponent != mine {
            guard let l = (try? Data(contentsOf: u)).flatMap({ try? JSONDecoder().decode(ShotLedger.self, from: $0) }) else { continue }
            if Date().timeIntervalSince(l.lastUsed) > 60 * 86400 { try? FileManager.default.removeItem(at: u); continue }
            out.formUnion(l.done)
        }
        return out
    }
}

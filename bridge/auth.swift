// C1 Console — accesso: di serie il PIN serve sempre, anche in rete locale e via cavo.
import Foundation
import Network

let supportDir: URL = {
    let u = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/C1Console")
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}()

/// PIN a 6 cifre, creato al primo avvio e conservato sul Mac.
let accessPIN: String = {
    let f = supportDir.appendingPathComponent("pin.txt")
    if let s = try? String(contentsOf: f, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), s.count >= 4 { return s }
    let p = String(format: "%06d", Int.random(in: 0...999_999))
    try? p.write(to: f, atomically: true, encoding: .utf8)
    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: f.path)
    return p
}()

/// Il PIN viene chiesto sempre. Solo se esiste il file "lan-senza-pin" la rete locale entra senza (sconsigliato).
var pinAlways: Bool { !FileManager.default.fileExists(atPath: supportDir.appendingPathComponent("lan-senza-pin").path) }

/// Il PIN è attivo di serie. Si spegne dal menu del bridge («Chiedi il PIN»): la scelta è il file "senza-pin".
private let noPinFile = supportDir.appendingPathComponent("senza-pin")
var pinDisabled: Bool { FileManager.default.fileExists(atPath: noPinFile.path) }
func setPinRequired(_ on: Bool) {
    if on { try? FileManager.default.removeItem(at: noPinFile) } else { try? Data().write(to: noPinFile) }
    guard pinDisabled != on else { log("impossibile cambiare l'impostazione del PIN"); return }
    log(on ? "PIN richiesto a tutti i dispositivi" : "PIN disattivato: entra chiunque raggiunga il Mac in rete")
    // chi era entrato senza PIN deve ripresentarsi: la pagina si ricarica e, se ha già il PIN salvato, rientra da sola
    if on { netQ.async { for c in clients.values { askPIN(c) } } }
}
/// true = può entrare senza PIN.
func isTrustedPeer(_ ep: NWEndpoint?) -> Bool { pinDisabled || (!pinAlways && isLocalPeer(ep)) }

func isLocalPeer(_ ep: NWEndpoint?) -> Bool {
    guard case let .hostPort(host, _)? = ep else { return false }
    switch host {
    case .ipv4(let a):
        let b = [UInt8](a.rawValue)
        guard b.count == 4 else { return false }
        if b[0] == 127 || b[0] == 10 || (b[0] == 192 && b[1] == 168) || (b[0] == 172 && (16...31).contains(b[1])) || (b[0] == 169 && b[1] == 254) { return true }
        return false        // compresi 100.64.0.0/10 (Tailscale): serve il PIN
    case .ipv6(let a):
        let b = [UInt8](a.rawValue)
        guard b.count == 16 else { return false }
        if b[0..<15].allSatisfy({ $0 == 0 }) && b[15] == 1 { return true }                 // ::1
        if b[0] == 0xfe && (b[1] & 0xc0) == 0x80 { return true }                          // fe80::/10
        if b[0..<10].allSatisfy({ $0 == 0 }) && b[10] == 0xff && b[11] == 0xff {           // IPv4 mappato
            let v4 = Array(b[12...])
            return v4[0] == 127 || v4[0] == 10 || (v4[0] == 192 && v4[1] == 168) || (v4[0] == 172 && (16...31).contains(v4[1]))
        }
        return false
    default: return false
    }
}

// MARK: - Controllo del PIN
// Il PIN può arrivare dalla pagina di accesso, dal cookie o dal WebSocket: tutti passano da checkPIN, così il limite
// ai tentativi vale ovunque. Durante il blocco si rifiuta anche il PIN giusto, altrimenti si potrebbe continuare a indovinare.

enum PINCheck: Equatable { case ok, missing, wrong, locked(Int) }       // locked: secondi che mancano

struct PINGuard {
    static let maxPerAddress = 5, lockTime = 300.0                       // 5 PIN diversi sbagliati: fermo 5 minuti
    static let maxTotal = 50, window = 900.0                             // in tutto 50 in 15 minuti: si fermano gli indirizzi mai entrati
    private struct Peer { var wrong: Set<String> = []; var last = Date.distantPast; var until = Date.distantPast }
    private var peers: [String: Peer] = [:]
    private var total: [Date] = []
    private var known: Set<String> = []                                  // già entrati: il blocco generale non li ferma mentre si lavora

    mutating func check(_ given: String?, from addr: String, pin: String, now: Date = Date()) -> PINCheck {
        peers = peers.filter { $0.value.until > now || now.timeIntervalSince($0.value.last) < Self.window }
        total.removeAll { now.timeIntervalSince($0) >= Self.window }
        var p = peers[addr] ?? Peer()
        if p.until > now { return .locked(Int(p.until.timeIntervalSince(now).rounded(.up))) }
        if !known.contains(addr), total.count >= Self.maxTotal { return .locked(Int((Self.window - now.timeIntervalSince(total[0])).rounded(.up))) }
        guard let given, !given.isEmpty else { return .missing }
        if given == pin { known.insert(addr); return .ok }
        // lo stesso PIN sbagliato conta una volta sola: un cookie vecchio viene rimandato a ogni richiesta
        guard p.wrong.insert(String(given.prefix(32))).inserted else { return .wrong }
        p.last = now; total.append(now)
        if p.wrong.count >= Self.maxPerAddress { p.wrong = []; p.until = now.addingTimeInterval(Self.lockTime) }
        peers[addr] = p
        return p.until > now ? .locked(Int(Self.lockTime)) : .wrong
    }
}
private var pinGuard = PINGuard()        // solo su netQ

func checkPIN(_ given: String?, from ep: NWEndpoint?) -> PINCheck {
    var addr = "?"
    if case let .hostPort(host, _)? = ep { addr = "\(host)" }
    let r = pinGuard.check(given, from: addr, pin: accessPIN)
    if r == .locked(Int(PINGuard.lockTime)) { log("troppi PIN errati da \(addr): bloccato per \(Int(PINGuard.lockTime / 60)) minuti") }
    return r
}

func pinCookie(_ req: String) -> String? {
    for line in req.components(separatedBy: "\r\n") {
        if line.isEmpty { break }            // fine delle intestazioni
        guard line.lowercased().hasPrefix("cookie:") else { continue }
        for part in line.dropFirst(7).split(separator: ";") {
            let kv = part.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1)
            if kv.count == 2, kv[0] == "c1pin" { return String(kv[1]) }
        }
    }
    return nil
}

/// Dice alla pagina di ricaricarsi (comparirà la richiesta del PIN) e chiude il collegamento.
func askPIN(_ c: NWConnection) {
    let ctx = NWConnection.ContentContext(identifier: "pin", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
    c.send(content: Data(#"{"t":"pin"}"#.utf8), contentContext: ctx, isComplete: true, completion: .contentProcessed { _ in
        netQ.asyncAfter(deadline: .now() + 0.3) { c.cancel() }
    })
}

/// Accesso HTTP: true se può passare. Altrimenti ha già risposto: pagina di accesso, o un errore leggibile per l'app e i moduli.
func authorized(_ req: String, conn c: NWConnection) -> Bool {
    let ep = c.currentPath?.remoteEndpoint ?? c.endpoint
    if isTrustedPeer(ep) { return true }
    let path = (req.split(separator: " ").dropFirst().first.map(String.init) ?? "/").components(separatedBy: "?")[0]
    func reply(_ status: String, _ type: String, _ body: String, _ extra: String = "", after: Double = 0) {
        let b = Data(body.utf8)
        let head = "HTTP/1.1 \(status)\r\n\(extra)Content-Type: \(type)\r\nContent-Length: \(b.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        netQ.asyncAfter(deadline: .now() + after) {       // aspetta solo questo collegamento, non gli altri
            c.send(content: Data(head.utf8) + b, completion: .contentProcessed { _ in discard(c) })
        }
    }
    let html = "text/html; charset=utf-8"
    if path == "/login", req.hasPrefix("POST") {
        let body = req.components(separatedBy: "\r\n\r\n").dropFirst().joined(separator: "\r\n\r\n")
        let pin = body.split(separator: "&").first { $0.hasPrefix("pin=") }.map { $0.dropFirst(4).trimmingCharacters(in: .whitespacesAndNewlines) }
        switch checkPIN(pin, from: ep) {
        case .ok: reply("303 See Other", html, "", "Location: /\r\nSet-Cookie: c1pin=\(accessPIN); Path=/; Max-Age=2592000; SameSite=Strict\r\n")
        case .locked(let s): reply("429 Too Many Requests", html, loginPage(lockedMessage(s)), "Retry-After: \(s)\r\n", after: 1)
        case .missing, .wrong: reply("401 Unauthorized", html, loginPage("PIN errato."), after: 1)
        }
        return false
    }
    let r = checkPIN(pinCookie(req), from: ep)
    if r == .ok { return true }
    var msg = "", status = "401 Unauthorized", extra = ""
    if case .locked(let s) = r { msg = lockedMessage(s); status = "429 Too Many Requests"; extra = "Retry-After: \(s)\r\n" }
    if path == "/" || path == "/login" || path.hasSuffix(".html") { reply(status, html, loginPage(msg), extra) }
    else {
        let err = msg.isEmpty ? "Il Mac chiede il PIN: apri la console sull'iPad e inseriscilo, poi riprova" : msg
        reply(status, "application/json", #"{"ok":false,"err":"\#(err)"}"#, extra)
    }
    return false
}
private func lockedMessage(_ s: Int) -> String { "Troppi tentativi. Riprova tra \(s > 60 ? "\((s + 59) / 60) minuti" : "un minuto")." }

/// Dopo una risposta d'errore scarta quello che il client sta ancora mandando: chiudendo subito, la risposta andrebbe persa.
private func discard(_ c: NWConnection) {
    netQ.asyncAfter(deadline: .now() + 2) { c.cancel() }
    func next() { c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 18) { _, _, end, err in if end || err != nil { c.cancel() } else { next() } } }
    next()
}

func loginPage(_ error: String) -> String {
    """
    <!DOCTYPE html><html lang="it"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
    <title>C1 Console</title><style>body{margin:0;min-height:100vh;display:grid;place-items:center;background:#111113;color:#eee;font:16px -apple-system,system-ui,sans-serif}
    form{background:#1c1c20;padding:28px;border-radius:16px;width:min(320px,86vw);display:flex;flex-direction:column;gap:14px;border:1px solid #2c2c32}
    h1{margin:0;font-size:20px}p{margin:0;color:#999;font-size:14px;line-height:1.4}
    input{font-size:28px;letter-spacing:.3em;text-align:center;padding:12px;border-radius:10px;border:1px solid #3a3a40;background:#111;color:#fff}
    button{font-size:17px;padding:12px;border-radius:10px;border:0;background:#f2a33a;color:#111;font-weight:600}.e{color:#ff8f88}</style></head>
    <body><form method="post" action="/login"><h1>C1 Console</h1><p>Inserisci il PIN che trovi sul Mac, nel menu di CaptureMaster Bridge.</p>
    \(error.isEmpty ? "" : "<p class=\"e\">\(error)</p>")<input name="pin" inputmode="numeric" autocomplete="one-time-code" autofocus required><button>Entra</button></form></body></html>
    """
}

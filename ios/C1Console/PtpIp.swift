import SwiftUI
import Network

// MARK: - PTP/IP: la camera in Wi‑Fi
// Stesso linguaggio del cavo (PTP), trasportato su TCP (porta 15740), con due connessioni: comandi ed eventi.
// Pacchetti: lunghezza (u32) + tipo (u32) + campi, tutto little-endian.
//  1 Init Command Request (GUID 16 byte, nome UTF‑16 terminato da 0, versione 0x00010000)
//  2 Init Command Ack (numero di connessione, GUID, nome, versione)   3/4 Init Event Request/Ack   5 Init Fail (motivo)
//  6 Operation Request (fase dati u32, codice u16, transazione u32, parametri)   7 Operation Response   8 Event
//  9 Start Data (transazione, lunghezza u64)   10 Data   12 End Data
// Nikon Z: alla prima volta la camera va abbinata (codice 0x952B, conferma 0x935A) e poi riconosce l'iPad dal GUID.

/// Una sola operazione alla volta sul canale comandi (polling, letture e comandi non si mescolano).
actor PtpOpLock {
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func lock() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func unlock() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }
}

struct PtpError: Error, LocalizedError {
    let msg: String
    var errorDescription: String? { msg }
}

final class PtpIpClient: @unchecked Sendable {
    private var cmd: NWConnection?
    private var evt: NWConnection?
    private let q = DispatchQueue(label: "ptpip")
    private var tid: UInt32 = 0
    var onEvent: ((UInt16, [UInt32]) -> Void)?
    var onClosed: ((String) -> Void)?

    /// Identità dell'iPad per la camera: deve restare sempre la stessa (l'abbinamento è legato al GUID).
    static let guid: Data = {
        if let d = UserDefaults.standard.data(forKey: "ptpipGUID"), d.count == 16 { return d }
        var d = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
        d[6] = (d[6] & 0x0F) | 0x40
        UserDefaults.standard.set(d, forKey: "ptpipGUID")
        return d
    }()
    static let name = "CaptureMaster iPad"

    // MARK: byte

    private static func u16(_ v: UInt16) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
    private static func u32(_ v: UInt32) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
    private static func u64(_ v: UInt64) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
    static func rd16(_ d: Data, _ o: Int) -> UInt16 { o + 2 <= d.count ? UInt16(d[d.startIndex + o]) | UInt16(d[d.startIndex + o + 1]) << 8 : 0 }
    static func rd32(_ d: Data, _ o: Int) -> UInt32 { o + 4 <= d.count ? (0..<4).reduce(UInt32(0)) { $0 | UInt32(d[d.startIndex + o + $1]) << (8 * $1) } : 0 }
    private static func packet(_ type: UInt32, _ body: Data) -> Data { u32(UInt32(8 + body.count)) + u32(type) + body }
    private static func utf16z(_ s: String) -> Data {
        var d = Data(); for c in s.utf16 { d += u16(c) }; return d + u16(0)
    }

    private func send(_ c: NWConnection, _ d: Data) async throws {
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
            c.send(content: d, completion: .contentProcessed { e in if let e { k.resume(throwing: e) } else { k.resume() } })
        }
    }
    private func recv(_ c: NWConnection, _ n: Int) async throws -> Data {
        if n == 0 { return Data() }
        return try await withCheckedThrowingContinuation { (k: CheckedContinuation<Data, Error>) in
            c.receive(minimumIncompleteLength: n, maximumLength: n) { d, _, done, e in
                if let e { k.resume(throwing: e) }
                else if let d, d.count == n { k.resume(returning: d) }
                else { k.resume(throwing: PtpError(msg: done ? "la camera ha chiuso il collegamento" : "dati incompleti")) }
            }
        }
    }
    /// Un pacchetto intero: (tipo, corpo)
    private func readPacket(_ c: NWConnection) async throws -> (UInt32, Data) {
        let h = try await recv(c, 8)
        let len = Int(Self.rd32(h, 0)), type = Self.rd32(h, 4)
        guard len >= 8, len < 64 << 20 else { throw PtpError(msg: "pacchetto non valido (\(len) byte)") }
        return (type, try await recv(c, len - 8))
    }

    private func open(_ host: String, timeout: Double) async throws -> NWConnection {
        let p = NWParameters.tcp
        if let t = p.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options { t.noDelay = true; t.connectionTimeout = Int(timeout) }
        let c = NWConnection(host: NWEndpoint.Host(host), port: 15740, using: p)
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
            var done = false
            c.stateUpdateHandler = { s in
                guard !done else { return }
                switch s {
                case .ready: done = true; k.resume()
                case .failed(let e): done = true; k.resume(throwing: e)
                case .waiting(let e): done = true; c.cancel(); k.resume(throwing: PtpError(msg: "camera non raggiungibile (\(e.localizedDescription))"))
                default: break
                }
            }
            c.start(queue: q)
        }
        return c
    }

    // MARK: collegamento

    /// Apre comandi + eventi. Ritorna il nome che la camera dichiara.
    func connect(host: String) async throws -> String {
        close()
        let c = try await open(host, timeout: 5)
        cmd = c
        try await send(c, Self.packet(1, Self.guid + Self.utf16z(Self.name) + Self.u32(0x00010000)))
        let (type, body) = try await readPacket(c)
        if type == 5 {
            let reason = Self.rd32(body, 0)
            throw PtpError(msg: reason == 1 ? "La camera è abbinata a un altro dispositivo in questo profilo di rete (rifiuto 1). Usa «Abbina» con un profilo nuovo."
                                            : String(format: "La camera ha rifiutato il collegamento (motivo 0x%X)", reason))
        }
        guard type == 2 else { throw PtpError(msg: "risposta inattesa all'avvio (tipo \(type))") }
        let connNo = Self.rd32(body, 0)
        var nameChars: [UInt16] = []; var o = 20
        while o + 2 <= body.count { let ch = Self.rd16(body, o); o += 2; if ch == 0 { break }; nameChars.append(ch) }
        let camName = String(utf16CodeUnits: nameChars, count: nameChars.count)

        let e = try await open(host, timeout: 5)
        evt = e
        try await send(e, Self.packet(3, Self.u32(connNo)))
        let (t2, _) = try await readPacket(e)
        guard t2 == 4 else { throw PtpError(msg: "canale eventi rifiutato (tipo \(t2))") }
        listenEvents(e)
        tid = 0
        return camName
    }

    private func listenEvents(_ e: NWConnection) {
        Task { [weak self] in
            while let self, self.evt === e {
                do {
                    let (type, body) = try await self.readPacket(e)
                    if type == 8 {
                        let code = Self.rd16(body, 0)
                        let params = stride(from: 6, to: body.count, by: 4).map { Self.rd32(body, $0) }
                        self.onEvent?(code, params)
                    } else if type == 13 {          // Probe Request: la camera controlla che ci siamo
                        try? await self.send(e, Self.packet(14, Data()))
                    }
                } catch {
                    if self.evt === e { self.onClosed?(error.localizedDescription) }
                    return
                }
            }
        }
    }

    func close() {
        let had = cmd != nil
        cmd?.cancel(); evt?.cancel(); cmd = nil; evt = nil
        if had { onClosed?("collegamento chiuso") }
    }

    /// Un'operazione PTP: (codice risposta, parametri, dati ricevuti)
    private let opLock = PtpOpLock()
    @discardableResult
    func op(_ code: UInt16, _ params: [UInt32] = [], dataOut: Data? = nil, timeout: Double = 20) async throws -> (UInt16, [UInt32], Data) {
        await opLock.lock()
        guard let c = cmd else { await opLock.unlock(); throw PtpError(msg: "non collegato") }
        // se la Wi‑Fi sparisce senza avvisare, il collegamento resterebbe appeso: lo chiudiamo noi
        let watchdog = DispatchWorkItem { [weak self] in self?.close() }
        q.asyncAfter(deadline: .now() + timeout, execute: watchdog)
        do {
            let r = try await opUnlocked(c, code, params, dataOut: dataOut)
            watchdog.cancel(); await opLock.unlock()
            return r
        } catch {
            watchdog.cancel(); await opLock.unlock()
            throw error
        }
    }

    private func opUnlocked(_ c: NWConnection, _ code: UInt16, _ params: [UInt32], dataOut: Data?) async throws -> (UInt16, [UInt32], Data) {
        tid += 1
        let t = tid
        var body = Self.u32(dataOut == nil ? 1 : 2) + Self.u16(code) + Self.u32(t)
        for p in params { body += Self.u32(p) }
        try await send(c, Self.packet(6, body))
        if let d = dataOut {
            try await send(c, Self.packet(9, Self.u32(t) + Self.u64(UInt64(d.count))))
            try await send(c, Self.packet(12, Self.u32(t) + d))
        }
        var data = Data()
        while true {
            let (type, b) = try await readPacket(c)
            switch type {
            case 9: data.reserveCapacity(Int(Self.rd32(b, 4)))
            case 10, 12: data += b.dropFirst(4)
            case 7:
                let rc = Self.rd16(b, 0)
                let ps = stride(from: 6, to: b.count, by: 4).map { Self.rd32(b, $0) }
                return (rc, ps, data)
            default: break
            }
        }
    }
}

// MARK: - Schermata di prova

@MainActor
final class WiFiCamTest: ObservableObject {
    @Published var host = UserDefaults.standard.string(forKey: "ptpipHost") ?? "192.168.1.1"
    @Published var log: [String] = []
    @Published var busy = false
    @Published var pin: String?
    @Published var connected = false
    private let ptp = PtpIpClient()
    private var pairedOK = false

    init() {
        ptp.onEvent = { [weak self] code, params in
            Task { @MainActor in
                self?.note(String(format: "evento 0x%04X %@", code, params.map { String(format: "%X", $0) }.joined(separator: " ")))
                if code == 0x4008 { self?.pairedOK = true }
            }
        }
        ptp.onClosed = { [weak self] why in Task { @MainActor in self?.connected = false; self?.note("collegamento chiuso: \(why)") } }
    }

    /// Indirizzi IPv4 Wi‑Fi dell'iPad: dicono su quale rete siamo.
    static func myAddresses() -> String {
        var out: [String] = []
        var ifa: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifa) == 0 else { return "?" }
        defer { freeifaddrs(ifa) }
        var p = ifa
        while let i = p {
            let name = String(cString: i.pointee.ifa_name)
            if let a = i.pointee.ifa_addr, a.pointee.sa_family == UInt8(AF_INET), name.hasPrefix("en") {
                var h = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                getnameinfo(a, socklen_t(a.pointee.sa_len), &h, socklen_t(h.count), nil, 0, NI_NUMERICHOST)
                out.append(String(cString: h))
            }
            p = i.pointee.ifa_next
        }
        return out.isEmpty ? "nessuna rete Wi‑Fi" : out.joined(separator: ", ")
    }

    func note(_ s: String) {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
        log.insert("\(f.string(from: Date()))  \(s)", at: 0)
    }

    private func run(_ title: String, _ body: @escaping () async throws -> Void) {
        guard !busy else { return }
        UserDefaults.standard.set(host, forKey: "ptpipHost")
        busy = true
        note("— \(title)")
        Task {
            do { try await body() } catch { note("errore: \(error.localizedDescription) — iPad: \(Self.myAddresses())") }
            busy = false
        }
    }

    private func openSession() async throws -> String {
        note("iPad: \(Self.myAddresses()) → camera \(host)")
        let name = try await ptp.connect(host: host)
        connected = true
        note("collegato a «\(name)»")
        let (rc, _, _) = try await ptp.op(0x1002, [1])
        note(String(format: "apertura sessione: 0x%04X%@", rc, rc == 0x2001 ? " (ok)" : rc == 0x201E ? " (già aperta)" : ""))
        return name
    }

    func connectTest() {
        run("Collego e leggo le informazioni") {
            _ = try await self.openSession()
            try await self.deviceInfo()
            let (rc, _, d) = try await self.ptp.op(0x1015, [0x5001])
            self.note(rc == 0x2001 && !d.isEmpty ? "batteria: \(d[d.startIndex])%" : String(format: "batteria non letta (0x%04X)", rc))
        }
    }

    private func deviceInfo() async throws {
        let (rc, _, d) = try await ptp.op(0x1001)
        guard rc == 0x2001 else { note(String(format: "informazioni camera: 0x%04X", rc)); return }
        var o = 8
        func str() -> String {
            guard o < d.count else { return "" }
            let n = Int(d[d.startIndex + o]); o += 1
            var cs: [UInt16] = []
            for _ in 0..<n { cs.append(PtpIpClient.rd16(d, o)); o += 2 }
            return String(utf16CodeUnits: cs.filter { $0 != 0 }, count: cs.filter { $0 != 0 }.count)
        }
        func arr16() -> [UInt16] { let n = Int(PtpIpClient.rd32(d, o)); o += 4; let a = (0..<n).map { PtpIpClient.rd16(d, o + 2 * $0) }; o += 2 * n; return a }
        _ = str(); o += 2
        let ops = arr16(); _ = arr16(); _ = arr16(); _ = arr16(); _ = arr16()
        let maker = str(), model = str(), version = str()
        note("\(maker) \(model), firmware \(version)")
        note("operazioni dichiarate: \(ops.count) — " + ops.prefix(40).map { String(format: "%04X", $0) }.joined(separator: " "))
    }

    /// Abbinamento Nikon: la camera mostra un codice, lo confronti con quello qui e confermi sulla camera.
    func pair() {
        run("Abbinamento") {
            _ = try await self.openSession()
            let (rc, _, d) = try await self.ptp.op(0x952B)
            guard rc == 0x2001, d.count >= 4 else { self.note(String(format: "la camera non ha dato il codice (0x%04X)", rc)); return }
            let n = Int(PtpIpClient.rd32(d, 0))
            let digits = d.dropFirst(4).prefix(n).map { String($0) }.joined()
            self.pin = digits
            self.note("codice di abbinamento: \(digits) — controlla che sia lo stesso sulla camera")
            let (rc2, _, _) = try await self.ptp.op(0x935A, [0x2001])
            self.note(String(format: "conferma inviata: 0x%04X. Ora conferma sulla camera…", rc2))
            self.pairedOK = false
            for _ in 0..<180 where !self.pairedOK { try? await Task.sleep(for: .seconds(0.5)) }
            if !self.pairedOK { self.pin = nil; self.note("nessuna conferma dalla camera entro 90 s"); self.ptp.close(); return }
            self.pin = nil
            self.note("abbinamento confermato dalla camera: riavvia la Wi‑Fi, mi ricollego…")
            self.ptp.close(); self.connected = false
            for i in 1...15 {
                try? await Task.sleep(for: .seconds(2))
                do { _ = try await self.openSession(); try await self.deviceInfo(); self.note("✓ abbinata"); return }
                catch { self.note("tentativo \(i): \(error.localizedDescription) — iPad: \(Self.myAddresses())") }
            }
            self.note("Non riesco a ricollegarmi. Chiudi il messaggio sulla camera, controlla che l'iPad sia sulla rete Wi‑Fi della camera e premi «2. Collega».")
        }
    }

    /// Legge per intero l'ultimo file della scheda e misura la velocità (non salva niente).
    func speedTest() {
        run("Prova velocità") {
            if !self.connected { _ = try await self.openSession() }
            let (rc, _, d) = try await self.ptp.op(0x1007, [0xFFFFFFFF, 0, 0])
            guard rc == 0x2001 else { self.note(String(format: "elenco file non letto (0x%04X)", rc)); return }
            let n = Int(PtpIpClient.rd32(d, 0))
            let handles = (0..<n).map { PtpIpClient.rd32(d, 4 + 4 * $0) }
            self.note("file sulla scheda: \(n)")
            for h in handles.reversed() {
                let (rc2, _, info) = try await self.ptp.op(0x1008, [h])
                guard rc2 == 0x2001, info.count > 53 else { continue }
                if PtpIpClient.rd16(info, 4) == 0x3001 { continue }       // cartella
                let size = PtpIpClient.rd32(info, 8)
                let nameLen = Int(info[info.startIndex + 52]); var cs: [UInt16] = []
                for i in 0..<max(0, nameLen - 1) { cs.append(PtpIpClient.rd16(info, 53 + 2 * i)) }
                let name = String(utf16CodeUnits: cs, count: cs.count)
                self.note(String(format: "leggo %@ (%.1f MB)…", name, Double(size) / 1_048_576))
                let t0 = Date(); var off: UInt32 = 0; var firstChunk = 0.0
                while off < size {
                    let (rc3, _, chunk) = try await self.ptp.op(0x101B, [h, off, min(4 << 20, size - off)])
                    guard rc3 == 0x2001, !chunk.isEmpty else { self.note(String(format: "lettura interrotta (0x%04X)", rc3)); return }
                    if off == 0 { firstChunk = Date().timeIntervalSince(t0) }
                    off += UInt32(chunk.count)
                }
                let s = Date().timeIntervalSince(t0)
                self.note(String(format: "✓ %@: %.1f MB in %.1f s = %.1f MB/s (primi 4 MB, cioè l'anteprima, in %.2f s)", name, Double(size) / 1_048_576, s, Double(size) / 1_048_576 / s, firstChunk))
                return
            }
            self.note("nessun file da leggere")
        }
    }

    func disconnect() { ptp.close(); connected = false; note("scollegato") }
}

struct WiFiCamTestView: View {
    @StateObject private var t = WiFiCamTest()

    var body: some View {
        List {
            Section {
                HStack {
                    Text("Indirizzo camera")
                    TextField("192.168.1.1", text: $t.host).multilineTextAlignment(.trailing)
                        .keyboardType(.numbersAndPunctuation).autocorrectionDisabled().textInputAutocapitalization(.never)
                }
                Button("1. Abbina (solo la prima volta)") { t.pair() }.disabled(t.busy)
                Button("2. Collega e leggi le informazioni") { t.connectTest() }.disabled(t.busy)
                Button("3. Prova velocità (legge l'ultimo file)") { t.speedTest() }.disabled(t.busy)
                if t.connected { Button("Scollega", role: .destructive) { t.disconnect() } }
            } footer: {
                Text("Sulla Z8: Rete › Connetti al computer › tipo «Controllo camera», profilo «Connessione diretta al computer» (la camera fa da rete Wi‑Fi). Poi sull'iPad: Impostazioni › Wi‑Fi › la rete della camera, e torna qui. Il Mac resta raggiungibile col collegamento diretto.")
            }
            if let pin = t.pin {
                Section("Codice di abbinamento") {
                    Text(pin).font(.system(size: 54, weight: .bold, design: .monospaced)).frame(maxWidth: .infinity)
                    Text("Deve essere lo stesso che vedi sulla camera: conferma sulla camera.").font(.footnote).foregroundStyle(.secondary)
                }
            }
            Section("Registro") {
                if t.busy { ProgressView() }
                ForEach(Array(t.log.enumerated()), id: \.offset) { _, l in Text(l).font(.caption.monospaced()) }
            }
        }
        .navigationTitle("Camera in Wi‑Fi (prova)")
        .navigationBarTitleDisplayMode(.inline)
    }
}

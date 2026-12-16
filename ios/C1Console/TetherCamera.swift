import Foundation
import ImageCaptureCore
import ImageIO
import SwiftUI
import WebKit

/// Camera collegata all'iPad col cavo (es. Nikon Z8 in MTP/PTP): ogni scatto nuovo viene scaricato
/// e mandato al bridge, che lo mette nella cartella Capture della sessione aperta in Capture One.
@MainActor
final class TetherManager: NSObject, ObservableObject {
    struct Shot: Identifiable {
        let id = UUID()
        let name: String
        var mb: Double = 0
        var state: String = "in arrivo dalla camera"
        var failed = false
        let start = Date()
        /// A che punto è il RAW, in breve, da mettere sull'anteprima
        var rawBadge: String {
            if state.hasPrefix("anteprima") { return "RAW in coda" }
            if state.hasPrefix("Wi‑Fi perso") { return "Wi‑Fi perso" }
            if state.hasPrefix("camera scollegata") { return "Camera scollegata" }
            if failed { return "RAW non arrivato" }
            let pct = state.replacingOccurrences(of: "leggo dalla camera…", with: "").trimmingCharacters(in: .whitespaces)
            return pct.isEmpty ? "RAW in arrivo" : "RAW \(pct)"
        }
    }

    @Published var running = false { didSet { refreshCamState() } }
    @Published var status = "Spento"
    @Published var cameraName = ""
    @Published var catalogReady = false { didSet { refreshCamState() } }
    @Published var shots: [Shot] = []
    @Published var events: [String] = []
    @AppStorage("tetherSendJPEG") var sendJPEG = false
    @AppStorage("tetherInstant") var instantOn = true
    @AppStorage("tetherInstantMac") var instantMacOn = true
    /// Collegamento con la camera: col cavo (false) o in Wi‑Fi con PTP/IP (true)
    @AppStorage("tetherWiFi") var wifiMode = false
    @AppStorage("ptpipHost") var wifiHost = "192.168.1.1"
    /// Collegamento Wi‑Fi in corso (nil = nessuno)
    private var wifi: PtpIpClient? { didSet { refreshCamState() } }
    private var wifiTask: Task<Void, Never>?
    private var wifiLastError = ""
    /// Ferma i tentativi (es. mentre la schermata di abbinamento usa la camera)
    var wifiPaused = false {
        didSet { if wifiPaused, let w = wifi { wifi = nil; w.onClosed = nil; w.close(); catalogReady = false; pollTask?.cancel(); status = "Wi‑Fi in pausa (abbinamento)" } }
    }
    private var hasLink: Bool { camera != nil || wifi != nil }

    /// Anteprima immediata: il JPEG incorporato nel NEF, mostrato sull'iPad mentre il RAW viaggia verso il Mac.
    struct Instant: Identifiable { let id: UUID; let name: String; let image: UIImage; var state: String; var arrived = false }
    @Published var instant: Instant?
    /// Anteprima piccola presa dal primo blocco del RAW, per i riquadri "in arrivo" (soprattutto in Wi‑Fi, dove il RAW ci mette ~13 s)
    @Published var earlyPreview: [UUID: UIImage] = [:] { didSet { for k in earlyJPEG.keys where earlyPreview[k] == nil { earlyJPEG[k] = nil } } }
    /// Lo stesso JPEG a piena risoluzione, ancora compresso (~2 MB), con l'orientamento: serve per lo zoom
    private(set) var earlyJPEG: [UUID: (Data, Int)] = [:]
    /// Stelle ed etichetta scelte sull'anteprima prima che arrivi il RAW
    struct EarlyMeta: Equatable { var rating = 0; var tag = 0 }
    @Published var earlyMeta: [UUID: EarlyMeta] = [:]
    /// Ultimo scatto di cui è arrivata l'anteprima (per «Segui» nel visore)
    @Published var newestPreview: UUID?
    /// Nome del file salvato, per ogni scatto arrivato (sessione locale)
    @Published var savedFile: [UUID: String] = [:]

    /// Stato della camera per il pallino nella console: off, wait, prep, ready, busy, error
    @Published private(set) var camState = "off"
    /// Spazio sull'iPad per gli scatti in coda (quando il Mac non è raggiungibile restano qui)
    @Published private(set) var freeGB: Double = 0
    @Published private(set) var freeShots = 0
    @Published private(set) var queuedCount = 0
    /// Testo breve per il pallino della console: stato + "|" + eventuale nota (coda, spazio)
    var camBadge: String {
        let note = queuedCount > 0 ? "In coda \(queuedCount) · ancora ~\(freeShots)"
                 : (running && freeShots < 300 ? "Spazio: ~\(freeShots) scatti" : "")
        return camState + "|" + note
    }
    func refreshSpace() {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        let free = (try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage ?? 0
        let sizes = shots.prefix(20).map(\.mb).filter { $0 > 1 }
        let avg = sizes.isEmpty ? 30 : sizes.reduce(0, +) / Double(sizes.count)      // MB per scatto (NEF Z8 ≈ 30)
        let usable = max(0, Double(free) / 1_048_576 - 2048)                            // 2 GB lasciati al sistema
        freeGB = Double(free) / 1_073_741_824
        freeShots = Int(usable / avg)
        queuedCount = queue.count + failedFiles.count + (inFlight == nil ? 0 : 1)
    }
    private func refreshCamState() {
        refreshSpace()
        let s: String
        if !running { s = "off" }
        else if !hasLink { s = "wait" }
        else if !catalogReady { s = "prep" }
        else if !failedFiles.isEmpty { s = "error" }
        else if !fetchingHandles.isEmpty || uploading { s = "busy" }
        else { s = "ready" }
        if s != camState { camState = s }
    }

    var baseURL: URL?
    /// Sessione offline: gli scatti restano in questa cartella dell'iPad invece di andare al Mac
    var offlineDir: URL?
    var onOfflineSaved: ((URL, UUID) -> Void)?
    /// Sessione dell'iPad a cui appartengono gli scatti, e quando è cominciata (per il controllo della scheda)
    var localSession: (id: UUID, start: Date)?
    /// false nella sessione locale: niente anteprima a tutto schermo, gli scatti compaiono nella griglia
    var previewHere = true
    /// scatti che stanno arrivando dalla camera (per i riquadri "in arrivo" della griglia)
    /// Restano anche quando la camera si stacca o il RAW non arriva, se c'è l'anteprima: così si può ancora guardare e scegliere
    var incoming: [Shot] {
        shots.filter { sh in
            if savedFile[sh.id] != nil { return false }
            if sh.failed || sh.state.hasPrefix("camera scollegata") { return earlyPreview[sh.id] != nil }
            return ["leggo", "anteprima", "Wi‑Fi perso"].contains { sh.state.hasPrefix($0) }
        }
        // in una raffica la camera può rispondere fuori ordine: vale l'ora di scatto, poi il nome
        .sorted { a, b in
            let t = shotTime[a.id] ?? a.start, u = shotTime[b.id] ?? b.start
            return abs(t.timeIntervalSince(u)) < 0.5 ? a.name.localizedStandardCompare(b.name) == .orderedDescending : t > u
        }
    }
    /// Chiave che non cambia quando il RAW arriva, né se lo scatto va richiesto di nuovo alla camera
    func key(_ shot: UUID) -> String { "scatto-" + (shotIdent[shot] ?? shot.uuidString) }
    /// file salvato → chiave dello scatto da cui viene
    var savedKeys: [String: String] { Dictionary(savedFile.map { ($0.value, key($0.key)) }, uniquingKeysWith: { min($0, $1) }) }
    private let browser = ICDeviceBrowser()
    private var camera: ICCameraDevice? { didSet { refreshCamState() } }
    private var known = Set<String>()           // scatti già presi in carico da quando l'app è aperta (CardItem.ident)
    private var queue: [(URL, UUID)] = [] { didSet { refreshSpace() } }
    private var uploading = false { didSet { refreshCamState() } }
    private var inFlight: URL? { didSet { refreshSpace() } }
    private let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("tether", isDirectory: true)
    /// File che stanno ancora arrivando: diventano foto (o vanno in coda per il Mac) solo quando sono completi
    private let partDir = FileManager.default.temporaryDirectory.appendingPathComponent("tether-part", isDirectory: true)
    override init() {
        super.init()
        browser.delegate = self
        try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: partDir)          // pezzi rimasti da una chiusura a metà
        try? FileManager.default.createDirectory(at: partDir, withIntermediateDirectories: true)
    }

    func start() {
        guard !running else { return }
        running = true
        KeepAwake.on(awakeKey)   // se l'iPad si blocca, l'app si ferma e gli scatti non arrivano
        resumeLeftovers()
        if wifiMode { startWiFi(); return }
        // il simulatore (e versioni vecchie di iPadOS) non hanno la richiesta di permesso: si parte direttamente
        guard browser.responds(to: NSSelectorFromString("requestContentsAuthorizationWithCompletion:")) else {
            note("richiesta di permesso non disponibile qui: parto direttamente")
            browser.start()
            status = "Collega la camera all'iPad col cavo USB‑C"
            return
        }
        status = "Chiedo il permesso di usare la camera…"
        browser.requestContentsAuthorization { s in
            Task { @MainActor in
                self.note("permesso contenuti: \(Self.auth(s))")
                if s != .authorized { self.status = "Permesso negato: Impostazioni › CaptureMaster, consenti Foto/Fotocamera e riapri" }
                self.browser.requestControlAuthorization { c in
                    Task { @MainActor in
                        self.note("permesso controllo: \(Self.auth(c))")
                        self.browser.start()
                        self.status = "Collega la camera all'iPad col cavo USB‑C"
                        self.watchForCamera()
                    }
                }
            }
        }
    }

    static func auth(_ s: ICAuthorizationStatus) -> String {
        switch s { case .authorized: return "concesso"; case .denied: return "negato"; case .restricted: return "limitato"; case .notDetermined: return "non ancora chiesto"; default: return s.rawValue }
    }
    /// Se dopo qualche secondo non arriva nessuna camera, scrive nel registro cosa controllare.
    private func watchForCamera() {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard let self, self.running, self.camera == nil else { return }
            self.note("nessuna camera vista dall'iPad. Controlla: camera accesa, cavo dati USB‑C (non solo ricarica), sulla Z8 modalità USB MTP/PTP, app Foto e File chiuse (possono tenere occupata la camera)")
            self.note("dispositivi visti: \(self.browser.devices?.count ?? 0)")
        }
    }

    func stop() {
        wifiTask?.cancel(); wifiTask = nil
        if let w = wifi { wifi = nil; w.onClosed = nil; w.close() }
        browser.stop()
        camera?.requestCloseSession()
        pollTask?.cancel(); pollTask = nil
        scanTask?.cancel(); recoverQueue.removeAll(); askMissing = []; baseline = nil
        linkGen += 1; linkLostAt = nil
        KeepAwake.off(awakeKey)
        camera = nil; running = false; catalogReady = false; cameraName = ""
        status = "Spento"
    }

    // MARK: Wi‑Fi (PTP/IP)

    private func startWiFi() {
        status = "Cerco la camera in Wi‑Fi (\(wifiHost))…"
        wifiLastError = ""
        wifiTask?.cancel()
        wifiTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.running, self.wifiMode else { return }
                if self.wifi == nil && !self.wifiPaused { await self.wifiConnectOnce() }
                try? await Task.sleep(for: .seconds(self.wifi == nil ? 2 : 3))
            }
        }
    }

    private func wifiConnectOnce() async {
        let c = PtpIpClient()
        c.onEvent = { [weak self] code, ps in Task { @MainActor in self?.handleEvent(code, ps.first ?? 0, source: "Wi‑Fi") } }
        c.onClosed = { [weak self, weak c] why in Task { @MainActor in self?.wifiLost(c, why) } }
        do {
            let name = try await c.connect(host: wifiHost)
            let (rc, _, _) = try await c.op(0x1002, [1])
            guard rc == 0x2001 || rc == 0x201E else { throw PtpError(msg: String(format: "la camera non apre la sessione (0x%04X)", rc)) }
            guard running, wifiMode, !wifiPaused else { c.onClosed = nil; c.close(); return }
            wifi = c
            cameraName = name.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
            wifiLastError = ""
            catalogReady = true
            status = "Pronto in Wi‑Fi: scatta con la \(cameraName). Arriva subito l'anteprima, poi il RAW."
            note("collegato in Wi‑Fi a \(cameraName)")
            unlockShooting()
            startPolling()
        } catch {
            c.onClosed = nil; c.close()
            let msg = error.localizedDescription
            if msg != wifiLastError {
                wifiLastError = msg
                note("Wi‑Fi: \(msg)")
                status = msg.contains("rifiuto 1") || msg.contains("abbinata a un altro")
                    ? "La camera non riconosce questo iPad: abbinala da «Abbina la camera in Wi‑Fi» qui sotto"
                    : "Cerco la camera in Wi‑Fi (\(wifiHost))… Controlla che l'iPad sia sulla rete Wi‑Fi della camera e che sulla camera sia attivo «Connetti al computer»."
            }
        }
    }

    private func wifiLost(_ c: PtpIpClient?, _ why: String) {
        guard let c, c === wifi else { return }
        wifi = nil; c.onClosed = nil; c.close()
        catalogReady = false; pollTask?.cancel(); pollTask = nil
        linkLostAt = Date(); linkGen += 1
        cameraName = ""
        note("Wi‑Fi: collegamento perso (\(why)), mi ricollego…")
        status = "Camera persa in Wi‑Fi: mi ricollego appena torna…"
    }

    private var logBuffer: [String] = []
    /// Manda il registro anche al bridge sul Mac (finestra del terminale), per capire i problemi a distanza.
    private func flushLog() async {
        guard let base = baseURL, !logBuffer.isEmpty else { logBuffer.removeAll(); return }
        let text = logBuffer.joined(separator: "\n"); logBuffer.removeAll()
        var c = URLComponents(url: base.appendingPathComponent("tether/upload"), resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "name", value: "camlog.txt")]
        var req = URLRequest(url: c.url!); req.httpMethod = "POST"; req.timeoutInterval = 10
        let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        if let pin = cookies.first(where: { $0.name == "c1pin" }) { req.setValue("c1pin=\(pin.value)", forHTTPHeaderField: "Cookie") }
        _ = try? await URLSession.shared.upload(for: req, from: Data(text.utf8))
    }

    func note(_ s: String) {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
        events.insert("\(f.string(from: Date()))  \(s)", at: 0)
        if events.count > 60 { events.removeLast(events.count - 60) }
        logBuffer.append(s)
        if logBuffer.count == 1 { Task { try? await Task.sleep(for: .seconds(0.8)); await self.flushLog() } }
    }

    private func wanted(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.uppercased()
        if ["NEF", "NRW", "DNG", "CR3", "CR2", "ARW", "RAF", "ORF", "RW2"].contains(ext) { return true }
        return sendJPEG && ["JPG", "JPEG", "HIF", "HEIF"].contains(ext)
    }

    fileprivate func cameraAdded(_ cam: ICCameraDevice) {
        camera = cam
        cam.delegate = self
        cameraName = cam.name ?? "Camera"
        status = "Apro il collegamento con \(cameraName)…"
        note("camera trovata: \(cameraName)")
        cam.requestOpenSession()
    }

    /// Le Nikon collegate via USB bloccano lo scatto dal corpo finché il computer non le mette in
    /// "modalità applicazione" (comando Nikon 0x9435, lo stesso che usano i programmi di tether).
    func unlockShooting() {
        guard hasLink else { return }
        sendPTP(code: 0x9435, params: [1], label: "sblocco scatto dal corpo") { _ in
            // gli scatti vanno salvati sulla scheda (0 = scheda, 1 = solo memoria della camera)
            self.sendPTP(code: 0x1016, params: [0xD10B], data: Data([0]), label: "salvataggio sulla scheda")
        }
    }

    /// Le Nikon in tether spesso non "spingono" i nuovi scatti: vanno chieste.
    /// Ogni secondo leggiamo la coda eventi Nikon (0x90C7); ogni 3 s confrontiamo l'elenco degli oggetti (0x1007).
    private var pollTask: Task<Void, Never>?
    private var baseline: Set<UInt32>?
    private var nikonEvents = true
    private func startPolling() {
        // collegamento nuovo: la camera può aver rinumerato gli oggetti e nel frattempo può aver scattato.
        // Si riparte dal controllo della scheda, che trova da solo quello che manca alla sessione.
        pollTask?.cancel(); baseline = nil; nikonEvents = true; nextScan = .distantPast
        linkGen += 1; doneHandles.removeAll(); attempts.removeAll(); recoverQueue.removeAll()
        pollTask = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(0.25))
                guard let self, self.hasLink, self.catalogReady else { continue }
                // col cavo, durante una lettura lasciamo libera la camera. In Wi‑Fi le operazioni sono già in fila
                // una alla volta: si controllano i nuovi scatti tra un blocco e l'altro del RAW, così le anteprime arrivano subito
                if self.wifi == nil && !self.fetchingHandles.isEmpty { continue }
                tick += 1
                if self.baseline == nil { self.startScan() }
                if self.nikonEvents { await self.pollNikonEvents() }
                if tick % 12 == 1 { await self.pollHandles() }   // ogni 3 s, come rete di sicurezza
            }
        }
    }
    private func ptp(_ code: UInt16, _ params: [UInt32]) async -> (Bool, UInt16, Data) {
        await withCheckedContinuation { k in
            sendPTP(code: code, params: params, label: String(format: "0x%04X", code), quiet: true, silentErrors: true) { ok, rc, data in k.resume(returning: (ok, rc, data)) }
        }
    }
    private func pollNikonEvents() async {
        let (ok, rc, d) = await ptp(0x90C7, [])
        if !ok { if rc == 0x2005 { nikonEvents = false; note("la camera non usa la coda eventi Nikon") }; return }
        guard d.count >= 2 else { return }
        let n = Int(d[0]) | Int(d[1]) << 8
        for i in 0..<n {
            let o = 2 + 6 * i; guard o + 6 <= d.count else { break }
            let code = UInt16(d[o]) | UInt16(d[o + 1]) << 8
            let p1 = UInt32(d[o + 2]) | UInt32(d[o + 3]) << 8 | UInt32(d[o + 4]) << 16 | UInt32(d[o + 5]) << 24
            handleEvent(code, p1, source: "coda Nikon")
        }
    }
    private static func handles(_ d: Data) -> Set<UInt32> {
        let b = [UInt8](d)
        guard b.count >= 4 else { return [] }
        func u32(_ o: Int) -> UInt32 { (0..<4).reduce(UInt32(0)) { $0 | UInt32(b[o + $1]) << (8 * UInt32($1)) } }
        return Set((0..<Int(u32(0))).lazy.map { 4 + 4 * $0 }.prefix { $0 + 4 <= b.count }.map(u32))
    }
    private func pollHandles() async {
        guard baseline != nil else { return }          // ci pensa il controllo della scheda
        let gen = linkGen
        let (ok, _, d) = await ptp(0x1007, [0xFFFFFFFF, 0, 0])
        guard ok, d.count >= 4, gen == linkGen, let old = baseline else { return }
        let set = Self.handles(d), new = set.subtracting(old)
        // tanti file insieme: scheda cambiata o camera che ha rinumerato tutto. Si confronta con la sessione, non si scarica alla cieca
        if new.count > 20 { note("\(new.count) file nuovi insieme: ricontrollo la scheda"); rescan(); return }
        baseline = set
        for h in new.sorted() { note(String(format: "nuovo oggetto trovato nell'elenco (0x%08X)", h)); fetchObject(handle: h, onlySession: true) }
    }

    // MARK: Controllo della scheda
    // A ogni collegamento (e a richiesta) si legge l'elenco della scheda e lo si confronta col registro della sessione:
    // gli scatti fatti dopo l'inizio della sessione e mai arrivati si scaricano, in ordine di scatto.

    @Published private(set) var scanning: String?                // avanzamento, nil = fermo
    @Published private(set) var cardMissing: [CardItem] = []     // della sessione, non ancora arrivati
    @Published private(set) var cardOthers: [CardItem] = []      // sulla scheda ma non nella sessione
    @Published private(set) var lastCheck: Date?
    @Published private(set) var unreadable = 0
    /// Scatti trovati dopo una lunga pausa: prima di scaricarli si chiede
    @Published var askMissing: [CardItem] = []
    private var cardItems: [CardItem] = []
    private var ledger: ShotLedger?
    private var ledgerKey = ""
    private var scanTask: Task<Void, Never>?
    private var nextScan = Date.distantPast
    private var linkGen = 0                         // cambia a ogni collegamento
    private var linkLostAt: Date?
    private var clockOffset: TimeInterval?          // ora della camera − ora dell'iPad
    private var clockRead = false
    private var attempts: [String: Int] = [:]
    private var shotIdent: [UUID: String] = [:]
    private(set) var shotTime: [UUID: Date] = [:]   // quando è stato fatto lo scatto, sull'ora dell'iPad
    private var recoverQueue: [CardItem] = []
    private var recoverTask: Task<Void, Never>?
    private let awakeKey = "camera-" + UUID().uuidString

    var canCheckCard: Bool { hasLink && catalogReady }
    func checkCard() { attempts.removeAll(); rescan() }
    private func rescan(after s: TimeInterval = 0) { baseline = nil; nextScan = Date().addingTimeInterval(s); startScan() }

    private func startScan() {
        guard scanTask == nil, hasLink, catalogReady, Date() >= nextScan else { return }
        scanTask = Task { [weak self] in
            guard let self else { return }
            await self.scanCard()
            self.scanning = nil; self.scanTask = nil
        }
    }

    /// Di quale sessione è il registro: quella dell'iPad, oppure quella aperta in Capture One.
    private func findLedgerKey() async -> String {
        if let l = localSession { return Self.localKey(l.id) }
        let d = UserDefaults.standard
        if let path = await macSessionPath() {
            let k = "mac-" + path
            d.set(k, forKey: "lastMacLedger"); return k
        }
        // Mac non raggiungibile: poco fa si lavorava a una sessione, è ancora quella
        if let k = d.string(forKey: "lastMacLedger"), let l = LedgerStore.load(k), !CardCheck.mustAsk(l) { return k }
        return "mac-"
    }
    static func localKey(_ id: UUID) -> String { "ipad-" + id.uuidString }

    private func macSessionPath() async -> String? {
        guard let base = baseURL else { return nil }
        var req = URLRequest(url: base.appendingPathComponent("sync/doc")); req.timeoutInterval = 5
        let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        if let pin = cookies.first(where: { $0.name == "c1pin" }) { req.setValue("c1pin=\(pin.value)", forHTTPHeaderField: "Cookie") }
        guard let (data, resp) = try? await URLSession.shared.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200,
              let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let p = o["path"] as? String, !p.isEmpty else { return nil }
        return p
    }

    private func openLedger(_ key: String) {
        let found = LedgerStore.load(key)
        if let l = localSession { ledger = found ?? ShotLedger(since: l.start) }
        else if let f = found, !(key == "mac-" && CardCheck.mustAsk(f)) { ledger = f }
        // sessione del Mac mai vista: da adesso, o da quando si è persa la camera
        else { ledger = ShotLedger(since: linkLostAt ?? Date()) }
        ledgerKey = key; linkLostAt = nil
    }
    private func saveLedger() {
        guard let l = ledger else { return }
        if !LedgerStore.save(l, ledgerKey) { note("non riesco a salvare il registro degli scatti (spazio finito?)") }
    }
    private func markDone(_ id: UUID) {
        guard let i = shotIdent[id] else { return }
        attempts[i] = nil
        ledger?.done.insert(i); ledger?.wanted.remove(i)
        if askMissing.isEmpty { ledger?.lastUsed = Date() }
        saveLedger()
        cardMissing.removeAll { $0.ident == i }; cardOthers.removeAll { $0.ident == i }
    }

    private func readClock() async {
        let t0 = Date()
        let (ok, _, d) = await ptp(0x1015, [0x5011])          // data e ora della camera
        let now = t0.addingTimeInterval(Date().timeIntervalSince(t0) / 2)
        if ok, let cam = CardCheck.string([UInt8](d), 0).flatMap({ CardCheck.parse($0.0) }) {
            let o = cam.timeIntervalSince(now)
            if !clockRead || abs(o - (clockOffset ?? 0)) > 2 { clockOffset = o }   // stabile tra un collegamento e l'altro
            clockRead = true
        } else if !clockRead {
            clockOffset = TimeInterval(TimeZone.current.secondsFromGMT())
            note("la camera non dice che ore sono: suppongo che abbia l'ora dell'iPad")
        }
    }

    private func scanCard() async {
        let gen = linkGen
        scanning = "Controllo la scheda…"
        let key = await findLedgerKey()
        await readClock()
        let (ok, rc, d) = await ptp(0x1007, [0xFFFFFFFF, 0, 0])
        guard gen == linkGen, !Task.isCancelled else { return }
        guard ok, d.count >= 4 else {
            note(String(format: "elenco della scheda non letto (0x%04X), riprovo", rc)); nextScan = Date().addingTimeInterval(5); return
        }
        let set = Self.handles(d)
        baseline = set; openLedger(key)
        var items: [CardItem] = [], todo = set.sorted(by: >), n = 0
        for round in 1...2 where !todo.isEmpty {
            var bad: [UInt32] = []
            for h in todo {
                let (ok, _, info) = await ptp(0x1008, [h])
                guard gen == linkGen, !Task.isCancelled else { return }
                if ok, let i = CardItem(handle: h, info: info) { items.append(i) } else { bad.append(h) }
                n += 1
                if round == 1, n % 25 == 0 { scanning = "Controllo la scheda… \(n) di \(set.count)" }
            }
            todo = bad
        }
        unreadable = todo.count
        if !todo.isEmpty { note("\(todo.count) file della scheda non leggibili adesso") }
        cardItems = items
        let r = compareCard()
        cardMissing = r.missing; cardOthers = r.others; lastCheck = Date()
        status = (wifi == nil ? "Pronto: scatta con la \(cameraName)." : "Pronto in Wi‑Fi: scatta con la \(cameraName). Arriva subito l'anteprima, poi il RAW.")
        let auto = r.missing.filter { (attempts[$0.ident] ?? 0) < 3 }
        guard !auto.isEmpty else {
            note("controllo della scheda: \(items.count) file, " + (r.missing.isEmpty ? "non manca niente" : "\(r.missing.count) scatti non si leggono"))
            ledger?.lastUsed = Date(); saveLedger(); return
        }
        if let l = ledger, CardCheck.mustAsk(l) {
            note("controllo della scheda: \(auto.count) scatti non sono nella sessione, chiedo prima di scaricarli")
            askMissing = auto; return
        }
        note("controllo della scheda: \(auto.count) scatti mancano, li scarico")
        ledger?.lastUsed = Date(); saveLedger()
        recover(auto)
    }

    private func compareCard() -> CardCheck.Result {
        guard let l = ledger else { return .init() }
        var present = Set<String>()
        for dir in [tmpDir, offlineDir].compactMap({ $0 }) {
            for f in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])) ?? [] {
                let size = (try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1, name = f.lastPathComponent
                present.insert("\(name)|\(size)")
                // "DSC_0001-1.NEF": è la DSC_0001 a cui unique() ha aggiunto un numero
                let ns = name as NSString, base = ns.deletingPathExtension
                if let m = base.range(of: "-[0-9]+$", options: .regularExpression) { present.insert("\(base[..<m.lowerBound]).\(ns.pathExtension)|\(size)") }
            }
        }
        var r = CardCheck.compare(cardItems.filter { wanted($0.name) }, ledger: l, clockOffset: clockOffset ?? 0, present: present,
                                  inHand: known.subtracting(l.done), elsewhere: LedgerStore.elsewhere(except: ledgerKey))
        // verso il Mac non c'è una copia qui: fa fede il registro
        if localSession == nil { r.others.removeAll { l.has($0) } }
        return r
    }
    func wasReceived(_ i: CardItem) -> Bool { ledger?.has(i) ?? false }
    /// Quando è stata fatta la foto, sull'ora dell'iPad
    func time(_ i: CardItem) -> Date? { i.cameraTime?.addingTimeInterval(-(clockOffset ?? 0)) }

    /// Risposta alla domanda dopo una lunga pausa
    func answerMissing(_ yes: Bool) {
        let items = askMissing; askMissing = []
        ledger?.lastUsed = Date()
        if yes { download(items) } else {
            ledger?.skipped.formUnion(items.map(\.ident)); saveLedger()
            let r = compareCard(); cardMissing = r.missing; cardOthers = r.others
        }
    }
    /// Scatti scelti a mano: restano segnati finché non arrivano, anche se il collegamento cade.
    func download(_ items: [CardItem]) {
        for i in items {
            if wasReceived(i) {                  // eliminato dall'iPad e richiesto di nuovo
                ledger?.done.remove(i.ident); ledger?.done.remove(i.short); known.remove(i.ident)
            }
            ledger?.wanted.insert(i.ident); ledger?.skipped.remove(i.ident)
            attempts[i.ident] = nil
        }
        saveLedger()
        recover(recoverQueue + items)
    }

    /// Uno alla volta e in ordine di scatto; gli scatti nuovi intanto passano.
    private func recover(_ items: [CardItem]) {
        var seen = Set<String>()
        recoverQueue = items.filter { seen.insert($0.ident).inserted }.sorted(by: CardCheck.inOrder)
        guard recoverTask == nil else { return }
        recoverTask = Task { [weak self] in
            while let self, self.running, self.hasLink, self.catalogReady, !self.recoverQueue.isEmpty {
                let i = self.recoverQueue.removeFirst()
                if self.known.contains(i.ident) { continue }               // sta già arrivando, o è arrivato nel frattempo
                self.doneHandles.remove(i.handle)
                self.fetchObject(handle: i.handle, expect: i.ident)
                while self.fetchingHandles.contains(i.handle) { try? await Task.sleep(for: .seconds(0.2)) }
                try? await Task.sleep(for: .seconds(0.4))                  // lascia il tempo di chiedere se ci sono scatti nuovi
            }
            self?.recoverTask = nil
        }
    }

    fileprivate func handleEvent(_ code: UInt16, _ p1: UInt32, source: String) {
        let names: [UInt16: String] = [0x4002: "nuovo oggetto", 0x400D: "scatto completato", 0x4006: "impostazione cambiata",
                                       0xC101: "scatto nella memoria della camera", 0xC102: "scatto completato (Nikon)", 0x400A: "scheda cambiata", 0x4004: "scheda inserita"]
        if code == 0x4006 || code == 0xC104 { return }   // cambi di impostazioni: troppo rumore
        note(String(format: "evento 0x%04X %@ (0x%08X) · %@", code, names[code] ?? "", p1, source))
        if code == 0xC101 { fetchObject(handle: p1 == 0 ? 0xFFFF0001 : p1) }
        else if code == 0x4004 { rescan(after: 1) }      // scheda inserita a camera collegata
        else if code == 0x4002 { baseline?.insert(p1); fetchObject(handle: p1) }
    }

    /// Legge uno scatto dalla camera via PTP (dalla scheda o dalla memoria interna) e lo mette in coda per il Mac.
    /// onlySession: file trovato in un elenco, non annunciato dalla camera: si prende solo se è di questa sessione.
    /// expect: lo scatto che ci si aspetta di trovare a quel numero.
    fileprivate func fetchObject(handle: UInt32, onlySession: Bool = false, expect: String? = nil, tries: Int = 1) {
        guard hasLink, catalogReady, !fetchingHandles.contains(handle), !doneHandles.contains(handle) else { return }
        fetchingHandles.insert(handle)
        sendPTP(code: 0x1008, params: [handle], label: "info scatto", quiet: true) { ok, _, info in
            guard ok, let item = CardItem(handle: handle, info: info) else {
                // appena scattato la camera può essere occupata: si riprova, altrimenti lo scatto andrebbe perso
                self.fetchingHandles.remove(handle)
                guard self.hasLink else { return }                     // al ricollegamento lo trova il controllo della scheda
                if tries >= 5 { if handle < 0xFFFF0000 { self.rescan(after: 5) }; return }
                Task {
                    try? await Task.sleep(for: .seconds(0.7))
                    self.fetchObject(handle: handle, onlySession: onlySession, expect: expect, tries: tries + 1)
                }
                return
            }
            let name = item.name
            @MainActor func skip() { self.fetchingHandles.remove(handle); self.doneHandles.insert(handle) }
            if item.isFolder { skip(); return }
            if let expect, expect != item.ident { self.fetchingHandles.remove(handle); self.note("la camera ha rinumerato i file: ricontrollo la scheda"); self.rescan(); return }
            if self.known.contains(item.ident) { skip(); return }
            if !self.wanted(name) { self.note("salto \(name) (tipo non scelto)"); skip(); return }
            if onlySession, self.clockRead, let l = self.ledger, let t = self.time(item), t < l.since.addingTimeInterval(-1) {
                self.note("salto \(name): è di prima della sessione"); skip(); return
            }
            self.known.insert(item.ident); self.doneHandles.insert(handle)
            var shot = Shot(name: name); shot.state = "leggo dalla camera…"
            shot.mb = Double(item.size) / 1_048_576
            // scatto già visto ma senza RAW (camera staccata a metà): il nuovo tentativo tiene anteprima, stelle ed etichetta
            let olds = self.shots.filter { self.shotIdent[$0.id] == item.ident && self.savedFile[$0.id] == nil }
            if self.offlineDir != nil, let old = olds.first(where: { self.earlyPreview[$0.id] != nil }) {
                self.earlyJPEG[shot.id] = self.earlyJPEG[old.id]
                self.earlyPreview[shot.id] = self.earlyPreview[old.id]
                self.earlyMeta[shot.id] = self.earlyMeta[old.id]
                for o in olds { self.earlyPreview[o.id] = nil }
                self.shots.removeAll { s in olds.contains { $0.id == s.id } }
            }
            self.shots.insert(shot, at: 0)
            self.shotIdent[shot.id] = item.ident
            self.shotTime[shot.id] = self.time(item)
            Task { await self.readPartial(item, id: shot.id) }
        }
    }
    private var doneHandles = Set<UInt32>()

    /// Lettura a blocchi da 4 MB con GetPartialObject (0x101B); ogni blocco si riprova fino a 6 volte.
    /// Un RAW intero alla volta: le anteprime (primo blocco) passano sempre avanti
    private var rawBusy = false
    private var rawWaiters: [CheckedContinuation<Void, Never>] = []
    private func rawSlot() async {
        if !rawBusy { rawBusy = true; return }
        await withCheckedContinuation { rawWaiters.append($0) }
    }
    private func rawSlotDone() {
        if rawWaiters.isEmpty { rawBusy = false } else { rawWaiters.removeFirst().resume() }
    }

    /// Lo scatto non è arrivato: torna tra quelli mancanti, così il prossimo controllo della scheda lo riprende.
    private func giveUp(_ item: CardItem, id: UUID, _ why: String) {
        known.remove(item.ident); doneHandles.remove(item.handle)
        note("\(item.name): \(why)")
        guard hasLink, running else {
            update(id) { $0.state = "camera scollegata: lo riprendo appena torna" }
            return
        }
        let n = (attempts[item.ident] ?? 0) + 1
        attempts[item.ident] = n
        update(id) { $0.state = why + (n < 3 ? ", lo riprovo tra poco" : ": riprova da «Controlla la scheda»"); $0.failed = true }
        rescan(after: n < 3 ? 15 : 0)
    }

    private func readPartial(_ item: CardItem, id: UUID) async {
        let handle = item.handle, size = item.size, name = item.name
        // se l'app va in background a metà, iOS ci lascia ancora ~30 s per finire il file
        let bg = UIApplication.shared.beginBackgroundTask(withName: "scatto") {}
        // una cartella per scatto: due foto diverse possono avere lo stesso nome
        let folder = partDir.appendingPathComponent(id.uuidString, isDirectory: true)
        defer {
            fetchingHandles.remove(handle); UIApplication.shared.endBackgroundTask(bg)
            try? FileManager.default.removeItem(at: folder)
        }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let part = folder.appendingPathComponent(name)
        FileManager.default.createFile(atPath: part.path, contents: nil)
        var url = part
        guard let h = try? FileHandle(forWritingTo: part) else { giveUp(item, id: id, "non riesco a scrivere sull'iPad"); return }
        let t0 = Date(); let chunk: UInt32 = 4 << 20
        // invio al Mac in contemporanea alla lettura (solo se non ci sono altri invii in corso, per tenere l'ordine)
        var streamer: StreamUploader? = nil
        if !uploading, queue.isEmpty, let req = await uploadRequest(name: name, size: Int(size)), !uploading, queue.isEmpty {
            streamer = StreamUploader(request: req); uploading = true; inFlight = part
        }
        func drop(_ why: String) {
            if streamer != nil { streamer?.cancel(); uploading = false; inFlight = nil; pump() }
            try? h.close()
            giveUp(item, id: id, why)
        }
        var off: UInt32 = 0, fails = 0, waited = 0, hasSlot = false, gen = linkGen
        defer { if hasSlot { rawSlotDone() } }
        while off < size {
            // in Wi‑Fi il controllo della scheda dura pochi secondi se i RAW aspettano, minuti se gli si mettono in mezzo
            if off > 0, wifi != nil, scanTask != nil, running { try? await Task.sleep(for: .seconds(0.2)); continue }
            if off > 0 && !hasSlot {
                update(id) { $0.state = "anteprima pronta, RAW in coda…" }
                await rawSlot(); hasSlot = true
            }
            // se il collegamento cade (Wi‑Fi perso, cavo staccato, camera spenta) aspettiamo che torni, fino a 2 minuti.
            // Col cavo «tornata» vuol dire elenco della scheda già letto: prima la camera rifiuta le letture
            if (!hasLink || !catalogReady) && running {
                if waited == 0 { update(id) { $0.state = wifiMode ? "Wi‑Fi perso, aspetto che torni…" : "camera scollegata o spenta, aspetto che torni…" } }
                waited += 1
                if waited >= 120 { drop("la camera non è tornata"); return }
                try? await Task.sleep(for: .seconds(1)); continue
            }
            if gen != linkGen {
                // dopo un ricollegamento quel numero può indicare un'altra foto: si controlla, per non mescolare due file
                let g = linkGen
                let (ok, _, info) = await ptp(0x1008, [handle])
                if ok, let now = CardItem(handle: handle, info: info) {
                    if now.ident != item.ident { drop("la camera ha rinumerato i file"); return }
                    gen = g
                }
                // se non risponde si passa alla lettura solo dopo averlo verificato
                else {
                    fails += 1
                    if fails >= 6 { drop("la camera non risponde"); return }
                    try? await Task.sleep(for: .seconds(0.7)); continue
                }
            }
            let readGen = linkGen
            let (ok, rc, d) = await ptp(0x101B, [handle, off, min(chunk, size - off)])
            if ok, !d.isEmpty, readGen == linkGen {
                if off == 0 && ((instantOn && previewHere) || (instantMacOn && baseURL != nil)) { showInstantPreview(d, name: name, id: id) }
                if off == 0 && !previewHere { makeEarlyPreview(d, id: id) }
                do { try h.write(contentsOf: d) } catch { drop("non riesco a scrivere sull'iPad (spazio finito?)"); return }
                streamer?.write(d); off += UInt32(d.count); fails = 0; waited = 0
                let pct = Int(Double(off) / Double(max(size, 1)) * 100)
                update(id) { $0.state = "leggo dalla camera… \(pct)%" }
                continue
            }
            if !running { drop("camera spenta dall'app"); return }
            fails += 1
            note(String(format: "blocco di %@ non letto (0x%04X), tentativo %d", name, rc, fails))
            if fails >= 6, hasLink, catalogReady { drop(String(format: "la camera non ha dato il file (0x%04X)", rc)); return }
            try? await Task.sleep(for: .seconds(0.7))
        }
        try? h.close()
        // completo: esce dalla cartella provvisoria
        if offlineDir == nil {
            let dest = Self.unique(tmpDir, name)         // un altro scatto con lo stesso nome può essere ancora in coda
            if (try? FileManager.default.moveItem(at: part, to: dest)) != nil { url = dest; if inFlight == part { inFlight = dest } }
            else { drop("non riesco a scrivere sull'iPad (spazio finito?)"); return }
        }
        note(String(format: "%@ letto dalla camera in %.1f s", name, Date().timeIntervalSince(t0)))
        guard let st = streamer else { downloaded(url, id: id); return }
        fetchingHandles.remove(handle)          // la camera è di nuovo libera per lo scatto successivo
        update(id) { $0.state = "invio al Mac…" }
        let (ok, msg) = await st.finish()
        uploading = false; inFlight = nil
        if ok {
            retryStep = 0
            markDone(id)
            try? FileManager.default.removeItem(at: url)
            update(id) { s in s.state = String(format: "in Capture One come %@ · totale %.1f s dallo scatto", msg, Date().timeIntervalSince(s.start)) }
            note(String(format: "%@ arrivato sul Mac %.1f s dopo l'inizio della lettura", name, Date().timeIntervalSince(t0)))
        } else {
            note("invio in diretta non riuscito (\(msg)): lo rimando dal file")
            queue.insert((url, id), at: 0)
        }
        pump()
    }

    private func uploadRequest(name: String, size: Int) async -> URLRequest? {
        guard let base = baseURL else { return nil }
        var c = URLComponents(url: base.appendingPathComponent("tether/upload"), resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "name", value: name)]
        var req = URLRequest(url: c.url!)
        req.httpMethod = "POST"; req.timeoutInterval = 300
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.setValue(String(size), forHTTPHeaderField: "Content-Length")
        let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        if let pin = cookies.first(where: { $0.name == "c1pin" }) { req.setValue("c1pin=\(pin.value)", forHTTPHeaderField: "Cookie") }
        return req
    }
    private var fetchingHandles = Set<UInt32>() { didSet { refreshCamState() } }

    /// Scatto comandato dall'iPad (utile anche per capire se il collegamento funziona).
    func takePicture() {
        guard hasLink else { return }
        note("scatto dall'iPad…")
        // Nikon: scatto con salvataggio sulla scheda (0x9207); se non lo accetta, lo scatto PTP standard
        sendPTP(code: 0x9207, params: [0xFFFFFFFF, 0], label: "scatto dall'iPad (Nikon)") { ok in
            if !ok { self.sendPTP(code: 0x100E, params: [0, 0], label: "scatto dall'iPad (standard)") }
        }
    }

    private var ptpTransaction: UInt32 = 1000
    static func ptpMeaning(_ rc: UInt16) -> String {
        switch rc {
        case 0x2002: return "errore generico"
        case 0x2005: return "comando non supportato"
        case 0x2013: return "scheda non disponibile (manca, è piena, protetta o la camera scatta solo in memoria)"
        case 0x2019: return "camera occupata"
        case 0x201E: return "comando rifiutato in questo stato"
        case 0xA00B: return "messa a fuoco non riuscita"
        default: return "codice sconosciuto"
        }
    }
    private func sendPTP(code: UInt16, params: [UInt32], data: Data? = nil, label: String, done: ((Bool) -> Void)? = nil) {
        sendPTP(code: code, params: params, data: data, label: label, quiet: false) { ok, _, _ in done?(ok) }
    }
    private func sendPTP(code: UInt16, params: [UInt32], data out: Data? = nil, label: String, quiet: Bool, silentErrors: Bool = false, done: @escaping (Bool, UInt16, Data) -> Void) {
        if let w = wifi {
            Task { @MainActor in
                do {
                    let (rc, _, inData) = try await w.op(code, params, dataOut: out)
                    if rc == 0x2001 { if !quiet { self.note("\(label): fatto ✓") }; done(true, rc, inData) }
                    else { if !silentErrors { self.note(String(format: "\(label): la camera risponde 0x%04X – ", rc) + Self.ptpMeaning(rc)) }; done(false, rc, inData) }
                } catch {
                    if !silentErrors { self.note("\(label): errore \(error.localizedDescription)") }
                    self.wifiLost(w, error.localizedDescription)
                    done(false, 0, Data())
                }
            }
            return
        }
        guard let cam = camera else { done(false, 0, Data()); return }
        ptpTransaction += 1
        var d = Data()
        func put32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func put16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        put32(UInt32(12 + 4 * params.count)); put16(1); put16(code); put32(ptpTransaction)
        params.forEach(put32)
        cam.requestSendPTPCommand(d, outData: out) { [weak self] inData, resp, err in
            let rc: UInt16 = resp.count >= 8 ? UInt16(resp[6]) | UInt16(resp[7]) << 8 : 0
            Task { @MainActor in
                guard let self else { return }
                if let err { if !silentErrors { self.note("\(label): errore \(err.localizedDescription)") }; done(false, 0, inData) }
                else if rc == 0x2001 { if !quiet { self.note("\(label): fatto ✓") }; done(true, rc, inData) }
                else { if !silentErrors { self.note(String(format: "\(label): la camera risponde 0x%04X – ", rc) + Self.ptpMeaning(rc)) }; done(false, rc, inData) }
            }
        }
    }

    fileprivate func catalogDone(_ cam: ICCameraDevice) {
        catalogReady = true
        status = "Controllo cosa manca sulla scheda…"
        note("elenco letto: \(cam.mediaFiles?.count ?? 0) file sulla scheda")
        unlockShooting()
        startPolling()
    }

    fileprivate func itemsAdded(_ items: [ICCameraItem]) {
        guard catalogReady, baseline != nil else { return }      // i file vecchi li guarda il controllo della scheda
        for case let f as ICCameraFile in items {
            fetchObject(handle: f.ptpObjectHandle, onlySession: true)   // lettura diretta: il download di sistema fallisce con la Z8 (-9934)
        }
    }

    private func update(_ id: UUID, _ change: (inout Shot) -> Void) {
        guard let i = shots.firstIndex(where: { $0.id == id }) else { return }
        change(&shots[i])
        if instant?.id == id {
            instant?.state = shots[i].state
            if shots[i].state.hasPrefix("in Capture One") || shots[i].state.hasPrefix("salvato") { instant?.arrived = true }
        }
    }

    /// Cerca nel primo blocco del NEF il JPEG incorporato più grande (Z8: ~2 MB a piena risoluzione) e lo mostra.
    private func showInstantPreview(_ head: Data, name: String, id: UUID) {
        let toMac = instantMacOn, showHere = instantOn && previewHere, base = baseURL
        Task.detached(priority: .userInitiated) {
            guard let (jpeg, orient) = Self.embeddedPreview(head) else { return }
            // anche sul Mac, sopra Capture One, prima ancora di decodificarla qui
            if toMac, let base { Task { await Self.sendPreviewToMac(jpeg, raw: name, orient: orient, base: base) } }
            guard showHere,
                  let src = CGImageSourceCreateWithData(jpeg as CFData, nil),
                  let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                        kCGImageSourceThumbnailMaxPixelSize: 3000] as CFDictionary)
            else { return }
            let o: UIImage.Orientation = [3: .down, 6: .right, 8: .left][orient] ?? .up
            let img = UIImage(cgImage: cg, scale: 1, orientation: o)
            await MainActor.run {
                let st = self.shots.first { $0.id == id }?.state ?? ""
                self.instant = Instant(id: id, name: name, image: img, state: st)
            }
        }
    }

    private func makeEarlyPreview(_ head: Data, id: UUID) {
        Task.detached(priority: .userInitiated) {
            guard let (jpeg, orient) = Self.embeddedPreview(head), let img = OfflineStore.decode(jpeg, orient: orient, maxPixel: 1800) else { return }
            await MainActor.run {
                guard self.savedFile[id] == nil else { return }      // il RAW è già arrivato
                let again = self.earlyPreview[id] != nil             // ripresa di uno scatto già visto: «Segui» non ci torna sopra
                self.earlyJPEG[id] = (jpeg, orient)
                self.earlyPreview[id] = img
                if again { return }
                self.newestPreview = id
                // tiene in memoria solo le anteprime degli scatti ancora in arrivo, più le ultime 10
                if self.earlyPreview.count > 10 {
                    let keep = Set(self.incoming.map(\.id) + self.shots.prefix(10).map(\.id))
                    for k in self.earlyPreview.keys where !keep.contains(k) { self.earlyPreview[k] = nil }
                }
                if self.earlyPreview.count > 40 { self.earlyPreview = self.earlyPreview.filter { k, _ in self.incoming.contains { $0.id == k } } }
            }
        }
    }

    nonisolated static func sendPreviewToMac(_ jpeg: Data, raw: String, orient: Int, base: URL) async {
        var c = URLComponents(url: base.appendingPathComponent("tether/upload"), resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "name", value: "instantpreview.jpg"), URLQueryItem(name: "raw", value: raw), URLQueryItem(name: "o", value: String(orient))]
        var req = URLRequest(url: c.url!); req.httpMethod = "POST"; req.timeoutInterval = 10
        req.networkServiceType = .responsiveData
        let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        if let pin = cookies.first(where: { $0.name == "c1pin" }) { req.setValue("c1pin=\(pin.value)", forHTTPHeaderField: "Cookie") }
        _ = try? await URLSession.shared.upload(for: req, from: jpeg)
    }

    /// Lettura minima del TIFF/NEF: IFD0 e sotto-IFD, tag 0x201/0x202 (JPEG) e 0x112 (orientamento).
    nonisolated static func embeddedPreview(_ d: Data) -> (Data, Int)? {
        let b = [UInt8](d)
        guard b.count > 16 else { return nil }
        let le = b[0] == 0x49
        func u16(_ o: Int) -> Int { o + 1 < b.count ? (le ? Int(b[o]) | Int(b[o+1]) << 8 : Int(b[o]) << 8 | Int(b[o+1])) : 0 }
        func u32(_ o: Int) -> Int { o + 3 < b.count ? (le ? u16(o) | u16(o+2) << 16 : u16(o) << 16 | u16(o+2)) : 0 }
        var best: (Int, Int)? = nil, orient = 1
        func ifd(_ o: Int, depth: Int) {
            guard o > 0, o + 2 < b.count, depth < 3 else { return }
            let n = u16(o); var jo = 0, jl = 0
            for i in 0..<min(n, 200) {
                let p = o + 2 + 12 * i, tag = u16(p), type = u16(p + 2), count = u32(p + 4)
                let val = type == 3 && count == 1 ? u16(p + 8) : u32(p + 8)
                switch tag {
                case 0x201: jo = val
                case 0x202: jl = val
                case 0x112 where depth == 0: orient = val
                case 0x14A: for k in 0..<min(count, 8) { ifd(count == 1 ? val : u32(val + 4 * k), depth: depth + 1) }
                default: break
                }
            }
            if jo > 0, jl > 0, jo + jl <= b.count, jl > (best?.1 ?? 0) { best = (jo, jl) }
        }
        ifd(u32(4), depth: 0)
        guard let (o, l) = best, l > 20_000 else { return nil }
        return (d.subdata(in: o..<(o + l)), orient)
    }

    static func unique(_ dir: URL, _ name: String) -> URL {
        var u = dir.appendingPathComponent(name); var i = 1
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        while FileManager.default.fileExists(atPath: u.path) { u = dir.appendingPathComponent("\(base)-\(i).\(ext)"); i += 1 }
        return u
    }

    private func downloaded(_ url: URL, id: UUID) {
        if let dir = offlineDir {
            var dest = url
            if url.deletingLastPathComponent().standardizedFileURL != dir.standardizedFileURL {
                dest = Self.unique(dir, url.lastPathComponent)
                do { try FileManager.default.moveItem(at: url, to: dest) } catch {
                    if let i = shotIdent[id] { known.remove(i) }
                    note("\(url.lastPathComponent) non salvato: \(error.localizedDescription)")
                    update(id) { $0.state = "non salvato sull'iPad (spazio finito?): riprova da «Controlla la scheda»"; $0.failed = true }
                    return
                }
            }
            update(id) { $0.state = String(format: "salvato sull'iPad in %.1f s", Date().timeIntervalSince($0.start)) }
            savedFile[id] = dest.lastPathComponent
            onOfflineSaved?(dest, id)
            markDone(id)
            earlyPreview[id] = nil          // ora c'è il file vero: l'anteprima in memoria non serve più
            refreshSpace()
            return
        }
        update(id) { $0.state = String(format: "scaricato in %.1f s, in coda per il Mac", Date().timeIntervalSince($0.start)) }
        queue.append((url, id))
        pump()
    }

    private func pump() {
        guard !uploading, !queue.isEmpty, let base = baseURL else { return }
        let (file, id) = queue.removeFirst()
        uploading = true; inFlight = file
        update(id) { $0.state = "invio al Mac…" }
        Task {
            let t0 = Date()
            var ok = false, msg = ""
            do {
                var c = URLComponents(url: base.appendingPathComponent("tether/upload"), resolvingAgainstBaseURL: false)!
                c.queryItems = [URLQueryItem(name: "name", value: file.lastPathComponent)]
                var req = URLRequest(url: c.url!)
                req.httpMethod = "POST"
                req.timeoutInterval = 300
                req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
                // da fuori casa serve il cookie del PIN che la console ha già salvato
                let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
                if let pin = cookies.first(where: { $0.name == "c1pin" }) { req.setValue("c1pin=\(pin.value)", forHTTPHeaderField: "Cookie") }
                let (data, resp) = try await URLSession.shared.upload(for: req, fromFile: file)
                let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                ok = (resp as? HTTPURLResponse)?.statusCode == 200 && obj?["ok"] as? Bool == true
                msg = ok ? (obj?["name"] as? String ?? "") : (obj?["err"] as? String ?? "risposta \((resp as? HTTPURLResponse)?.statusCode ?? 0)")
            } catch { msg = error.localizedDescription }
            let secs = Date().timeIntervalSince(t0)
            await MainActor.run {
                if self.handedOff.remove(file) != nil && !ok {
                    // il file era già stato copiato nella sessione dell'iPad: niente nuovi tentativi verso il Mac
                    try? FileManager.default.removeItem(at: file)
                    self.update(id) { $0.state = "resta nella sessione dell'iPad" }
                } else if ok {
                    self.retryStep = 0
                    self.markDone(id)
                    try? FileManager.default.removeItem(at: file)
                    self.update(id) { s in s.state = String(format: "in Capture One come %@ · invio %.1f s · totale %.1f s", msg, secs, Date().timeIntervalSince(s.start)) }
                } else {
                    self.failedFiles.append((file, id))
                    let wait = self.retryDelays[min(self.retryStep, self.retryDelays.count - 1)]
                    self.update(id) { $0.state = "invio non riuscito (\(msg)): riprovo da solo tra \(Int(wait)) s"; $0.failed = true }
                    self.scheduleRetry(after: wait)
                }
                self.uploading = false; self.inFlight = nil
                self.pump()
            }
        }
    }

    private var failedFiles: [(URL, UUID)] = [] { didSet { refreshCamState() } }
    var hasFailed: Bool { !failedFiles.isEmpty }
    // Riprova automatica: aspetta sempre di più (2, 5, 10, poi 30 s) finché tutti i file non sono sul Mac.
    private let retryDelays: [TimeInterval] = [2, 5, 10, 30]
    private var retryStep = 0
    private var retryTask: Task<Void, Never>?
    private func scheduleRetry(after wait: TimeInterval) {
        guard retryTask == nil else { return }
        retryStep += 1
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard let self, !Task.isCancelled else { return }
            self.retryTask = nil
            self.retryFailed()
        }
    }
    func retryFailed() {
        retryTask?.cancel(); retryTask = nil
        for (_, id) in failedFiles { update(id) { $0.failed = false; $0.state = "di nuovo in coda" } }
        queue.append(contentsOf: failedFiles); failedFiles.removeAll(); pump()
    }
    /// File mandati al Mac mentre si passava alla sessione locale: copiati lì, alla fine dell'invio non si ritentano.
    private var handedOff = Set<URL>()

    /// «Prosegui sull'iPad»: gli scatti non ancora arrivati al Mac passano nella sessione locale, prima di quelli nuovi.
    /// Quello in invio proprio adesso viene copiato: se arriva anche al Mac, al sync il bridge lo riconosce
    /// (contenuto identico) e non ne fa un doppione. Restituisce i file messi nella sessione, nell'ordine di scatto.
    func handOverToLocal(_ dir: URL, session: OfflineSession) -> [(URL, Date)] {
        retryTask?.cancel(); retryTask = nil
        let fm = FileManager.default
        func born(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast }
        var out: [(Date, URL)] = []
        // il registro della sessione dell'iPad parte da quello del Mac: così riprende anche gli scatti non ancora letti dalla camera
        let key = Self.localKey(session.id)
        var led = LedgerStore.load(key) ?? {
            var l = ShotLedger(since: min(session.created, ledger?.since ?? session.created))
            l.lastUsed = ledger?.lastUsed ?? session.created
            return l
        }()
        let waiting = failedFiles + queue
        failedFiles.removeAll(); queue.removeAll()
        for (f, id) in waiting where fm.fileExists(atPath: f.path) {
            let when = shotTime[id] ?? born(f), dest = Self.unique(dir, f.lastPathComponent), short = Self.short(f)
            if (try? fm.moveItem(at: f, to: dest)) != nil {
                out.append((when, dest)); led.done.insert(shotIdent[id] ?? short)
                update(id) { $0.failed = false; $0.state = "spostato nella sessione dell'iPad" }
            }
        }
        // (se la camera non ha ancora finito di darlo è un pezzo di file: lo riprende il controllo della scheda)
        if let f = inFlight, f.deletingLastPathComponent().lastPathComponent == tmpDir.lastPathComponent, fm.fileExists(atPath: f.path) {
            let when = born(f), dest = Self.unique(dir, f.lastPathComponent)
            if (try? fm.copyItem(at: f, to: dest)) != nil { handedOff.insert(f); out.append((when, dest)); led.done.insert(Self.short(f)) }
        }
        // rimasti da una volta precedente (app chiusa senza rete)
        for f in (try? fm.contentsOfDirectory(at: tmpDir, includingPropertiesForKeys: [.creationDateKey])) ?? []
        where !f.lastPathComponent.hasPrefix(".") && f.lastPathComponent != inFlight?.lastPathComponent {
            let when = born(f), dest = Self.unique(dir, f.lastPathComponent), short = Self.short(f)
            if (try? fm.moveItem(at: f, to: dest)) != nil { out.append((when, dest)); led.done.insert(short) }
        }
        LedgerStore.save(led, key)
        if !out.isEmpty { note("\(out.count) scatti non ancora sul Mac passano nella sessione dell'iPad") }
        refreshCamState()
        return out.sorted { $0.0 < $1.0 }.map { ($0.1, $0.0) }     // in ordine di scatto
    }
    private static func short(_ f: URL) -> String {
        "\(f.lastPathComponent)|\((try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1)"
    }

    /// File rimasti da una volta precedente (app chiusa o rete assente): li rimette in coda.
    func resumeLeftovers() {
        var inQueue = Set((queue + failedFiles).map { $0.0.lastPathComponent })
        if let f = inFlight { inQueue.insert(f.lastPathComponent) }
        let files = ((try? FileManager.default.contentsOfDirectory(at: tmpDir, includingPropertiesForKeys: [.fileSizeKey])) ?? [])
            .filter { !$0.lastPathComponent.hasPrefix(".") && !inQueue.contains($0.lastPathComponent) }
        guard !files.isEmpty else { return }
        note("riprendo \(files.count) file rimasti da inviare")
        for f in files {
            var shot = Shot(name: f.lastPathComponent)
            shot.mb = Double((try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) / 1_048_576
            shot.state = "rimasto da prima, in coda per il Mac"
            shots.insert(shot, at: 0)
            shotIdent[shot.id] = Self.short(f)
            queue.append((f, shot.id))
        }
        pump()
    }
}

extension TetherManager: ICDeviceBrowserDelegate {
    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        Task { @MainActor in
            if let cam = device as? ICCameraDevice { self.cameraAdded(cam) } else { self.note("dispositivo non camera: \(device.name ?? "?")") }
        }
    }
    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        Task { @MainActor in
            self.note("scollegato: \(device.name ?? "?")")
            if device === self.camera { self.camera = nil; self.catalogReady = false; self.cameraName = ""; self.linkLostAt = Date(); self.linkGen += 1; self.status = "Camera scollegata: ricollegala col cavo" }
        }
    }
}

extension TetherManager: ICCameraDeviceDelegate {
    nonisolated func device(_ device: ICDevice, didOpenSessionWithError error: (any Error)?) {
        Task { @MainActor in
            if let error { self.status = "La camera non si è aperta: \(error.localizedDescription)"; self.note("apertura fallita: \(error.localizedDescription)") }
            else { self.status = "Leggo cosa c'è sulla scheda…"; self.note("collegamento aperto") }
        }
    }
    nonisolated func device(_ device: ICDevice, didCloseSessionWithError error: (any Error)?) {
        Task { @MainActor in self.note("collegamento chiuso\(error.map { ": \($0.localizedDescription)" } ?? "")") }
    }
    nonisolated func didRemove(_ device: ICDevice) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {
        Task { @MainActor in self.itemsAdded(items) }
    }
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: (any Error)?) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: (any Error)?) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
    nonisolated func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {
        let code = eventData.count >= 8 ? UInt16(eventData[6]) | UInt16(eventData[7]) << 8 : 0
        let p1: UInt32 = eventData.count >= 16 ? eventData[12..<16].enumerated().reduce(0) { $0 | UInt32($1.element) << (8 * UInt32($1.offset)) } : 0
        Task { @MainActor in self.handleEvent(code, p1, source: "dalla camera") }
    }
    nonisolated func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {
        Task { @MainActor in self.catalogDone(device) }
    }
    nonisolated func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {
        Task { @MainActor in self.note("la camera ora permette l'accesso") }
    }
    nonisolated func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {
        Task { @MainActor in self.note("la camera blocca l'accesso (sbloccala o cambia modalità USB)") }
    }
}

/// Schermata di prova: stato, scatti arrivati con i tempi, eventi della camera.
struct TetherView: View {
    @ObservedObject var tether: TetherManager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Collegamento", selection: $tether.wifiMode) {
                        Label("Cavo USB‑C", systemImage: "cable.connector").tag(false)
                        Label("Wi‑Fi", systemImage: "wifi").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: tether.wifiMode) { _, _ in if tether.running { tether.stop(); tether.start() } }
                    HStack(spacing: 14) {
                        Image(systemName: tether.catalogReady ? "camera.fill" : (tether.wifiMode ? "wifi" : "cable.connector"))
                            .font(.title).foregroundStyle(tether.catalogReady ? .green : .orange)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(tether.cameraName.isEmpty ? "Nessuna camera" : tether.cameraName).font(.headline)
                            Text(tether.status).font(.callout).foregroundStyle(.secondary)
                        }
                    }.padding(.vertical, 4)
                    NavigationLink { CardCheckView(tether: tether) } label: {
                        HStack {
                            Label("Controlla la scheda", systemImage: "sdcard")
                            Spacer()
                            if tether.scanning != nil { ProgressView() }
                            else if !tether.cardMissing.isEmpty { Text("\(tether.cardMissing.count) mancanti").foregroundStyle(.orange) }
                            else if tether.lastCheck != nil { Text("non manca niente").foregroundStyle(.secondary) }
                        }
                    }
                    HStack {
                        Image(systemName: "internaldrive").foregroundStyle(tether.freeShots < 300 ? .orange : .secondary)
                        Text(String(format: "Spazio sull'iPad: %.0f GB · circa %d scatti", tether.freeGB, tether.freeShots))
                        Spacer()
                        if tether.queuedCount > 0 { Text("in coda: \(tether.queuedCount)").foregroundStyle(.orange) }
                    }.font(.callout)
                    Toggle("Manda anche i JPEG/HEIF", isOn: $tether.sendJPEG)
                    Toggle("Anteprima immediata sull'iPad", isOn: $tether.instantOn)
                    if tether.offlineDir == nil { Toggle("Anteprima immediata anche sul Mac", isOn: $tether.instantMacOn) }
                    if !tether.cameraName.isEmpty {
                        Button("Sblocca lo scatto dalla camera") { tether.unlockShooting() }
                        Button("Scatta dall'iPad") { tether.takePicture() }
                    }
                    if tether.hasFailed { Button("Riprova ora (altrimenti riprova da solo)") { tether.retryFailed() } }
                    if tether.wifiMode {
                        NavigationLink("Abbina la camera in Wi‑Fi, prova velocità") {
                            WiFiCamTestView()
                                .onAppear { tether.wifiPaused = true }
                                .onDisappear { tether.wifiPaused = false }
                        }
                    }
                } footer: {
                    Text("A ogni collegamento gli scatti fatti durante la sessione e non ancora arrivati si scaricano da soli, in ordine di scatto. "
                         + (tether.wifiMode
                          ? "Sulla Z8: Rete › Connetti al computer, tipo «Controllo camera», con la connessione diretta attiva; l'iPad sulla rete Wi‑Fi della camera. La prima volta abbina la camera. In Wi‑Fi (circa 2 MB/s) arriva subito l'anteprima, il RAW segue in coda. "
                          : "Sulla Z8: menu Rete › USB › MTP/PTP. ")
                         + (tether.offlineDir == nil ? "Gli scatti vanno nella cartella Capture della sessione aperta in Capture One."
                            : "Sessione offline: gli scatti restano sull'iPad e vanno al Mac quando premi «Sincronizza»."))
                }
                Section("Scatti") {
                    if tether.shots.isEmpty { Text("Ancora nessuno scatto").foregroundStyle(.secondary) }
                    ForEach(tether.shots) { s in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack { Text(s.name).font(.body.monospaced()); Spacer(); Text(String(format: "%.1f MB", s.mb)).foregroundStyle(.secondary) }
                            Text(s.state).font(.caption).foregroundStyle(s.failed ? .red : .secondary)
                        }
                    }
                }
                Section("Eventi della camera") {
                    ForEach(Array(tether.events.enumerated()), id: \.offset) { _, e in Text(e).font(.caption.monospaced()) }
                }
            }
            .navigationTitle("Camera su iPad")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(tether.running ? "Spegni" : "Accendi") { tether.running ? tether.stop() : tether.start() }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Chiudi") { dismiss() } }
            }
        }
        .onAppear { if !tether.running { tether.start() } }
    }
}


/// Invio HTTP che parte subito e riceve i dati man mano che arrivano dalla camera.
final class StreamUploader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let input: InputStream, output: OutputStream
    private let writeQ = DispatchQueue(label: "tether.stream")
    private let lock = NSLock()
    private var session: URLSession!
    private var task: URLSessionUploadTask?
    private var body = Data(), status = 0
    private var result: (Bool, String)?
    private var waiter: CheckedContinuation<(Bool, String), Never>?
    private var gaveStream = false

    init(request: URLRequest) {
        var i: InputStream?, o: OutputStream?
        Stream.getBoundStreams(withBufferSize: 1 << 20, inputStream: &i, outputStream: &o)
        input = i!; output = o!
        super.init()
        output.open()
        session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        task = session.uploadTask(withStreamedRequest: request)
        task?.resume()
    }
    func write(_ d: Data) {
        writeQ.async { [output] in
            d.withUnsafeBytes { raw in
                guard let p = raw.bindMemory(to: UInt8.self).baseAddress else { return }
                var off = 0
                while off < d.count { let n = output.write(p + off, maxLength: d.count - off); if n <= 0 { return }; off += n }
            }
        }
    }
    func cancel() { task?.cancel(); writeQ.async { self.output.close() } }
    func finish() async -> (Bool, String) {
        writeQ.async { self.output.close() }
        return await withCheckedContinuation { k in
            lock.lock(); defer { lock.unlock() }
            if let r = result { k.resume(returning: r) } else { waiter = k }
        }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, needNewBodyStream completionHandler: @escaping (InputStream?) -> Void) {
        lock.lock(); let first = !gaveStream; gaveStream = true; lock.unlock()
        completionHandler(first ? input : nil)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock(); body.append(data); lock.unlock()
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let code = (task.response as? HTTPURLResponse)?.statusCode ?? 0
        lock.lock()
        let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        let ok = error == nil && code == 200 && obj?["ok"] as? Bool == true
        let r: (Bool, String) = ok ? (true, obj?["name"] as? String ?? "") : (false, error?.localizedDescription ?? (obj?["err"] as? String ?? "risposta \(code)"))
        result = r; let w = waiter; waiter = nil
        lock.unlock()
        w?.resume(returning: r)
        session.finishTasksAndInvalidate()
    }
}

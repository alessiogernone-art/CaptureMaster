import Foundation
import Network

/// Collegamento via cavo col Mac. Col cavo non c'è una rete: è il bridge che, tramite il canale USB di macOS,
/// apre connessioni verso questa app (porta 8790) e le tiene pronte. Per usarle l'app apre una porta locale
/// (127.0.0.1:8789): ogni richiesta che arriva lì viaggia su una di quelle connessioni fino al bridge.
final class UsbLink: ObservableObject, @unchecked Sendable {
    static let shared = UsbLink()
    static let localURL = URL(string: "http://127.0.0.1:8789")!

    /// true quando il Mac è collegato col cavo e ha connessioni pronte
    @Published private(set) var ready = false

    private let q = DispatchQueue(label: "usblink")
    private var fromMac: NWListener?
    private var local: NWListener?
    private var idle: [NWConnection] = []        // solo su q
    private var waiting: [NWConnection] = []     // richieste locali in attesa di una connessione dal Mac (solo su q)

    func start() {
        guard fromMac == nil else { return }
        // connessioni aperte dal Mac attraverso il cavo
        let p = NWParameters.tcp
        p.allowLocalEndpointReuse = true
        if let l = try? NWListener(using: p, on: 8790) {
            l.newConnectionHandler = { [weak self] c in self?.addTunnel(c) }
            l.start(queue: q)
            fromMac = l
        }
        // porta locale usata dal sync
        let lp = NWParameters.tcp
        lp.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: 8789)
        lp.allowLocalEndpointReuse = true
        if let l = try? NWListener(using: lp) {
            l.newConnectionHandler = { [weak self] c in self?.request(c) }
            l.start(queue: q)
            local = l
        }
    }

    private func addTunnel(_ c: NWConnection) {
        c.stateUpdateHandler = { [weak self] s in
            guard let self else { return }
            switch s {
            case .failed, .cancelled:
                self.q.async { self.idle.removeAll { $0 === c }; self.publishOnQ() }
            default: break
            }
        }
        q.async {
            c.start(queue: self.q)
            if let w = self.waiting.first { self.waiting.removeFirst(); self.pair(w, c) }
            else { self.idle.append(c); self.publishOnQ() }
        }
    }

    private func publishOnQ() {
        let r = !idle.isEmpty
        DispatchQueue.main.async { if self.ready != r { self.ready = r } }
    }

    private func request(_ c: NWConnection) {
        c.start(queue: q)
        if let t = idle.first {
            idle.removeFirst(); publishOnQ(); pair(c, t)
        } else {
            waiting.append(c)
            q.asyncAfter(deadline: .now() + 5) { [weak self] in        // nessun Mac col cavo: la richiesta fallisce
                guard let self, let i = self.waiting.firstIndex(where: { $0 === c }) else { return }
                self.waiting.remove(at: i); c.cancel()
            }
        }
    }

    private func pair(_ a: NWConnection, _ b: NWConnection) {
        var closed = false
        func close() { if closed { return }; closed = true; a.cancel(); b.cancel() }
        a.stateUpdateHandler = { s in if case .failed = s { close() } }
        b.stateUpdateHandler = { s in if case .failed = s { close() } }
        pipe(a, b, close)
        pipe(b, a, close)
    }

    /// Copia i byte continuando a leggere mentre i blocchi precedenti partono (fino a 4 MB in viaggio):
    /// aspettando la conferma di ogni blocco il cavo resterebbe fermo a ogni giro.
    private func pipe(_ from: NWConnection, _ to: NWConnection, _ close: @escaping () -> Void) {
        let limit = 4 << 20
        var flying = 0, paused = false      // solo su q
        func read() {
            from.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, done, err in
                if let data, !data.isEmpty {
                    flying += data.count
                    to.send(content: data, completion: .contentProcessed { e in
                        flying -= data.count
                        if e != nil { close(); return }
                        if paused, flying < limit { paused = false; read() }
                    })
                }
                if done || err != nil {
                    to.send(content: nil, isComplete: true, completion: .contentProcessed { _ in
                        self?.q.asyncAfter(deadline: .now() + 1) { close() }
                    })
                } else if flying < limit { read() } else { paused = true }
            }
        }
        read()
    }
}

import Foundation
import Network

/// Collegamento diretto iPad–Mac sul Wi‑Fi tra dispositivi Apple (lo stesso che usa AirDrop):
/// niente router né hotspot in mezzo, quindi ogni scatto viaggia in aria una volta sola.
///
/// La console e gli invii non cambiano: l'app apre due porte locali (8787 pagina, 8788 tempo reale)
/// e ogni collegamento che arriva lì viene girato al bridge del Mac sul canale diretto.
final class PeerLink: @unchecked Sendable {
    static let localURL = URL(string: "http://127.0.0.1:8787")!

    let macName: String
    private let q = DispatchQueue(label: "peerlink")
    private var listeners: [NWListener] = []
    private var open: [ObjectIdentifier: NWConnection] = [:]
    /// stato da mostrare (ultima cosa successa sul canale diretto)
    var onStatus: ((String) -> Void)?

    init(macName: String) { self.macName = macName }

    /// Il Mac visto sull'interfaccia diretta (awdl), per tipo di servizio
    private var direct: [String: (NWEndpoint, NWInterface)] = [:]
    private var browsers: [NWBrowser] = []
    private var anyPath: [String: NWEndpoint] = [:]

    func start() throws {
        stop()
        for t in ["_c1console._tcp", "_c1consolews._tcp"] { browse(t) }
        listeners = [try listen(local: 8787, serviceType: "_c1console._tcp"),
                     try listen(local: 8788, serviceType: "_c1consolews._tcp")]
    }

    func stop() {
        listeners.forEach { $0.cancel() }; listeners = []
        browsers.forEach { $0.cancel() }; browsers = []
        q.async { self.open.values.forEach { $0.cancel() }; self.open = [:] }
    }

    /// Cerca il Mac anche sul Wi‑Fi tra dispositivi; teniamo da parte il risultato che passa da awdl.
    private func browse(_ type: String) {
        let p = NWParameters.tcp
        p.includePeerToPeer = true
        let b = NWBrowser(for: .bonjour(type: type, domain: nil), using: p)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self else { return }
            for r in results {
                guard case let .service(name, _, _, _) = r.endpoint, name == self.macName else { continue }
                self.anyPath[type] = r.endpoint
                if let i = r.interfaces.first(where: { $0.name.hasPrefix("awdl") || $0.name.hasPrefix("llw") }) {
                    if self.direct[type] == nil, type == "_c1console._tcp" { self.onStatus?("Mac trovato in diretta (\(i.name))") }
                    self.direct[type] = (r.endpoint, i)
                }
            }
        }
        b.start(queue: q)
        browsers.append(b)
    }

    private func parameters(on iface: NWInterface?) -> NWParameters {
        let p = NWParameters.tcp
        p.includePeerToPeer = true
        if let iface { p.requiredInterface = iface }
        if let tcp = p.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options { tcp.noDelay = true }
        return p
    }

    private func listen(local port: UInt16, serviceType: String) throws -> NWListener {
        let p = NWParameters.tcp
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        p.allowLocalEndpointReuse = true
        let l = try NWListener(using: p)
        l.newConnectionHandler = { [weak self] inbound in self?.forward(inbound, serviceType: serviceType) }
        l.stateUpdateHandler = { [weak self] s in
            if case .failed(let e) = s { self?.onStatus?("porta locale \(port) non disponibile: \(e)") }
        }
        l.start(queue: q)
        return l
    }

    private func forward(_ inbound: NWConnection, serviceType: String, waited: Int = 0) {
        // in diretta se il Mac è già stato visto su awdl; altrimenti riproviamo ogni 0,1 s per 3 s, poi va bene qualsiasi strada
        if direct[serviceType] == nil && waited < 30 {
            q.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.forward(inbound, serviceType: serviceType, waited: waited + 1) }
            return
        }
        let outbound: NWConnection
        if let (ep, iface) = direct[serviceType] {
            outbound = NWConnection(to: ep, using: parameters(on: iface))
        } else {
            onStatus?("collegamento diretto non disponibile: uso la rete")
            outbound = NWConnection(to: anyPath[serviceType] ?? .service(name: macName, type: serviceType, domain: "local.", interface: nil), using: parameters(on: nil))
        }
        let a = ObjectIdentifier(inbound), b = ObjectIdentifier(outbound)
        open[a] = inbound; open[b] = outbound
        func close() {
            inbound.cancel(); outbound.cancel()
            open[a] = nil; open[b] = nil
        }
        outbound.stateUpdateHandler = { [weak self] s in
            switch s {
            case .ready:
                let via = outbound.currentPath?.availableInterfaces.first?.name ?? "?"
                self?.onStatus?(via.hasPrefix("awdl") || via.hasPrefix("llw") ? "collegato in diretta (\(via))" : "collegato tramite la rete (\(via))")
                self?.pipe(inbound, outbound, close)
                self?.pipe(outbound, inbound, close)
            case .waiting(let e):
                self?.onStatus?("cerco il Mac in diretta… (\(e.localizedDescription))")
            case .failed, .cancelled: close()
            default: break
            }
        }
        inbound.stateUpdateHandler = { s in if case .failed = s { close() } }
        inbound.start(queue: q)
        outbound.start(queue: q)
        // niente rotellina infinita: se in 8 s non si collega, chiudiamo e la console mostra l'errore
        q.asyncAfter(deadline: .now() + 8) { [weak self] in
            if outbound.state != .ready { self?.onStatus?("il Mac non risponde sul collegamento diretto"); close() }
        }
    }

    /// Copia i byte da una connessione all'altra. Quando un lato chiude (es. il bridge dopo una risposta HTTP)
    /// lo diciamo all'altro e chiudiamo la coppia poco dopo.
    private func pipe(_ from: NWConnection, _ to: NWConnection, _ close: @escaping () -> Void) {
        from.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, done, err in
            let finished = done || err != nil
            let next: () -> Void = {
                if finished {
                    to.send(content: nil, isComplete: true, completion: .contentProcessed { _ in })
                    self?.q.asyncAfter(deadline: .now() + 1) { close() }
                } else { self?.pipe(from, to, close) }
            }
            if let data, !data.isEmpty {
                to.send(content: data, completion: .contentProcessed { e in if e != nil { close() } else { next() } })
            } else { next() }
        }
    }
}

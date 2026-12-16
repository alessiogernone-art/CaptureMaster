import Foundation
import Network

/// Un Mac con il bridge C1 Console.
struct MacEntry: Identifiable, Hashable {
    var id: String { name }
    let name: String
    var url: URL?          // nil finché l'indirizzo non è risolto
}

/// Cerca i bridge annunciati con Bonjour (_c1console._tcp) e ne ricava l'indirizzo IPv4.
@MainActor
final class Discovery: ObservableObject {
    @Published private(set) var macs: [MacEntry] = []
    @Published private(set) var searching = false
    private var browser: NWBrowser?
    private var resolving: [String: NWConnection] = [:]

    func start() {
        stop()
        searching = true
        let p = NWParameters.tcp
        p.includePeerToPeer = true      // trova il Mac anche col solo collegamento diretto, senza rete in comune
        let b = NWBrowser(for: .bonjour(type: "_c1console._tcp", domain: nil), using: p)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor in self?.update(results) }
        }
        b.stateUpdateHandler = { [weak self] state in
            if case .failed = state { Task { @MainActor in self?.searching = false } }
        }
        b.start(queue: .main)
        browser = b
    }

    func stop() {
        browser?.cancel(); browser = nil
        resolving.values.forEach { $0.cancel() }; resolving = [:]
        searching = false
    }

    private func update(_ results: Set<NWBrowser.Result>) {
        var next: [MacEntry] = []
        for r in results {
            guard case let .service(name, _, _, _) = r.endpoint else { continue }
            let known = macs.first { $0.name == name }
            next.append(MacEntry(name: name, url: known?.url))
            if known?.url == nil { resolve(name: name, endpoint: r.endpoint) }
        }
        macs = next.sorted { $0.name < $1.name }
    }

    /// Bonjour dà solo il nome del servizio: una connessione di prova rivela IP e porta.
    private func resolve(name: String, endpoint: NWEndpoint) {
        guard resolving[name] == nil else { return }
        let params = NWParameters.tcp
        if let ip = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options { ip.version = .v4 }
        let c = NWConnection(to: endpoint, using: params)
        resolving[name] = c
        c.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                var url: URL?
                if case let .hostPort(host, port)? = c.currentPath?.remoteEndpoint {
                    var h = "\(host)"
                    if let pct = h.firstIndex(of: "%") { h = String(h[..<pct]) }   // via l'interfaccia (es. %en0)
                    url = URL(string: "http://\(h):\(port.rawValue)")
                }
                c.cancel()
                Task { @MainActor in self?.resolved(name, url) }
            case .failed, .cancelled:
                Task { @MainActor in self?.resolving[name] = nil }
            default: break
            }
        }
        c.start(queue: .main)
    }

    private func resolved(_ name: String, _ url: URL?) {
        resolving[name] = nil
        if let i = macs.firstIndex(where: { $0.name == name }) { macs[i].url = url }
    }
}

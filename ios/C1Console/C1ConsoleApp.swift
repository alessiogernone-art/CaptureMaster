import SwiftUI

@main
struct C1ConsoleApp: App {
    @StateObject private var state = AppState()
    init() { UsbLink.shared.start() }      // il Mac col cavo può collegarsi in qualsiasi momento
    var body: some Scene {
        WindowGroup {
            RootView().environmentObject(state).preferredColorScheme(.dark)
        }
    }
}

/// Quale Mac usare, ricordato tra un avvio e l'altro.
@MainActor
final class AppState: ObservableObject {
    @Published var current: URL?
    @Published var currentName: String = ""
    /// true quando l'utente ha scelto "Cambia Mac": niente collegamento automatico.
    @Published var manualPick = false

    private let d = UserDefaults.standard
    var lastURL: URL? { d.string(forKey: "lastURL").flatMap(URL.init(string:)) }
    var lastName: String { d.string(forKey: "lastName") ?? "" }
    var manualHosts: [String] {
        get { d.stringArray(forKey: "manualHosts") ?? [] }
        set { d.set(newValue, forKey: "manualHosts") }
    }

    @Published var direct = false
    @Published var directStatus = ""
    private var link: PeerLink?
    var lastDirect: Bool { d.bool(forKey: "lastDirect") }

    func connect(_ url: URL, name: String) {
        link?.stop(); link = nil; direct = false
        d.set(url.absoluteString, forKey: "lastURL"); d.set(name, forKey: "lastName"); d.set(false, forKey: "lastDirect")
        currentName = name; current = url; manualPick = false
    }
    /// Collegamento diretto col Mac (Wi‑Fi tra dispositivi Apple, come AirDrop): funziona anche senza rete.
    func connectDirect(name: String) {
        link?.stop()
        let l = PeerLink(macName: name)
        l.onStatus = { [weak self] s in Task { @MainActor in self?.directStatus = s } }
        do { try l.start() } catch { directStatus = "non riesco ad aprire il collegamento diretto: \(error.localizedDescription)"; return }
        link = l; direct = true
        d.set(name, forKey: "lastName"); d.set(true, forKey: "lastDirect")
        currentName = name; current = PeerLink.localURL; manualPick = false
    }
    func disconnect() { link?.stop(); link = nil; direct = false; current = nil; manualPick = true }

    /// Accetta "192.168.1.112", "mac.local", "100.64.1.2:8787" o un URL completo.
    static func url(fromTyped s: String) -> URL? {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        if !t.contains("://") { t = "http://" + t }
        guard var c = URLComponents(string: t), c.host != nil else { return nil }
        if c.port == nil { c.port = 8787 }
        c.path = ""
        return c.url
    }
}

struct RootView: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        Group {
            if let url = state.current { ConsoleView(url: url).id(url) }
            else { ConnectView() }
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
    }
}

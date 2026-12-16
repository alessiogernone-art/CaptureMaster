import Cocoa
import ServiceManagement

// MARK: - App per la barra dei menu
// Quando il bridge gira come "CaptureMaster Bridge.app": icona nella barra dei menu con stato, indirizzi e PIN,
// registro su file, avvio all'accesso (agente di launchd: se il bridge si chiude per errore, macOS lo riavvia).

let runningAsApp = Bundle.main.bundlePath.hasSuffix(".app")
let logFileURL = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Logs/CaptureMaster Bridge.log")
private let agentPlist = "it.gernone.capturemaster.bridge.plist"

/// Nell'app non c'è un terminale: i messaggi vanno nel registro (che si azzera oltre i 5 MB).
func redirectLogToFile() {
    let fm = FileManager.default
    if let size = (try? fm.attributesOfItem(atPath: logFileURL.path))?[.size] as? Int, size > 5 << 20 {
        try? fm.removeItem(at: logFileURL)
    }
    freopen(logFileURL.path, "a", stdout)
    freopen(logFileURL.path, "a", stderr)
}

/// Un altro bridge risponde già sulla porta 8787 (l'app aperta due volte, o il bridge avviato dal terminale)?
func bridgeAlreadyRunning() -> Bool {
    // avviate nello stesso istante (macOS e lo script di installazione): resta la prima, altrimenti si chiuderebbero a vicenda.
    // Una copia già attiva da prima si riconosce comunque dalla porta occupata, qui sotto.
    let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "-")
        .filter { $0.processIdentifier < ProcessInfo.processInfo.processIdentifier }
    if runningAsApp && !others.isEmpty { return true }
    let s = socket(AF_INET, SOCK_STREAM, 0); defer { close(s) }
    var a = sockaddr_in(); a.sin_family = sa_family_t(AF_INET); a.sin_port = in_port_t(UInt16(httpPort.rawValue).bigEndian)
    a.sin_addr.s_addr = inet_addr("127.0.0.1")
    return withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } } == 0
}

final class MenuBar: NSObject, NSMenuDelegate {
    static let shared = MenuBar()
    private var item: NSStatusItem!
    private var ipads = 0

    func install() {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let img = NSImage(systemSymbolName: "camera.aperture", accessibilityDescription: "CaptureMaster Bridge")
        img?.isTemplate = true
        item.button?.image = img
        let m = NSMenu(); m.delegate = self; m.autoenablesItems = false
        item.menu = m
        // l'icona è piena quando un iPad è collegato, sbiadita quando no
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refreshCount() }
        refreshCount()
        askPermissions()
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            guard let self, runningAsApp else { return }
            let ok = AXIsProcessTrusted() && CGPreflightScreenCaptureAccess()
            self.item.button?.image = NSImage(systemSymbolName: ok ? "camera.aperture" : "exclamationmark.triangle", accessibilityDescription: "CaptureMaster Bridge")
            self.item.button?.image?.isTemplate = true
        }
        if runningAsApp && !UserDefaults.standard.bool(forKey: "loginOffered") {
            UserDefaults.standard.set(true, forKey: "loginOffered")
            setLaunchAtLogin(true)
        }
    }

    private func refreshCount() {
        netQ.async {
            let n = clients.count
            DispatchQueue.main.async { self.ipads = n; self.item.button?.appearsDisabled = n == 0 }
        }
    }

    func menuNeedsUpdate(_ m: NSMenu) {
        m.removeAllItems()
        func add(_ title: String, _ action: Selector? = nil, key: String = "", rep: Any? = nil, enabled: Bool = true) {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.target = self; i.representedObject = rep; i.isEnabled = enabled && action != nil
            m.addItem(i)
        }
        add("CaptureMaster Bridge", enabled: false)
        add(isRunning() ? "● Capture One aperto" : "○ Capture One non aperto", enabled: false)
        add(ipads == 0 ? "Nessun iPad collegato" : ipads == 1 ? "1 iPad collegato" : "\(ipads) iPad collegati", enabled: false)
        if !AXIsProcessTrusted() { add("⚠︎ Manca il permesso Accessibilità (zoom, anteprima sul Mac)…", #selector(openAXSettings)) }
        if !CGPreflightScreenCaptureAccess() { add("⚠︎ Manca il permesso Registrazione schermo (anteprima dal vivo)…", #selector(openScreenSettings)) }
        m.addItem(.separator())
        for ip in lanAddresses() {
            let parts = ip.components(separatedBy: "   ")
            let url = "http://\(parts[0]):\(httpPort)"
            add((parts.count > 1 ? "Tailscale: " : "In rete: ") + url, #selector(copyText(_:)), rep: url)
        }
        if pinDisabled { add("⚠︎ Senza PIN: entra chiunque sia in rete", enabled: false) }
        else { add("PIN: \(accessPIN)", #selector(copyText(_:)), rep: accessPIN) }
        add("(clic su una riga per copiarla)", enabled: false)
        m.addItem(.separator())
        add("Apri la console nel browser", #selector(openConsole))
        add("Mostra il registro", #selector(openLog))
        let pin = NSMenuItem(title: "Chiedi il PIN", action: #selector(togglePIN), keyEquivalent: "")
        pin.target = self; pin.state = pinDisabled ? .off : .on
        m.addItem(pin)
        let login = NSMenuItem(title: "Avvia all'accesso", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self; login.state = launchAtLoginEnabled ? .on : .off
        login.isEnabled = runningAsApp
        m.addItem(login)
        m.addItem(.separator())
        add("Esci da CaptureMaster Bridge", #selector(quit), key: "q")
    }

    @objc private func copyText(_ i: NSMenuItem) {
        guard let s = i.representedObject as? String else { return }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s, forType: .string)
    }
    @objc private func openAXSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
    @objc private func openScreenSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }
    /// Al primo avvio dell'app macOS chiede i permessi (e la mette negli elenchi di Impostazioni di Sistema).
    func askPermissions() {
        guard runningAsApp else { return }
        if !AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary) {
            log("manca il permesso Accessibilità: Impostazioni di Sistema › Privacy e sicurezza › Accessibilità")
        }
        if !CGPreflightScreenCaptureAccess() {
            CGRequestScreenCaptureAccess()
            log("manca il permesso Registrazione schermo: Impostazioni di Sistema › Privacy e sicurezza › Registrazione schermo")
        }
        // l'icona avvisa finché manca qualcosa
        item.button?.image = NSImage(systemSymbolName: AXIsProcessTrusted() && CGPreflightScreenCaptureAccess() ? "camera.aperture" : "exclamationmark.triangle",
                                     accessibilityDescription: "CaptureMaster Bridge")
        item.button?.image?.isTemplate = true
    }

    @objc private func openConsole() { NSWorkspace.shared.open(URL(string: "http://localhost:\(httpPort)")!) }
    @objc private func openLog() { NSWorkspace.shared.open(logFileURL) }
    @objc private func togglePIN() { setPinRequired(pinDisabled) }
    @objc private func toggleLogin() { setLaunchAtLogin(!launchAtLoginEnabled) }
    @objc private func quit() { log("chiuso dal menu"); exit(0) }   // uscita normale: launchd non lo riavvia

    private var launchAtLoginEnabled: Bool { SMAppService.agent(plistName: agentPlist).status == .enabled }
    private func setLaunchAtLogin(_ on: Bool) {
        let s = SMAppService.agent(plistName: agentPlist)
        do {
            if on { try s.register() } else { try s.unregister() }
            log(on ? "avvio all'accesso attivato" : "avvio all'accesso disattivato")
        } catch {
            log("avvio all'accesso: \(error.localizedDescription)")
        }
        if s.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }
}

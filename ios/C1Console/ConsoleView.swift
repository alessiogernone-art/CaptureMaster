import SwiftUI
import WebKit
import Photos
import UniformTypeIdentifiers

/// La console vera e propria: la stessa interfaccia web servita dal bridge, a schermo intero.
struct ConsoleView: View {
    let url: URL
    @EnvironmentObject var state: AppState
    @State private var failed: String?
    @State private var loading = true
    @State private var showMenu = false
    @State private var reloadToken = 0
    @State private var showTether = false
    @StateObject private var tether = TetherManager()
    @State private var awakeKey = "console-" + UUID().uuidString
    @State private var askNewSession = false
    @State private var creatingLocal = false
    @State private var openedLocal: OfflineSession?
    @State private var askContinue = false
    @State private var continueError: String?
    @State private var pickMacSession = false
    @State private var chosenMac: MacSessionItem?     // nil: la sessione aperta in Capture One
    @State private var js: (Int, String) = (0, "")

    /// Crea la sessione locale legata a quella del Mac e la apre; la camera passa alla sessione locale.
    private func continueOnIPad() {
        Task { @MainActor in
            do {
                let s = try await OfflineSync.shared.continueOnIPad(base: url, macName: state.currentName, db: chosenMac?.db.isEmpty == false ? chosenMac?.db : nil)
                if tether.running { tether.stop() }
                // scatti scaricati dalla camera ma non ancora arrivati al Mac: entrano nella sessione locale, per primi
                let store = OfflineStore.shared
                for (u, t) in tether.handOverToLocal(store.photosDir(s), session: s) { store.registerFile(u, in: s.id, shot: t) }
                try? await Task.sleep(nanoseconds: 400_000_000)
                openedLocal = s
            } catch { continueError = error.localizedDescription }
        }
    }

    var body: some View {
        ZStack {
            Color(red: 0.067, green: 0.067, blue: 0.075).ignoresSafeArea()
            WebConsole(url: startURL, reloadToken: reloadToken, camState: tether.camBadge, js: js,
                       onLoaded: { loading = false; failed = nil },
                       onFailed: { msg in loading = false; failed = msg },
                       onNative: handleNative,
                       onThreeFingerTap: { showMenu = true })
                .ignoresSafeArea()
                .opacity(failed == nil ? 1 : 0)
            if loading && failed == nil { ProgressView().controlSize(.large) }
            if let failed { failure(failed) }
            if let inst = tether.instant { InstantOverlay(inst: inst) { if tether.instant?.id == inst.id { tether.instant = nil } }.id(inst.id) }
        }
        .onAppear { KeepAwake.on(awakeKey) }     // lo schermo resta acceso mentre lavori
        .onDisappear { KeepAwake.off(awakeKey) }
        .modifier(AskMissing(tether: tether, enabled: !showTether))
        .sheet(isPresented: $showTether) { TetherView(tether: tether) }
        .onAppear { tether.baseURL = url; tether.resumeLeftovers() }   // scatti rimasti da inviare: ripartono da soli
        .confirmationDialog("Nuova sessione", isPresented: $askNewSession, titleVisibility: .visible) {
            Button("Su Capture One, sul Mac") { js = (js.0 + 1, "openNewSession()") }
            Button("In locale sull'iPad") { creatingLocal = true }
            Button("Prosegui quella aperta sull'iPad") { chosenMac = nil; askContinue = true }
            Button("Prosegui un'altra sessione del Mac…") { pickMacSession = true }
            Button("Annulla", role: .cancel) {}
        } message: {
            Text("In locale: scatti e importi sull'iPad anche senza Mac, poi la sincronizzi dalla schermata iniziale.")
        }
        .sheet(isPresented: $creatingLocal) {
            NewOfflineSessionView { s in
                let c = OfflineStore.shared.create(s)
                if tether.running { tether.stop() }       // la camera la prende la sessione locale
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { openedLocal = c }
            }
        }
        .fullScreenCover(item: $openedLocal) { s in OfflineSessionView(id: s.id, target: nil) }
        .sheet(isPresented: $pickMacSession) {
            MacSessionPicker(base: url) { item in
                chosenMac = item
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { askContinue = true }
            }
        }
        .alert(chosenMac.map { "Proseguire sull'iPad «\($0.name)»?" } ?? "Proseguire sull'iPad la sessione aperta?", isPresented: $askContinue) {
            Button("Prosegui sull'iPad") { continueOnIPad() }
            Button("Annulla", role: .cancel) {}
        } message: {
            Text((chosenMac == nil ? "" : "Capture One non la apre adesso: i nomi sull'iPad sono provvisori. ")
                 + "Gli scatti restano sull'iPad anche lontano dal Mac. Al rientro, «Sincronizza» apre questa stessa sessione in Capture One e ci aggiunge le foto dopo l'ultima, con i nomi in sequenza e controllati su tutte le cartelle della sessione. Nessun file già presente sul Mac viene sostituito o cancellato.")
        }
        .alert("Non posso proseguire la sessione", isPresented: Binding(get: { continueError != nil }, set: { if !$0 { continueError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(continueError ?? "") }
        .confirmationDialog(state.currentName, isPresented: $showMenu, titleVisibility: .visible) {
            Button("Camera su iPad (tether)") { showTether = true }
            Button("Prosegui la sessione sull'iPad (senza Mac)") { chosenMac = nil; askContinue = true }
            Button("Prosegui un'altra sessione del Mac…") { pickMacSession = true }
            if state.direct {
                if let u = state.lastURL { Button("Torna alla rete Wi‑Fi") { state.connect(u, name: state.currentName) } }
            } else {
                Button("Collegamento diretto (come AirDrop)") { state.connectDirect(name: state.currentName) }
            }
            Button("Ricarica la console") { reload() }
            Button("Schermata iniziale") { state.disconnect() }
            Button("Annulla", role: .cancel) {}
        }
    }

    /// Riparte dall'ultima modalità usata (tablet o handheld), ricordata dall'app per qualsiasi indirizzo del Mac.
    private var startURL: URL {
        let last = UserDefaults.standard.string(forKey: "lastMode") == "handheld" ? "handheld" : "tablet"
        var c = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        c.path = last == "handheld" ? "/handheld.html" : "/"
        c.queryItems = [URLQueryItem(name: "last", value: last)]
        return c.url ?? url
    }

    private func reload() { failed = nil; loading = true; reloadToken += 1 }

    private func handleNative(_ msg: [String: Any]) {
        switch msg["t"] as? String {
        case "changeMac": state.disconnect()
        case "reload": reload()
        case "menu": showMenu = true
        case "tether": showTether = true
        case "newSession": askNewSession = true
        case "nameFormat": C1Naming.learn(format: msg["v"] as? String)
        case "mode": if let m = msg["m"] as? String, m == "tablet" || m == "handheld" { UserDefaults.standard.set(m, forKey: "lastMode") }
        default: break
        }
    }

    private func failure(_ msg: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "wifi.exclamationmark").font(.system(size: 54)).foregroundStyle(.orange)
            Text(state.direct ? "Collegamento diretto con \(state.currentName) non riuscito" : "Non riesco a raggiungere \(state.currentName)").font(.title2.bold()).multilineTextAlignment(.center)
            Text((state.direct ? "Controlla che sul Mac sia aperto il bridge e che Wi‑Fi e Bluetooth siano accesi su Mac e iPad. \(state.directStatus)" : "Controlla che sul Mac sia aperto il bridge e che l'iPad sia sulla stessa rete.") + "\n\(msg)")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 440)
            if tether.running {
                Label("Camera: gli scatti restano sull'iPad e partono appena il Mac torna. In coda: \(tether.queuedCount) · spazio per circa \(tether.freeShots) scatti",
                      systemImage: "internaldrive").font(.callout).foregroundStyle(tether.freeShots < 300 ? .orange : .secondary).frame(maxWidth: 440)
            }
            HStack(spacing: 12) {
                Button("Cambia Mac") { state.disconnect() }.buttonStyle(.bordered)
                if !state.direct { Button("Collegamento diretto") { state.connectDirect(name: state.currentName) }.buttonStyle(.bordered) }
                Button("Riprova") { reload() }.buttonStyle(.borderedProminent)
            }.controlSize(.large).padding(.top, 6)
        }.padding(30)
    }
}

/// WKWebView configurata come un'app: niente zoom, niente rimbalzi, niente gesti di Safari.
struct WebConsole: UIViewRepresentable {
    let url: URL
    let reloadToken: Int
    var camState: String = "off"
    var js: (Int, String) = (0, "")
    var onLoaded: () -> Void
    var onFailed: (String) -> Void
    var onNative: ([String: Any]) -> Void
    var onThreeFingerTap: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()                   // cookie del PIN ricordati
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        let ucc = WKUserContentController()
        // la pagina sa di essere nell'app nativa (schermo intero, menu "Cambia Mac")
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        ucc.addUserScript(WKUserScript(source: """
            window.C1Native = { platform: "ios", version: "\(version)",
              send: function (m) { window.webkit.messageHandlers.c1native.postMessage(m); },
              changeMac: function () { this.send({ t: "changeMac" }); },
              menu: function () { this.send({ t: "menu" }); },
              tether: function () { this.send({ t: "tether" }); } };
            """, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        ucc.add(context.coordinator, name: "c1native")
        cfg.userContentController = ucc

        let web = WKWebView(frame: .zero, configuration: cfg)
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        web.isOpaque = false
        web.backgroundColor = UIColor(red: 0.067, green: 0.067, blue: 0.075, alpha: 1)
        web.scrollView.backgroundColor = web.backgroundColor
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.scrollView.bounces = false
        web.allowsBackForwardNavigationGestures = false
        web.allowsLinkPreview = false
        #if DEBUG
        web.isInspectable = true                            // ispezionabile da Safari sul Mac
        #endif
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.threeFingerTap))
        tap.numberOfTouchesRequired = 3
        tap.cancelsTouchesInView = false
        web.addGestureRecognizer(tap)
        context.coordinator.lastToken = reloadToken
        web.load(URLRequest(url: url))
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.sentCam != camState {
            context.coordinator.sentCam = camState
            web.evaluateJavaScript("window.c1CamState && window.c1CamState('\(camState.replacingOccurrences(of: "'", with: " "))')")
        }
        if context.coordinator.lastJS != js.0 {
            context.coordinator.lastJS = js.0
            web.evaluateJavaScript(js.1)
        }
        if context.coordinator.lastToken != reloadToken {
            context.coordinator.lastToken = reloadToken
            if web.url == nil { web.load(URLRequest(url: url)) } else { web.reload() }
        }
    }

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        web.configuration.userContentController.removeScriptMessageHandler(forName: "c1native")
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        var parent: WebConsole
        var lastToken = 0
        var sentCam = ""
        var lastJS = 0
        init(_ p: WebConsole) { parent = p }

        @objc func threeFingerTap() { parent.onThreeFingerTap() }

        func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let m = message.body as? [String: Any] else { return }
            if m["t"] as? String == "saveImage", let w = message.webView { saveImage(m, from: w); return }
            if m["t"] as? String == "saveImages", let w = message.webView { saveImages(m, from: w); return }
            parent.onNative(m)
        }
        /// Più copie JPEG: l'app le scarica dal Mac (stesso indirizzo della pagina, col cookie del PIN)
        /// e le salva tutte in Foto, oppure in File con un'unica finestra.
        private func saveImages(_ m: [String: Any], from w: WKWebView) {
            let say: (String) -> Void = { t in
                let js = t.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
                w.evaluateJavaScript("typeof toast === 'function' && toast('\(js)', true)") }
            let items = (m["items"] as? [[String: Any]] ?? []).compactMap { it -> (URL, String)? in
                guard let u = it["url"] as? String, let base = w.url, let url = URL(string: u, relativeTo: base)?.absoluteURL else { return nil }
                return (url, ((it["name"] as? String) ?? url.lastPathComponent).replacingOccurrences(of: "/", with: "-"))
            }
            guard !items.isEmpty else { say("Nessuna copia da salvare"); return }
            let toPhotos = m["to"] as? String == "photos"
            Task { @MainActor in
                say(items.count == 1 ? (toPhotos ? "Salvo in Foto…" : "Preparo il file…") : "Scarico \(items.count) foto dal Mac…")
                let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
                let pin = cookies.first { $0.name == "c1pin" }?.value
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent("SaveCopy-\(UUID().uuidString)", isDirectory: true)
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                var files: [URL] = []
                for (url, name) in items {
                    var c = URLComponents(url: url, resolvingAgainstBaseURL: true)!
                    c.queryItems = (c.queryItems ?? []) + [URLQueryItem(name: "dl", value: "1")]
                    var req = URLRequest(url: c.url ?? url); req.timeoutInterval = 120
                    if let pin { req.setValue("c1pin=\(pin)", forHTTPHeaderField: "Cookie") }
                    guard let (data, resp) = try? await URLSession.shared.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200 else { continue }
                    let f = dir.appendingPathComponent(name)
                    if (try? data.write(to: f, options: .atomic)) != nil { files.append(f) }
                }
                guard !files.isEmpty else { say("Copie non scaricate dal Mac"); return }
                let missed = items.count - files.count
                if toPhotos {
                    let st = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
                    guard st == .authorized || st == .limited else { say("Serve il permesso: Impostazioni › CaptureMaster › Foto › Aggiungi solo foto"); return }
                    do {
                        try await PHPhotoLibrary.shared().performChanges { for f in files { PHAssetCreationRequest.creationRequestForAssetFromImage(atFileURL: f) } }
                        say((files.count == 1 ? "Salvata in Foto" : "\(files.count) foto salvate in Foto") + (missed > 0 ? " (\(missed) non scaricate)" : ""))
                    } catch { say("Foto non salvate: " + error.localizedDescription) }
                } else {
                    let picker = UIDocumentPickerViewController(forExporting: files, asCopy: true)
                    var top = w.window?.rootViewController
                    while let p = top?.presentedViewController { top = p }
                    top?.present(picker, animated: true)
                }
            }
        }
        /// Copia JPEG dell'esportazione: la pagina manda i byte, qui si salvano in Foto o in File.
        private func saveImage(_ m: [String: Any], from w: WKWebView) {
            let say: (String) -> Void = { t in
                let js = t.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
                w.evaluateJavaScript("typeof toast === 'function' && toast('\(js)', true)") }
            guard let b64 = (m["data"] as? String)?.components(separatedBy: ",").last, let data = Data(base64Encoded: b64) else { say("Copia non leggibile"); return }
            var name = (m["name"] as? String ?? "Copia.jpg").replacingOccurrences(of: "/", with: "-")
            if name.isEmpty { name = "Copia.jpg" }
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("SaveCopy", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let file = dir.appendingPathComponent(name)
            do { try data.write(to: file, options: .atomic) } catch { say("Non riesco a preparare il file"); return }
            if m["to"] as? String == "photos" {
                Task { @MainActor in
                    let st = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
                    guard st == .authorized || st == .limited else { say("Serve il permesso: Impostazioni › CaptureMaster › Foto › Aggiungi solo foto"); return }
                    do { try await PHPhotoLibrary.shared().performChanges { PHAssetCreationRequest.creationRequestForAssetFromImage(atFileURL: file) }; say("Salvata in Foto") }
                    catch { say("Foto non salvata: " + error.localizedDescription) }
                }
            } else {
                let picker = UIDocumentPickerViewController(forExporting: [file], asCopy: true)
                var top = w.window?.rootViewController
                while let p = top?.presentedViewController { top = p }
                top?.present(picker, animated: true)
            }
        }
        func webView(_ w: WKWebView, didFinish _: WKNavigation!) {
            parent.onLoaded()
            w.evaluateJavaScript("window.c1CamState && window.c1CamState('\(parent.camState.replacingOccurrences(of: "'", with: " "))')")
        }
        func webView(_ w: WKWebView, didFail _: WKNavigation!, withError e: Error) { fail(e) }
        func webView(_ w: WKWebView, didFailProvisionalNavigation _: WKNavigation!, withError e: Error) { fail(e) }
        private func fail(_ e: Error) {
            if (e as NSError).code == NSURLErrorCancelled { return }
            parent.onFailed(e.localizedDescription)
        }
        /// Il bridge si è chiuso o riavviato mentre la pagina era aperta: ricarica.
        func webViewWebContentProcessDidTerminate(_ w: WKWebView) { w.reload() }

        /// I link verso altri siti (es. download dell'esportazione) si aprono fuori dall'app.
        func webView(_ w: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if let u = action.request.url, action.navigationType == .linkActivated, u.host() != parent.url.host() {
                UIApplication.shared.open(u); decisionHandler(.cancel); return
            }
            decisionHandler(.allow)
        }
        // window.alert / confirm / prompt della pagina come avvisi nativi
        func webView(_ w: WKWebView, runJavaScriptAlertPanelWithMessage m: String, initiatedByFrame _: WKFrameInfo, completionHandler: @escaping () -> Void) {
            present(UIAlertController(title: nil, message: m, preferredStyle: .alert), actions: [("OK", .default, completionHandler)], from: w)
        }
        func webView(_ w: WKWebView, runJavaScriptConfirmPanelWithMessage m: String, initiatedByFrame _: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
            present(UIAlertController(title: nil, message: m, preferredStyle: .alert),
                    actions: [("Annulla", .cancel, { completionHandler(false) }), ("OK", .default, { completionHandler(true) })], from: w)
        }
        func webView(_ w: WKWebView, runJavaScriptTextInputPanelWithPrompt p: String, defaultText: String?, initiatedByFrame _: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
            let a = UIAlertController(title: nil, message: p, preferredStyle: .alert)
            a.addTextField { $0.text = defaultText }
            present(a, actions: [("Annulla", .cancel, { completionHandler(nil) }), ("OK", .default, { completionHandler(a.textFields?.first?.text) })], from: w)
        }
        private func present(_ a: UIAlertController, actions: [(String, UIAlertAction.Style, () -> Void)], from w: WKWebView) {
            for (t, s, h) in actions { a.addAction(UIAlertAction(title: t, style: s) { _ in h() }) }
            var vc = w.window?.rootViewController
            while let p = vc?.presentedViewController { vc = p }
            vc?.present(a, animated: true)
        }
    }
}


/// Anteprima immediata a tutto schermo: si chiude da sola quando il RAW è in Capture One
/// (a meno che tu non stia ingrandendo), oppure con un tocco.
struct InstantOverlay: View {
    let inst: TetherManager.Instant
    var close: () -> Void
    @State private var scale: CGFloat = 1
    @State private var base: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.94).ignoresSafeArea()
            Image(uiImage: inst.image).resizable().scaledToFit()
                .scaleEffect(scale).offset(offset)
                .gesture(MagnificationGesture()
                    .onChanged { scale = max(1, min(8, base * $0)) }
                    .onEnded { _ in base = scale; if scale <= 1.01 { withAnimation { offset = .zero; lastOffset = .zero } } })
                .simultaneousGesture(DragGesture()
                    .onChanged { g in if scale > 1 { offset = CGSize(width: lastOffset.width + g.translation.width, height: lastOffset.height + g.translation.height) } }
                    .onEnded { _ in lastOffset = offset })
                .onTapGesture(count: 2) { withAnimation { if scale > 1 { scale = 1; base = 1; offset = .zero; lastOffset = .zero } else { scale = 3; base = 3 } } }
                .onTapGesture { close() }
                .ignoresSafeArea()
            HStack(spacing: 10) {
                Circle().fill(inst.arrived ? Color.green : Color.orange).frame(width: 9, height: 9)
                Text(inst.name).font(.callout.weight(.semibold))
                Text(inst.arrived ? "in Capture One" : "RAW in arrivo…").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button { close() } label: { Image(systemName: "xmark").font(.callout.weight(.bold)).padding(8) }
                    .background(.ultraThinMaterial, in: Circle())
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(.ultraThinMaterial, in: Capsule()).padding(.top, 12).padding(.horizontal, 16)
        }
        .foregroundStyle(.white)
        .transition(.opacity)
        .onChange(of: inst.arrived) { _, arrived in
            // passa alla foto vera in Capture One, se non stai guardando un dettaglio
            if arrived { DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { if scale <= 1.01 { close() } } }
        }
    }
}


/// Elenco delle sessioni del Mac (anche non aperte in Capture One) da proseguire sull'iPad.
struct MacSessionPicker: View {
    let base: URL
    var showCurrent = false        // in cima: la sessione aperta adesso in Capture One
    let onPick: (MacSessionItem) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var items: [MacSessionItem]?
    @State private var error: String?
    @State private var query = ""

    var body: some View {
        NavigationStack {
            Group {
                if let error { ContentUnavailableView("Elenco non disponibile", systemImage: "exclamationmark.triangle", description: Text(error)) }
                else if let items {
                    let shown = query.isEmpty ? items : items.filter { $0.name.localizedCaseInsensitiveContains(query) }
                    if shown.isEmpty && !query.isEmpty { ContentUnavailableView.search(text: query) }
                    else if shown.isEmpty { ContentUnavailableView("Nessuna sessione sul Mac", systemImage: "folder") }
                    else { List {
                        if showCurrent && query.isEmpty {
                            Button { dismiss(); onPick(MacSessionItem(name: "", db: "", loc: "", date: nil)) } label: {
                                Label("La sessione aperta adesso in Capture One", systemImage: "dot.radiowaves.left.and.right").font(.body.weight(.medium))
                            }
                        }
                        ForEach(shown) { it in
                        Button {
                            dismiss(); onPick(it)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(it.name).font(.body.weight(.medium))
                                Text([it.loc, it.date.map { $0.formatted(date: .abbreviated, time: .shortened) }].compactMap { $0 }.joined(separator: " · "))
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    } } }
                } else { ProgressView("Cerco le sessioni sul Mac…") }
            }
            .searchable(text: $query, prompt: "Cerca una sessione")
            .navigationTitle("Prosegui una sessione del Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } } }
        }
        .task {
            do { items = try await OfflineSync.shared.macSessions(base: base) }
            catch { self.error = error.localizedDescription }
        }
        .preferredColorScheme(.dark)
    }
}

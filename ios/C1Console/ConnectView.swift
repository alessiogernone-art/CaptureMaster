import SwiftUI

/// Prima schermata: i Mac trovati in rete, l'ultimo usato e l'indirizzo a mano.
struct ConnectView: View {
    @EnvironmentObject var state: AppState
    @StateObject private var discovery = Discovery()
    @ObservedObject private var usb = UsbLink.shared
    @State private var typed = ""
    @State private var typedError = false
    @FocusState private var fieldFocused: Bool

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(white: 0.09), Color(white: 0.03)], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
            ScrollView {
                VStack(spacing: 28) {
                    header
                    found
                    OfflineSection(target: syncTarget)
                    if let last = state.lastURL, !discovery.macs.contains(where: { $0.url == last }) { lastUsed(last) }
                    manual
                    Text("Sul Mac deve essere aperto il bridge di CaptureMaster. Con la stessa rete Wi-Fi tocca il Mac; senza rete, o con l'hotspot dell'iPhone, usa «Collegamento diretto» (Wi‑Fi e Bluetooth accesi su entrambi). Da fuori casa scrivi l'indirizzo Tailscale del Mac.")
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 30)
                }
                .frame(maxWidth: 560).padding(.vertical, 60).padding(.horizontal, 20)
                .frame(maxWidth: .infinity)
            }
        }
        .onAppear { discovery.start() }
        .onDisappear { discovery.stop() }
        .onChange(of: discovery.macs) { _, macs in autoConnect(macs) }
    }

    private var header: some View {
        VStack(spacing: 14) {
            Image("Logo").resizable().frame(width: 92, height: 92)
                .clipShape(RoundedRectangle(cornerRadius: 21, style: .continuous))
                .shadow(color: .black.opacity(0.5), radius: 18, y: 8)
            Text("CaptureMaster").font(.largeTitle.bold())
            Text("Scegli il Mac con Capture One").foregroundStyle(.secondary)
        }
    }

    private var found: some View {
        section("Mac in rete") {
            if discovery.macs.isEmpty {
                HStack(spacing: 12) {
                    ProgressView()
                    Text("Cerco i Mac con il bridge…").foregroundStyle(.secondary)
                    Spacer()
                }.padding(16)
            }
            ForEach(discovery.macs) { mac in
                row(icon: "desktopcomputer", title: mac.name,
                    subtitle: mac.url.map { "Rete Wi‑Fi · " + ($0.host() ?? "") } ?? "Nessuna rete in comune: usa il collegamento diretto",
                    badge: mac.name == state.lastName ? "Ultimo usato" : nil) {
                    if let u = mac.url { state.connect(u, name: mac.name) } else { state.connectDirect(name: mac.name) }
                }
                row(icon: "dot.radiowaves.left.and.right", title: "Collegamento diretto",
                    subtitle: "Mac e iPad si parlano direttamente, come AirDrop: più veloce con l'hotspot e funziona anche senza rete",
                    badge: nil) { state.connectDirect(name: mac.name) }
                    .padding(.leading, 28)
            }
            if !state.directStatus.isEmpty {
                Text(state.directStatus).font(.footnote).foregroundStyle(.secondary).padding([.horizontal, .bottom], 14)
            }
        }
    }

    private func lastUsed(_ url: URL) -> some View {
        section("Ultimo usato") {
            row(icon: "clock.arrow.circlepath", title: state.lastName.isEmpty ? (url.host() ?? "") : state.lastName,
                subtitle: url.host() ?? "", badge: nil) { state.connect(url, name: state.lastName) }
            if !state.lastName.isEmpty {
                row(icon: "dot.radiowaves.left.and.right", title: "Collegamento diretto con \(state.lastName)",
                    subtitle: "Come AirDrop, senza rete", badge: nil) { state.connectDirect(name: state.lastName) }
            }
        }
    }

    private var manual: some View {
        section("Indirizzo a mano") {
            HStack(spacing: 10) {
                Image(systemName: "network").foregroundStyle(.secondary).frame(width: 30)
                TextField("es. 192.168.1.112", text: $typed)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .focused($fieldFocused).submitLabel(.go).onSubmit(connectTyped)
                Button("Collega", action: connectTyped).buttonStyle(.borderedProminent).disabled(typed.isEmpty)
            }.padding(14)
            if typedError { Text("Indirizzo non valido").font(.footnote).foregroundStyle(.red).padding([.horizontal, .bottom], 14) }
            ForEach(state.manualHosts, id: \.self) { h in
                row(icon: "link", title: h, subtitle: "Aggiunto a mano", badge: nil) {
                    if let u = AppState.url(fromTyped: h) { state.connect(u, name: h) }
                }
            }
        }
    }

    private func connectTyped() {
        guard let u = AppState.url(fromTyped: typed) else { typedError = true; return }
        typedError = false
        let host = u.host() ?? typed
        if !state.manualHosts.contains(host) { state.manualHosts = [host] + state.manualHosts.prefix(4) }
        state.connect(u, name: host)
    }

    /// All'avvio si ricollega da solo al Mac usato l'ultima volta, anche se nel frattempo ha cambiato IP.
    /// Mac per il sync delle sessioni offline: preferisce l'ultimo usato, in rete se possibile, se no in diretta.
    private var syncTarget: (URL?, String)? {
        if usb.ready { return (UsbLink.localURL, "Mac via cavo USB") }      // col cavo è la strada più veloce
        let macs = discovery.macs.sorted { ($0.name == state.lastName ? 0 : 1) < ($1.name == state.lastName ? 0 : 1) }
        if let m = macs.first(where: { $0.url != nil }) { return (m.url, m.name) }
        if let m = macs.first { return (nil, m.name) }
        return nil
    }

    private func autoConnect(_ macs: [MacEntry]) {
        // con sessioni offline ancora da mandare restiamo qui, così si vede «Sincronizza»
        if OfflineStore.shared.sessions.contains(where: { !$0.fullySynced }) { return }
        guard !state.manualPick, !state.lastName.isEmpty,
              let m = macs.first(where: { $0.name == state.lastName }) else { return }
        if state.lastDirect { state.connectDirect(name: m.name) }
        else if let u = m.url { state.connect(u, name: m.name) }
    }

    // MARK: componenti

    private func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.leading, 6)
            VStack(spacing: 0) { content() }
                .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private func row(icon: String, title: String, subtitle: String, badge: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.title3).foregroundStyle(.tint).frame(width: 30)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(title).font(.body.weight(.medium)).foregroundStyle(.primary)
                        if let badge { Text(badge).font(.caption2.weight(.semibold)).padding(.horizontal, 7).padding(.vertical, 2)
                            .background(Color.green.opacity(0.2), in: Capsule()).foregroundStyle(.green) }
                    }
                    Text(subtitle).font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16).padding(.vertical, 13).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

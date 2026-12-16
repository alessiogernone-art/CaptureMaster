import SwiftUI

/// Modalità zaino: l'iPad sta nello zaino mentre si scatta. Schermo nero e acceso (se si blocca, iOS ferma l'app
/// e gli scatti non arrivano), luminosità al minimo, tocchi ignorati: si esce solo tenendo premuto.
struct BackpackView: View {
    @ObservedObject var tether: TetherManager
    let sessionID: UUID
    @ObservedObject private var store = OfflineStore.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var pressing = false
    @State private var before: CGFloat?
    private let hold = 2.0

    private var screen: UIScreen? { UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }.first }

    var body: some View {
        ZStack {
            Color.black
            VStack(spacing: 18) {
                ZStack {
                    Circle().stroke(.white.opacity(0.15), lineWidth: 5)
                    Circle().trim(from: 0, to: pressing ? 1 : 0).stroke(.orange, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(pressing ? .linear(duration: hold) : .easeOut(duration: 0.2), value: pressing)
                    Image(systemName: "backpack").font(.system(size: 40))
                }.frame(width: 110, height: 110)
                CamPill(state: tether.camState, wifi: tether.wifiMode)
                let n = store.session(sessionID)?.photos.count ?? 0, coming = tether.incoming.count
                Text((n == 1 ? "1 foto" : "\(n) foto") + (coming > 0 ? " · \(coming) in arrivo" : "")).font(.title3.monospacedDigit())
                Text("Tieni premuto due secondi per uscire").font(.callout).foregroundStyle(.secondary)
            }
            .opacity(0.6)
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .onLongPressGesture(minimumDuration: hold, maximumDistance: 60) { dismiss() } onPressingChanged: { pressing = $0 }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .defersSystemGestures(on: .all)            // un tocco sul bordo non apre subito notifiche o Centro di Controllo
        .onAppear { KeepAwake.on("zaino"); dim() }
        .onDisappear { KeepAwake.off("zaino"); restore() }
        // fuori dall'app la luminosità torna quella di prima
        .onChange(of: phase) { _, p in if p == .active { dim() } else { restore() } }
        .preferredColorScheme(.dark)
    }

    private func dim() {
        guard before == nil, let s = screen else { return }
        before = s.brightness; s.brightness = 0
    }
    private func restore() {
        guard let b = before else { return }
        screen?.brightness = b; before = nil
    }
}

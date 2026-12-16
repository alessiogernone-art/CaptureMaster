import SwiftUI

/// Confronto tra la scheda della camera e la sessione, con la scelta a mano di cosa scaricare.
struct CardCheckView: View {
    @ObservedObject var tether: TetherManager
    @State private var picked = Set<String>()

    var body: some View {
        List {
            Section {
                if let s = tether.scanning {
                    HStack(spacing: 12) { ProgressView(); Text(s).monospacedDigit() }
                } else {
                    Button { tether.checkCard() } label: { Label("Controlla adesso", systemImage: "arrow.clockwise") }
                        .disabled(!tether.canCheckCard)
                }
                if !tether.canCheckCard { Text("Collega la camera per controllare la scheda").foregroundStyle(.secondary) }
                else if let d = tether.lastCheck, tether.scanning == nil {
                    Text("Ultimo controllo alle \(d.formatted(date: .omitted, time: .standard))").foregroundStyle(.secondary)
                    if tether.unreadable > 0 { Text("\(tether.unreadable) file non leggibili adesso: riprova").foregroundStyle(.orange) }
                }
            }
            if tether.lastCheck != nil {
                Section("Mancano alla sessione") {
                    if tether.cardMissing.isEmpty { Label("Non manca niente", systemImage: "checkmark.circle").foregroundStyle(.green) }
                    else { pickAll(tether.cardMissing) }
                    ForEach(tether.cardMissing) { row($0) }
                }
                if !tether.cardOthers.isEmpty {
                    Section {
                        pickAll(tether.cardOthers)
                        ForEach(tether.cardOthers.reversed()) { row($0) }          // i più recenti in alto
                    } header: { Text("Altri scatti sulla scheda") } footer: {
                        Text("Fatti prima di questa sessione, arrivati in un'altra, o tolti da questa. Non si scaricano da soli.")
                    }
                }
            }
        }
        .navigationTitle("Controlla la scheda").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(picked.isEmpty ? "Scarica" : "Scarica \(picked.count)") {
                    tether.download((tether.cardMissing + tether.cardOthers).filter { picked.contains($0.ident) })
                    picked.removeAll()
                }.disabled(picked.isEmpty || !tether.canCheckCard)
            }
        }
        // uno scatto scelto può arrivare da solo nel frattempo
        .onChange(of: tether.cardMissing) { _, _ in picked.formIntersection((tether.cardMissing + tether.cardOthers).map(\.ident)) }
    }

    private func pickAll(_ items: [CardItem]) -> some View {
        let ids = Set(items.map(\.ident)), all = ids.isSubset(of: picked)
        return Button(all ? "Deseleziona tutti" : "Seleziona tutti (\(items.count))") {
            if all { picked.subtract(ids) } else { picked.formUnion(ids) }
        }
    }

    private func row(_ i: CardItem) -> some View {
        Button { if picked.remove(i.ident) == nil { picked.insert(i.ident) } } label: {
            HStack {
                Image(systemName: picked.contains(i.ident) ? "checkmark.circle.fill" : "circle").foregroundStyle(.orange)
                Text(i.name).font(.body.monospaced())
                if tether.wasReceived(i) { Text("tolto da questa sessione").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Text(tether.time(i)?.formatted(date: .abbreviated, time: .standard) ?? "ora sconosciuta").font(.callout).foregroundStyle(.secondary)
            }
        }.buttonStyle(.plain)
    }
}

/// Dopo una lunga pausa la scheda può contenere un altro lavoro: si chiede prima di scaricare.
struct AskMissing: ViewModifier {
    @ObservedObject var tether: TetherManager
    /// false mentre è aperta un'altra schermata: la domanda aspetta che si chiuda
    let enabled: Bool

    func body(content: Content) -> some View {
        let n = tether.askMissing.count
        content.alert(n == 1 ? "Sulla scheda c'è 1 scatto che manca" : "Sulla scheda ci sono \(n) scatti che mancano",
                      isPresented: Binding(get: { enabled && !tether.askMissing.isEmpty }, set: { _ in })) {
            Button("Scarica") { tether.answerMissing(true) }
            Button("Non scaricare", role: .cancel) { tether.answerMissing(false) }
        } message: { Text(range + "Sono di questa sessione? Se no, restano sulla scheda e li trovi in «Controlla la scheda».") }
    }

    private var range: String {
        guard let a = tether.askMissing.first.flatMap(tether.time), let b = tether.askMissing.last.flatMap(tether.time) else { return "" }
        let f = { (d: Date) in d.formatted(date: .abbreviated, time: .shortened) }
        return f(a) == f(b) ? "Fatti il \(f(a)). " : "Fatti dal \(f(a)) al \(f(b)). "
    }
}

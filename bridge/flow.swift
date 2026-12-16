// CaptureMaster — punto di aggancio per una sorgente dell'anteprima diversa dalla registrazione della finestra.
// Qui non c'è nessuna sorgente: start() risponde sempre no e l'anteprima usa LivePreview (media.swift).
// Chi ne ha una propria può metterla in bridge-locale/flow.swift: run.sh e tools/build-app.sh la usano al posto di questo file.
import Foundation

final class LiveFlow {
    var active: Bool { false }
    static func reachable(doc: String, variant: String) -> Bool { false }
    func start(doc: String) -> Bool { false }
    func stop() {}
    func nudge(resend: Bool = false) {}
    func dragging() {}
    func clientReady() {}
    func setZoom(_ s: Double, _ fx: Double, _ fy: Double, pct: Int?, view: CGSize?) {}
    /// La foto intera, comprese le parti fuori dal ritaglio. nil: si usa la miniatura.
    func uncropped(_ id: String) -> (jpg: Data?, moving: Bool) { (nil, false) }
}

let liveFlow = LiveFlow()
var flowBlockedUntil = Date.distantPast       // netQ: dopo un errore, un attimo di pausa prima di riprovare

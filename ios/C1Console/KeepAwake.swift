import UIKit

/// Schermo sempre acceso finché almeno uno ne ha bisogno (console, camera, sincronizzazione).
/// Prima ognuno accendeva e spegneva per conto suo: il primo che finiva lasciava spegnere lo schermo agli altri.
@MainActor
enum KeepAwake {
    private static var owners = Set<String>()
    static func on(_ who: String) { owners.insert(who); apply() }
    static func off(_ who: String) { owners.remove(who); apply() }
    private static func apply() { UIApplication.shared.isIdleTimerDisabled = !owners.isEmpty }
}

// C1 Console — filtro stelle / etichette di Capture One, comandato dall'iPad.
// AppleScript sa usare solo i filtri salvati con un nome, quindi si premono (Accessibilità) le voci dello strumento Filtri:
// funziona anche con Capture One in secondo piano. Un clic su una voce sostituisce tutto il filtro; sulla voce già accesa lo spegne.
// Più voci insieme vogliono il tasto Cmd premuto davvero: quelle restano un filtro del solo iPad.
import AppKit

struct MacFilter: Equatable { var tag: Bool; var v: Int        // etichetta colore (0…7) o stelle (0…5)
    var json: [String: Any] { ["kind": tag ? "tags" : "ratings", "v": v] }
}
// Tutto sulla main queue, come il resto dello stato.
var macFilter: MacFilter? = nil
private var macFilterAt = Date.distantPast, macMiss = 0, macSeen: MacFilter? = nil
private var macWant: MacFilter?? = nil, macBusy = false, macHides = false
private let filterQ = DispatchQueue(label: "filters")

func forgetMacFilter() { macFilter = nil; macMiss = 0; macSeen = nil }

/// Dopo ogni lettura dell'elenco: il filtro che ricordiamo è ancora quello del Mac? Se lì è stato cambiato, lo si ricava dalle foto visibili.
func checkMacFilter(ratings: [Int], tags: [Int], visible: [Bool], ids: [String]) {
    macHides = visible.contains(false)
    guard !macBusy, Date().timeIntervalSince(macFilterAt) > 1.5, ratings.count == ids.count, tags.count == ids.count, visible.count == ids.count else { return }
    func fits(_ f: MacFilter?) -> Bool {
        ids.indices.allSatisfy { i in visible[i] == (f.map { ($0.tag ? tags : ratings)[i] == $0.v } ?? true) || ids[i] == currentVariant }
    }
    if fits(macFilter) { macMiss = 0; return }
    var guess: MacFilter? = nil
    if visible.contains(true), visible.contains(false) {
        let c = ((0...5).map { MacFilter(tag: false, v: $0) } + (0...7).map { MacFilter(tag: true, v: $0) }).filter { f in
            ids.indices.allSatisfy { visible[$0] == ((f.tag ? tags : ratings)[$0] == f.v) } }
        if c.count == 1 { guess = c[0] }
    }
    // due letture uguali di fila: subito dopo una stella Capture One può non aver ancora aggiornato la vista
    macMiss = guess == macSeen || macMiss == 0 ? macMiss + 1 : 1
    macSeen = guess
    if macMiss >= 2 { macMiss = 0; macFilter = guess }
}

func filterCommand(_ c: String, _ msg: [String: Any]) -> Bool {
    guard c == "macFilter" else { return false }
    let kind = msg["kind"] as? String, v = msg["v"] as? Int ?? Int(msg["v"] as? Double ?? -1)
    let f: MacFilter? = kind == "tags" && (0...7).contains(v) ? MacFilter(tag: true, v: v) : kind == "ratings" && (0...5).contains(v) ? MacFilter(tag: false, v: v) : nil
    if f == nil, macFilter == nil, !macHides, !macBusy { return true }      // sul Mac si vede già tutto
    macWant = .some(f)
    runMacFilter()
    return true
}
/// Una richiesta alla volta; se nel frattempo ne arrivano altre conta solo l'ultima.
private func runMacFilter() {
    guard !macBusy, let f = macWant else { return }
    macWant = nil; macBusy = true
    let doc = lastDocName
    filterQ.async {
        let err = applyMacFilter(f, doc: doc)
        DispatchQueue.main.async {
            macBusy = false
            if let err { log("filtro sul Mac: \(err)"); broadcast(["t": "macFilterError", "msg": err]) }
            else if lastDocName == doc { macFilter = f; macFilterAt = Date(); macMiss = 0 }
            if macWant != nil { runMacFilter(); return }
            for d in [0.3, 1.0] { DispatchQueue.main.asyncAfter(deadline: .now() + d) {
                pollState(force: true)
                // la foto aperta è rimasta fuori dal filtro: si apre la prima di quelle mostrate, invece di restare senza
                if d == 1.0, !macBusy, err == nil, lastDocName == doc, let id = filmIDs.first, !filmIDs.contains(currentVariant) { try? selectVariant(id); pollState(force: true) }
            } }
        }
    }
}

// MARK: - Strumento Filtri

private func ax(_ e: AXUIElement, _ k: String) -> AnyObject? { var v: AnyObject?; return AXUIElementCopyAttributeValue(e, k as CFString, &v) == .success ? v : nil }
private func kids(_ e: AXUIElement) -> [AXUIElement] { ax(e, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
private func role(_ e: AXUIElement) -> String { ax(e, kAXRoleAttribute) as? String ?? "" }
private func first(_ e: AXUIElement, _ depth: Int, _ ok: (AXUIElement) -> Bool) -> AXUIElement? {
    if ok(e) { return e }
    guard depth > 0 else { return nil }
    for c in kids(e) { if let f = first(c, depth - 1, ok) { return f } }
    return nil
}
private func filterOutline(_ doc: String) -> AXUIElement? {
    guard let a = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else { return nil }
    let app = AXUIElementCreateApplication(a.processIdentifier)
    AXUIElementSetMessagingTimeout(app, 3)
    let wins = ax(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
    // con più sessioni aperte conta la finestra di quella attuale; lo strumento può anche essere in una finestrella a parte
    let mine = wins.filter { ax($0, kAXTitleAttribute) as? String == doc }, loose = wins.filter { !(ax($0, kAXTitleAttribute) as? String ?? "").contains(".co") }
    for w in mine + loose {
        if let t = first(w, 10, { ax($0, kAXIdentifierAttribute) as? String == "Tools_MetadataFilters" }), let o = first(t, 4, { role($0) == kAXOutlineRole }) { return o }
    }
    return nil
}
private struct Group { var head: AXUIElement; var items: [AXUIElement] }
private func groups(_ o: AXUIElement) -> [Group] {
    var out: [Group] = []
    for r in ax(o, kAXRowsAttribute) as? [AXUIElement] ?? [] {
        if (ax(r, kAXDisclosureLevelAttribute) as? Int ?? 0) == 0 { out.append(Group(head: r, items: [])) } else if !out.isEmpty { out[out.count - 1].items.append(r) }
    }
    return out
}
private func title(_ row: AXUIElement) -> String { first(row, 2) { role($0) == kAXStaticTextRole }.flatMap { ax($0, kAXValueAttribute) as? String } ?? "" }
/// Le voci si riconoscono dai simboli (stelle e pallini), non dal nome: vale in qualsiasi lingua.
private func isRight(_ g: Group, tag: Bool) -> Bool {
    let t = g.items.map { title($0).trimmingCharacters(in: .whitespaces) }
    return tag ? t.count == 8 && t.allSatisfy { $0.hasPrefix("\u{fffc}") && $0.count > 2 }
               : t.count == 6 && t.dropFirst().allSatisfy { $0 == "\u{fffc}" }
}
private func items(_ o: AXUIElement, tag: Bool) -> [AXUIElement]? { groups(o).first { isRight($0, tag: tag) }?.items }
private func toggleGroup(_ g: Group) { if let d = first(g.head, 2, { role($0) == kAXDisclosureTriangleRole }) { AXUIElementPerformAction(d, kAXPressAction as CFString); Thread.sleep(forTimeInterval: 0.25) } }

/// Preme la voce `v`. Le righe si rileggono ogni volta: dopo un clic Capture One le ricrea.
private func press(_ o: AXUIElement, tag: Bool, _ v: Int) -> Bool {
    for _ in 0..<12 {
        if let l = items(o, tag: tag), v < l.count, let b = first(l[v], 2, { role($0) == kAXButtonRole }) {
            let r = AXUIElementPerformAction(b, kAXPressAction as CFString)
            if r == .success || r == .cannotComplete { Thread.sleep(forTimeInterval: 0.2); return true }
        }
        Thread.sleep(forTimeInterval: 0.1)
    }
    return false
}

/// nil se è andata bene, altrimenti il motivo.
private func applyMacFilter(_ f: MacFilter?, doc: String) -> String? {
    guard AXIsProcessTrusted() else { return "manca il permesso Accessibilità sul Mac" }
    var back = ""                                   // scheda da rimettere davanti alla fine
    defer { if !back.isEmpty { _ = c1Script("set selected of (first tool tab of current document whose id is \(quoted(back))) to true") } }
    var o = filterOutline(doc)
    if o == nil {
        // strumento in una scheda non aperta (o chiuso): si apre un attimo e poi si torna dov'era
        let r = c1Script("""
        set d to current document
        set was to ""
        repeat with t in tool tabs of d
            if selected of t then set was to id of t
        end repeat
        repeat with t in tool tabs of d
            if (id of tools of t) contains "MetadataFilters" then
                set selected of t to true
                set expanded of (first tool of t whose id is "MetadataFilters") to true
                if was is id of t then return "ok"
                return "ok " & was
            end if
        end repeat
        return "manca"
        """)
        guard r.ok, r.text.hasPrefix("ok") else { return r.text == "manca" ? "in Capture One aggiungi lo strumento Filtri a una scheda degli strumenti" : "strumento Filtri non raggiungibile (\(r.text))" }
        back = String(r.text.dropFirst(3))
        for _ in 0..<20 { o = filterOutline(doc); if o != nil { break }; Thread.sleep(forTimeInterval: 0.1) }
    }
    guard let o else { return "lo strumento Filtri di Capture One non si vede: la colonna degli strumenti è nascosta?" }
    let tag = f?.tag ?? false
    var useTag = tag
    if items(o, tag: tag) == nil, f == nil, items(o, tag: true) != nil { useTag = true }      // per azzerare va bene qualsiasi gruppo
    if items(o, tag: useTag) == nil {
        // gruppo chiuso: si prova ad aprire quelli chiusi, richiudendo quelli sbagliati
        for i in groups(o).indices {
            let g = groups(o)
            guard i < g.count, g[i].items.isEmpty else { continue }
            toggleGroup(g[i])
            if items(o, tag: useTag) != nil { break }
            let n = groups(o); if i < n.count, !n[i].items.isEmpty { toggleGroup(n[i]) }
        }
    }
    guard items(o, tag: useTag) != nil else { return "nello strumento Filtri di Capture One manca il gruppo \(useTag ? "Tag Colore" : "Classificazione")" }
    // Non si può leggere quale voce è accesa: passando prima da un'altra, il risultato è sempre quello voluto.
    let v = f?.v ?? 1, other = v == 0 ? 1 : 0
    guard press(o, tag: useTag, other), press(o, tag: useTag, v), f != nil || press(o, tag: useTag, v) else { return "lo strumento Filtri di Capture One non risponde" }
    return nil
}

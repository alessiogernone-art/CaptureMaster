import Foundation

// MARK: - Collegamento via cavo con l'iPad
// Col cavo, Mac e iPad non hanno una rete in comune, ma macOS (usbmuxd, lo stesso canale di Finder e Xcode)
// permette al Mac di aprire connessioni verso una porta dell'app sull'iPad. Le apre il bridge e le tiene pronte:
// quando l'app ne usa una (per mandare foto), il bridge la gira al proprio server HTTP sulla 8787.

let usbAppPort: UInt16 = 8790
private let usbPool = 4                     // connessioni pronte per ogni iPad
private let usbQ = DispatchQueue(label: "usb")
private var usbDevices: [Int: Int] = [:]    // DeviceID -> connessioni pronte (solo su usbQ)
private var usbAttached = Set<Int>()

private func muxConnect() -> Int32? {
    let s = socket(AF_UNIX, SOCK_STREAM, 0)
    guard s >= 0 else { return nil }
    var a = sockaddr_un(); a.sun_family = sa_family_t(AF_UNIX)
    let path = "/var/run/usbmuxd"
    withUnsafeMutablePointer(to: &a.sun_path) { p in
        p.withMemoryRebound(to: CChar.self, capacity: 104) { _ = strncpy($0, path, 103) }
    }
    let ok = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        connect(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } } == 0
    if !ok { close(s); return nil }
    var one: Int32 = 1; setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    // di serie questi socket tengono solo 8 KB: con le foto usbmuxd passerebbe il tempo ad aspettarci
    var size: Int32 = 2 << 20
    setsockopt(s, SOL_SOCKET, SO_RCVBUF, &size, socklen_t(MemoryLayout<Int32>.size))
    setsockopt(s, SOL_SOCKET, SO_SNDBUF, &size, socklen_t(MemoryLayout<Int32>.size))
    return s
}

private func writeAll(_ s: Int32, _ d: Data) -> Bool {
    d.withUnsafeBytes { buf in
        var off = 0
        while off < buf.count {
            let n = write(s, buf.baseAddress! + off, buf.count - off)
            if n <= 0 { return false }
            off += n
        }
        return true
    }
}

private func readExact(_ s: Int32, _ n: Int) -> Data? {
    var d = Data(count: n), off = 0
    while off < n {
        let r = d.withUnsafeMutableBytes { read(s, $0.baseAddress! + off, n - off) }
        if r <= 0 { return nil }
        off += r
    }
    return d
}

/// Messaggio usbmuxd: intestazione di 16 byte (lunghezza, versione 1, tipo 8 = plist, tag) + plist XML.
private func muxSend(_ s: Int32, _ obj: [String: Any], tag: UInt32) -> Bool {
    var m = obj
    m["ClientVersionString"] = "CaptureMasterBridge"; m["ProgName"] = "CaptureMasterBridge"
    guard let body = try? PropertyListSerialization.data(fromPropertyList: m, format: .xml, options: 0) else { return false }
    var head = Data()
    for v in [UInt32(16 + body.count), 1, 8, tag] { withUnsafeBytes(of: v.littleEndian) { head.append(contentsOf: $0) } }
    return writeAll(s, head + body)
}

private func muxRead(_ s: Int32) -> [String: Any]? {
    guard let h = readExact(s, 16) else { return nil }
    let len = Int(h.withUnsafeBytes { $0.load(as: UInt32.self).littleEndian })
    guard len >= 16, len < 1 << 20, let body = readExact(s, len - 16) else { return nil }
    return (try? PropertyListSerialization.propertyList(from: body, format: nil)) as? [String: Any]
}

/// Ascolta gli iPad che si collegano col cavo e tiene pronte le connessioni verso l'app.
func startUSB() {
    Thread.detachNewThread {
        while true {
            guard let s = muxConnect() else { Thread.sleep(forTimeInterval: 5); continue }
            if muxSend(s, ["MessageType": "Listen"], tag: 1) {
                while let m = muxRead(s) {
                    let type = m["MessageType"] as? String ?? ""
                    let id = (m["DeviceID"] as? Int) ?? ((m["Properties"] as? [String: Any])?["DeviceID"] as? Int) ?? -1
                    if type == "Attached", ((m["Properties"] as? [String: Any])?["ConnectionType"] as? String) == "USB" {
                        usbQ.async {
                            guard !usbAttached.contains(id) else { return }
                            usbAttached.insert(id); usbDevices[id] = 0
                            log("iPad collegato col cavo (USB)")
                            for _ in 0..<usbPool { openTunnel(id) }
                        }
                    } else if type == "Detached" {
                        usbQ.async {
                            if usbAttached.remove(id) != nil { usbDevices[id] = nil; log("iPad scollegato dal cavo") }
                        }
                    }
                }
            }
            close(s)
            Thread.sleep(forTimeInterval: 2)
        }
    }
}

/// Una connessione verso l'app: se l'app non è aperta riprova ogni 2 s finché l'iPad resta collegato.
private func openTunnel(_ id: Int) {
    Thread.detachNewThread {
        while usbQ.sync(execute: { usbAttached.contains(id) }) {
            guard let s = muxConnect() else { Thread.sleep(forTimeInterval: 2); continue }
            let port = Int(usbAppPort.bigEndian)       // usbmuxd vuole la porta in ordine di rete
            guard muxSend(s, ["MessageType": "Connect", "DeviceID": id, "PortNumber": port], tag: 2),
                  let r = muxRead(s), (r["Number"] as? Int) == 0 else {
                close(s); Thread.sleep(forTimeInterval: 2); continue     // app chiusa o in background
            }
            // pronta: aspettiamo che l'app la usi (i primi byte), poi apriamo il server HTTP e ne prepariamo un'altra
            var first = Data(count: 65536)
            let n = first.withUnsafeMutableBytes { read(s, $0.baseAddress!, 65536) }
            if n <= 0 { close(s); continue }           // chiusa senza essere usata (app chiusa): ne riapriamo una
            first.count = n
            openTunnel(id)
            bridgeToHTTP(s, first: first)
            return
        }
    }
}

private func bridgeToHTTP(_ dev: Int32, first: Data) {
    let h = socket(AF_INET, SOCK_STREAM, 0)
    var a = sockaddr_in(); a.sin_family = sa_family_t(AF_INET); a.sin_port = UInt16(httpPort.rawValue).bigEndian
    a.sin_addr.s_addr = inet_addr("127.0.0.1")
    let ok = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        connect(h, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } } == 0
    var one: Int32 = 1; setsockopt(h, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    guard ok, writeAll(h, first) else { close(h); close(dev); return }
    // due direzioni, ognuna sul suo thread; quando una finisce chiudiamo la scrittura dell'altra parte
    func copy(_ from: Int32, _ to: Int32, done: @escaping () -> Void) {
        Thread.detachNewThread {
            var buf = [UInt8](repeating: 0, count: 1 << 20)
            while true {
                let n = read(from, &buf, buf.count)
                if n <= 0 { break }
                if !buf.withUnsafeBytes({ writeAll(to, Data($0.prefix(n))) }) { break }
            }
            shutdown(to, SHUT_WR)
            done()
        }
    }
    let left = DispatchGroup(); left.enter(); left.enter()
    copy(dev, h) { left.leave() }
    copy(h, dev) { left.leave() }
    left.notify(queue: usbQ) { close(dev); close(h) }
}

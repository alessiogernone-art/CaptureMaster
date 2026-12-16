import SwiftUI
import UIKit

// MARK: - Contact sheet (provini) dalla sessione locale: PDF o pagine JPEG da mandare subito

struct ContactSheetOptions: Equatable {
    var cols = 4
    var rows = 5
    var landscape = false
    var showName = true
    var showRating = true
    var title = ""
    var pdf = true
    /// Nome da scrivere sotto ogni foto (file → nome); se manca, il nome della camera
    var names: [String: String] = [:]
}

// MARK: - Nome che la foto avrà in Capture One

/// Il bridge rinomina gli scatti col formato del "prossimo scatto" della sessione (es. "[Nome][Contatore Fotocamera]").
/// L'app impara il formato dalla console o dalla sincronizzazione e lo applica qui allo stesso modo.
enum C1Naming {
    static var format: String { UserDefaults.standard.string(forKey: "c1NameFormat") ?? "" }
    static var newCounter: Int { UserDefaults.standard.object(forKey: "c1NewCounter") as? Int ?? 1 }
    static func learn(format: String?, newSessionCounter: Int? = nil) {
        if let f = format { UserDefaults.standard.set(f, forKey: "c1NameFormat") }
        if let c = newSessionCounter { UserDefaults.standard.set(c, forKey: "c1NewCounter") }
    }
    static var known: Bool { UserDefaults.standard.object(forKey: "c1NameFormat") != nil }

    /// Nomi (senza estensione) per le foto date. Quelle già arrivate sul Mac hanno il nome vero.
    static func names(session s: OfflineSession, photos: [OfflinePhoto]) -> [String: String] {
        let f = s.cont?.format ?? format
        let capName = s.captureName.trimmingCharacters(in: .whitespaces).isEmpty ? s.name : s.captureName
        // il contatore cresce nell'ordine in cui le foto vengono mandate al Mac (ordine di arrivo, solo quelle non ancora inviate)
        var counter = s.cont?.counter ?? newCounter
        let step = s.cont?.step ?? 1
        // sessione proseguita: come fa il bridge, si salta un numero se quel nome c'è già sul Mac
        let taken = Set((s.cont?.names ?? []).map { $0.lowercased() })
        var order: [String: Int] = [:]
        for p in s.photos where !p.synced {
            let original = (p.file as NSString).deletingPathExtension
            var guard_ = 0
            while !taken.isEmpty, taken.contains(apply(f, original: original, capName: capName, counter: counter).lowercased()), guard_ < 500 { counter += step; guard_ += 1 }
            order[p.file] = counter; counter += step
        }
        var out: [String: String] = [:]
        for p in photos {
            let original = (p.file as NSString).deletingPathExtension
            if let m = p.macFile, !m.isEmpty { out[p.file] = (m as NSString).deletingPathExtension; continue }
            out[p.file] = f.isEmpty ? original : apply(f, original: original, capName: capName, counter: order[p.file] ?? counter)
        }
        return out
    }

    /// Come counterDigits() nel bridge: "[Contatore]", "[Contatore a 4 Numeri]"… → cifre minime; nil se non è il contatore.
    static func counterDigits(_ t: String) -> Int? {
        guard t.hasPrefix("contatore") || t.hasPrefix("counter") || t.hasPrefix("capture counter") else { return nil }
        for w in ["fotocamera", "camera", "importazione", "import", "output", "uscita", "esportazione", "export"] where t.contains(w) { return nil }
        return Int(t.filter(\.isNumber)).map { max(1, min($0, 9)) } ?? 4
    }

    /// Stesse regole di captureBaseName() nel bridge
    static func apply(_ format: String, original: String, capName: String, counter: Int) -> String {
        let camDigits = String(original.reversed().prefix { $0.isNumber }.reversed())
        var out = "", rest = Substring(format)
        while let open = rest.firstIndex(of: "[") {
            out += rest[..<open]
            guard let close = rest[open...].firstIndex(of: "]") else { out += rest[open...]; rest = ""; break }
            let token = rest[rest.index(after: open)..<close].lowercased()
            switch token {
            case "nome", "name", "capture name", "nome acquisizione": out += capName
            case "contatore fotocamera", "camera counter": out += camDigits
            case "nome file", "image name", "original name", "nome originale": out += original
            default: if let n = counterDigits(token) { out += String(format: "%0\(n)d", counter) }
            }
            rest = rest[rest.index(after: close)...]
        }
        out += rest
        let clean = out.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-").trimmingCharacters(in: .whitespaces)
        return clean.isEmpty ? original : clean
    }
}

enum ContactSheet {
    /// A4 in punti
    static func pageSize(_ o: ContactSheetOptions) -> CGSize { o.landscape ? CGSize(width: 842, height: 595) : CGSize(width: 595, height: 842) }

    /// Crea il file (PDF) o i file (un JPEG per pagina) nella cartella temporanea e li restituisce.
    @MainActor static func render(session: OfflineSession, photos: [OfflinePhoto], options o: ContactSheetOptions,
                       progress: @escaping @Sendable (Int, Int) -> Void) async -> [URL] {
        let store = OfflineStore.shared
        let urls = photos.map { store.url(session, $0) }
        return await Task.detached(priority: .userInitiated) { () -> [URL] in
            let size = pageSize(o)
            let perPage = max(1, o.cols * o.rows)
            let pages = stride(from: 0, to: photos.count, by: perPage).map { Array($0..<min($0 + perPage, photos.count)) }
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("provini-\(UUID().uuidString.prefix(6))", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let base = safeName(o.title.isEmpty ? session.name : o.title)
            let layout = Layout(size: size, o: o)
            // risoluzione delle miniature: ~250 dpi sulla cella, per stampare bene anche il PDF
            let px = Int(max(layout.cell.width, layout.cell.height) * 3.5)
            var done = 0
            func drawPage(_ ctx: CGContext, _ idx: [Int], _ n: Int) {
                layout.drawHeader(ctx, title: o.title.isEmpty ? session.name : o.title, page: n + 1, of: pages.count, count: photos.count)
                for (k, i) in idx.enumerated() {
                    autoreleasepool {
                        let img = OfflineStore.image(at: urls[i], maxPixel: px)
                        layout.drawCell(ctx, k, image: img, photo: photos[i])
                    }
                    done += 1; progress(done, photos.count)
                }
            }
            if o.pdf {
                let url = dir.appendingPathComponent("\(base) provini.pdf")
                let r = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: size))
                try? r.writePDF(to: url) { c in
                    for (n, idx) in pages.enumerated() { c.beginPage(); drawPage(c.cgContext, idx, n) }
                }
                return [url]
            }
            var out: [URL] = []
            let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 3; fmt.opaque = true
            let r = UIGraphicsImageRenderer(size: size, format: fmt)
            for (n, idx) in pages.enumerated() {
                let data = r.jpegData(withCompressionQuality: 0.88) { c in drawPage(c.cgContext, idx, n) }
                let url = dir.appendingPathComponent(pages.count == 1 ? "\(base) provini.jpg" : String(format: "%@ provini %02d.jpg", base, n + 1))
                try? data.write(to: url); out.append(url)
            }
            return out
        }.value
    }

    static func safeName(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?%*|\"<>")
        let t = s.components(separatedBy: bad).joined(separator: "-").trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? "Provini" : t
    }

    struct Layout {
        let size: CGSize, o: ContactSheetOptions
        let margin: CGFloat = 28, header: CGFloat = 34, gap: CGFloat = 8
        var caption: CGFloat { (o.showName || o.showRating) ? 14 : 0 }
        var cell: CGSize {
            let w = (size.width - 2 * margin - CGFloat(o.cols - 1) * gap) / CGFloat(o.cols)
            let h = (size.height - 2 * margin - header - CGFloat(o.rows - 1) * gap) / CGFloat(o.rows)
            return CGSize(width: w, height: h)
        }
        func frame(_ k: Int) -> CGRect {
            let c = k % o.cols, r = k / o.cols
            return CGRect(x: margin + CGFloat(c) * (cell.width + gap), y: margin + header + CGFloat(r) * (cell.height + gap),
                          width: cell.width, height: cell.height)
        }

        func drawHeader(_ ctx: CGContext, title: String, page: Int, of pages: Int, count: Int) {
            UIColor.white.setFill(); ctx.fill(CGRect(origin: .zero, size: size))
            let t: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: UIColor.black]
            (title as NSString).draw(at: CGPoint(x: margin, y: margin - 4), withAttributes: t)
            let f = DateFormatter(); f.dateFormat = "d/M/yyyy"
            let right = "\(count) foto · \(f.string(from: Date())) · pagina \(page)/\(pages)"
            let a: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 9), .foregroundColor: UIColor.darkGray]
            let rs = (right as NSString).size(withAttributes: a)
            (right as NSString).draw(at: CGPoint(x: size.width - margin - rs.width, y: margin), withAttributes: a)
            UIColor(white: 0.85, alpha: 1).setFill()
            ctx.fill(CGRect(x: margin, y: margin + 20, width: size.width - 2 * margin, height: 0.5))
        }

        func drawCell(_ ctx: CGContext, _ k: Int, image: UIImage?, photo: OfflinePhoto) {
            let f = frame(k)
            let box = CGRect(x: f.minX, y: f.minY, width: f.width, height: f.height - caption)
            UIColor(white: 0.95, alpha: 1).setFill(); ctx.fill(box)
            if let image, image.size.width > 0 {
                let s = min(box.width / image.size.width, box.height / image.size.height)
                let w = image.size.width * s, h = image.size.height * s
                image.draw(in: CGRect(x: box.midX - w / 2, y: box.midY - h / 2, width: w, height: h))
            }
            guard caption > 0 else { return }
            var x = f.minX
            let y = box.maxY + 2
            if o.showRating, photo.tag > 0, photo.tag < c1TagUIColors.count {
                c1TagUIColors[photo.tag].setFill()
                ctx.fillEllipse(in: CGRect(x: x, y: y + 2.5, width: 7, height: 7)); x += 10
            }
            let font = UIFont.systemFont(ofSize: cell.width < 90 ? 6.5 : 8)
            var text = o.showName ? (o.names[photo.file] ?? (photo.file as NSString).deletingPathExtension) : ""
            if o.showRating, photo.rating > 0 { text += (text.isEmpty ? "" : "  ") + String(repeating: "★", count: photo.rating) }
            let a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.darkGray]
            (text as NSString).draw(in: CGRect(x: x, y: y, width: f.maxX - x, height: caption), withAttributes: a)
        }
    }
}

let c1TagUIColors: [UIColor] = c1TagColors.map { UIColor($0) }

// MARK: - Schermata di scelta

struct ContactSheetView: View {
    let session: OfflineSession
    let photos: [OfflinePhoto]
    @Environment(\.dismiss) private var dismiss
    @AppStorage("csCols") private var cols = 4
    @AppStorage("csRows") private var rows = 5
    @AppStorage("csLandscape") private var landscape = false
    @AppStorage("csName") private var showName = true
    @AppStorage("csRating") private var showRating = true
    @AppStorage("csPDF") private var pdf = true
    @AppStorage("csC1Names") private var c1Names = true
    @State private var title = ""
    @State private var working = false
    @State private var done = 0
    @State private var files: [URL] = []
    @State private var sharing = false

    private var options: ContactSheetOptions {
        ContactSheetOptions(cols: cols, rows: rows, landscape: landscape, showName: showName, showRating: showRating, title: title, pdf: pdf,
                            names: showName && c1Names ? C1Naming.names(session: session, photos: photos) : [:])
    }
    private var exampleName: String {
        guard let p = photos.first else { return "" }
        return options.names[p.file] ?? (p.file as NSString).deletingPathExtension
    }
    private var pages: Int { (photos.count + cols * rows - 1) / max(1, cols * rows) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Titolo", text: $title)
                    Picker("Formato", selection: $pdf) {
                        Text("PDF").tag(true)
                        Text("JPEG (una per pagina)").tag(false)
                    }.pickerStyle(.segmented)
                } footer: { Text("\(photos.count) foto · \(pages) \(pages == 1 ? "pagina" : "pagine") A4") }
                Section("Griglia") {
                    Picker("Pagina", selection: $landscape) {
                        Text("Verticale").tag(false)
                        Text("Orizzontale").tag(true)
                    }.pickerStyle(.segmented)
                    Stepper("Colonne: \(cols)", value: $cols, in: 1...8)
                    Stepper("Righe: \(rows)", value: $rows, in: 1...10)
                    HStack {
                        ForEach([(2, 2), (3, 4), (4, 5), (5, 7), (6, 8)], id: \.0) { c, r in
                            Button("\(c)×\(r)") { cols = c; rows = r }
                                .buttonStyle(.bordered).tint(cols == c && rows == r ? .orange : .gray)
                        }
                    }
                    Toggle("Stelle ed etichetta colore", isOn: $showRating)
                }
                Section {
                    Toggle("Nome sotto la foto", isOn: $showName)
                    if showName {
                        Picker("Nome", selection: $c1Names) {
                            Text("Come in Capture One").tag(true)
                            Text("Come sulla camera").tag(false)
                        }.pickerStyle(.segmented)
                    }
                } footer: {
                    if showName {
                        if c1Names && !C1Naming.known {
                            Text("Non conosco ancora il formato dei nomi di Capture One: collegati una volta al Mac con la console e lo imparo. Per ora uso il nome della camera.")
                        } else if c1Names {
                            Text("Es. «\(exampleName)». Per le foto già mandate al Mac è il nome vero; per le altre è quello che avranno con il formato «\(C1Naming.format.isEmpty ? "nome della camera" : C1Naming.format)».")
                        } else {
                            Text("Es. «\(exampleName)»")
                        }
                    }
                }
                Section("Anteprima prima pagina") {
                    SheetPreview(options: options, count: min(photos.count, cols * rows))
                        .frame(maxWidth: .infinity).frame(height: 300)
                }
            }
            .navigationTitle("Contact sheet").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if working { ProgressView("\(done)/\(photos.count)") }
                    else { Button("Crea e condividi") { make() }.disabled(photos.isEmpty) }
                }
            }
            .sheet(isPresented: $sharing) { ShareSheet(items: files) }
        }
        .onAppear { if title.isEmpty { title = session.name } }
    }

    private func make() {
        working = true; done = 0
        let o = options, s = session, ph = photos
        Task {
            let out = await ContactSheet.render(session: s, photos: ph, options: o) { d, _ in Task { @MainActor in done = d } }
            working = false
            files = out
            if !out.isEmpty { sharing = true }
        }
    }
}

/// Schema della pagina con le celle, per vedere subito la griglia scelta.
private struct SheetPreview: View {
    let options: ContactSheetOptions
    let count: Int
    var body: some View {
        let size = ContactSheet.pageSize(options)
        let l = ContactSheet.Layout(size: size, o: options)
        GeometryReader { g in
            let s = min(g.size.width / size.width, g.size.height / size.height)
            ZStack(alignment: .topLeading) {
                Rectangle().fill(.white)
                ForEach(0..<options.cols * options.rows, id: \.self) { k in
                    let f = l.frame(k)
                    Rectangle().fill(k < count ? Color(white: 0.7) : Color(white: 0.93))
                        .frame(width: f.width * s, height: (f.height - l.caption) * s)
                        .offset(x: f.minX * s, y: f.minY * s)
                }
                Rectangle().fill(Color(white: 0.3)).frame(width: 120 * s, height: 6 * s).offset(x: l.margin * s, y: l.margin * s)
            }
            .frame(width: size.width * s, height: size.height * s)
            .position(x: g.size.width / 2, y: g.size.height / 2)
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: items, applicationActivities: nil) }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

// MARK: - Esporta: Foto (2048 px), RAW su File, JPEG a piena risoluzione su File, provini

import Photos
import UniformTypeIdentifiers

enum PhotoExport {
    /// JPEG dal RAW (o dall'immagine) con il lato lungo al massimo `maxPixel` (nil = piena risoluzione)
    nonisolated static func jpeg(_ src: URL, maxPixel: Int?, to dir: URL) -> URL? {
        guard let s = CGImageSourceCreateWithURL(src as CFURL, nil) else { return nil }
        var opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceShouldCacheImmediately: true]
        if let m = maxPixel { opts[kCGImageSourceThumbnailMaxPixelSize] = m }
        else {
            // piena risoluzione: lato lungo dell'immagine
            let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any]
            let w = p?[kCGImagePropertyPixelWidth] as? Int ?? 8256, h = p?[kCGImagePropertyPixelHeight] as? Int ?? 5504
            opts[kCGImageSourceThumbnailMaxPixelSize] = max(w, h)
        }
        guard let cg = CGImageSourceCreateThumbnailAtIndex(s, 0, opts as CFDictionary) else { return nil }
        let out = dir.appendingPathComponent((src.deletingPathExtension().lastPathComponent) + ".jpg")
        guard let d = CGImageDestinationCreateWithURL(out as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(d, cg, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        return CGImageDestinationFinalize(d) ? out : nil
    }

    static func tempDir() -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("export-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
}

/// Tasto con la freccia di condivisione: le quattro esportazioni per le foto scelte.
struct ExportButton: View {
    let session: OfflineSession
    let photos: [OfflinePhoto]
    @ObservedObject var store = OfflineStore.shared
    @State private var busy = ""
    @State private var exportURLs: [URL] = []
    @State private var exporting = false
    @State private var contactSheet = false
    @State private var message: String?

    var body: some View {
        Menu {
            Section(photos.count == 1 ? "1 foto" : "\(photos.count) foto") {
                Button("Salva copia in Foto (2048 px)", systemImage: "photo.badge.plus") { toPhotos() }
                Button("Salva RAW su File", systemImage: "folder") { rawToFiles() }
                Button("Esporta JPEG su File (piena risoluzione)", systemImage: "doc.richtext") { jpegToFiles() }
                Button(photos.count == 1 ? "Crea provino a contatto" : "Crea provini a contatto", systemImage: "square.grid.3x3") { contactSheet = true }
            }
        } label: {
            if busy.isEmpty { Label("Esporta", systemImage: "square.and.arrow.up") }
            else { HStack(spacing: 6) { ProgressView(); Text(busy).font(.footnote) } }
        }
        .disabled(photos.isEmpty || !busy.isEmpty)
        .sheet(isPresented: $exporting) { FileExporter(urls: exportURLs) }
        .sheet(isPresented: $contactSheet) { ContactSheetView(session: session, photos: photos) }
        .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) { Button("OK") {} }
    }

    private var sources: [URL] { photos.map { store.url(session, $0) } }

    private func rawToFiles() {
        exportURLs = sources; exporting = true
    }

    private func jpegToFiles() {
        let src = sources
        busy = "JPEG 0/\(src.count)"
        Task {
            let dir = PhotoExport.tempDir()
            var out: [URL] = []
            for (i, u) in src.enumerated() {
                if let j = await Task.detached(priority: .userInitiated, operation: { PhotoExport.jpeg(u, maxPixel: nil, to: dir) }).value { out.append(j) }
                busy = "JPEG \(i + 1)/\(src.count)"
            }
            busy = ""
            if out.isEmpty { message = "Non sono riuscito a creare i JPEG"; return }
            exportURLs = out; exporting = true
        }
    }

    private func toPhotos() {
        let src = sources
        Task {
            let st = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard st == .authorized || st == .limited else { message = "Serve il permesso: Impostazioni › CaptureMaster › Foto › Aggiungi solo foto"; return }
            busy = "Foto 0/\(src.count)"
            let dir = PhotoExport.tempDir()
            var ok = 0
            for (i, u) in src.enumerated() {
                if let j = await Task.detached(priority: .userInitiated, operation: { PhotoExport.jpeg(u, maxPixel: 2048, to: dir) }).value {
                    do {
                        try await PHPhotoLibrary.shared().performChanges { PHAssetCreationRequest.creationRequestForAssetFromImage(atFileURL: j) }
                        ok += 1
                    } catch {}
                }
                busy = "Foto \(i + 1)/\(src.count)"
            }
            busy = ""
            try? FileManager.default.removeItem(at: dir)
            message = ok == src.count ? (ok == 1 ? "Copia salvata in Foto" : "\(ok) copie salvate in Foto") : "Salvate \(ok) di \(src.count) in Foto"
        }
    }
}

/// «Salva su File»: copia i file nella cartella scelta (iPad, iCloud, disco esterno…)
struct FileExporter: UIViewControllerRepresentable {
    let urls: [URL]
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        UIDocumentPickerViewController(forExporting: urls, asCopy: true)
    }
    func updateUIViewController(_ vc: UIDocumentPickerViewController, context: Context) {}
}

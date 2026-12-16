import SwiftUI

// MARK: - Le foto di una sessione locale: quelle già sull'iPad e quelle di cui c'è solo l'anteprima

/// Un riquadro della griglia, o una pagina del visore. La chiave resta la stessa quando il RAW arriva:
/// così chi sta guardando l'anteprima resta sulla stessa foto, zoom compreso.
struct SessionItem: Identifiable {
    let id: String
    var shot: TetherManager.Shot?      // in arrivo: per ora c'è al massimo l'anteprima
    var photo: OfflinePhoto?           // già sull'iPad
    var name: String { photo?.file ?? shot?.name ?? "" }

    /// sort: 0 più recenti, 1 più vecchie, 2 A‑Z, 3 Z‑A
    @MainActor
    static func list(_ s: OfflineSession?, _ tether: TetherManager, sort: Int, keep: (String, TetherManager.EarlyMeta) -> Bool) -> [SessionItem] {
        let keys = tether.savedKeys
        var seen = Set<String>()
        let photos = (s?.photos ?? []).compactMap { p -> SessionItem? in
            var k = keys[p.file] ?? p.file
            if !seen.insert(k).inserted { k = p.file }          // lo stesso scatto scaricato due volte
            return keep(k, .init(rating: p.rating, tag: p.tag)) ? SessionItem(id: k, photo: p) : nil
        }
        let coming = tether.incoming.compactMap { sh -> SessionItem? in
            let k = tether.key(sh.id)
            return seen.insert(k).inserted && keep(k, tether.earlyMeta[sh.id] ?? .init()) ? SessionItem(id: k, shot: sh) : nil
        }
        switch sort {
        case 1: return photos + coming.reversed()
        case 2: return (photos + coming).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case 3: return (photos + coming).sorted { $0.name.localizedStandardCompare($1.name) == .orderedDescending }
        default: return coming + photos.reversed()
        }
    }
}

// MARK: - Foto a tutto schermo: scorri, zoom, stelle e colori

struct SessionViewer: View {
    let sessionID: UUID
    @ObservedObject var tether: TetherManager
    let sort: Int
    let matches: (TetherManager.EarlyMeta) -> Bool
    @ObservedObject private var store = OfflineStore.shared
    @Environment(\.dismiss) private var dismiss
    @AppStorage("viewerFollow") private var follow = false
    @State private var current: String
    /// Le foto già passate dal filtro restano: cambiando le stelle la foto non sparisce sotto il dito
    @State private var kept: Set<String>
    @State private var lastIndex = 0
    @State private var zoomed = false

    init(start: String, sessionID: UUID, tether: TetherManager, sort: Int, matches: @escaping (TetherManager.EarlyMeta) -> Bool) {
        self.sessionID = sessionID; self.tether = tether; self.sort = sort; self.matches = matches
        _current = State(initialValue: start); _kept = State(initialValue: [start])
    }

    private var items: [SessionItem] {
        SessionItem.list(store.session(sessionID), tether, sort: sort) { k, m in kept.contains(k) || matches(m) }
            .filter { $0.photo != nil || $0.shot.map { tether.earlyPreview[$0.id] != nil } == true }
    }

    var body: some View {
        let items = items
        let item = items.first { $0.id == current }
        ZStack {
            Color.black.ignoresSafeArea()
            PhotoPager(keys: items.map(\.id), current: $current, zoomed: $zoomed, source: source(items)).ignoresSafeArea()
            VStack {
                HStack(spacing: 12) {
                    Text(item?.name ?? "").font(.callout.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                    if let sh = item?.shot { badge(sh) }
                    Spacer()
                    FollowToggle(follow: $follow, tether: tether) { sh in
                        guard !zoomed else { return }          // sta guardando un dettaglio: non gli si toglie la foto da sotto
                        kept.insert(tether.key(sh.id)); current = tether.key(sh.id)
                    }
                    if let s = store.session(sessionID), let p = item?.photo { ExportButton(session: s, photos: [p]).labelStyle(.iconOnly).font(.title2).tint(.white) }
                    Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").font(.title) }.tint(.white)
                }.padding()
                Spacer()
                if let item { controls(item) }
            }
        }
        .statusBarHidden()
        .onChange(of: items.map(\.id), initial: true) { _, keys in
            kept.formUnion(keys)
            if let i = keys.firstIndex(of: current) { lastIndex = i }
            else if keys.isEmpty { dismiss() }
            else { current = keys[min(lastIndex, keys.count - 1)] }        // la foto non c'è più: si passa alla vicina
        }
        .onChange(of: current) { _, c in if let i = self.items.firstIndex(where: { $0.id == c }) { lastIndex = i } }
    }

    private func source(_ items: [SessionItem]) -> (String) -> PageSource? {
        let byKey = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let s = store.session(sessionID)
        return { k in
            guard let it = byKey[k] else { return nil }
            if let p = it.photo, let s { return .file(store.url(s, p), thumb: store.thumbURL(s, p)) }
            if let sh = it.shot, let img = tether.earlyPreview[sh.id] { return .preview(img, jpeg: tether.earlyJPEG[sh.id]) }
            return nil
        }
    }

    private func badge(_ sh: TetherManager.Shot) -> some View {
        HStack(spacing: 6) {
            if sh.failed { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) } else { ProgressView().controlSize(.small) }
            Text(sh.rawBadge).font(.footnote.weight(.semibold).monospacedDigit()).lineLimit(1)
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(.ultraThinMaterial, in: Capsule())
    }

    private func meta(_ it: SessionItem) -> TetherManager.EarlyMeta {
        if let p = it.photo { return .init(rating: p.rating, tag: p.tag) }
        return it.shot.flatMap { tether.earlyMeta[$0.id] } ?? .init()
    }

    /// Sulla foto vera, oppure sull'anteprima: in quel caso passano alla foto quando arriva il RAW
    private func set(_ it: SessionItem, _ change: (inout TetherManager.EarlyMeta) -> Void) {
        var m = meta(it); change(&m)
        if let f = it.photo?.file {
            store.update(sessionID) { s in if let i = s.photos.firstIndex(where: { $0.file == f }) { s.photos[i].rating = m.rating; s.photos[i].tag = m.tag } }
        } else if let sh = it.shot { tether.earlyMeta[sh.id] = m }
    }

    private func controls(_ it: SessionItem) -> some View {
        let m = meta(it)
        return HStack(spacing: 22) {
            HStack(spacing: 10) {
                ForEach(1...5, id: \.self) { n in
                    Button { set(it) { $0.rating = $0.rating == n ? 0 : n } } label: {
                        Image(systemName: n <= m.rating ? "star.fill" : "star").font(.title2)
                    }.tint(.yellow)
                }
            }
            Divider().frame(height: 28)
            HStack(spacing: 10) {
                ForEach(1...7, id: \.self) { t in
                    Button { set(it) { $0.tag = $0.tag == t ? 0 : t } } label: {
                        Circle().fill(c1TagColors[t]).frame(width: 26, height: 26)
                            .overlay(Circle().stroke(.white, lineWidth: m.tag == t ? 3 : 0))
                    }
                }
            }
            if it.photo?.synced == true { Label("già in Capture One", systemImage: "checkmark.circle").font(.footnote).foregroundStyle(.green) }
        }
        .padding(.horizontal, 22).padding(.vertical, 14)
        .background(.ultraThinMaterial, in: Capsule())
        .padding(.bottom, 24)
    }
}

/// Tasto «Segui»: se attivo, il visore passa da solo a ogni nuova anteprima che arriva dalla camera.
struct FollowToggle: View {
    @Binding var follow: Bool
    @ObservedObject var tether: TetherManager
    let go: (TetherManager.Shot) -> Void

    var body: some View {
        Button { follow.toggle() } label: {
            Label("Segui", systemImage: follow ? "arrow.right.circle.fill" : "arrow.right.circle")
                .font(.callout.weight(.semibold))
                .padding(.horizontal, 12).padding(.vertical, 7)
                .foregroundStyle(follow ? .black : .white)
                .background(follow ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.ultraThinMaterial), in: Capsule())
        }
        .buttonStyle(.plain)
        .onChange(of: tether.newestPreview) { _, _ in if follow { jumpToNewest() } }
    }

    /// Solo quando arriva un'anteprima nuova
    private func jumpToNewest() {
        guard let id = tether.newestPreview, let sh = tether.shots.first(where: { $0.id == id }),
              tether.earlyPreview[id] != nil else { return }
        go(sh)
    }
}

// MARK: - Scorrimento tra le foto

/// Da dove prende l'immagine una pagina
enum PageSource {
    case preview(UIImage, jpeg: (Data, Int)?)     // il JPEG dentro il RAW che sta arrivando
    case file(URL, thumb: URL)
    var tag: String { switch self { case .preview: return "anteprima"; case .file(let u, _): return u.path } }
}

/// Pagine di UIKit invece di TabView: l'elenco cambia mentre si guarda (scatti nuovi, RAW arrivati) e qui la foto
/// aperta resta ferma; e con la foto ingrandita il dito la sposta, passando alla vicina solo dal bordo, come in Foto.
struct PhotoPager: UIViewControllerRepresentable {
    let keys: [String]
    @Binding var current: String
    @Binding var zoomed: Bool
    let source: (String) -> PageSource?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> UIPageViewController {
        let p = UIPageViewController(transitionStyle: .scroll, navigationOrientation: .horizontal, options: [.interPageSpacing: 24])
        p.view.backgroundColor = .black
        p.dataSource = context.coordinator; p.delegate = context.coordinator
        context.coordinator.show(current, in: p)
        return p
    }

    func updateUIViewController(_ p: UIPageViewController, context: Context) {
        let c = context.coordinator
        c.parent = self
        for page in c.pages.allObjects { if let s = source(page.key) { page.show(s) } }
        if current != c.shown {
            guard keys.contains(current) else { return }
            let t = CATransition(); t.type = .fade; t.duration = 0.2
            p.view.layer.add(t, forKey: "cambio")
            c.show(current, in: p)
        } else { c.refreshNeighbours(p) }
    }

    @MainActor
    final class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
        var parent: PhotoPager
        var shown = ""
        let pages = NSHashTable<ZoomPage>.weakObjects()
        private var neighbours: [String?] = []
        private var moving = false

        init(_ p: PhotoPager) { parent = p }

        private func page(_ key: String) -> ZoomPage {
            let z = ZoomPage(key: key)
            z.onZoom = { [weak self, weak z] on in
                guard let self, let z, z.key == self.shown else { return }
                self.setZoomed(on)
            }
            if let s = parent.source(key) { z.show(s) }
            pages.add(z)
            return z
        }
        private func setZoomed(_ on: Bool) {
            DispatchQueue.main.async { if self.parent.zoomed != on { self.parent.zoomed = on } }
        }
        private func around(_ key: String, _ d: Int) -> String? {
            guard let i = parent.keys.firstIndex(of: key), parent.keys.indices.contains(i + d) else { return nil }
            return parent.keys[i + d]
        }

        func show(_ key: String, in p: UIPageViewController) {
            shown = key; moving = false
            neighbours = [around(key, -1), around(key, 1)]
            p.setViewControllers([page(key)], direction: .forward, animated: false)
            setZoomed(false)
        }

        /// UIPageViewController tiene da parte le due pagine vicine: se l'elenco è cambiato gliele si fa richiedere
        func refreshNeighbours(_ p: UIPageViewController) {
            guard !moving, parent.keys.contains(shown) else { return }
            let n = [around(shown, -1), around(shown, 1)]
            guard n != neighbours else { return }
            neighbours = n
            p.dataSource = nil; p.dataSource = self
        }

        func pageViewController(_ p: UIPageViewController, viewControllerBefore v: UIViewController) -> UIViewController? {
            (v as? ZoomPage).flatMap { around($0.key, -1) }.map(page)
        }
        func pageViewController(_ p: UIPageViewController, viewControllerAfter v: UIViewController) -> UIViewController? {
            (v as? ZoomPage).flatMap { around($0.key, 1) }.map(page)
        }
        func pageViewController(_ p: UIPageViewController, willTransitionTo pending: [UIViewController]) { moving = true }
        func pageViewController(_ p: UIPageViewController, didFinishAnimating finished: Bool, previousViewControllers prev: [UIViewController], transitionCompleted done: Bool) {
            moving = false
            if done, let z = p.viewControllers?.first as? ZoomPage {
                shown = z.key
                neighbours = [around(z.key, -1), around(z.key, 1)]
                for case let old as ZoomPage in prev where old !== z { old.reset() }
                parent.current = z.key
                setZoomed(z.isZoomed)
            }
            refreshNeighbours(p)
        }
    }
}

/// Una foto: pizzica o tocca due volte per ingrandire. La piena risoluzione si carica solo quando serve.
final class ZoomPage: UIViewController, UIScrollViewDelegate {
    let key: String
    var onZoom: ((Bool) -> Void)?
    private let scroll = UIScrollView()
    private let imageView = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .large)
    private var source: PageSource?
    private var base: UIImage?                // per la foto intera
    private var full = false                  // sullo schermo c'è la piena risoluzione
    private var loading: Task<Void, Never>?
    private var loadingFull: Task<Void, Never>?
    private var laidOut = CGSize.zero
    private var ratio: CGFloat = 0
    var isZoomed: Bool { scroll.zoomScale > 1.01 }

    init(key: String) { self.key = key; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError() }
    deinit { loading?.cancel(); loadingFull?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        scroll.delegate = self
        scroll.minimumZoomScale = 1; scroll.maximumZoomScale = 8
        scroll.showsVerticalScrollIndicator = false; scroll.showsHorizontalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.decelerationRate = .fast
        imageView.contentMode = .scaleAspectFit
        scroll.addSubview(imageView)
        view.addSubview(scroll); view.addSubview(spinner)
        spinner.color = .white
        let two = UITapGestureRecognizer(target: self, action: #selector(doubleTap)); two.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(two)
        if imageView.image == nil { spinner.startAnimating() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        spinner.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        if view.bounds.size != laidOut { fit() }
    }

    /// Foto intera e centrata (all'inizio, quando si gira l'iPad, se cambiano le proporzioni)
    private func fit() {
        laidOut = view.bounds.size
        scroll.setZoomScale(1, animated: false)
        scroll.frame = view.bounds
        guard let img = imageView.image, img.size.width > 0, img.size.height > 0, laidOut.width > 0 else { return }
        ratio = img.size.width / img.size.height
        let k = min(laidOut.width / img.size.width, laidOut.height / img.size.height)
        imageView.frame = CGRect(x: 0, y: 0, width: img.size.width * k, height: img.size.height * k)
        scroll.contentSize = imageView.frame.size
        centre()
    }
    private func centre() {
        imageView.center = CGPoint(x: max(scroll.contentSize.width, scroll.bounds.width) / 2, y: max(scroll.contentSize.height, scroll.bounds.height) / 2)
    }

    /// Sostituisce l'immagine senza perdere ingrandimento e posizione
    private func put(_ img: UIImage) {
        imageView.image = img
        spinner.stopAnimating()
        guard isViewLoaded, img.size.height > 0 else { return }
        if abs(img.size.width / img.size.height - ratio) > ratio * 0.01 || ratio == 0 { fit() }
    }

    func show(_ s: PageSource) {
        guard s.tag != source?.tag else { return }
        source = s
        loading?.cancel(); loadingFull?.cancel(); loadingFull = nil
        switch s {
        case .preview(let img, _):
            base = img; full = false; put(img)
        case .file(let url, let thumb):
            let empty = base == nil
            loading = Task { [weak self] in
                if empty, let t = await Task.detached(priority: .userInitiated, operation: { UIImage(contentsOfFile: thumb.path) }).value,
                   let self, !Task.isCancelled { self.put(t) }
                let img = await Task.detached(priority: .userInitiated, operation: { OfflineStore.image(at: url, maxPixel: 2400) }).value
                guard let self, !Task.isCancelled, let img else { self?.spinner.stopAnimating(); return }
                self.base = img
                if !self.full { self.put(img) }
                if self.isZoomed { self.loadFull() }
            }
        }
    }

    private func loadFull() {
        guard !full, loadingFull == nil, let s = source else { return }
        loadingFull = Task { [weak self] in
            let img = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                switch s {
                case .preview(_, let j): return j.flatMap { OfflineStore.decode($0.0, orient: $0.1, maxPixel: 12_000) }
                case .file(let u, _): return OfflineStore.fullImage(at: u)
                }
            }.value
            guard let self, !Task.isCancelled else { return }
            self.loadingFull = nil
            guard let img, self.isZoomed else { return }       // intanto è tornata intera: non serve più
            self.full = true; self.put(img)
        }
    }

    /// Foto di nuovo intera: 45 MP rimpiccioliti sgranano, e occupano circa 180 MB
    private func dropFull() {
        loadingFull?.cancel(); loadingFull = nil
        if full { full = false; if let base { put(base) } }
    }
    /// Uscita dallo schermo
    func reset() {
        scroll.setZoomScale(1, animated: false)
        dropFull()
    }

    @objc private func doubleTap(_ g: UITapGestureRecognizer) {
        guard imageView.image != nil else { return }
        if isZoomed { scroll.setZoomScale(1, animated: true); return }
        let z: CGFloat = 3, p = g.location(in: imageView)
        let w = scroll.bounds.width / z, h = scroll.bounds.height / z
        scroll.zoom(to: CGRect(x: p.x - w / 2, y: p.y - h / 2, width: w, height: h), animated: true)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView.image == nil ? nil : imageView }
    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centre()
        if isZoomed { loadFull() }
    }
    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        if !isZoomed { dropFull() }
        onZoom?(isZoomed)
    }
}

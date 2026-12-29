import AppKit
import ImageIO
import PhotosCore
import SwiftUI

/// Small pictures out of the app's own store, unpacked off the main thread.
@MainActor final class Previews {
    struct Key: Hashable { let id: Int64, side: Int, changed: Int64, edit: Edit? }
    final class Name: NSObject { let k: Key; init(_ k: Key) { self.k = k }; override var hash: Int { k.hashValue }; override func isEqual(_ o: Any?) -> Bool { (o as? Name)?.k == k } }
    private let engine: Engine, store = NSCache<Name, CGImage>(), queue = OperationQueue()
    private var waiting: [Key: [@MainActor (CGImage) -> Void]] = [:]
    init(_ e: Engine) { engine = e; store.totalCostLimit = 400 << 20; queue.maxConcurrentOperationCount = 4; queue.qualityOfService = .userInitiated }
    static func key(_ p: Photo, _ side: Int) -> Key { Key(id: p.id, side: side, changed: p.changed, edit: p.edit) }
    func ready(_ k: Key) -> CGImage? { store.object(forKey: Name(k)) }
    /// `isWanted` is asked right before the work, so that what was scrolled past is not unpacked.
    func get(_ k: Key, isWanted: @escaping @MainActor () -> Bool = { true }, _ then: @escaping @MainActor (CGImage) -> Void) {
        if let i = ready(k) { return then(i) }
        if waiting[k] != nil { waiting[k]!.append(then); return }
        waiting[k] = [then]
        let e = engine
        let o = BlockOperation {
            let go = DispatchQueue.main.sync { MainActor.assumeIsolated { () -> Bool in if isWanted() || (self.waiting[k]?.count ?? 0) > 1 { return true }; self.waiting[k] = nil; return false } }
            guard go else { return }
            let i = autoreleasepool { e.preview(k.id).flatMap { d in CGImageSourceCreateWithData(d as CFData, nil).flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: k.side, kCGImageSourceShouldCacheImmediately: true] as CFDictionary) } } }
            DispatchQueue.main.async { MainActor.assumeIsolated { let all = self.waiting.removeValue(forKey: k) ?? []; if let i { self.store.setObject(i, forKey: Name(k), cost: i.width * i.height * 4); for x in all { x(i) } } } }
        }
        // The newest wish first
        o.queuePriority = .high
        queue.addOperation(o)
    }
}
/// One preview in a SwiftUI page.
struct Small: View {
    let model: PhotosModel, id: Int64
    var fills = false
    @State private var image: CGImage?
    @State private var wanted: Previews.Key?
    private var key: Previews.Key? { model.shelf.photo(id).map { Previews.key($0, 420) } }
    var body: some View {
        ZStack {
            Color.gray.opacity(0.18)
            if let i = image { Image(decorative: i, scale: 1).resizable().aspectRatio(contentMode: fills ? .fill : .fit) }
        }
        .clipped()
        .task(id: key) { wanted = key; if let k = key { model.previews.get(k) { if wanted == k { image = $0 } } } }
        .accessibilityHidden(true)
    }
}

/// Where each picture and heading of the grid is. Only sums, so a hundred thousand take a moment.
struct GridPlan: Equatable {
    static let gap = 4.0, head = 46.0
    struct Part: Equatable { let range: Range<Int>, y: Double, rows: Int }
    private(set) var parts: [Part] = [], columns = 1, side = 100.0, height = 0.0
    let hasHeads: Bool
    init(_ stretches: [Stretch], width: Double, wish: Double) {
        columns = max(1, Int((width + Self.gap) / (wish + Self.gap)))
        side = max(8, ((width - Self.gap * Double(columns - 1)) / Double(columns)).rounded(.down))
        hasHeads = stretches.contains { $0.year != 0 }
        var y = 0.0
        for s in stretches {
            let rows = (s.range.count + columns - 1) / columns
            parts.append(Part(range: s.range, y: y, rows: rows))
            y += (hasHeads ? Self.head : 0) + Double(rows) * (side + Self.gap) + (hasHeads ? 10 : 0)
        }
        height = y
    }
    private func part(at n: Int) -> Int? { var a = 0, b = parts.count; while a < b { let m = (a + b) / 2; if parts[m].range.upperBound <= n { a = m + 1 } else { b = m } }; return a < parts.count && parts[a].range.contains(n) ? a : nil }
    func frame(_ n: Int) -> CGRect? {
        guard let k = part(at: n) else { return nil }
        let p = parts[k], i = n - p.range.lowerBound
        return CGRect(x: Double(i % columns) * (side + Self.gap), y: p.y + (hasHeads ? Self.head : 0) + Double(i / columns) * (side + Self.gap), width: side, height: side)
    }
    func head(_ k: Int) -> CGRect { CGRect(x: 0, y: parts[k].y, width: 4_000, height: Self.head) }
    /// The parts and pictures between two heights.
    func visible(_ a: Double, _ b: Double) -> (parts: Range<Int>, ids: [Range<Int>]) {
        var lo = 0, hi = parts.count
        while lo < hi { let m = (lo + hi) / 2, end = m + 1 < parts.count ? parts[m + 1].y : height; if end <= a { lo = m + 1 } else { hi = m } }
        var k = lo, out: [Range<Int>] = []
        while k < parts.count, parts[k].y < b {
            let p = parts[k], top = p.y + (hasHeads ? Self.head : 0), step = side + Self.gap
            let first = max(0, Int(((a - top) / step).rounded(.down))), last = min(p.rows - 1, Int(((b - top) / step).rounded(.down)))
            if first <= last { out.append((p.range.lowerBound + first * columns)..<min(p.range.upperBound, p.range.lowerBound + (last + 1) * columns)) }
            k += 1
        }
        return (lo..<max(lo, k), out)
    }
    func index(at p: CGPoint) -> Int? { for r in visible(p.y, p.y + 0.1).ids { for n in r where frame(n)?.contains(p) == true { return n } }; return nil }
    /// One row up or down, in the nearest column.
    func beside(_ n: Int, rows: Int) -> Int? {
        guard let k = part(at: n) else { return nil }
        let p = parts[k], i = n - p.range.lowerBound, column = i % columns, row = i / columns + rows
        if row >= 0, row < p.rows { return min(p.range.upperBound - 1, p.range.lowerBound + row * columns + column) }
        let o = k + (rows > 0 ? 1 : -1)
        guard parts.indices.contains(o) else { return nil }
        let q = parts[o], r = rows > 0 ? 0 : q.rows - 1
        return min(q.range.upperBound - 1, q.range.lowerBound + r * columns + column)
    }
}

/// The grid itself: as many layers as fit on the screen, used again and again.
final class GridView: NSView {
    final class Tile { let layer = CALayer(), frame = CALayer(), badge = CATextLayer(), heart = CATextLayer(); var id: Int64 = 0, key: Previews.Key? }
    weak var model: PhotosModel?
    private(set) var shown = Shown(), plan = GridPlan([], width: 100, wish: 100)
    private var shelf = Shelf(), wish = 170.0, tiles: [Int: Tile] = [:], spare: [Tile] = [], heads: [Int: CATextLayer] = [:], selection: Set<Int64> = [], focus: Int64?, anchor: Int?, reveal = 0, skin = Skin.dark, elements: [Int: Element] = [:]
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    private var width: Double { max(60, (enclosingScrollView?.contentSize.width ?? bounds.width)) }
    func update(_ m: PhotosModel, _ s: Skin) {
        model = m
        let wish = [64.0, 112, 176][m.span.rawValue], isNew = m.shown != shown || wish != self.wish
        let hold = isNew ? top() : nil
        (shelf, skin) = (m.shelf, s)
        if isNew {
            let was = shown
            (shown, self.wish) = (m.shown, wish)
            arrange(hold.map { h in (was.ids.isEmpty ? nil : h.0, h.1) })
        }
        if selection != m.selection || focus != m.focus { (selection, focus) = (m.selection, m.focus); NSAccessibility.post(element: self, notification: .selectedChildrenChanged) }
        if reveal != m.reveal { reveal = m.reveal; show(m.focus) }
        place()
        for (n, t) in tiles { fill(t, n) }
        for (k, h) in heads { colour(h, k) }
    }
    /// The first picture that can be seen, and how far down it is.
    private func top() -> (Int64, Double)? {
        let y = visibleRect.minY
        guard y > 1, let n = plan.visible(y, y + 200).ids.first?.lowerBound, shown.ids.indices.contains(n), let f = plan.frame(n) else { return nil }
        return (shown.ids[n], f.minY - y)
    }
    private func arrange(_ hold: (Int64?, Double)?) {
        for t in tiles.values { t.layer.isHidden = true; spare.append(t) }
        for h in heads.values { h.removeFromSuperlayer() }
        (tiles, heads, elements, anchor) = ([:], [:], [:], nil)
        plan = GridPlan(shown.stretches, width: width, wish: wish)
        setFrameSize(NSSize(width: width, height: max(plan.height + 12, enclosingScrollView?.contentSize.height ?? 0)))
        guard let clip = enclosingScrollView?.contentView else { return }
        if let id = hold?.0, let n = shown.ids.firstIndex(of: id), let f = plan.frame(n) { clip.scroll(to: NSPoint(x: 0, y: max(0, min(f.minY - (hold?.1 ?? 0), frame.height - clip.bounds.height)))) } else if hold == nil { clip.scroll(to: .zero) } else { clip.scroll(to: NSPoint(x: 0, y: max(0, min(clip.bounds.minY, frame.height - clip.bounds.height)))) }
        enclosingScrollView?.reflectScrolledClipView(clip)
        NSAccessibility.post(element: self, notification: .layoutChanged)
    }
    func widthChanged() { if abs(width - Double(frame.width)) > 0.5 { let t = top(); arrange(t.map { ($0.0, $0.1) }) }; place() }
    func scrolled() { place() }

    /// Layers for what can be seen, and a little beyond.
    private func place() {
        guard layer != nil else { wantsLayer = true; return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let v = visibleRect, see = plan.visible(v.minY - 200, v.maxY + 200), want = Set(see.ids.joined())
        for n in Array(tiles.keys) where !want.contains(n) { let t = tiles.removeValue(forKey: n)!; t.layer.isHidden = true; t.key = nil; spare.append(t) }
        for k in Array(heads.keys) where !see.parts.contains(k) { heads.removeValue(forKey: k)!.removeFromSuperlayer() }
        elements = elements.filter { want.contains($0.key) }
        for n in want where tiles[n] == nil { let t = spare.popLast() ?? fresh(); tiles[n] = t; t.layer.isHidden = false; t.layer.contents = nil; t.key = nil; fill(t, n) }
        if plan.hasHeads { for k in see.parts where heads[k] == nil { let h = CATextLayer(); h.fontSize = 17; h.font = NSFont.systemFont(ofSize: 17, weight: .semibold); h.contentsScale = scale; h.frame = CGRect(x: 2, y: plan.parts[k].y + 16, width: width, height: 24); colour(h, k); layer!.addSublayer(h); heads[k] = h } }
    }
    private func colour(_ h: CATextLayer, _ k: Int) { h.string = shown.stretches[k].title; h.foregroundColor = NSColor(skin.ink).cgColor }
    private var scale: CGFloat { window?.backingScaleFactor ?? 2 }
    private func fresh() -> Tile {
        let t = Tile()
        t.layer.cornerRadius = 5; t.layer.masksToBounds = true; t.layer.borderWidth = 0.5; t.layer.borderColor = NSColor.gray.withAlphaComponent(0.45).cgColor; t.layer.contentsGravity = .resizeAspectFill
        t.frame.cornerRadius = 5
        for (b, side) in [(t.badge, CATextLayerAlignmentMode.right), (t.heart, .left)] { b.fontSize = 11; b.font = NSFont.systemFont(ofSize: 11, weight: .bold); b.alignmentMode = side; b.foregroundColor = .white; b.contentsScale = scale; b.shadowOpacity = 0.9; b.shadowRadius = 2; b.shadowOffset = .zero; t.layer.addSublayer(b) }
        t.layer.addSublayer(t.frame)
        layer!.addSublayer(t.layer)
        return t
    }
    private func fill(_ t: Tile, _ n: Int) {
        guard shown.ids.indices.contains(n), let f = plan.frame(n), let p = shelf.photo(shown.ids[n]) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        t.id = p.id
        t.layer.frame = f
        t.frame.frame = t.layer.bounds
        let isSelected = selection.contains(p.id)
        t.frame.borderWidth = isSelected ? 3.5 : focus == p.id && window?.firstResponder === self ? 1.5 : 0
        t.frame.borderColor = isSelected ? NSColor(Color(hex: 0xFFC857)).cgColor : .white
        t.layer.backgroundColor = NSColor.gray.withAlphaComponent(0.22).cgColor
        let isAway = shelf.away.contains(p.folder)
        t.layer.opacity = isAway || p.state != .there ? 0.55 : 1
        let isLarge = f.width > 90
        t.badge.isHidden = !isLarge; t.heart.isHidden = !isLarge
        t.badge.string = isAway ? "AWAY" : p.kind == .video ? "▶ " + Self.clock(p.duration) : shelf.video[p.id] != nil ? "LIVE" : p.kind == .raw ? "RAW" : ""
        t.heart.string = (p.favourite ? "♥ " : "") + (p.edit != nil ? "✎ " : "") + String(repeating: "★", count: p.rating)
        t.badge.frame = CGRect(x: 6, y: f.height - 20, width: f.width - 12, height: 15)
        t.heart.frame = CGRect(x: 6, y: 6, width: f.width - 12, height: 15)
        let k = Previews.key(p, f.width * scale > 200 ? 420 : 160)
        guard t.key != k, let m = model else { return }
        t.key = k
        m.previews.get(k, isWanted: { [weak t] in t?.key == k }) { [weak t] i in if t?.key == k { CATransaction.begin(); CATransaction.setDisableActions(true); t?.layer.contents = i; CATransaction.commit() } }
    }
    static func clock(_ s: Double) -> String { let n = Int(min(1e7, max(0, s)).rounded()); return n >= 3_600 ? String(format: "%d:%02d:%02d", n / 3_600, n / 60 % 60, n % 60) : String(format: "%d:%02d", n / 60, n % 60) }
    func show(_ id: Int64?) {
        guard let id, let n = shown.ids.firstIndex(of: id), let f = plan.frame(n) else { return }
        scrollToVisible(f.insetBy(dx: 0, dy: -60))
        place()
    }

    // MARK: Mouse and keys

    private func index(_ e: NSEvent) -> Int? { plan.index(at: convert(e.locationInWindow, from: nil)) }
    private func select(_ n: Int, _ flags: NSEvent.ModifierFlags) {
        guard let m = model, shown.ids.indices.contains(n) else { return }
        let id = shown.ids[n]
        if flags.contains(.shift), let a = anchor ?? focus.flatMap({ shown.ids.firstIndex(of: $0) }) { m.selection = Set(shown.ids[min(a, n)...max(a, n)]); anchor = a } else if flags.contains(.command) { if m.selection.contains(id) { m.selection.remove(id) } else { m.selection.insert(id) }; anchor = n } else { m.selection = [id]; anchor = n }
        m.focus = id
    }
    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        guard let n = index(e) else {
            // A heading leads from years to months to days
            if let m = model, m.span != .days, plan.hasHeads, let k = heads.first(where: { plan.head($0.key).contains(convert(e.locationInWindow, from: nil)) })?.key { closer(k) } else if !e.modifierFlags.contains(.command) { model?.selection = [] }
            return
        }
        if e.clickCount == 2 { model?.open(shown.ids[n]) } else { select(n, e.modifierFlags) }
    }
    private func closer(_ k: Int) { guard let m = model else { return }; m.focus = shown.ids[plan.parts[k].range.lowerBound]; m.span = m.span == .years ? .months : .days; Task { try? await Task.sleep(for: .milliseconds(250)); m.reveal += 1 } }
    override func menu(for e: NSEvent) -> NSMenu? {
        guard let n = index(e), let m = model else { return nil }
        if !m.selection.contains(shown.ids[n]) { select(n, []) }
        return Actions.menu(m, m.chosen)
    }
    override func keyDown(with e: NSEvent) {
        guard let m = model else { return super.keyDown(with: e) }
        let now = focus.flatMap { shown.ids.firstIndex(of: $0) }, flags = e.modifierFlags.intersection([.shift])
        func go(_ n: Int?) { if let n, shown.ids.indices.contains(n) { select(n, flags); m.reveal += 1 } }
        switch e.keyCode {
        case 123: go(now.map { $0 - 1 } ?? 0)
        case 124: go(now.map { $0 + 1 } ?? 0)
        case 125: go(now.map { plan.beside($0, rows: 1) ?? $0 } ?? 0)
        case 126: go(now.map { plan.beside($0, rows: -1) ?? $0 } ?? 0)
        case 115: go(0)
        case 119: go(shown.ids.count - 1)
        case 36, 49, 76: if let f = focus { m.open(f) }
        case 53: m.selection = []
        case 116, 121: if let s = enclosingScrollView { let c = s.contentView; c.scroll(to: NSPoint(x: 0, y: max(0, min(frame.height - c.bounds.height, c.bounds.minY + (e.keyCode == 121 ? 0.9 : -0.9) * c.bounds.height)))); s.reflectScrolledClipView(c) }
        default: if !Actions.key(e, m) { super.keyDown(with: e) }
        }
    }
    override func selectAll(_ sender: Any?) { model?.selection = Set(shown.ids) }
    override func becomeFirstResponder() -> Bool { Task { @MainActor [weak self] in self?.redo() }; return true }
    override func resignFirstResponder() -> Bool { Task { @MainActor [weak self] in self?.redo() }; return true }
    private func redo() { for (n, t) in tiles { fill(t, n) } }

    // MARK: VoiceOver

    final class Element: NSAccessibilityElement {
        weak var view: GridView?
        var id: Int64 = 0
        override func accessibilityPerformPress() -> Bool { let (v, id) = (view, id); MainActor.assumeIsolated { v?.model?.open(id) }; return true }
        override func setAccessibilityFocused(_ f: Bool) { if f { let (v, id) = (view, id); MainActor.assumeIsolated { guard let m = v?.model else { return }; m.focus = id; m.selection = [id]; m.reveal += 1 } } }
    }
    static func words(_ p: Photo, _ s: Shelf) -> String {
        var out = [p.kind == .video ? "Video" : s.video[p.id] != nil ? "Live Photo" : "Picture", Wall.text(p.taken, "EEEEdMMMMyjmm"), p.name]
        if !p.caption.isEmpty { out.append(p.caption) }
        if p.favourite { out.append("favourite") }
        if p.rating > 0 { out.append("\(p.rating) stars") }
        if s.away.contains(p.folder) { out.append("its disk is not connected") }
        return out.joined(separator: ", ")
    }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .list }
    override func accessibilityLabel() -> String? { "Pictures, \(shown.ids.count.formatted())" }
    override func accessibilityChildren() -> [Any]? {
        let v = visibleRect
        return plan.visible(v.minY, v.maxY).ids.joined().compactMap { n -> Element? in
            guard shown.ids.indices.contains(n), let p = shelf.photo(shown.ids[n]), let f = plan.frame(n) else { return nil }
            let e = elements[n] ?? Element()
            elements[n] = e
            (e.view, e.id) = (self, p.id)
            e.setAccessibilityRole(.button); e.setAccessibilityParent(self); e.setAccessibilityLabel(Self.words(p, shelf)); e.setAccessibilitySelected(selection.contains(p.id)); e.setAccessibilityFrameInParentSpace(NSRect(x: f.minX, y: frame.height - f.maxY, width: f.width, height: f.height))
            return e
        }
    }
}
struct Grid: NSViewRepresentable {
    let model: PhotosModel
    @Environment(\.skin) private var skin
    final class Scroller: NSScrollView {
        var watch: NSObjectProtocol?
        override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); (documentView as? GridView)?.widthChanged() }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let w = watch { NotificationCenter.default.removeObserver(w); watch = nil }
            guard window != nil else { return }
            watch = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: contentView, queue: nil) { [weak self] _ in MainActor.assumeIsolated { (self?.documentView as? GridView)?.scrolled() } }
        }
    }
    func makeNSView(context: Context) -> Scroller {
        let s = Scroller(), g = GridView()
        s.drawsBackground = false; s.hasVerticalScroller = true; s.scrollerStyle = .overlay; s.autohidesScrollers = true
        s.contentView.postsBoundsChangedNotifications = true
        s.contentInsets = NSEdgeInsetsZero
        g.wantsLayer = true
        s.documentView = g
        return s
    }
    func updateNSView(_ s: Scroller, context: Context) {
        // Named here, so that SwiftUI calls again when one of them changes
        _ = (model.shown, model.shelf.turn, model.selection, model.focus, model.reveal, model.span)
        (s.documentView as? GridView)?.update(model, skin)
    }
}

/// What can be done with pictures, for menus and keys alike.
@MainActor enum Actions {
    static func menu(_ m: PhotosModel, _ ids: [Int64]) -> NSMenu {
        let menu = NSMenu(), n = ids.count
        guard n > 0 else { return menu }
        func add(_ t: String, _ go: @escaping @MainActor () -> Void) { menu.addItem(ActionItem(t, run: go)) }
        if m.source == .lost { add("Forget \(count(n, "Picture", "Pictures"))…") { m.forgetting = ids }; return menu }
        if n == 1 { add("Open") { m.open(ids[0]) } }
        add(ids.allSatisfy { m.shelf.photo($0)?.favourite == true } ? "Not a Favourite" : "Favourite") { m.favourite(ids) }
        let stars = NSMenuItem(title: "Rating", action: nil, keyEquivalent: ""), sm = NSMenu()
        for k in 0...5 { sm.addItem(ActionItem(k == 0 ? "None" : String(repeating: "★", count: k)) { m.rate(ids, k) }) }
        stars.submenu = sm; menu.addItem(stars)
        let albums = NSMenuItem(title: "Add to Album", action: nil, keyEquivalent: ""), am = NSMenu()
        for a in m.shelf.albums where a.rules == nil { am.addItem(ActionItem(a.name) { m.act { try $0.add(ids, to: a.id) } }) }
        if !am.items.isEmpty { am.addItem(.separator()) }
        am.addItem(ActionItem("New Album…") { m.sheet = .albumName(nil, ids) })
        albums.submenu = am; menu.addItem(albums)
        if let a = m.handAlbum { add("Take Out of “\(a.name)”") { m.act { try $0.remove(ids, from: a.id) } } }
        add("Tags…") { m.sheet = .tags(ids) }
        let isHidden = ids.allSatisfy { m.shelf.photo($0)?.hidden == true }
        add(isHidden ? "Show Again" : "Hide") { m.hide(ids, !isHidden) }
        menu.addItem(.separator())
        add("Export \(count(n, "Picture", "Pictures"))…") { m.sheet = .export(ids) }
        add("Show in Finder") { m.finder(ids) }
        add("Open in Another App") { m.openElsewhere(ids) }
        return menu
    }
    /// Letters and digits without ⌘. True when it was one of them.
    static func key(_ e: NSEvent, _ m: PhotosModel) -> Bool {
        guard e.modifierFlags.intersection([.command, .control, .option]).isEmpty, let c = e.charactersIgnoringModifiers?.lowercased(), !m.chosen.isEmpty, m.source != .lost else { return false }
        switch c {
        case "f": m.favourite(m.chosen)
        case "0", "1", "2", "3", "4", "5": m.rate(m.chosen, Int(c)!)
        case "i" where m.viewing != nil: m.hasInfo.toggle()
        default: return false
        }
        return true
    }
}

import AVKit
import NovrinUI
import PhotosCore
import SwiftUI

/// One picture or video, large.
struct Viewer: View {
    @Bindable var model: PhotosModel
    let id: Int64
    @State private var small: CGImage?
    @Environment(\.skin) private var skin
    var body: some View {
        let p = model.shelf.photo(id)
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Button { model.close() } label: { Label("Back", systemImage: "chevron.left") }.buttonStyle(.chip)
                IconButton("Previous", "arrow.left") { model.step(-1) }.disabled(model.shown.ids.first == id)
                IconButton("Next", "arrow.right") { model.step(1) }.disabled(model.shown.ids.last == id)
                Text(verbatim: p?.name ?? "").font(.system(size: 14, weight: .semibold)).lineLimit(1).truncationMode(.middle).padding(.leading, 6)
                Spacer(minLength: 4)
                if let p {
                    if model.shelf.video[id] != nil { IconButton(model.playsLive ? "Show the still picture" : "Play the Live Photo", "livephoto.play", isOn: model.playsLive) { model.toggleLive() } }
                    IconButton("Favourite", p.favourite ? "heart.fill" : "heart", isOn: p.favourite) { model.favourite([id]) }
                    if p.kind != .video { Button("Edit") { model.isEditing = true }.buttonStyle(.chip) }
                    IconButton("Slideshow", "play.rectangle") { model.slides() }
                    IconButton("Export…", "square.and.arrow.up") { model.sheet = .export([id]) }
                    IconButton("Information", "info.circle", isOn: model.hasInfo) { model.hasInfo.toggle() }
                }
            }
            .padding(.horizontal, 24)
            HStack(spacing: 12) {
                ZStack {
                    Color.black
                    if let p, p.kind == .video || model.playsLive { if let f = model.film { Film(url: f, loops: model.playsLive).id(f) } else if model.viewProblem == nil { ProgressView().controlSize(.small).environment(\.colorScheme, .dark) } } else {
                        Zoom(image: model.large ?? small, dots: p.map { CGSize(width: $0.shown.width, height: $0.shown.height) } ?? .zero, name: p.map { GridView.words($0, model.shelf) } ?? "", need: { model.need($0) }, key: keys).id(id)
                    }
                    if let t = model.viewProblem { VStack { Spacer(); Text(verbatim: t + (small != nil ? " This is only the small preview." : "")).font(.system(size: 13, weight: .medium)).foregroundStyle(.white).padding(.horizontal, 14).padding(.vertical, 8).background(.black.opacity(0.75), in: .rect(cornerRadius: 9)).padding(16) } }
                }
                .clipShape(.rect(cornerRadius: 16)).frame(maxWidth: .infinity, maxHeight: .infinity)
                if model.hasInfo, let p { Info(model: model, p: p).frame(width: 270).id(id) }
            }
            .padding(.horizontal, 24).padding(.bottom, 16)
        }
        .padding(.top, 16)
        .task(id: id) { small = nil; if let p { model.previews.get(Previews.key(p, 420)) { if model.viewing == p.id { small = $0 } } } }
    }
    private func keys(_ e: NSEvent) -> Bool {
        switch e.keyCode {
        case 123: model.step(-1)
        case 124: model.step(1)
        case 53, 36, 49: model.close()
        default: return Actions.key(e, model)
        }
        return true
    }
}
/// Apple's player, without its way to other apps.
struct Film: NSViewRepresentable {
    let url: URL
    var loops = false
    final class Holder { var watch: NSObjectProtocol? }
    func makeCoordinator() -> Holder { Holder() }
    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView(), a = AVURLAsset(url: url, options: [AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue]), p = AVPlayer(playerItem: AVPlayerItem(asset: a))
        p.allowsExternalPlayback = false
        v.player = p
        v.controlsStyle = loops ? .none : .inline
        v.allowsPictureInPicturePlayback = false; v.showsSharingServiceButton = false; v.updatesNowPlayingInfoCenter = false
        if loops { context.coordinator.watch = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: p.currentItem, queue: .main) { [weak p] _ in MainActor.assumeIsolated { p?.seek(to: .zero); p?.play() } }; p.play() }
        return v
    }
    func updateNSView(_ v: AVPlayerView, context: Context) {}
    static func dismantleNSView(_ v: AVPlayerView, coordinator c: Holder) { v.player?.pause(); v.player = nil; if let w = c.watch { NotificationCenter.default.removeObserver(w) } }
}

/// A picture that can be zoomed with two fingers, the wheel, a double click or ⌘+ and ⌘−, and moved about.
struct Zoom: NSViewRepresentable {
    let image: CGImage?, dots: CGSize, name: String
    let need: (Int) -> Void, key: (NSEvent) -> Bool
    /// The one on the screen, for the menu.
    static weak var front: ZoomView?
    func makeNSView(context: Context) -> ZoomView { let v = ZoomView(); Self.front = v; return v }
    func updateNSView(_ v: ZoomView, context: Context) { (v.need, v.key, v.name) = (need, key, name); v.set(image, dots) }
}
final class ZoomView: NSView {
    var need: ((Int) -> Void)?, key: ((NSEvent) -> Bool)?, name = ""
    private let picture = CALayer()
    private var dots = CGSize.zero, centre = CGPoint(x: 0.5, y: 0.5)
    /// 1 shows all of it.
    private(set) var zoom = 1.0
    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true; layer!.masksToBounds = true; picture.contentsGravity = .resize; picture.minificationFilter = .trilinear; layer!.addSublayer(picture) }
    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if window != nil { DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { if let s = self, let w = s.window, !(w.firstResponder is NSText) { w.makeFirstResponder(s) } } } } }
    func set(_ i: CGImage?, _ d: CGSize) { picture.contents = i; dots = d; place() }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); place() }
    private var scale: Double { Double(window?.backingScaleFactor ?? 2) }
    /// How large all of it is when it just fits; small pictures are not blown up.
    private var fit: Double { guard dots.width > 0, dots.height > 0, bounds.width > 1 else { return 1 }; return min(1 / scale, bounds.width / dots.width, bounds.height / dots.height) }
    /// One dot of the picture on one dot of the screen, or twice as large for small ones.
    private var most: Double { max(4, 3 / scale / fit) }
    private func place() {
        guard dots.width > 0, bounds.width > 1 else { return }
        let w = dots.width * fit * zoom, h = dots.height * fit * zoom
        func within(_ c: Double, _ size: Double, _ room: Double) -> Double { size <= room ? 0.5 : min(1 - room / size / 2, max(room / size / 2, c)) }
        centre = CGPoint(x: within(centre.x, w, bounds.width), y: within(centre.y, h, bounds.height))
        CATransaction.begin(); CATransaction.setDisableActions(true)
        picture.frame = CGRect(x: bounds.midX - centre.x * w, y: bounds.midY - centre.y * h, width: w, height: h)
        CATransaction.commit()
        // In steps, so that pinching does not ask for a new picture each time
        let side = max(w, h) * scale
        need?([1_600, 3_200, 6_400, 12_800].first { Double($0) >= side * 0.95 } ?? 65_000)
    }
    func set(zoom z: Double, at p: CGPoint? = nil) {
        let p = p ?? CGPoint(x: bounds.midX, y: bounds.midY), new = min(most, max(1, z)), f = picture.frame
        guard f.width > 0 else { return }
        // What is under the fingers stays there
        let u = CGPoint(x: (p.x - f.minX) / f.width, y: (p.y - f.minY) / f.height)
        zoom = new
        let w = dots.width * fit * new, h = dots.height * fit * new
        centre = CGPoint(x: u.x + (bounds.midX - p.x) / w, y: u.y + (bounds.midY - p.y) / h)
        place()
    }
    override func magnify(with e: NSEvent) { set(zoom: zoom * (1 + e.magnification), at: convert(e.locationInWindow, from: nil)) }
    override func scrollWheel(with e: NSEvent) {
        if e.modifierFlags.contains(.command) || !e.hasPreciseScrollingDeltas { set(zoom: zoom * (1 + e.scrollingDeltaY * (e.hasPreciseScrollingDeltas ? 0.01 : 0.1)), at: convert(e.locationInWindow, from: nil)) } else { move(e.scrollingDeltaX, -e.scrollingDeltaY) }
    }
    private func move(_ x: Double, _ y: Double) { let f = picture.frame; guard zoom > 1, f.width > 0 else { return }; centre.x -= x / f.width; centre.y -= y / f.height; place() }
    override func mouseDragged(with e: NSEvent) { move(e.deltaX, -e.deltaY) }
    override func mouseDown(with e: NSEvent) { window?.makeFirstResponder(self); if e.clickCount == 2 { set(zoom: zoom > 1.01 ? 1 : max(2, 1 / scale / fit), at: convert(e.locationInWindow, from: nil)) } }
    override func keyDown(with e: NSEvent) { if key?(e) != true { super.keyDown(with: e) } }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .image }
    override func accessibilityLabel() -> String? { name }
}

struct Info: View {
    let model: PhotosModel, p: Photo
    @State private var caption = ""
    @FocusState private var isWriting: Bool
    @Environment(\.skin) private var skin
    private func line(_ name: String, _ text: String?) -> some View { Group { if let t = text, !t.isEmpty { VStack(alignment: .leading, spacing: 1) { Text(verbatim: name).font(.system(size: 11)).foregroundStyle(skin.soft); Text(verbatim: t).font(.system(size: 12.5)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }.accessibilityElement(children: .combine) } } }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 11) {
                Text(verbatim: Wall.text(p.taken, "EEEEdMMMMyjmm")).font(.system(size: 14, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                if p.isFileDate { Note("There is no date in the file; this is the date of the file.") }
                Stars(rating: p.rating) { model.rate([p.id], $0) }.foregroundStyle(skin.accent(.orange))
                TextField("Caption", text: $caption, prompt: Text("Write a caption"), axis: .vertical).lineLimit(1...6).textFieldStyle(.roundedBorder).focused($isWriting).onSubmit { model.caption(p.id, caption) }
                    .onChange(of: caption) { if isWriting { model.draft = (p.id, caption) } }
                    .onChange(of: isWriting) { if !isWriting { model.caption(p.id, caption) } }.onDisappear { model.caption(p.id, caption) }
                Flow { ForEach(model.shelf.tags[p.id] ?? [], id: \.self) { t in Text(verbatim: t).font(.system(size: 12)).padding(.horizontal, 8).padding(.vertical, 3).background(skin.faint, in: .capsule) }; Button("Tags…") { model.sheet = .tags([p.id]) }.modifier(PaneButton()) }
                Divider()
                line("Camera", p.camera); line("Lens", p.lens); line("Exposure", p.exposure)
                line("Size", "\(p.width.formatted(.number.grouping(.never))) × \(p.height.formatted(.number.grouping(.never))) · \(bytes(p.size))" + (p.duration > 0 ? " · \(GridView.clock(p.duration))" : "") + (p.frames > 1 ? " · \(p.frames) pictures" : ""))
                line("Place", p.place.map { Places.text($0.latitude, $0.longitude) })
                line("Folder", model.shelf.url(p).map { ($0.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath })
                if let a = names { line("Albums", a) }
                if let s = model.seen {
                    line("Things in it, as macOS guesses", s.things.map(\.name).joined(separator: ", "))
                    if p.faces > 0 { line("Faces", p.faces.formatted()) }
                    line("Words in it", String(s.text.prefix(1_500)))
                }
                HStack { Button("Show in Finder") { model.finder([p.id]) }.modifier(PaneButton()) }
            }
            .padding(16).frame(width: 270, alignment: .leading)
        }
        .modifier(PaneBack())
        .onAppear { caption = p.caption }
        .onChange(of: p.caption) { if !isWriting { caption = p.caption } }
    }
    private var names: String? { let a = model.shelf.albums.filter { $0.members.contains(p.id) }.map(\.name); return a.isEmpty ? nil : a.joined(separator: ", ") }
}

/// Pictures one after the other over the whole window.
struct Slideshow: View {
    @Bindable var model: PhotosModel
    @State private var image: CGImage?
    @State private var next: CGImage?
    @State private var isPaused = false
    @State private var turn = 0
    final class Keys: NSView {
        var go: ((UInt16) -> Void)?
        override var acceptsFirstResponder: Bool { true }
        override func viewDidMoveToWindow() { DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { if let s = self { s.window?.makeFirstResponder(s) } } } }
        override func keyDown(with e: NSEvent) { if [49, 53, 123, 124].contains(e.keyCode) { go?(e.keyCode) } else { super.keyDown(with: e) } }
        override func mouseDown(with e: NSEvent) { go?(124) }
    }
    struct Catcher: NSViewRepresentable { let go: (UInt16) -> Void; func makeNSView(context: Context) -> Keys { Keys() }; func updateNSView(_ v: Keys, context: Context) { v.go = go } }
    /// Videos are left out: they have their own player.
    private var all: [Int64] { model.shown.ids.filter { model.shelf.photo($0).map { $0.kind != .video } ?? false } }
    var body: some View {
        ZStack {
            Color.black
            if let i = image { Image(decorative: i, scale: 1).resizable().aspectRatio(contentMode: .fit).id(turn).transition(.opacity) }
            Catcher { k in switch k { case 49: isPaused.toggle(); case 53: model.isSliding = false; case 123: step(-1); default: step(1) } }.accessibilityLabel("Slideshow")
            VStack {
                HStack { Spacer(); IconButton(isPaused ? "Go on" : "Pause", isPaused ? "play.fill" : "pause.fill") { isPaused.toggle() }; Button("End") { model.isSliding = false }.buttonStyle(.chip) }.padding(16)
                Spacer()
            }
        }
        .ignoresSafeArea()
        .task(id: model.viewing) { await load() }
        .task(id: "\(isPaused) \(turn)") { if !isPaused, image != nil { try? await Task.sleep(for: .seconds(model.setting.slideSeconds)); if !Task.isCancelled { step(1) } } }
        .onAppear { if let v = model.viewing, !all.contains(v) { model.viewing = all.first; if all.isEmpty { model.isSliding = false } } }
    }
    private func step(_ by: Int) {
        let a = all
        guard !a.isEmpty, let v = model.viewing else { model.isSliding = false; return }
        let n = ((a.firstIndex(of: v) ?? 0) + by + a.count) % a.count
        if a[n] == v { turn += 1 } else { model.viewing = a[n]; model.focus = a[n]; model.selection = [a[n]] }
    }
    private func load() async {
        guard let id = model.viewing, let p = model.shelf.photo(id) else { return }
        for _ in 0..<150 where model.viewing == id && model.large == nil && model.viewProblem == nil { try? await Task.sleep(for: .milliseconds(40)); if Task.isCancelled { return } }
        if let l = model.large { show(l) } else { model.previews.get(Previews.key(p, 420)) { show($0) } }
    }
    private func show(_ i: CGImage) { withAnimation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .easeInOut(duration: 0.6)) { image = i; turn += 1 } }
}

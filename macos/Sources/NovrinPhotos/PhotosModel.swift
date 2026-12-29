import AppKit
import PhotosCore
import SwiftUI

/// Which pictures the grid shows.
enum Source: Hashable {
    case all, favourites, videos, live, hidden, lost, album(Int64), area(Area)
    var emptyText: String {
        switch self {
        case .all: "No pictures here yet."
        case .favourites: "Nothing is marked as a favourite yet. Press F on a picture."
        case .videos: "There are no videos."
        case .live: "There are no Live Photos."
        case .hidden: "Nothing is hidden."
        case .lost: "Everything you made notes about is where it should be."
        case .album: "This album is empty. Add pictures from Photos: select them, then choose an album."
        case .area: "There is nothing here any more."
        }
    }
}
enum Sheet: Identifiable, Equatable {
    case export([Int64]), importing(URL?), rules(Int64?, Filter), tags([Int64]), albumName(Int64?, [Int64])
    var id: String { switch self { case .export: "export"; case .importing: "import"; case .rules: "rules"; case .tags: "tags"; case .albumName: "album" } }
}

@MainActor @Observable final class PhotosModel {
    @ObservationIgnored let engine: Engine
    @ObservationIgnored let previews: Previews
    var section = Section.photos { didSet { if section != oldValue { leave() } } }
    var isLight = false
    private(set) var shelf = Shelf()
    private(set) var status = PhotosCore.Status()
    private(set) var setting = Settings()
    var messages: [String] = []
    /// Set when the folder of the app cannot be used at all.
    var problem: String?
    var sheet: Sheet?

    // What the grid shows
    var album: Source? { didSet { if album != oldValue { leave() } } }
    var area: Area? { didSet { if area != oldValue { leave() } } }
    var question = "" { didSet { if question != oldValue { list(after: 0.15) } } }
    var rules: [Rule] = [] { didSet { if rules != oldValue { list() } } }
    var span = Span.days { didSet { if span != oldValue { list() } } }
    private(set) var shown = Shown()
    private(set) var isListing = false
    var selection: Set<Int64> = []
    var focus: Int64?
    /// Raised when the grid is to scroll to `focus`.
    var reveal = 0
    var wantsSearch = 0

    // The large view
    var viewing: Int64? { didSet { if viewing != oldValue { isEditing = false; load() } } }
    private(set) var large: CGImage?
    private(set) var viewProblem: String?
    private(set) var film: URL?
    @ObservationIgnored private var largeID: Int64?
    @ObservationIgnored private var largeSide = 0
    var isEditing = false { didSet { if !isEditing { openEdit = nil } } }
    /// Changes in the editor that were not saved yet.
    @ObservationIgnored var openEdit: (id: Int64, edit: Edit?)?
    var hasInfo = true
    /// The editor opens with the frame for cropping.
    var crops = false
    var playsLive = false
    private(set) var seen: Seen?
    var isSliding = false

    // Duplicates
    private(set) var twins: Twins?
    private(set) var twinProgress: Double?
    private(set) var sharpness: [Int64: Double] = [:]
    var marked: Set<Int64> = []
    var sort = Twins.Sort.exact
    private(set) var moving: Int?
    private(set) var batches: [Batch] = []
    private(set) var lastReport: TrashReport?
    private(set) var twinsAreOld = false
    // Copies
    private(set) var transfer: Progress?
    private(set) var result: Transfer?
    private(set) var resultIsImport = false
    @ObservationIgnored private var stopper = Stop()

    // Each on a queue of its own, so that a slow disk does not hold up the rest
    @ObservationIgnored private let listing = DispatchQueue(label: "org.novrin.photos.list", qos: .userInitiated)
    @ObservationIgnored private let working = DispatchQueue(label: "org.novrin.photos.work", qos: .userInitiated)
    @ObservationIgnored private let opening = DispatchQueue(label: "org.novrin.photos.open", qos: .userInitiated)
    @ObservationIgnored private let copying = DispatchQueue(label: "org.novrin.photos.copy", qos: .userInitiated)
    @ObservationIgnored private var turn = 0
    @ObservationIgnored private var viewTurn = 0
    @ObservationIgnored private var waits: Task<Void, Never>?
    @ObservationIgnored private var relist: Task<Void, Never>?
    @ObservationIgnored private var lastList = Date.distantPast
    /// Shows files in the Finder or opens them; the self-test puts its own here.
    @ObservationIgnored var hand: ([URL], Bool) -> Void = { u, isFinder in if isFinder { NSWorkspace.shared.activateFileViewerSelecting(u) } else { for x in u { NSWorkspace.shared.open(x) } } }

    final class Stop: @unchecked Sendable { private let turn = NSLock(); private var on = false; var isSet: Bool { turn.withLock { on } }; func set() { turn.withLock { on = true } } }

    init(engine: Engine) { self.engine = engine; previews = Previews(engine) }
    func start() {
        engine.start { [weak self] s, st in DispatchQueue.main.async { MainActor.assumeIsolated { self?.take(s, st) } } }
        setting = engine.setting
        refreshBatches()
    }
    private func take(_ s: Shelf?, _ st: PhotosCore.Status) {
        if status != st { status = st }
        guard let s else { return }
        shelf = s
        if case .album(let id)? = album, !s.albums.contains(where: { $0.id == id }) { album = nil }
        if twins != nil { twinsAreOld = twins!.groups.contains { !$0.isFresh(in: s) } }
        // While pictures come in, the grid follows once a second
        guard relist == nil else { return }
        relist = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, 1 - Date.now.timeIntervalSince(self?.lastList ?? .distantPast))))
            self?.relist = nil
            self?.list()
        }
    }
    func say(_ e: any Error) { say((e as? LocalizedError)?.errorDescription ?? e.localizedDescription) }
    func say(_ t: String) { if !messages.contains(t) { messages.append(t) } }
    /// Does something with the library, one after the other, and tells what did not work.
    func act(_ body: @escaping @Sendable (Engine) throws -> Void, then: (@MainActor () -> Void)? = nil) {
        let e = engine
        away(working, { try body(e) }) { [weak self] r in if case .failure(let x) = r { self?.say(x) } else { then?() } }
    }
    func set(_ change: (inout Settings) -> Void) { var s = setting; change(&s); setting = s; act { [s] in try $0.set(s) } }

    // MARK: The list

    var source: Source? {
        switch section { case .photos: .all; case .albums: album; case .places: area.map { .area($0) }; default: nil }
    }
    var title: String {
        switch source {
        case .all, nil: "Photos"
        case .favourites: "Favourites"; case .videos: "Videos"; case .live: "Live Photos"; case .hidden: "Hidden"; case .lost: "Not Found"
        case .album(let id): shelf.albums.first { $0.id == id }?.name ?? ""
        case .area(let a): Places.text(a.latitude, a.longitude)
        }
    }
    /// An album filled by hand, whose pictures stay in the order they were added.
    var handAlbum: Album? { if case .album(let id)? = source, let a = shelf.albums.first(where: { $0.id == id }), a.rules == nil { return a }; return nil }
    private func leave() {
        (selection, focus, viewing, isSliding) = ([], nil, nil, false)
        question = ""; rules = []
        shown = Shown()
        list()
        if section == .duplicates { refreshBatches() }
    }
    var filter: Filter { Filter(rules + (question.allSatisfy(\.isWhitespace) ? [] : [.words(question)])) }
    func list(after wait: Double = 0) {
        waits?.cancel()
        turn += 1
        guard let source else { shown = Shown(); return }
        isListing = true
        let turn = turn
        waits = Task { [weak self] in
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard let self, !Task.isCancelled, turn == self.turn else { return }
            let (s, f, e, span) = (shelf, filter, engine, span)
            away(listing, { try Self.pick(source, f, s, e, span) }) { [weak self] r in
                guard let self, turn == self.turn else { return }
                isListing = false
                lastList = .now
                switch r {
                case .success(let x):
                    if x != shown { shown = x }
                    let have = selection.isEmpty && focus == nil && viewing == nil ? [] : Set(x.ids)
                    if !selection.isSubset(of: have) { selection.formIntersection(have) }
                    if let f = focus, !have.contains(f) { focus = nil }
                    if let v = viewing, !have.contains(v) { viewing = nil }
                case .failure(let x): say(x)
                }
            }
        }
    }
    nonisolated static func pick(_ source: Source, _ f: Filter, _ s: Shelf, _ e: Engine, _ span: Span) throws -> Shown {
        var ids: [Int64], by: Span? = span
        switch source {
        case .hidden: ids = s.order.filter { s.photo($0)?.hidden == true }
        case .lost: return Shown(s.lost.map(\.id), by: nil, in: s)
        case .album(let id):
            guard let a = s.albums.first(where: { $0.id == id }) else { return Shown() }
            if let r = a.rules { ids = try e.pick(r, from: s.order, in: s) } else { by = nil; ids = a.members.filter { s.photo($0).map { $0.state == .there && $0.isKnown && s.folder($0.folder) != nil } ?? false } }
        case .favourites: ids = try e.pick(Filter([.favourite]), from: s.order, in: s)
        case .videos: ids = try e.pick(Filter([.kind(.video)]), from: s.order, in: s)
        case .live: ids = try e.pick(Filter([.live]), from: s.order, in: s)
        case .area(let a): ids = try e.pick(Filter([.area(a)]), from: s.order, in: s)
        case .all: ids = s.order
        }
        if source != .hidden { ids = ids.filter { s.photo($0)?.hidden != true } }
        return Shown(f.rules.isEmpty ? ids : try e.pick(f, from: ids, in: s), by: by, in: s)
    }

    // MARK: Notes

    /// The picture in the large view, or the selected ones.
    var chosen: [Int64] { if let v = viewing { return [v] }; return shown.ids.filter(selection.contains) }
    func favourite(_ ids: [Int64]) {
        guard !ids.isEmpty else { return }
        let on = !ids.allSatisfy { shelf.photo($0)?.favourite == true }
        act { try $0.note(ids) { $0.favourite = on } }
    }
    func rate(_ ids: [Int64], _ n: Int) { if !ids.isEmpty { act { try $0.note(ids) { $0.rating = n } } } }
    func hide(_ ids: [Int64], _ on: Bool) { if !ids.isEmpty { act { try $0.note(ids) { $0.hidden = on } } } }
    /// A caption that is being written, so that quitting does not lose it.
    @ObservationIgnored var draft: (id: Int64, text: String)?
    /// Before the app ends: what was written, and all that is still in the line.
    func flush() {
        if let d = draft { caption(d.id, d.text) }
        let all = DispatchSemaphore(value: 0)
        working.async { all.signal() }
        // Not for ever: a disk may not answer
        _ = all.wait(timeout: .now() + 5)
    }
    /// Pictures under Not Found whose notes the user wants to delete, until the question is answered.
    var forgetting: [Int64]?
    func forget(_ ids: [Int64]) { act { try $0.forget(ids) } }
    func caption(_ id: Int64, _ t: String) { if draft?.id == id { draft = nil }; if shelf.photo(id)?.caption != t { act { try $0.note([id]) { $0.caption = t } } } }
    func finder(_ ids: [Int64]) { files(ids) { [weak self] in self?.hand($0, true) } }
    func openElsewhere(_ ids: [Int64]) { files(Array(ids.prefix(20))) { [weak self] in self?.hand($0, false) } }
    private func files(_ ids: [Int64], _ then: @escaping @MainActor ([URL]) -> Void) {
        guard !ids.isEmpty else { return }
        let e = engine
        away(opening, { try ids.prefix(200).map { try e.url($0) } }) { [weak self] r in switch r { case .success(let u): then(u); case .failure(let x): self?.say(x) } }
    }

    // MARK: The large view

    func open(_ id: Int64) { focus = id; if !selection.contains(id) { selection = [id] }; viewing = id }
    func step(_ by: Int) {
        guard let v = viewing, let n = shown.ids.firstIndex(of: v), shown.ids.indices.contains(n + by) else { return }
        viewing = shown.ids[n + by]
        focus = viewing
        selection = [shown.ids[n + by]]
    }
    func close() { viewing = nil; isSliding = false; reveal += 1 }
    private func load() {
        viewTurn += 1
        (large, largeID, largeSide, viewProblem, film, playsLive, seen) = (nil, nil, 0, nil, nil, false, nil)
        guard let id = viewing, let p = shelf.photo(id) else { return }
        let (e, turn) = (engine, viewTurn)
        away(listing, { e.seen(id) }) { [weak self] r in if turn == self?.viewTurn { self?.seen = try? r.get() } }
        if p.kind == .video { away(opening, { try e.url(id) }) { [weak self] r in guard let self, turn == viewTurn else { return }; switch r { case .success(let u): film = u; case .failure(let x): viewProblem = (x as? LocalizedError)?.errorDescription } } } else { need(1_600) }
    }
    /// Reads the picture so that its longer side has this many dots.
    func need(_ side: Int) {
        guard let id = viewing, let p = shelf.photo(id), p.kind != .video else { return }
        let full = max(p.shown.width, p.shown.height), want = min(full, side)
        guard largeID != id || largeSide < want else { return }
        largeID = id; largeSide = want
        let (e, turn, edit) = (engine, viewTurn, p.edit)
        away(opening, { try e.view(id, side: want, edit: edit) }) { [weak self] r in
            guard let self, turn == viewTurn, largeSide == want else { return }
            switch r { case .success(let d): large = d.image; case .failure(let x): viewProblem = (x as? LocalizedError)?.errorDescription ?? x.localizedDescription }
        }
    }
    func toggleLive() {
        guard let id = viewing, let v = shelf.video[id] else { return }
        if playsLive { playsLive = false; return }
        let (e, turn) = (engine, viewTurn)
        away(opening, { try e.url(v) }) { [weak self] r in guard let self, turn == viewTurn else { return }; switch r { case .success(let u): film = u; playsLive = true; case .failure(let x): say(x) } }
    }
    /// The editor stays open until the edit is kept: when that fails, nothing the user set is gone.
    func save(_ edit: Edit?, of id: Int64, then: (@MainActor (Bool) -> Void)? = nil) {
        let e = engine
        away(working, { try e.set(edit: edit, of: id) }) { [weak self] r in
            guard let self else { return }
            if case .failure(let x) = r { say(x); then?(false); return }
            if viewing == id { isEditing = false; Task { @MainActor in try? await Task.sleep(for: .milliseconds(50)); if self.viewing == id { self.load() } } }
            then?(true)
        }
    }
    func slides() { guard let f = viewing ?? chosen.first ?? shown.ids.first else { return }; viewing = f; isSliding = true }

    // MARK: Duplicates

    func lookForTwins() {
        guard twinProgress == nil, moving == nil else { return }
        twinProgress = 0
        stopper = Stop()
        let (e, stop) = (engine, stopper)
        away(copying, { () -> (Twins, [Int64: Double]) in
            var told = Date.distantPast
            let t = try e.twins(isCancelled: { stop.isSet }) { p in if Date.now.timeIntervalSince(told) > 0.1 { told = .now; DispatchQueue.main.async { MainActor.assumeIsolated { [weak self] in if self?.twinProgress != nil { self?.twinProgress = p } } } } }
            var s: [Int64: Double] = [:]
            for g in t.groups where g.sort != .exact { for id in g.ids { s[id] = e.sharpness(id) } }
            return (t, s)
        }) { [weak self] r in
            guard let self else { return }
            twinProgress = nil
            if stop.isSet { return }
            switch r { case .success(let x): (twins, sharpness, marked, lastReport, twinsAreOld) = (x.0, x.1, [], nil, false); case .failure(let x): say(x) }
        }
    }
    func stop() { stopper.set(); engine.stopTransfer() }
    /// All but the first one of a group. Those that have to stay because another group needs them are left out.
    func markOthers(_ groups: [Twins.Group]) { for g in groups { marked.subtract([g.ids[0]]); marked.formUnion(g.ids.dropFirst().filter { shelf.photo($0)?.state == .there }) } }
    /// Every group has to keep one.
    var emptyGroups: [Twins.Group] { twins?.groups.filter { $0.ids.allSatisfy(marked.contains) } ?? [] }
    func trash() {
        guard let t = twins, !marked.isEmpty, moving == nil, emptyGroups.isEmpty else { return }
        let (e, m) = (engine, marked), groups = t.groups.filter { $0.ids.contains(where: m.contains) }
        moving = 0
        stopper = Stop()
        let stop = stopper
        away(copying, { try e.trash(m, of: groups, isCancelled: { stop.isSet }) { n in DispatchQueue.main.async { MainActor.assumeIsolated { [weak self] in if self?.moving != nil { self?.moving = n } } } } }) { [weak self] r in
            guard let self else { return }
            moving = nil
            switch r { case .success(let x): lastReport = x; case .failure(let x): say(x) }
            // What went is out of the groups; what stayed keeps its mark off
            marked = []
            Task { @MainActor [weak self] in try? await Task.sleep(for: .milliseconds(150)); self?.tidyTwins() }
            refreshBatches()
        }
    }
    private func tidyTwins() {
        guard var t = twins else { return }
        t.groups = t.groups.compactMap { g in let left = g.ids.filter { shelf.photo($0)?.state == .there }; return left.count == g.ids.count ? g : left.count > 1 ? g.only(left) : nil }
        twins = t
        twinsAreOld = t.groups.contains { !$0.isFresh(in: shelf) }
    }
    func putBack(_ b: String) {
        guard moving == nil else { return }
        let e = engine
        away(copying, { try e.putBack(b) }) { [weak self] r in
            guard let self else { return }
            switch r {
            case .success(let x):
                lastReport = nil
                if x.failed.isEmpty { twins = nil } else { say("\(count(x.done, "file is", "files are")) back. \(count(x.failed.count, "file", "files")) could not be put back: " + x.failed.prefix(3).map { "\($0.name): \($0.reason)" }.joined(separator: " ")) }
            case .failure(let x): say(x)
            }
            refreshBatches()
        }
    }
    func forget(batch b: String) { act({ try $0.forget(batch: b) }) { [weak self] in self?.refreshBatches() } }
    func refreshBatches() { let e = engine; away(working, { try e.batches() }) { [weak self] r in if let b = try? r.get(), self?.batches != b { self?.batches = b } } }

    // MARK: Folders and copies

    func add(_ urls: [URL]) { for u in urls { act { try $0.add(u) } } }
    func pick() {
        let p = NSOpenPanel()
        (p.canChooseFiles, p.canChooseDirectories, p.allowsMultipleSelection) = (false, true, true)
        p.prompt = "Add"; p.message = "Pick a folder with pictures. They stay where they are."
        p.begin { [weak self] r in if r == .OK { self?.add(p.urls) } }
    }
    func move(_ f: Folder) {
        let p = NSOpenPanel()
        (p.canChooseFiles, p.canChooseDirectories) = (false, true)
        p.prompt = "This Is It"; p.message = "Where is “\(f.name)” now?"
        p.begin { [weak self] r in if r == .OK, let u = p.url { self?.act { try $0.move(f.id, to: u) } } }
    }
    private func tell(_ p: Progress) { if transfer != nil { transfer = p } }
    private func finish(_ r: Result<Transfer, any Error>) { transfer = nil; switch r { case .success(let x): result = x; case .failure(let x): sheet = nil; say(x) } }
    func clearResult() { result = nil }
    func importAll(_ from: URL, into f: Int64, _ d: DayFolders) {
        guard transfer == nil else { return }
        (transfer, result, resultIsImport, stopper) = (Progress(), nil, true, Stop())
        let (e, stop) = (engine, stopper)
        away(copying, { try e.importAll(from: from, into: f, by: d, isCancelled: { stop.isSet }) { p in DispatchQueue.main.async { MainActor.assumeIsolated { [weak self] in self?.tell(p) } } } }) { [weak self] in self?.finish($0) }
    }
    func export(_ ids: [Int64], to u: URL, _ r: Recipe) {
        guard transfer == nil else { return }
        (transfer, result, resultIsImport, stopper) = (Progress(), nil, false, Stop())
        let (e, stop) = (engine, stopper)
        away(copying, { try e.export(ids, to: u, r, isCancelled: { stop.isSet }) { p in DispatchQueue.main.async { MainActor.assumeIsolated { [weak self] in self?.tell(p) } } } }) { [weak self] in self?.finish($0) }
    }
    func saveNotes(to u: URL) { act { try $0.notes().write(to: u, options: .atomic) } }
    func saveNotes() {
        let p = NSSavePanel()
        p.nameFieldStringValue = "Novrin Photos notes.json"
        p.begin { [weak self] r in if r == .OK, let u = p.url { self?.saveNotes(to: u) } }
    }
    func replaceLibrary(_ copy: String?) { act { try $0.replace(with: copy) } }
}

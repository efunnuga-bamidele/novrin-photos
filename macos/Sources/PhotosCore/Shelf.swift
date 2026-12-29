import Foundation

public struct Folder: Codable, Equatable, Identifiable, Sendable {
    public let id: Int64
    public var root: Root
    public var name: String { root.path == "/" ? "/" : Paths.name(root.path) }
}

/// One file with a picture or video in it, for its whole life. Albums point to the number, not to the path.
public struct Photo: Equatable, Identifiable, Sendable {
    public enum State: Int, Sendable { case there = 0, missing, trashed }
    /// How far the app is with it.
    public enum Step: Int, Sendable { case waiting = 0, done, failed }
    public let id: Int64
    // The file
    public internal(set) var folder: Int64, path: String, size: Int64, changed: Int64
    var number: Int64
    public internal(set) var state = State.there
    /// When it was found to be missing.
    var gone: Int64 = 0
    // What is in it
    public internal(set) var kind = Kind.picture, width = 0, height = 0, frames = 1
    /// The camera's clock, see `Wall`.
    public internal(set) var taken: Int64 = 0
    public internal(set) var isFileDate = true
    public internal(set) var camera: String?, lens: String?, exposure: String?
    public internal(set) var latitude: Double?, longitude: Double?, altitude: Double?
    public internal(set) var duration = 0.0
    var pair: String?
    /// SHA-256 of the whole file; for videos of size and samples.
    public internal(set) var print: Data?
    public internal(set) var look = Step.waiting, study = Step.waiting, reason: String?
    var tries = 0
    /// Faces that were counted, or -1 while nobody looked.
    public internal(set) var faces = -1
    // What the user made
    public var favourite = false, hidden = false, rating = 0, caption = ""
    public var edit: Edit?

    init(id: Int64, folder: Int64, path: String, size: Int64, changed: Int64, number: Int64) { (self.id, self.folder, self.path, self.size, self.changed, self.number) = (id, folder, path, size, changed, number) }
    public var name: String { Paths.name(path) }
    public var place: (latitude: Double, longitude: Double)? { latitude.flatMap { a in longitude.map { (a, $0) } } }
    /// It was looked at once, so there is something to show.
    public var isKnown: Bool { width > 0 }
    var hasNotes: Bool { favourite || hidden || rating > 0 || !caption.isEmpty || edit != nil }
    /// Width and height as shown, with the edit.
    public var shown: (width: Int, height: Int) { edit?.size(width, height) ?? (width, height) }
}

public struct Album: Equatable, Identifiable, Sendable {
    public let id: Int64
    public var name: String
    /// In the order they were added.
    public internal(set) var members: [Int64] = []
    /// A smart album has rules instead of members.
    public var rules: Filter?
}

/// Everything the window shows, in memory. A copy of it is handed over; the engine keeps its own.
public struct Shelf: Sendable {
    /// By their number.
    public internal(set) var photos: [Photo] = []
    public internal(set) var folders: [Folder] = [], albums: [Album] = []
    public internal(set) var tags: [Int64: [String]] = [:]
    /// Folders whose disk is not there at the moment.
    public internal(set) var away: Set<Int64> = []
    /// The still of a Live Photo and its video, and the other way round.
    public private(set) var video: [Int64: Int64] = [:], still: [Int64: Int64] = [:]
    /// What belongs into the grid, newest first.
    public private(set) var order: [Int64] = []
    /// Rises with every change.
    public internal(set) var turn = 0
    public init() {}

    func index(_ id: Int64) -> Int? {
        var a = 0, b = photos.count
        while a < b { let m = (a + b) / 2; if photos[m].id < id { a = m + 1 } else { b = m } }
        return a < photos.count && photos[a].id == id ? a : nil
    }
    public func photo(_ id: Int64) -> Photo? { index(id).map { photos[$0] } }
    public func folder(_ id: Int64) -> Folder? { folders.first { $0.id == id } }
    /// The picture's file is there, and its disk too.
    public func isReachable(_ p: Photo) -> Bool { p.state == .there && !away.contains(p.folder) && folders.contains { $0.id == p.folder } }
    /// The whole path, as far as it is known.
    public func url(_ p: Photo) -> URL? { folder(p.folder).map { URL(fileURLWithPath: Paths.join($0.root.path, p.path)) } }
    func hasNotes(_ p: Photo) -> Bool { p.hasNotes || tags[p.id] != nil || albums.contains { $0.members.contains(p.id) } }
    /// All numbers with something the user made.
    func noted() -> Set<Int64> { var s = Set(tags.keys); for a in albums { s.formUnion(a.members) }; for p in photos where p.hasNotes { s.insert(p.id) }; return s }

    /// Works out the Live Photos and the order again, after pictures came, went or changed.
    mutating func arrange() {
        (video, still) = ([:], [:])
        var stills: [String: Int64] = [:]
        func key(_ p: Photo) -> String? { p.pair.map { "\(p.folder)/\(Paths.folder(p.path))\n\($0)" } }
        for p in photos where p.state == .there && p.kind != .video { if let k = key(p), stills[k] == nil { stills[k] = p.id } }
        if !stills.isEmpty { for p in photos where p.state == .there && p.kind == .video { if let k = key(p), let s = stills[k], video[s] == nil { video[s] = p.id; still[p.id] = s } } }
        let mine = Set(folders.map(\.id))
        var all: [(Int64, Int64)] = []
        all.reserveCapacity(photos.count)
        for p in photos where p.state == .there && p.width > 0 && mine.contains(p.folder) && still[p.id] == nil { all.append((p.taken, p.id)) }
        all.sort { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 > $1.1 }
        order = all.map(\.1)
        turn += 1
    }

    /// Pictures that the user worked on and that are not at their place any more.
    public var lost: [Photo] { let n = noted(); return photos.filter { $0.state == .missing && n.contains($0.id) } }
    public var unread: [Photo] { photos.filter { $0.look == .failed && $0.state == .there } }
    public var allTags: [String] { Array(Set(tags.values.joined())).sorted { $0.localizedStandardCompare($1) == .orderedAscending } }
    public var cameras: [String] { Array(Set(order.lazy.compactMap { self.photo($0)?.camera })).sorted { $0.localizedStandardCompare($1) == .orderedAscending } }
}

/// Years, months or days of a list that is in order.
public enum Span: Int, CaseIterable, Sendable {
    case years = 0, months, days
    public var title: String { switch self { case .years: "Years"; case .months: "Months"; case .days: "Days" } }
}
public struct Stretch: Equatable, Sendable {
    public let year: Int, month: Int, day: Int
    public let range: Range<Int>
    public var title: String {
        let t = Wall.seconds(max(1826, year), max(1, month), max(1, day)) ?? 0
        return month == 0 ? String(year) : day == 0 ? Wall.text(t, "MMMMy") : Wall.text(t, "EEEEdMMMMy")
    }
}
/// A list of pictures as it is shown, with its headings.
public struct Shown: Equatable, Sendable {
    public var ids: [Int64] = [], stretches: [Stretch] = []
    public init() {}
    /// Headings only fit when the list is in the order of the days.
    public init(_ ids: [Int64], by span: Span?, in shelf: Shelf) {
        self.ids = ids
        guard let span else { stretches = ids.isEmpty ? [] : [Stretch(year: 0, month: 0, day: 0, range: 0..<ids.count)]; return }
        var start = 0, last: (Int, Int, Int)?
        for (n, id) in ids.enumerated() {
            guard let p = shelf.photo(id) else { continue }
            let d = Wall.day(p.taken), now = (d.year, span == .years ? 0 : d.month, span == .days ? d.day : 0)
            if let l = last, l != now { stretches.append(Stretch(year: l.0, month: l.1, day: l.2, range: start..<n)); start = n }
            last = now
        }
        if let l = last { stretches.append(Stretch(year: l.0, month: l.1, day: l.2, range: start..<ids.count)) }
    }
}
